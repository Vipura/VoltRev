import 'dart:math' as math;

import '../../physics/telemetry_frame.dart';
import 'elm327_parser.dart';

/// Freshness state of incoming OBD-II telemetry samples.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
enum ObdFreshness { fresh, degraded, stale }

/// Pure-Dart rate-adaptive smoother, between-sample speed/RPM predictor,
/// brake estimator, and 750 ms staleness watchdog with stable-recovery
/// hysteresis.
///
/// Adapts smoothing time constants automatically to the measured OBD update
/// rate (tighter on fast 30–50 Hz USB, smoother on slower/jitterier 5–15 Hz
/// BLE) and never allocates inside [sampleAt] on the 100 Hz physics tick.
class ObdTelemetrySmoother {
  /// Maximum linear extrapolation horizon (seconds) between OBD updates.
  static const double maxPredictHorizonSec = 0.16;

  /// Staleness thresholds (seconds):
  /// - `> 350 ms`: hold speed (stop extrapolating), mark degraded.
  /// - `> 750 ms`: enter stale fallback (switch to sensor fusion + HUD badge).
  static const double degradedThresholdSec = 0.35;
  static const double staleThresholdSec = 0.75;

  /// Consecutive valid samples (within [staleThresholdSec] of each other)
  /// required to leave stale fallback and return automatically to OBD.
  static const int stableRecoverySampleCount = 3;

  /// Plausible longitudinal acceleration clamp (m/s^2).
  static const double maxPlausibleAccelMps2 = 10.0;

  /// Plausible engine RPM slew clamp (RPM/s) for between-sample prediction.
  static const double maxPlausibleRpmRatePerSec = 14000.0;

  /// Bounds for update-rate-adaptive exponential smoothing time constants (s).
  static const double minThrottleSmoothTauSec = 0.025;
  static const double maxThrottleSmoothTauSec = 0.140;
  static const double minSpeedSmoothTauSec = 0.020;
  static const double maxSpeedSmoothTauSec = 0.120;
  static const double minRpmSmoothTauSec = 0.020;
  static const double maxRpmSmoothTauSec = 0.120;
  static const double accelSmoothTauSec = 0.080;
  static const double brakeSmoothTauSec = 0.045;

  /// Deceleration threshold (m/s^2) with closed pedal indicating active braking.
  static const double brakeDecelThresholdMps2 = -1.2;
  static const double fullBrakeDecelRefMps2 = 6.5;

  /// Speed threshold below which vehicle is treated as stationary (m/s).
  static const double stationarySpeedMps = 0.15;

  /// Idle decay time constant (s) once OBD goes stale without sensor fallback.
  static const double staleDecayTauSec = 1.0;

  double _lastRawSpeedMps = 0.0;
  double _lastSpeedTimestampSec = 0.0;
  double _smoothedSpeedMps = 0.0;
  bool _hasSpeedSample = false;

  double _lastRawRpm = 0.0;
  double _lastRpmTimestampSec = 0.0;
  double _smoothedRpm = 0.0;
  double _estimatedRpmRate = 0.0;
  bool _hasRpmSample = false;

  double _estimatedAccelMps2 = 0.0;
  double _targetThrottle = 0.0;
  double _smoothedThrottle = 0.0;
  double _smoothedBrake = 0.0;

  double _lastAnySampleSec = -10.0;
  double _lastReadSec = 0.0;
  double _emaSamplePeriodSec = 0.04; // Defaults to ~25 Hz until measured.
  bool _hasEverReceivedSample = false;

  bool _inStaleFallback = false;
  int _recoveryStreak = 0;

  /// True once at least one valid RPM PID (`0x0C`) reading has been ingested.
  bool get hasRpmSample => _hasRpmSample;

  /// Estimated sample period (s) derived from inter-arrival timing or explicit Hz.
  double get estimatedSamplePeriodSec => _emaSamplePeriodSec;

  /// Current rate-adaptive throttle smoothing time constant (seconds).
  double get currentThrottleSmoothTauSec => (_emaSamplePeriodSec * 0.65).clamp(
    minThrottleSmoothTauSec,
    maxThrottleSmoothTauSec,
  );

