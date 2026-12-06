import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../physics/telemetry_frame.dart';
import 'mount_calibrator.dart';
import 'speed_fusion_filter.dart';
import 'telemetry_source.dart';
import 'vec3.dart';

/// Location access state reported by [SensorPlatformAdapter.ensureLocationAccess].
enum LocationAccessResult { granted, serviceDisabled, denied, deniedForever }

/// Hardware-timestamped 3-axis IMU reading (accelerometer m/s^2 or gyro rad/s).
class ImuSample {
  const ImuSample({required this.vector, required this.timestamp});

  final Vec3 vector;
  final DateTime timestamp;
}

/// Minimal GPS speed fix passed into [LiveSensorTelemetrySource].
class GpsFix {
  const GpsFix({
    required this.speedMps,
    required this.hasSpeed,
    required this.speedAccuracyMps,
    required this.hasSpeedAccuracy,
    required this.horizontalAccuracyM,
    required this.hasHorizontalAccuracy,
    this.timestamp,
  });

  final double speedMps;
  final bool hasSpeed;
  final double speedAccuracyMps;
  final bool hasSpeedAccuracy;
  final double horizontalAccuracyM;
  final bool hasHorizontalAccuracy;
  final DateTime? timestamp;
}

/// Thin mockable wrapper around `sensors_plus` and `geolocator` so live sensor
/// calibration, permission handling, and fusion can be tested on host.
abstract class SensorPlatformAdapter {
  Stream<ImuSample> accelerometerStream({required Duration samplingPeriod});
  Stream<ImuSample> gyroscopeStream({required Duration samplingPeriod});
  Future<LocationAccessResult> ensureLocationAccess();
  Stream<GpsFix> gpsFixStream();
}

/// Production adapter backed by `sensors_plus 7.1.1` and `geolocator 14.1.2`.
class DeviceSensorPlatformAdapter implements SensorPlatformAdapter {
  @override
  Stream<ImuSample> accelerometerStream({required Duration samplingPeriod}) {
    return accelerometerEventStream(samplingPeriod: samplingPeriod).map(
      (e) => ImuSample(vector: Vec3(e.x, e.y, e.z), timestamp: e.timestamp),
    );
  }

  @override
  Stream<ImuSample> gyroscopeStream({required Duration samplingPeriod}) {
    return gyroscopeEventStream(samplingPeriod: samplingPeriod).map(
      (e) => ImuSample(vector: Vec3(e.x, e.y, e.z), timestamp: e.timestamp),
    );
  }

  @override
  Future<LocationAccessResult> ensureLocationAccess() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      return LocationAccessResult.serviceDisabled;
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    return switch (permission) {
      LocationPermission.always ||
      LocationPermission.whileInUse => LocationAccessResult.granted,
      LocationPermission.deniedForever => LocationAccessResult.deniedForever,
      LocationPermission.denied ||
      LocationPermission.unableToDetermine => LocationAccessResult.denied,
    };
  }

  @override
  Stream<GpsFix> gpsFixStream() {
    final LocationSettings settings;
    if (defaultTargetPlatform == TargetPlatform.android) {
      settings = AndroidSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
        intervalDuration: const Duration(milliseconds: 500),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'VoltRev Live Drive',
          notificationText: 'Engine simulator & GPS speed telemetry active',
          notificationChannelName: 'VoltRev Telemetry',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      settings = AppleSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        activityType: ActivityType.automotiveNavigation,
        distanceFilter: 0,
        pauseLocationUpdatesAutomatically: false,
        allowBackgroundLocationUpdates: true,
        showBackgroundLocationIndicator: true,
      );
    } else {
      settings = const LocationSettings(
        accuracy: LocationAccuracy.bestForNavigation,
        distanceFilter: 0,
      );
    }

    return Geolocator.getPositionStream(locationSettings: settings).map(
      (pos) => GpsFix(
        speedMps: pos.speed,
        hasSpeed: pos.hasSpeed && pos.speed >= 0.0,
        speedAccuracyMps: pos.speedAccuracy,
        hasSpeedAccuracy: pos.hasSpeedAccuracy,
        horizontalAccuracyM: pos.accuracy,
        hasHorizontalAccuracy: pos.hasAccuracy,
        timestamp: pos.timestamp,
      ),
    );
  }
}

