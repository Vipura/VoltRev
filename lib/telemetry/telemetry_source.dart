import 'package:flutter/foundation.dart';

import '../physics/telemetry_frame.dart';

/// Lifecycle state of the 1-tap phone-mount orientation calibrator.
enum CalibrationStatus { uncalibrated, calibrating, calibrated, failed }

/// Immutable status snapshot exposed by a [TelemetrySource] for HUD display.
class CalibrationState {
  const CalibrationState({
    required this.status,
    this.progress = 0.0,
    this.message = '',
  });

  const CalibrationState.ready([this.message = 'Bench calibrated'])
    : status = CalibrationStatus.calibrated,
      progress = 1.0;

  const CalibrationState.uncalibrated([
    this.message = 'Place phone in mount & tap Calibrate while stopped',
  ]) : status = CalibrationStatus.uncalibrated,
       progress = 0.0;

  final CalibrationStatus status;

  /// Capture progress in `[0.0, 1.0]` while [status] is [CalibrationStatus.calibrating].
  final double progress;

  final String message;

  bool get isCalibrated => status == CalibrationStatus.calibrated;
}

/// Abstract telemetry provider consumed by the simulation loop.
/// Physics consumes only [TelemetryFrame] and never knows whether Live sensors
/// or Bench mock controls are active.
abstract class TelemetrySource {
  TelemetrySourceKind get kind;

  ValueListenable<CalibrationState> get calibrationState;

  /// Begins producing telemetry updates (sensor streams or virtual pedals).
  Future<void> start();

  /// Pauses/stops telemetry acquisition without destroying the source.
  Future<void> stop();

  /// Synchronous lock-free read of the most recent [TelemetryFrame].
  TelemetryFrame readLatest();

  /// Runs 1-tap stationary mount calibration (no-op success for Bench mode).
  Future<void> calibrate();

  /// Releases all streams and notifiers cleanly.
  Future<void> dispose();
}
