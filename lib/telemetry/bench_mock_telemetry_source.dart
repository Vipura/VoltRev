import 'package:flutter/foundation.dart';

import '../physics/telemetry_frame.dart';
import 'telemetry_source.dart';

/// Desk/Bench telemetry simulator producing realistic longitudinal speed and
/// forward acceleration from virtual gas/brake pedals.
class BenchMockTelemetrySource implements TelemetrySource {
  BenchMockTelemetrySource()
    : _calibrationState = ValueNotifier<CalibrationState>(
        const CalibrationState.ready('Bench mode ready'),
      );

  /// Peak longitudinal drive acceleration at wide-open throttle (m/s^2).
  static const double maxDriveAccelMps2 = 7.8;

  /// Smooth speed-dependent torque curve parameters.
  static const double torqueCurveLowSpeedFactor = 0.85;
  static const double torqueCurvePeakSpeedMps = 22.0;
  static const double torqueCurveSpreadMps = 32.0;
  static const double torqueCurveMinFactor = 0.55;

  /// Peak braking deceleration when virtual brake is held (m/s^2).
  static const double maxBrakeDecelMps2 = 10.5;

  /// Constant rolling resistance deceleration when moving (m/s^2).
  static const double rollingResistanceMps2 = 0.22;

  /// In-gear engine braking deceleration when off-throttle (m/s^2).
  static const double engineBrakingDecelMps2 = 3.2;

  /// Throttle threshold below which engine braking engages in gear.
  static const double engineBrakingThrottleThreshold = 0.05;

  /// Quadratic aerodynamic drag coefficient (`a_drag = aeroDragCoeff * v^2`).
  static const double aeroDragCoeff = 0.0014;

  /// Maximum simulated ground speed cap (m/s, ~306 km/h).
  static const double maxSpeedMps = 85.0;

  /// Speed threshold below which the bench vehicle is treated as stationary.
  static const double stationaryThresholdMps = 0.15;

  final ValueNotifier<CalibrationState> _calibrationState;

  double _sliderThrottle = 0.0;
  bool _pedalHeld = false;
  bool _brakeHeld = false;
  bool _neutralDisconnect = false;

  double _speedMps = 0.0;
  double _forwardAccelMps2 = 0.0;
  TelemetryFrame _latest = const TelemetryFrame.idle(
    sourceKind: TelemetrySourceKind.bench,
  );

  @override
  TelemetrySourceKind get kind => TelemetrySourceKind.bench;

  @override
  ValueListenable<CalibrationState> get calibrationState => _calibrationState;

  double get speedMps => _speedMps;

  void setSliderThrottle(double value) {
    _sliderThrottle = value.clamp(0.0, 1.0);
    _rebuildFrame();
  }

  void setPedalHeld(bool held) {
    _pedalHeld = held;
    _rebuildFrame();
  }

  void setBrakeHeld(bool held) {
    _brakeHeld = held;
    _rebuildFrame();
  }

  /// Disconnects virtual drive force while in Neutral so users can free-rev at
  /// standstill or coast freely without accelerating ground speed.
  void setNeutralDisconnect(bool inNeutral) {
    _neutralDisconnect = inNeutral;
  }

  void resetSpeed() {
    _speedMps = 0.0;
    _forwardAccelMps2 = 0.0;
    _rebuildFrame();
  }

  /// Advances the bench longitudinal vehicle model by a fixed timestep [dtSec].
  void step(double dtSec) {
    if (dtSec <= 0.0 || !dtSec.isFinite) return;

    final throttle = _pedalHeld ? 1.0 : _sliderThrottle;
    final brake = _brakeHeld ? 1.0 : 0.0;

    final normalized =
        (_speedMps - torqueCurvePeakSpeedMps) / torqueCurveSpreadMps;
    final torqueFactor = (1.0 - 0.35 * normalized * normalized).clamp(
      torqueCurveMinFactor,
      1.0,
    );
    final driveAccel = _neutralDisconnect
        ? 0.0
        : throttle * maxDriveAccelMps2 * torqueFactor;
    final aeroDrag = aeroDragCoeff * _speedMps * _speedMps;
    final rolling = _speedMps > 0.02 ? rollingResistanceMps2 : 0.0;
    final engineBraking =
        (!_neutralDisconnect &&
            _speedMps > 0.02 &&
            throttle < engineBrakingThrottleThreshold)
        ? engineBrakingDecelMps2 *
              (1.0 - throttle / engineBrakingThrottleThreshold)
        : 0.0;
    final brakeDecel = _speedMps > 0.01 ? brake * maxBrakeDecelMps2 : 0.0;

    var netAccel = driveAccel - aeroDrag - rolling - engineBraking - brakeDecel;
    var nextSpeed = _speedMps + netAccel * dtSec;

    if (nextSpeed <= 0.0) {
      nextSpeed = 0.0;
      if (netAccel < 0.0) netAccel = 0.0;
    } else if (nextSpeed >= maxSpeedMps) {
      nextSpeed = maxSpeedMps;
      if (netAccel > 0.0) netAccel = 0.0;
    }

    _speedMps = nextSpeed;
    _forwardAccelMps2 = netAccel;
    _rebuildFrame();
  }

  void _rebuildFrame() {
    final throttle = _pedalHeld ? 1.0 : _sliderThrottle;
    final brake = _brakeHeld ? 1.0 : 0.0;
    _latest = TelemetryFrame(
      speedMps: _speedMps,
      forwardAccelMps2: _forwardAccelMps2,
      throttle: throttle,
      brake: brake,
      isStationary: _speedMps < stationaryThresholdMps,
      isCalibrated: true,
      sourceKind: TelemetrySourceKind.bench,
      gpsConfidence: 1.0,
    );
  }

  @override
  Future<void> start() async {
    _rebuildFrame();
  }

  @override
  Future<void> stop() async {}

  @override
  TelemetryFrame readLatest() => _latest;

  @override
  Future<void> calibrate() async {
    _calibrationState.value = const CalibrationState.ready('Bench calibrated');
  }

  @override
  Future<void> dispose() async {
    _calibrationState.dispose();
  }
}
