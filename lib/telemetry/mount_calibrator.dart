import 'dart:math' as math;

import 'vec3.dart';

/// Orthonormal vehicle-frame basis derived from stationary gravity capture.
/// Pure Dart: no Flutter or platform imports.
class MountCalibration {
  const MountCalibration({
    required this.gravityRest,
    required this.upAxis,
    required this.forwardAxis,
    required this.rightAxis,
    required this.rmsNoiseMps2,
    this.isForwardRefined = false,
  });

  /// Default upright portrait assumption (screen facing driver, `-Z` forward)
  /// used before the user runs 1-tap calibration.
  static const MountCalibration defaultUpright = MountCalibration(
    gravityRest: Vec3(0.0, 9.80665, 0.0),
    upAxis: Vec3(0.0, 1.0, 0.0),
    forwardAxis: Vec3(0.0, 0.0, -1.0),
    rightAxis: Vec3(1.0, 0.0, 0.0),
    rmsNoiseMps2: 0.0,
    isForwardRefined: false,
  );

  /// Mean resting accelerometer vector including gravity (m/s^2).
  final Vec3 gravityRest;

  /// Unit vector pointing world UP in phone coordinates.
  final Vec3 upAxis;

  /// Unit vector pointing vehicle FORWARD (horizontal) in phone coordinates.
  final Vec3 forwardAxis;

  /// Unit vector pointing vehicle RIGHT (horizontal) in phone coordinates.
  final Vec3 rightAxis;

  /// Measured RMS accelerometer noise during calibration (m/s^2).
  final double rmsNoiseMps2;

  /// True once straight-line GPS acceleration has refined the yaw forward axis.
  final bool isForwardRefined;

  /// Removes resting gravity from raw [accel] and projects onto vehicle forward.
  double projectForwardAccel(Vec3 accel) {
    final linear = accel - gravityRest;
    return linear.dot(forwardAxis);
  }

  /// Removes resting gravity from raw [accel] and projects onto vehicle lateral right.
  double projectLateralAccel(Vec3 accel) {
    final linear = accel - gravityRest;
    return linear.dot(rightAxis);
  }

  /// Removes resting gravity from raw [accel] and projects onto world vertical up.
  double projectVerticalAccel(Vec3 accel) {
    final linear = accel - gravityRest;
    return linear.dot(upAxis);
  }
}

/// Result returned by [MountCalibrator.finalize].
class MountCalibrationResult {
  const MountCalibrationResult.success(this.calibration)
    : errorMessage = null,
      isSuccess = true;

  const MountCalibrationResult.failure(this.errorMessage)
    : calibration = null,
      isSuccess = false;

  final MountCalibration? calibration;
  final String? errorMessage;
  final bool isSuccess;
}

/// Captures ~0.5 s of stationary accelerometer readings and computes the 3D
/// rotation basis that isolates horizontal vehicle forward acceleration for an
/// upright or tilted mount facing the driver. Rejects nearly-flat mounts.
/// Pure Dart: no Flutter or platform imports.
class MountCalibrator {
  /// Target stationary capture window duration (seconds).
  static const double targetDurationSec = 0.5;

  /// Minimum samples required for a statistically stable gravity average.
  static const int minSampleCount = 15;

  /// Maximum allowed RMS sample deviation during stationary capture (m/s^2).
  static const double maxStationaryRmsMps2 = 0.55;

  /// Sanity window for measured Earth gravity magnitude (m/s^2).
  static const double minGravityMagnitudeMps2 = 8.4;
  static const double maxGravityMagnitudeMps2 = 11.4;

  /// Minimum horizontal projection length of `-Z` (phone back) required so
  /// nearly-flat face-up/face-down mounts are rejected cleanly.
  static const double flatProjectionThreshold = 0.25;

  final List<Vec3> _samples = <Vec3>[];

  int get sampleCount => _samples.length;

  void reset() {
    _samples.clear();
  }