/// Live Drive [TelemetrySource] fusing 50–100 Hz accelerometer/gyroscope with
/// 1–10 Hz GPS speed through [MountCalibrator], [ForwardAxisRefiner], and
/// [SpeedFusionFilter].
class LiveSensorTelemetrySource implements TelemetrySource {
  LiveSensorTelemetrySource({
    SensorPlatformAdapter? adapter,
    Duration imuSamplingPeriod = const Duration(milliseconds: 10),
    Duration calibrationDuration = const Duration(milliseconds: 500),
    int Function()? clockMicros,
  }) : _adapter = adapter ?? DeviceSensorPlatformAdapter(),
       _imuSamplingPeriod = imuSamplingPeriod,
       _calibrationDuration = calibrationDuration,
       _clockMicros = clockMicros,
       _calibrationState = ValueNotifier<CalibrationState>(
         const CalibrationState.uncalibrated(),
       ),
       _sensorNotice = ValueNotifier<String?>(null);

  final SensorPlatformAdapter _adapter;
  final Duration _imuSamplingPeriod;
  final Duration _calibrationDuration;
  final int Function()? _clockMicros;

  final MountCalibrator _calibrator = MountCalibrator();
  final ForwardAxisRefiner _forwardRefiner = ForwardAxisRefiner();
  final DynamicGravityTracker _gravityTracker = DynamicGravityTracker();
  final SpeedFusionFilter _fusion = SpeedFusionFilter();
  final Stopwatch _imuClock = Stopwatch();

  final ValueNotifier<CalibrationState> _calibrationState;
  final ValueNotifier<String?> _sensorNotice;

  MountCalibration _activeCalibration = MountCalibration.defaultUpright;
  bool _hasUserCalibration = false;
  bool _isRunning = false;
  bool _isDisposed = false;
  int _startGeneration = 0;

  StreamSubscription<ImuSample>? _accelSub;
  StreamSubscription<ImuSample>? _gyroSub;
  StreamSubscription<GpsFix>? _gpsSub;

  Completer<void>? _calibrationCompleter;
  Timer? _calibrationTimer;
  int? _lastAccelTimestampMicros;
  int? _lastGpsTimestampMicros;
  int? _lastGpsArrivalMicros;
  double _gpsElapsedSec = 0.0;
  double _latestGyroMag = 0.0;

  TelemetryFrame _latestFrame = const TelemetryFrame.idle(
    sourceKind: TelemetrySourceKind.live,
    isCalibrated: false,
  );

  @override
  TelemetrySourceKind get kind => TelemetrySourceKind.live;

  @override
  ValueListenable<CalibrationState> get calibrationState => _calibrationState;

  /// Non-fatal sensor/GPS status message (e.g. GPS denied, no gyroscope).
  ValueListenable<String?> get sensorNotice => _sensorNotice;

  /// Exposes active mount calibration for diagnostics and testing.
  MountCalibration get activeCalibration => _activeCalibration;

  @override
  Future<void> start() async {
    if (_isRunning || _isDisposed) return;
    _isRunning = true;
    final generation = ++_startGeneration;
    _fusion.reset();
    _forwardRefiner.reset();
    _gravityTracker.reset(_activeCalibration);
    _imuClock
      ..reset()
      ..start();
    _lastAccelTimestampMicros = null;
    _lastGpsTimestampMicros = null;
    _lastGpsArrivalMicros = null;
    _gpsElapsedSec = 0.0;
    _latestGyroMag = 0.0;

    // 1) Start IMU accelerometer stream (50–100 Hz).
    _accelSub = _adapter
        .accelerometerStream(samplingPeriod: _imuSamplingPeriod)
        .listen(
          _onAccelerometer,
          onError: (Object err) {
            debugPrint('VoltRev: accelerometer error: $err');
            _sensorNotice.value = 'Accelerometer unavailable on this device';
          },
          cancelOnError: false,
        );

    // 2) Start optional gyroscope stream (graceful fallback if missing).
    _gyroSub = _adapter
        .gyroscopeStream(samplingPeriod: _imuSamplingPeriod)
        .listen(
          _onGyroscope,
          onError: (Object err) {
            debugPrint('VoltRev: gyroscope unavailable (continuing): $err');
          },
          cancelOnError: false,
        );

    // 3) Request location access & start GPS speed stream if granted.
    try {
      final access = await _adapter.ensureLocationAccess();
      if (!_isRunning || _isDisposed || generation != _startGeneration) return;
      switch (access) {
        case LocationAccessResult.granted:
          _sensorNotice.value = null;
          await _gpsSub?.cancel();
          if (!_isRunning || _isDisposed || generation != _startGeneration) {
            return;
          }
          _gpsSub = _adapter.gpsFixStream().listen(
            _onGpsFix,
            onError: (Object err) {
              debugPrint('VoltRev: GPS stream error: $err');
              _sensorNotice.value = 'GPS stream interrupted — using IMU only';
            },
            cancelOnError: false,
          );
        case LocationAccessResult.serviceDisabled:
          _sensorNotice.value =
              'Location services OFF — enable GPS for accurate speed & screen-lock tracking';
        case LocationAccessResult.denied:
          _sensorNotice.value =
              'Location permission needed for GPS road speed (including screen-locked). Using IMU only.';
        case LocationAccessResult.deniedForever:
          _sensorNotice.value =
              'Location permission denied permanently — enable in Settings for GPS speed.';
      }
    } catch (e) {
      debugPrint('VoltRev: location init failed: $e');
      _sensorNotice.value = 'GPS unavailable — using IMU acceleration only';
    }
  }