  /// Current rate-adaptive speed smoothing time constant (seconds).
  double get currentSpeedSmoothTauSec => (_emaSamplePeriodSec * 0.55).clamp(
    minSpeedSmoothTauSec,
    maxSpeedSmoothTauSec,
  );

  /// Current rate-adaptive RPM smoothing time constant (seconds).
  double get currentRpmSmoothTauSec => (_emaSamplePeriodSec * 0.55).clamp(
    minRpmSmoothTauSec,
    maxRpmSmoothTauSec,
  );

  void reset() {
    _lastRawSpeedMps = 0.0;
    _lastSpeedTimestampSec = 0.0;
    _smoothedSpeedMps = 0.0;
    _hasSpeedSample = false;
    _lastRawRpm = 0.0;
    _lastRpmTimestampSec = 0.0;
    _smoothedRpm = 0.0;
    _estimatedRpmRate = 0.0;
    _hasRpmSample = false;
    _estimatedAccelMps2 = 0.0;
    _targetThrottle = 0.0;
    _smoothedThrottle = 0.0;
    _smoothedBrake = 0.0;
    _lastAnySampleSec = -10.0;
    _lastReadSec = 0.0;
    _emaSamplePeriodSec = 0.04;
    _hasEverReceivedSample = false;
    _inStaleFallback = false;
    _recoveryStreak = 0;
  }

  /// Ingests a decoded [ObdPidReading] stamped at monotonic [nowSec].
  /// Optionally accepts [measuredRateHz] and worker-measured [sampleDtSec] so
  /// main-isolate UI jank never distorts acceleration / RPM-slope derivatives,
  /// while [nowSec] remains the single monotonic clock for staleness age.
  void ingestSample(
    ObdPidReading reading,
    double nowSec, {
    double? measuredRateHz,
    double? sampleDtSec,
  }) {
    if (!reading.hasAnyValue || !nowSec.isFinite) return;

    final validWorkerDt =
        sampleDtSec != null &&
        sampleDtSec.isFinite &&
        sampleDtSec >= 0.005 &&
        sampleDtSec <= 1.0;

    final gapSec = _hasEverReceivedSample ? (nowSec - _lastAnySampleSec) : 0.0;
    if (_hasEverReceivedSample && gapSec > staleThresholdSec) {
      _inStaleFallback = true;
      _recoveryStreak = 1;
    } else if (_inStaleFallback) {
      _recoveryStreak++;
      if (_recoveryStreak >= stableRecoverySampleCount) {
        _inStaleFallback = false;
        _recoveryStreak = 0;
      }
    }

    if (measuredRateHz != null &&
        measuredRateHz > 0.5 &&
        measuredRateHz.isFinite) {
      final period = (1.0 / measuredRateHz).clamp(0.015, 0.30);
      _emaSamplePeriodSec += (period - _emaSamplePeriodSec) * 0.35;
    } else if (validWorkerDt && sampleDtSec <= 0.50) {
      _emaSamplePeriodSec += (sampleDtSec - _emaSamplePeriodSec) * 0.25;
    } else if (_hasEverReceivedSample && gapSec >= 0.01 && gapSec <= 0.50) {
      _emaSamplePeriodSec += (gapSec - _emaSamplePeriodSec) * 0.25;
    }

    _hasEverReceivedSample = true;
    _lastAnySampleSec = nowSec;

    final speed = reading.speedMps;
    if (speed != null && speed.isFinite && speed >= 0.0) {
      final safeSpeed = speed.clamp(0.0, 100.0);
      if (_hasSpeedSample) {
        final arrivalDt = nowSec - _lastSpeedTimestampSec;
        final dt = validWorkerDt ? sampleDtSec : arrivalDt;
        if (dt >= 0.005 && dt <= 1.0) {
          final rawAccel = ((safeSpeed - _lastRawSpeedMps) / dt).clamp(
            -maxPlausibleAccelMps2,
            maxPlausibleAccelMps2,
          );
          final alpha = 1.0 - math.exp(-dt / accelSmoothTauSec);
          _estimatedAccelMps2 += (rawAccel - _estimatedAccelMps2) * alpha;
        } else if (arrivalDt > 1.0) {
          _estimatedAccelMps2 = 0.0;
        }
      } else {
        _smoothedSpeedMps = safeSpeed;
      }
      _lastRawSpeedMps = safeSpeed;
      _lastSpeedTimestampSec = nowSec;
      _hasSpeedSample = true;
      if (safeSpeed < stationarySpeedMps) {
        _estimatedAccelMps2 = 0.0;
      }
    }

    final rpm = reading.rpm;
    if (rpm != null && rpm.isFinite && rpm >= 0.0) {
      final safeRpm = rpm.clamp(0.0, 16000.0);
      if (_hasRpmSample) {
        final arrivalDt = nowSec - _lastRpmTimestampSec;
        final dt = validWorkerDt ? sampleDtSec : arrivalDt;
        if (dt >= 0.005 && dt <= 1.0) {
          final rawSlope = ((safeRpm - _lastRawRpm) / dt).clamp(
            -maxPlausibleRpmRatePerSec,
            maxPlausibleRpmRatePerSec,
          );
          final alpha = 1.0 - math.exp(-dt / accelSmoothTauSec);
          _estimatedRpmRate += (rawSlope - _estimatedRpmRate) * alpha;
        } else if (arrivalDt > 1.0) {
          _estimatedRpmRate = 0.0;
        }
      } else {
        _smoothedRpm = safeRpm;
      }
      _lastRawRpm = safeRpm;
      _lastRpmTimestampSec = nowSec;
      _hasRpmSample = true;
    }

    final throttle = reading.throttle;
    if (throttle != null && throttle.isFinite) {
      _targetThrottle = throttle.clamp(0.0, 1.0);
    }
  }