  void addSample(Vec3 accelMps2) {
    if (!accelMps2.x.isFinite ||
        !accelMps2.y.isFinite ||
        !accelMps2.z.isFinite) {
      return;
    }
    _samples.add(accelMps2);
  }

  /// Computes a [MountCalibration] from the collected samples, or returns a
  /// descriptive failure if the phone moved too much, had too few samples, or
  /// is mounted nearly flat.
  MountCalibrationResult finalize() {
    if (_samples.length < minSampleCount) {
      return const MountCalibrationResult.failure(
        'Too few accelerometer samples; keep phone mounted and try again.',
      );
    }

    var sumX = 0.0;
    var sumY = 0.0;
    var sumZ = 0.0;
    for (var i = 0; i < _samples.length; i++) {
      final s = _samples[i];
      sumX += s.x;
      sumY += s.y;
      sumZ += s.z;
    }

    final invN = 1.0 / _samples.length;
    final mean = Vec3(sumX * invN, sumY * invN, sumZ * invN);
    final gravityMag = mean.length;

    if (gravityMag < minGravityMagnitudeMps2 ||
        gravityMag > maxGravityMagnitudeMps2) {
      return const MountCalibrationResult.failure(
        'Abnormal gravity reading; calibrate while vehicle is stopped.',
      );
    }

    var sqErrorSum = 0.0;
    for (var i = 0; i < _samples.length; i++) {
      final diff = _samples[i] - mean;
      sqErrorSum += diff.lengthSquared;
    }
    final rmsNoise = math.sqrt(sqErrorSum * invN);
    if (rmsNoise > maxStationaryRmsMps2) {
      return const MountCalibrationResult.failure(
        'Movement detected; hold vehicle stationary for 0.5 s and retry.',
      );
    }

    final up = mean.normalized();

    // Assume phone screen faces driver: `-Z` points through the back of the
    // phone toward the windshield. Project onto the horizontal plane normal to `up`.
    const screenForwardHint = Vec3(0.0, 0.0, -1.0);
    final forwardCandidate = screenForwardHint - up * screenForwardHint.dot(up);

    // Reject nearly-flat mounts (screen face-up/face-down) where -Z aligns
    // closely with gravity and yaw toward the windshield cannot be inferred.
    if (forwardCandidate.length < flatProjectionThreshold) {
      return const MountCalibrationResult.failure(
        'Phone is nearly flat; mount upright facing driver and tap Calibrate again.',
      );
    }

    final forward = forwardCandidate.normalized();
    final right = forward.cross(up).normalized();
    final orthoForward = up.cross(right).normalized();

    return MountCalibrationResult.success(
      MountCalibration(
        gravityRest: mean,
        upAxis: up,
        forwardAxis: orthoForward,
        rightAxis: right,
        rmsNoiseMps2: rmsNoise,
      ),
    );
  }
}

/// Automatically refines the horizontal vehicle forward axis during the first
/// straight-line acceleration using GPS speed increase as ground truth.
/// Pure Dart: no Flutter or platform imports.
class ForwardAxisRefiner {
  /// Minimum GPS speed gain (m/s) across a straight acceleration window.
  static const double minGpsSpeedDeltaMps = 2.0;

  /// Valid GPS comparison window bounds (seconds).
  static const double minWindowSec = 0.4;
  static const double maxWindowSec = 3.5;

  /// Minimum mean horizontal linear acceleration magnitude (m/s^2).
  static const double minMeanAccelMps2 = 1.0;

  /// Maximum angular rotation rate (rad/s) considered straight-line driving.
  static const double maxGyroRateRadPerSec = 0.45;

  /// Minimum cosine similarity with initial `-Z` forward hint to prevent
  /// false sign flips under braking or bad mounting.
  static const double minForwardAlignmentDot = 0.35;

  /// Minimum IMU samples accumulated across the GPS window.
  static const int minImuSamples = 15;

  Vec3 _accumHorizontalAccel = Vec3.zero;
  int _imuSampleCount = 0;
  bool _windowCorruptedByCorner = false;
  double? _prevGpsSpeedMps;
  double? _prevGpsTimeSec;
  bool _refined = false;