  @override
  Future<void> stop() async {
    if (!_isRunning) return;
    _isRunning = false;
    _startGeneration++;
    _cancelActiveCalibration();

    await _accelSub?.cancel();
    await _gyroSub?.cancel();
    await _gpsSub?.cancel();
    _accelSub = null;
    _gyroSub = null;
    _gpsSub = null;
    _imuClock.stop();
  }

  @override
  TelemetryFrame readLatest() => _latestFrame;

  /// Runs a ~0.5 s stationary accelerometer capture to solve mount gravity
  /// orientation and zero out tilt bias.
  @override
  Future<void> calibrate() async {
    if (_isDisposed) return;
    if (!_isRunning) {
      await start();
    }
    if (_isDisposed) return;

    _cancelActiveCalibration();
    _calibrator.reset();
    _calibrationCompleter = Completer<void>();
    _calibrationState.value = const CalibrationState(
      status: CalibrationStatus.calibrating,
      progress: 0.1,
      message: 'Hold still for 0.5 s...',
    );

    _calibrationTimer = Timer(_calibrationDuration, _finishCalibration);
    return _calibrationCompleter!.future;
  }

  void _onAccelerometer(ImuSample sample) {
    if (_isDisposed || !_isRunning) return;

    final accel = sample.vector;
    final sampleMicros = sample.timestamp.microsecondsSinceEpoch;
    final prevMicros = _lastAccelTimestampMicros;
    final double dtSec;
    if (prevMicros == null) {
      dtSec = _imuSamplingPeriod.inMicroseconds / 1000000.0;
    } else {
      final deltaMicros = sampleMicros - prevMicros;
      if (deltaMicros <= 0) {
        // Ignore duplicate or out-of-order sensor timestamp without moving
        // baseline backwards.
        return;
      }
      dtSec = deltaMicros / 1000000.0;
    }
    _lastAccelTimestampMicros = sampleMicros;

    if (_calibrationCompleter != null && !_calibrationCompleter!.isCompleted) {
      _calibrator.addSample(accel);
      final progress =
          (_calibrator.sampleCount / (MountCalibrator.minSampleCount * 2.0))
              .clamp(0.1, 0.95);
      _calibrationState.value = CalibrationState(
        status: CalibrationStatus.calibrating,
        progress: progress,
        message: 'Calibrating mount (${_calibrator.sampleCount} samples)...',
      );
      return;
    }

    if (_hasUserCalibration && !_activeCalibration.isForwardRefined) {
      _forwardRefiner.addImuSample(
        rawAccel: accel,
        calibration: _activeCalibration,
        gyroRateRadPerSec: _latestGyroMag,
      );
    }

    // Slowly update vertical/lateral gravity estimate ONLY while gyro is quiet.
    // Never modifies `_activeCalibration.forwardAxis` or forward acceleration.
    _gravityTracker.update(
      rawAccel: accel,
      dtSec: dtSec,
      gyroRateRadPerSec: _latestGyroMag,
    );
    _latestGyroMag *= math.exp(-dtSec / SpeedFusionFilter.gyroDecayTauSec);

    final forwardAccel = _activeCalibration.projectForwardAccel(accel);
    final lateralAccel = _gravityTracker.projectLateralAccel(
      accel,
      _activeCalibration,
    );
    final verticalAccel = _gravityTracker.projectVerticalAccel(
      accel,
      _activeCalibration,
    );
    _fusion.predictImu(
      forwardAccel,
      dtSec,
      lateralAccelMps2: lateralAccel,
      verticalAccelMps2: verticalAccel,
    );
    _latestFrame = _fusion.toTelemetryFrame(isCalibrated: _hasUserCalibration);
  }

