import 'dart:math' as math;

import '../physics/telemetry_frame.dart';

/// Pure-Dart 2-state 1D Kalman filter (`[speedMps, accelBiasMps2]`) fusing
/// 50–100 Hz gravity-compensated forward acceleration with 1–10 Hz GPS speed,
/// Zero-Velocity Updates (ZUPT), bump/lateral-G rejection, GPS jump clamping,
/// road-grade bias tracking, and virtual throttle/brake estimation.
///
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class SpeedFusionFilter {
  SpeedFusionFilter();

  /// Process noise variance for velocity prediction (`(m/s)^2 / s`).
  static const double processNoiseSpeed = 0.25;

  /// Process noise variance for accelerometer/road-grade bias (`(m/s^2)^2 / s`).
  static const double processNoiseBias = 0.04;

  /// Minimum GPS measurement standard deviation (m/s) to avoid over-trusting
  /// quantized or noisy fixes.
  static const double minGpsSpeedStdMps = 0.45;

  /// Horizontal GPS accuracy ceiling (m) above which speed fixes are ignored.
  static const double maxAcceptedGpsHorizontalAccuracyM = 35.0;

  /// Maximum plausible single-fix GPS speed jump (m/s) when GPS is fresh.
  static const double maxGpsSpeedJumpMps = 12.0;

  /// Tolerance (m/s) within which a second consecutive GPS fix confirms a real
  /// step change rather than a single-fix outlier.
  static const double gpsJumpConfirmToleranceMps = 6.0;

  /// Hard clamp on tracked accelerometer/grade bias (m/s^2, ~20 deg slope).
  static const double maxTrackedBiasMps2 = 3.5;

  /// Maximum plausible forward acceleration before spike rejection (m/s^2).
  static const double maxPlausibleAccelMps2 = 16.0;

  /// Low-pass smoothing time constant (s) for raw IMU forward acceleration.
  static const double accelFilterTauSec = 0.045;

  /// Thresholds for bump / hard-cornering rejection.
  static const double highGyroRateRadPerSec = 1.2;
  static const double gyroDecayTauSec = 0.25;
  static const double bumpVerticalThresholdMps2 = 3.5;
  static const double highLateralGThresholdMps2 = 3.0;
  static const double bumpThrottleHoldTauSec = 0.80;

  /// Stationary ZUPT detection thresholds.
  static const double zuptMaxGpsSpeedMps = 0.45;
  static const double zuptNoGpsMaxSpeedMps = 1.2;
  static const double zuptMaxAccelAbsMps2 = 0.35;
  static const double zuptHoldDurationSec = 0.40;
  static const double zuptMeasurementVar = 0.01;

  /// GPS staleness window (s) after which confidence decays and gentle coast
  /// damping prevents unbounded drift inside tunnels.
  static const double gpsStaleThresholdSec = 3.0;
  static const double gpsLostDecayTauSec = 6.0;

  /// Road-load compensation & throttle/brake mapping constants.
  static const double rollingDragMps2 = 0.18;
  static const double aeroDragCoeff = 0.0009;
  static const double fullThrottleAccelRefMps2 = 4.2;
  static const double throttleDeadbandMps2 = 0.15;
  static const double brakeDeadbandMps2 = 0.55;
  static const double fullBrakeDecelRefMps2 = 6.5;
  static const double pedalSmoothTauSec = 0.055;

  // 2-state Kalman vector: speed (m/s) and accel/grade bias (m/s^2).
  double _speedMps = 0.0;
  double _accelBiasMps2 = 0.0;

  // Symmetric 2x2 covariance matrix P.
  double _p00 = 1.0;
  double _p01 = 0.0;
  double _p11 = 0.5;

  double _filteredForwardAccel = 0.0;
  double _lastCorrectedAccel = 0.0;
  double _smoothedThrottle = 0.0;
  double _smoothedBrake = 0.0;

  double _timeSinceGpsSec = 10.0;
  double _lastGpsSpeedMps = 0.0;
  double? _pendingJumpSpeedMps;
  bool _hasEverHadGps = false;
  double _stillTimerSec = 0.0;
  double _latestGyroMagRadPerSec = 0.0;

  double get speedMps => _speedMps;
  double get accelBiasMps2 => _accelBiasMps2;
  double get forwardAccelMps2 => _lastCorrectedAccel;
  double get throttle => _smoothedThrottle;
  double get brake => _smoothedBrake;
  bool get isStationary => _speedMps < 0.25 && _stillTimerSec >= 0.2;

  /// Resets filter states (e.g. after recalibration or mode switch).
  void reset() {
    _speedMps = 0.0;
    _accelBiasMps2 = 0.0;
    _p00 = 1.0;
    _p01 = 0.0;
    _p11 = 0.5;
    _filteredForwardAccel = 0.0;
    _lastCorrectedAccel = 0.0;
    _smoothedThrottle = 0.0;
    _smoothedBrake = 0.0;
    _timeSinceGpsSec = 10.0;
    _lastGpsSpeedMps = 0.0;
    _pendingJumpSpeedMps = null;
    _hasEverHadGps = false;
    _stillTimerSec = 0.0;
    _latestGyroMagRadPerSec = 0.0;
  }

  /// Records the latest gyroscope angular rate magnitude (rad/s) so sudden
  /// phone tilt/jolt events damp spurious accelerometer spikes.
  void updateGyroMagnitude(double angularRateRadPerSec) {
    if (!angularRateRadPerSec.isFinite) return;
    _latestGyroMagRadPerSec = angularRateRadPerSec.abs();
  }

  /// High-rate IMU prediction step (50–100 Hz) using gravity-removed forward
  /// acceleration [forwardAccelMps2] and timestep [dtSec].
  void predictImu(
    double forwardAccelMps2,
    double dtSec, {
    double lateralAccelMps2 = 0.0,
    double verticalAccelMps2 = 0.0,
  }) {
    if (!forwardAccelMps2.isFinite || !dtSec.isFinite || dtSec <= 0.0) return;
    final dt = dtSec.clamp(0.001, 0.1);

    final clampedRaw = forwardAccelMps2.clamp(
      -maxPlausibleAccelMps2,
      maxPlausibleAccelMps2,
    );

    final safeLat = lateralAccelMps2.isFinite ? lateralAccelMps2.abs() : 0.0;
    final safeVert = verticalAccelMps2.isFinite ? verticalAccelMps2.abs() : 0.0;
    final isBumpOrHardTurn =
        safeVert > bumpVerticalThresholdMps2 ||
        safeLat > highLateralGThresholdMps2 ||
        _latestGyroMagRadPerSec > highGyroRateRadPerSec;

    // Decay stale gyro magnitude over time so a stalled gyro never latches.
    _latestGyroMagRadPerSec *= math.exp(-dt / gyroDecayTauSec);

    // Hold filtered forward acceleration during potholes/hard turns to reject
    // vertical/lateral crosstalk; otherwise low-pass track normally.
    if (!isBumpOrHardTurn) {
      final lpAlpha = 1.0 - math.exp(-dt / accelFilterTauSec);
      _filteredForwardAccel += (clampedRaw - _filteredForwardAccel) * lpAlpha;
    }

    final correctedAccel = _filteredForwardAccel - _accelBiasMps2;
    _lastCorrectedAccel = correctedAccel;
    _timeSinceGpsSec += dt;

    // State prediction: v' = v + (a - b)*dt, b' = b
    _speedMps = (_speedMps + correctedAccel * dt).clamp(0.0, 100.0);

    // Covariance prediction: P' = F * P * F^T + Q, F = [[1, -dt], [0, 1]]
    final p00New =
        _p00 - 2.0 * dt * _p01 + dt * dt * _p11 + processNoiseSpeed * dt;
    final p01New = _p01 - dt * _p11;
    final p11New = _p11 + processNoiseBias * dt;
    _p00 = p00New;
    _p01 = p01New;
    _p11 = p11New;

    // Stationary detection for ZUPT (Zero-Velocity Update).
    // When GPS has not locked yet, only allow ZUPT at low speeds so IMU-only
    // cruising is never slammed to 0 m/s.
    final gpsSaysStill = _hasEverHadGps
        ? (_timeSinceGpsSec <= gpsStaleThresholdSec &&
              _lastGpsSpeedMps <= zuptMaxGpsSpeedMps)
        : _speedMps <= zuptNoGpsMaxSpeedMps;
    final accelStill =
        !isBumpOrHardTurn && correctedAccel.abs() <= zuptMaxAccelAbsMps2;

    if (gpsSaysStill && accelStill) {
      _stillTimerSec += dt;
      if (_stillTimerSec >= zuptHoldDurationSec) {
        _applySpeedMeasurement(0.0, zuptMeasurementVar);
        if (_speedMps < 0.08) _speedMps = 0.0;
      }
    } else if (!isBumpOrHardTurn) {
      _stillTimerSec = 0.0;
    }

    // Gentle speed decay when GPS is lost (e.g. long tunnel) and accel is near zero.
    if (_timeSinceGpsSec > gpsStaleThresholdSec &&
        correctedAccel.abs() < 0.45) {
      _speedMps *= math.exp(-dt / gpsLostDecayTauSec);
    }

    // Estimate virtual throttle & brake demand from bias-corrected acceleration
    // plus aerodynamic & rolling resistance at current speed.
    final roadLoad = _speedMps > 0.35
        ? rollingDragMps2 + aeroDragCoeff * _speedMps * _speedMps
        : 0.0;
    final propulsiveAccel = correctedAccel + roadLoad;

    if (isBumpOrHardTurn) {
      // Hold / gently damp throttle toward speed-dependent road-load baseline
      // during potholes and sweeping corners instead of cutting to 0.0.
      final baselineThrottle = _speedMps > 0.35
          ? ((roadLoad - throttleDeadbandMps2) / fullThrottleAccelRefMps2)
                .clamp(0.0, 1.0)
          : 0.0;
      final holdAlpha = 1.0 - math.exp(-dt / bumpThrottleHoldTauSec);
      _smoothedThrottle =
          (_smoothedThrottle +
                  (baselineThrottle - _smoothedThrottle) * holdAlpha)
              .clamp(0.0, 1.0);
      _smoothedBrake = (_smoothedBrake * (1.0 - holdAlpha)).clamp(0.0, 1.0);
    } else {
      double targetThrottle = 0.0;
      double targetBrake = 0.0;
      if (correctedAccel < -brakeDeadbandMps2 && _speedMps > 0.3) {
        targetBrake =
            ((-correctedAccel - brakeDeadbandMps2) / fullBrakeDecelRefMps2)
                .clamp(0.0, 1.0);
      } else if (propulsiveAccel > throttleDeadbandMps2 &&
          (_speedMps > 0.25 || correctedAccel > 0.35)) {
        targetThrottle =
            ((propulsiveAccel - throttleDeadbandMps2) /
                    fullThrottleAccelRefMps2)
                .clamp(0.0, 1.0);
      }

      final pedalAlpha = 1.0 - math.exp(-dt / pedalSmoothTauSec);
      _smoothedThrottle =
          (_smoothedThrottle +
                  (targetThrottle - _smoothedThrottle) * pedalAlpha)
              .clamp(0.0, 1.0);
      _smoothedBrake =
          (_smoothedBrake + (targetBrake - _smoothedBrake) * pedalAlpha).clamp(
            0.0,
            1.0,
          );
    }
  }

  /// Low-rate GPS measurement update (1–10 Hz). Ignores invalid, low-accuracy,
  /// or physically impossible single-fix speed jump spikes.
  void updateGps({
    required double speedMps,
    required bool hasSpeed,
    double speedAccuracyMps = 0.8,
    bool hasSpeedAccuracy = false,
    double horizontalAccuracyM = 10.0,
    bool hasHorizontalAccuracy = true,
  }) {
    if (!hasSpeed || !speedMps.isFinite || speedMps < 0.0) return;
    if (hasHorizontalAccuracy &&
        horizontalAccuracyM > maxAcceptedGpsHorizontalAccuracyM) {
      return;
    }

    final safeSpeed = speedMps.clamp(0.0, 100.0);

    // Reject single-fix GPS speed jump outliers, but recover smoothly with a
    // clamped step if a second consecutive fix confirms the new speed.
    var effectiveSpeed = safeSpeed;
    if (_hasEverHadGps &&
        _timeSinceGpsSec <= gpsStaleThresholdSec &&
        (safeSpeed - _speedMps).abs() > maxGpsSpeedJumpMps) {
      final pending = _pendingJumpSpeedMps;
      if (pending != null &&
          (safeSpeed - pending).abs() <= gpsJumpConfirmToleranceMps) {
        _pendingJumpSpeedMps = null;
        effectiveSpeed =
            (_speedMps +
                    (safeSpeed - _speedMps).clamp(
                      -maxGpsSpeedJumpMps,
                      maxGpsSpeedJumpMps,
                    ))
                .clamp(0.0, 100.0);
      } else {
        _pendingJumpSpeedMps = safeSpeed;
        return;
      }
    } else {
      _pendingJumpSpeedMps = null;
    }

    final stdMps =
        hasSpeedAccuracy && speedAccuracyMps.isFinite && speedAccuracyMps > 0.0
        ? math.max(minGpsSpeedStdMps, speedAccuracyMps)
        : 0.85;
    final measurementVar = stdMps * stdMps;

    // Seed speed directly on the very first valid GPS fix if starting from cold.
    if (!_hasEverHadGps && _speedMps < 0.5) {
      _hasEverHadGps = true;
      _lastGpsSpeedMps = effectiveSpeed;
      _timeSinceGpsSec = 0.0;
      _speedMps = effectiveSpeed;
      _p00 = measurementVar;
      return;
    }

    _hasEverHadGps = true;
    _lastGpsSpeedMps = effectiveSpeed;
    _timeSinceGpsSec = 0.0;

    _applySpeedMeasurement(effectiveSpeed, measurementVar);
  }

  void _applySpeedMeasurement(double measuredSpeedMps, double measurementVar) {
    final innovation = measuredSpeedMps - _speedMps;
    final s = _p00 + measurementVar;
    if (s <= 1e-9) return;

    final k0 = _p00 / s;
    final k1 = _p01 / s;

    _speedMps = (_speedMps + k0 * innovation).clamp(0.0, 100.0);
    _accelBiasMps2 = (_accelBiasMps2 + k1 * innovation).clamp(
      -maxTrackedBiasMps2,
      maxTrackedBiasMps2,
    );

    final p00Next = (1.0 - k0) * _p00;
    final p01Next = (1.0 - k0) * _p01;
    final p11Next = _p11 - k1 * _p01;
    _p00 = math.max(1e-6, p00Next);
    _p01 = p01Next;
    _p11 = math.max(1e-6, p11Next);
  }

  /// Produces an immutable [TelemetryFrame] snapshot for `DrivetrainPhysics`.
  TelemetryFrame toTelemetryFrame({required bool isCalibrated}) {
    final gpsConfidence = !_hasEverHadGps
        ? 0.0
        : (_timeSinceGpsSec <= gpsStaleThresholdSec
              ? 1.0
              : math.exp(-(_timeSinceGpsSec - gpsStaleThresholdSec) / 4.0));

    return TelemetryFrame(
      speedMps: _speedMps,
      forwardAccelMps2: _lastCorrectedAccel,
      throttle: _smoothedThrottle.clamp(0.0, 1.0),
      brake: _smoothedBrake.clamp(0.0, 1.0),
      isStationary: isStationary,
      isCalibrated: isCalibrated,
      sourceKind: TelemetrySourceKind.live,
      gpsConfidence: gpsConfidence.clamp(0.0, 1.0),
    );
  }
}