  bool get isRefined => _refined;

  void reset() {
    _accumHorizontalAccel = Vec3.zero;
    _imuSampleCount = 0;
    _windowCorruptedByCorner = false;
    _prevGpsSpeedMps = null;
    _prevGpsTimeSec = null;
    _refined = false;
  }

  /// Accumulates horizontal linear acceleration while driving straight.
  void addImuSample({
    required Vec3 rawAccel,
    required MountCalibration calibration,
    required double gyroRateRadPerSec,
  }) {
    if (_refined) return;
    if (!rawAccel.x.isFinite || !rawAccel.y.isFinite || !rawAccel.z.isFinite) {
      return;
    }
    if (gyroRateRadPerSec.abs() > maxGyroRateRadPerSec) {
      _windowCorruptedByCorner = true;
      return;
    }

    final linear = rawAccel - calibration.gravityRest;
    final horizontal =
        linear - calibration.upAxis * linear.dot(calibration.upAxis);
    _accumHorizontalAccel = _accumHorizontalAccel + horizontal;
    _imuSampleCount++;
  }

  /// Evaluates the latest GPS speed fix against the previous fix; returns a
  /// refined [MountCalibration] once a clean straight acceleration occurs.
  MountCalibration? onGpsSpeed({
    required double gpsSpeedMps,
    required double timestampSec,
    required MountCalibration currentCalibration,
  }) {
    if (_refined) return null;
    if (!gpsSpeedMps.isFinite || gpsSpeedMps < 0.0 || !timestampSec.isFinite) {
      return null;
    }

    final prevSpeed = _prevGpsSpeedMps;
    final prevTime = _prevGpsTimeSec;

    if (prevSpeed == null || prevTime == null) {
      _prevGpsSpeedMps = gpsSpeedMps;
      _prevGpsTimeSec = timestampSec;
      _clearAccumulator();
      return null;
    }

    final dt = timestampSec - prevTime;
    final deltaSpeed = gpsSpeedMps - prevSpeed;

    if (dt < minWindowSec) {
      // Wait for sufficient GPS delta window before advancing baseline.
      return null;
    }

    MountCalibration? refinedCal;
    if (dt <= maxWindowSec &&
        !_windowCorruptedByCorner &&
        deltaSpeed >= minGpsSpeedDeltaMps &&
        _imuSampleCount >= minImuSamples) {
      final meanHorizontal = _accumHorizontalAccel * (1.0 / _imuSampleCount);
      final mag = meanHorizontal.length;
      if (mag >= minMeanAccelMps2) {
        final meanDir = meanHorizontal.normalized();
        if (meanDir.dot(currentCalibration.forwardAxis) >=
            minForwardAlignmentDot) {
          final up = currentCalibration.upAxis;
          final right = meanDir.cross(up).normalized();
          if (right.length > 0.5) {
            final orthoForward = up.cross(right).normalized();
            _refined = true;
            refinedCal = MountCalibration(
              gravityRest: currentCalibration.gravityRest,
              upAxis: up,
              forwardAxis: orthoForward,
              rightAxis: right,
              rmsNoiseMps2: currentCalibration.rmsNoiseMps2,
              isForwardRefined: true,
            );
          }
        }
      }
    }

    // Advance baseline for next potential window if not yet refined.
    _prevGpsSpeedMps = gpsSpeedMps;
    _prevGpsTimeSec = timestampSec;
    _clearAccumulator();
    return refinedCal;
  }

  void _clearAccumulator() {
    _accumHorizontalAccel = Vec3.zero;
    _imuSampleCount = 0;
    _windowCorruptedByCorner = false;
  }
}

