/// Origin of a [TelemetryFrame]. Physics never branches on this; it is carried
/// strictly for HUD telemetry display and diagnostics.
enum TelemetrySourceKind { bench, live, obd }

/// Immutable input snapshot produced by any `TelemetrySource` (Bench or Live).
/// Pure Dart: no Flutter imports.
class TelemetryFrame {
  const TelemetryFrame({
    required this.speedMps,
    required this.forwardAccelMps2,
    required this.throttle,
    required this.brake,
    required this.isStationary,
    required this.isCalibrated,
    required this.sourceKind,
    this.gpsConfidence = 1.0,
    this.measuredRpm,
  });

  const TelemetryFrame.idle({
    this.sourceKind = TelemetrySourceKind.bench,
    this.isCalibrated = true,
  }) : speedMps = 0.0,
       forwardAccelMps2 = 0.0,
       throttle = 0.0,
       brake = 0.0,
       isStationary = true,
       gpsConfidence = 1.0,
       measuredRpm = null;

  /// Estimated longitudinal ground speed in m/s (`>= 0`).
  final double speedMps;

  /// Gravity-compensated forward acceleration in m/s^2.
  final double forwardAccelMps2;

  /// Normalized accelerator pedal / demand (`0.0..1.0`).
  final double throttle;

  /// Normalized brake demand (`0.0..1.0`).
  final double brake;

  /// True when vehicle is detected stationary (ZUPT or bench idle).
  final bool isStationary;

  /// True when mount orientation calibration is valid (always true in Bench).
  final bool isCalibrated;

  /// Informational source tag.
  final TelemetrySourceKind sourceKind;

  /// GPS fix confidence (`0.0..1.0`).
  final double gpsConfidence;

  /// Optional directly measured engine RPM (e.g. OBD-II Mode 01 PID `0x0C`)
  /// when the user enables direct RPM tracking on an ICE/hybrid vehicle.
  /// Always `null` for EVs (no RPM PID), Bench, and Live Sensor modes.
  final double? measuredRpm;
}