  /// Returns current freshness state at monotonic [nowSec].
  ObdFreshness freshnessAt(double nowSec) {
    if (!_hasEverReceivedSample) return ObdFreshness.stale;
    final age = nowSec - _lastAnySampleSec;
    if (age > staleThresholdSec) return ObdFreshness.stale;
    if (_inStaleFallback) return ObdFreshness.stale;
    if (age > degradedThresholdSec) return ObdFreshness.degraded;
    return ObdFreshness.fresh;
  }

  /// True when OBD data has been absent for > 750 ms OR has not yet produced
  /// [stableRecoverySampleCount] consecutive valid samples after a dropout.
  bool isStaleFallbackActiveAt(double nowSec) {
    if (!_hasEverReceivedSample) return true;
    final age = nowSec - _lastAnySampleSec;
    if (age > staleThresholdSec) {
      _inStaleFallback = true;
      _recoveryStreak = 0;
      return true;
    }
    return _inStaleFallback;
  }

  /// Produces a smooth, rate-adaptively interpolated [TelemetryFrame] at
  /// monotonic [nowSec]. Synchronous and allocation-minimal for 100 Hz physics.
  TelemetryFrame sampleAt(double nowSec, {bool useDirectRpm = false}) {
    final dtRead = (_lastReadSec > 0.0 && nowSec > _lastReadSec)
        ? (nowSec - _lastReadSec).clamp(0.001, 0.1)
        : 0.01;
    _lastReadSec = nowSec;

    final isFallback = isStaleFallbackActiveAt(nowSec);
    final freshness = freshnessAt(nowSec);

    if (isFallback || freshness == ObdFreshness.stale) {
      // Smoothly decay toward safe idle so audio never freezes at high RPM
      // when sensor fallback is unavailable.
      final decayAlpha = 1.0 - math.exp(-dtRead / staleDecayTauSec);
      _smoothedThrottle += (0.0 - _smoothedThrottle) * decayAlpha;
      _smoothedBrake += (0.0 - _smoothedBrake) * decayAlpha;
      _smoothedSpeedMps *= (1.0 - decayAlpha);
      _lastRawSpeedMps *= (1.0 - decayAlpha);
      if (_smoothedSpeedMps < 0.05) {
        _smoothedSpeedMps = 0.0;
        _lastRawSpeedMps = 0.0;
      }
      if (_hasRpmSample) {
        _smoothedRpm *= (1.0 - decayAlpha);
      }
      return TelemetryFrame(
        speedMps: _smoothedSpeedMps,
        forwardAccelMps2: 0.0,
        throttle: _smoothedThrottle.clamp(0.0, 1.0),
        brake: _smoothedBrake.clamp(0.0, 1.0),
        isStationary: _smoothedSpeedMps < stationarySpeedMps,
        isCalibrated: false,
        sourceKind: TelemetrySourceKind.obd,
        gpsConfidence: 0.0,
        measuredRpm: null,
      );
    }

    // Extrapolate speed between fresh OBD samples, then smooth with
    // update-rate-adaptive time constant to eliminate BLE jitter steps.
    final horizon = math.min(maxPredictHorizonSec, _emaSamplePeriodSec * 1.5);
    final double targetSpeed;
    if (!_hasSpeedSample) {
      targetSpeed = 0.0;
    } else if (freshness == ObdFreshness.fresh) {
      final ageSinceSpeed = (nowSec - _lastSpeedTimestampSec).clamp(
        0.0,
        horizon,
      );
      targetSpeed = (_lastRawSpeedMps + _estimatedAccelMps2 * ageSinceSpeed)
          .clamp(0.0, 100.0);
    } else {
      targetSpeed = _lastRawSpeedMps;
    }
    final speedAlpha = 1.0 - math.exp(-dtRead / currentSpeedSmoothTauSec);
    _smoothedSpeedMps =
        (_smoothedSpeedMps + (targetSpeed - _smoothedSpeedMps) * speedAlpha)
            .clamp(0.0, 100.0);
    if (_lastRawSpeedMps < stationarySpeedMps && _smoothedSpeedMps < 0.08) {
      _smoothedSpeedMps = 0.0;
    }

    double? directRpm;
    if (useDirectRpm && _hasRpmSample) {
      final double targetRpm;
      if (freshness == ObdFreshness.fresh) {
        final ageSinceRpm = (nowSec - _lastRpmTimestampSec).clamp(0.0, horizon);
        targetRpm = (_lastRawRpm + _estimatedRpmRate * ageSinceRpm).clamp(
          0.0,
          16000.0,
        );
      } else {
        targetRpm = _lastRawRpm;
      }
      final rpmAlpha = 1.0 - math.exp(-dtRead / currentRpmSmoothTauSec);
      _smoothedRpm = (_smoothedRpm + (targetRpm - _smoothedRpm) * rpmAlpha)
          .clamp(0.0, 16000.0);
      directRpm = _smoothedRpm;
    }

    final throttleAlpha = 1.0 - math.exp(-dtRead / currentThrottleSmoothTauSec);
    _smoothedThrottle =
        (_smoothedThrottle +
                (_targetThrottle - _smoothedThrottle) * throttleAlpha)
            .clamp(0.0, 1.0);

    final targetBrake =
        (_smoothedThrottle < 0.06 &&
            _smoothedSpeedMps > stationarySpeedMps &&
            _estimatedAccelMps2 < brakeDecelThresholdMps2)
        ? ((-_estimatedAccelMps2 + brakeDecelThresholdMps2) /
                  fullBrakeDecelRefMps2)
              .clamp(0.0, 1.0)
        : 0.0;
    final brakeAlpha = 1.0 - math.exp(-dtRead / brakeSmoothTauSec);
    _smoothedBrake =
        (_smoothedBrake + (targetBrake - _smoothedBrake) * brakeAlpha).clamp(
          0.0,
          1.0,
        );

    return TelemetryFrame(
      speedMps: _smoothedSpeedMps,
      forwardAccelMps2: freshness == ObdFreshness.fresh
          ? _estimatedAccelMps2
          : 0.0,
      throttle: _smoothedThrottle,
      brake: _smoothedBrake,
      isStationary: _smoothedSpeedMps < stationarySpeedMps,
      isCalibrated: true,
      sourceKind: TelemetrySourceKind.obd,
      gpsConfidence: freshness == ObdFreshness.fresh ? 1.0 : 0.4,
      measuredRpm: directRpm,
    );
  }
}
