import 'simulation_constants.dart';

/// Result of advancing [FixedStepAccumulator] by a wall-clock elapsed delta.
class AccumulatorTickResult {
  const AccumulatorTickResult({
    required this.physicsSteps,
    required this.shouldUpdateAudio,
    required this.audioDtSec,
    required this.shouldUpdateUi,
  });

  /// Number of fixed [SimulationConstants.physicsDt] steps to execute.
  final int physicsSteps;

  /// Whether the `<= 60 Hz` audio update tick should run now.
  final bool shouldUpdateAudio;

  /// Elapsed simulated seconds since the previous audio update tick.
  final double audioDtSec;

  /// Whether a new UI snapshot should be published to `ValueNotifier`s.
  final bool shouldUpdateUi;
}

/// Drift-free fixed-timestep accumulator.
/// Pure Dart: time deltas are injected by the caller (`Stopwatch`) with no
/// internal clock or Flutter dependency.
class FixedStepAccumulator {
  FixedStepAccumulator({
    this.fixedDtSec = SimulationConstants.physicsDt,
    this.maxFrameDeltaSec = SimulationConstants.maxFrameDeltaSec,
    this.audioIntervalSec = SimulationConstants.audioUpdateIntervalSec,
    this.uiIntervalSec = SimulationConstants.uiSnapshotIntervalSec,
  }) : assert(fixedDtSec > 0),
       assert(maxFrameDeltaSec >= fixedDtSec),
       assert(audioIntervalSec > 0),
       assert(uiIntervalSec > 0);

  static const double _stepEpsilon = 1e-12;

  final double fixedDtSec;
  final double maxFrameDeltaSec;
  final double audioIntervalSec;
  final double uiIntervalSec;

  double _physicsAccum = 0.0;
  double _audioAccum = 0.0;
  double _uiAccum = 0.0;

  /// Leftover sub-step time carried into the next update (seconds).
  double get remainderSec => _physicsAccum;

  /// Advances the accumulator by [elapsedSec] and reports how many fixed
  /// physics steps and decimated audio/UI updates are due.
  AccumulatorTickResult advance(double elapsedSec) {
    if (elapsedSec <= 0.0 || !elapsedSec.isFinite) {
      return const AccumulatorTickResult(
        physicsSteps: 0,
        shouldUpdateAudio: false,
        audioDtSec: 0.0,
        shouldUpdateUi: false,
      );
    }

    final clampedDelta = elapsedSec > maxFrameDeltaSec
        ? maxFrameDeltaSec
        : elapsedSec;

    _physicsAccum += clampedDelta;

    var steps = 0;
    while (_physicsAccum + _stepEpsilon >= fixedDtSec) {
      _physicsAccum -= fixedDtSec;
      if (_physicsAccum < 0.0) _physicsAccum = 0.0;
      steps++;
    }

    final simulatedDelta = steps * fixedDtSec;
    _audioAccum += simulatedDelta;
    _uiAccum += simulatedDelta;

    var shouldUpdateAudio = false;
    var audioDt = 0.0;
    if (_audioAccum + _stepEpsilon >= audioIntervalSec) {
      shouldUpdateAudio = true;
      audioDt = _audioAccum;
      _audioAccum = 0.0;
    }

    var shouldUpdateUi = false;
    if (_uiAccum + _stepEpsilon >= uiIntervalSec) {
      shouldUpdateUi = true;
      _uiAccum = 0.0;
    }

    return AccumulatorTickResult(
      physicsSteps: steps,
      shouldUpdateAudio: shouldUpdateAudio,
      audioDtSec: audioDt,
      shouldUpdateUi: shouldUpdateUi,
    );
  }

  /// Resets all accumulated sub-step time (e.g. when resuming from pause).
  void reset() {
    _physicsAccum = 0.0;
    _audioAccum = 0.0;
    _uiAccum = 0.0;
  }
}