  void _onGyroscope(ImuSample sample) {
    if (_isDisposed || !_isRunning) return;
    _latestGyroMag = sample.vector.length;
    _fusion.updateGyroMagnitude(_latestGyroMag);
  }

  void _onGpsFix(GpsFix fix) {
    if (_isDisposed || !_isRunning) return;

    // Advance GPS-domain elapsed clock strictly from GPS-to-GPS deltas (or
    // arrival-to-arrival Stopwatch deltas when fix.timestamp is absent).
    // Never subtract an IMU timestamp from a GPS timestamp.
    final arrivalMicros = _clockMicros?.call() ?? _imuClock.elapsedMicroseconds;
    final fixTimestampMicros = fix.timestamp?.microsecondsSinceEpoch;
    if (fixTimestampMicros != null) {
      final prevGpsMicros = _lastGpsTimestampMicros;
      if (prevGpsMicros != null) {
        final deltaMicros = fixTimestampMicros - prevGpsMicros;
        if (deltaMicros > 0) {
          _gpsElapsedSec += deltaMicros / 1000000.0;
        }
      }
      _lastGpsTimestampMicros = fixTimestampMicros;
    } else {
      final prevArrival = _lastGpsArrivalMicros;
      if (prevArrival != null) {
        final deltaMicros = arrivalMicros - prevArrival;
        if (deltaMicros > 0) {
          _gpsElapsedSec += deltaMicros / 1000000.0;
        }
      }
    }
    _lastGpsArrivalMicros = arrivalMicros;

    if (_hasUserCalibration &&
        !_activeCalibration.isForwardRefined &&
        fix.hasSpeed &&
        (!fix.hasHorizontalAccuracy ||
            fix.horizontalAccuracyM <=
                SpeedFusionFilter.maxAcceptedGpsHorizontalAccuracyM)) {
      final refined = _forwardRefiner.onGpsSpeed(
        gpsSpeedMps: fix.speedMps,
        timestampSec: _gpsElapsedSec,
        currentCalibration: _activeCalibration,
      );
      if (refined != null) {
        _activeCalibration = refined;
        _calibrationState.value = const CalibrationState.ready(
          'Mount calibrated • Forward axis refined',
        );
      }
    }

    _fusion.updateGps(
      speedMps: fix.speedMps,
      hasSpeed: fix.hasSpeed,
      speedAccuracyMps: fix.speedAccuracyMps,
      hasSpeedAccuracy: fix.hasSpeedAccuracy,
      horizontalAccuracyM: fix.horizontalAccuracyM,
      hasHorizontalAccuracy: fix.hasHorizontalAccuracy,
    );
    _latestFrame = _fusion.toTelemetryFrame(isCalibrated: _hasUserCalibration);
  }

  void _finishCalibration() {
    _calibrationTimer = null;
    final completer = _calibrationCompleter;
    _calibrationCompleter = null;
    if (_isDisposed) {
      if (completer != null && !completer.isCompleted) completer.complete();
      return;
    }

    final result = _calibrator.finalize();
    if (result.isSuccess && result.calibration != null) {
      _activeCalibration = result.calibration!;
      _hasUserCalibration = true;
      _fusion.reset();
      _forwardRefiner.reset();
      _gravityTracker.reset(_activeCalibration);
      _lastAccelTimestampMicros = null;
      _lastGpsTimestampMicros = null;
      _lastGpsArrivalMicros = null;
      _gpsElapsedSec = 0.0;
      _calibrationState.value = const CalibrationState.ready(
        'Mount calibrated',
      );
    } else {
      _calibrationState.value = CalibrationState(
        status: CalibrationStatus.failed,
        progress: 0.0,
        message: result.errorMessage ?? 'Calibration failed — try again',
      );
    }

    _latestFrame = _fusion.toTelemetryFrame(isCalibrated: _hasUserCalibration);
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void _cancelActiveCalibration() {
    _calibrationTimer?.cancel();
    _calibrationTimer = null;
    final completer = _calibrationCompleter;
    _calibrationCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await stop();
    _calibrationState.dispose();
    _sensorNotice.dispose();
  }
}