/// Slow low-pass gravity tracker restricted strictly to vertical and lateral
/// separation (pothole bump & cornering detection).
///
/// Updates ONLY while the gyroscope is quiet and total acceleration magnitude is
/// close to the calibrated gravity, and renormalizes after every update so its
/// magnitude stays locked to the calibrated gravity. NEVER modifies the
/// calibrated forward axis or forward-axis acceleration.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class DynamicGravityTracker {
  DynamicGravityTracker([
    MountCalibration initial = MountCalibration.defaultUpright,
  ]) : _gx = initial.gravityRest.x,
       _gy = initial.gravityRest.y,
       _gz = initial.gravityRest.z,
       _calibratedMagnitude = initial.gravityRest.length;

  /// Slow low-pass time constant (seconds) so transient bumps/turns are ignored.
  static const double trackingTauSec = 3.5;

  /// Maximum gyroscope angular rate magnitude (rad/s) considered quiet.
  static const double quietGyroMaxRadPerSec = 0.25;

  /// Maximum deviation of `|rawAccel|` from calibrated gravity (m/s^2) allowed
  /// during slow gravity tracking (skips hard accel/braking/pothole events).
  static const double maxMagnitudeDeviationMps2 = 1.8;

  double _gx;
  double _gy;
  double _gz;
  double _calibratedMagnitude;

  Vec3 get currentGravity => Vec3(_gx, _gy, _gz);
  double get calibratedMagnitude => _calibratedMagnitude;

  /// Resets the tracked gravity vector to [calibration.gravityRest].
  void reset(MountCalibration calibration) {
    _gx = calibration.gravityRest.x;
    _gy = calibration.gravityRest.y;
    _gz = calibration.gravityRest.z;
    _calibratedMagnitude = calibration.gravityRest.length;
  }

  /// Slowly adapts the tracked gravity estimate when the gyro is quiet and the
  /// accelerometer magnitude is close to 1g, preserving calibrated magnitude.
  void update({
    required Vec3 rawAccel,
    required double dtSec,
    required double gyroRateRadPerSec,
  }) {
    if (!dtSec.isFinite || dtSec <= 0.0) return;
    if (!rawAccel.x.isFinite || !rawAccel.y.isFinite || !rawAccel.z.isFinite) {
      return;
    }
    if (!gyroRateRadPerSec.isFinite ||
        gyroRateRadPerSec.abs() > quietGyroMaxRadPerSec) {
      return;
    }

    final rawMag = rawAccel.length;
    if ((rawMag - _calibratedMagnitude).abs() > maxMagnitudeDeviationMps2) {
      return;
    }

    final clampedDt = dtSec.clamp(0.001, 0.1);
    final alpha = 1.0 - math.exp(-clampedDt / trackingTauSec);
    var nx = _gx + (rawAccel.x - _gx) * alpha;
    var ny = _gy + (rawAccel.y - _gy) * alpha;
    var nz = _gz + (rawAccel.z - _gz) * alpha;

    // Keep tracked gravity magnitude strictly locked to calibrated gravity.
    final len = math.sqrt(nx * nx + ny * ny + nz * nz);
    if (len > 1e-6 && len.isFinite && _calibratedMagnitude > 1e-6) {
      final scale = _calibratedMagnitude / len;
      nx *= scale;
      ny *= scale;
      nz *= scale;
    }

    _gx = nx;
    _gy = ny;
    _gz = nz;
  }

  /// Projects gravity-removed lateral acceleration along [calibration.rightAxis].
  double projectLateralAccel(Vec3 rawAccel, MountCalibration calibration) {
    final lx = rawAccel.x - _gx;
    final ly = rawAccel.y - _gy;
    final lz = rawAccel.z - _gz;
    return lx * calibration.rightAxis.x +
        ly * calibration.rightAxis.y +
        lz * calibration.rightAxis.z;
  }

  /// Projects gravity-removed vertical acceleration along [calibration.upAxis].
  double projectVerticalAccel(Vec3 rawAccel, MountCalibration calibration) {
    final lx = rawAccel.x - _gx;
    final ly = rawAccel.y - _gy;
    final lz = rawAccel.z - _gz;
    return lx * calibration.upAxis.x +
        ly * calibration.upAxis.y +
        lz * calibration.upAxis.z;
  }
}
