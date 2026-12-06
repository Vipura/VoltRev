import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/physics/fixed_step_accumulator.dart';
import 'package:voltrev/physics/simulation_constants.dart';

void main() {
  group('FixedStepAccumulator', () {
    test('accumulates sub-step remainders without drift over 1 second', () {
      final accumulator = FixedStepAccumulator();
      var totalPhysicsSteps = 0;
      var totalAudioUpdates = 0;

      // 125 frames of 8 ms = 1.000 s exact wall time.
      for (var i = 0; i < 125; i++) {
        final tick = accumulator.advance(0.008);
        totalPhysicsSteps += tick.physicsSteps;
        if (tick.shouldUpdateAudio) totalAudioUpdates++;
      }

      // 100 Hz physics => 100 fixed steps (within +/-1 for floating-point edge).
      expect(totalPhysicsSteps, inInclusiveRange(99, 100));
      // Audio ticks are strictly capped at <= 60 Hz.
      expect(totalAudioUpdates, lessThanOrEqualTo(60));
      expect(totalAudioUpdates, greaterThanOrEqualTo(45));
    });

    test('clamps OS stall spikes to maxFrameDeltaSec', () {
      final accumulator = FixedStepAccumulator();
      final tick = accumulator.advance(5.0);

      final expectedMaxSteps =
          (SimulationConstants.maxFrameDeltaSec / SimulationConstants.physicsDt)
              .round();
      expect(tick.physicsSteps, expectedMaxSteps);
    });

    test('ignores non-positive and non-finite deltas and resets cleanly', () {
      final accumulator = FixedStepAccumulator();
      expect(accumulator.advance(0.0).physicsSteps, 0);
      expect(accumulator.advance(-0.2).physicsSteps, 0);
      expect(accumulator.advance(double.nan).physicsSteps, 0);

      accumulator.advance(0.006);
      expect(accumulator.remainderSec, closeTo(0.006, 1e-9));
      accumulator.reset();
      expect(accumulator.remainderSec, 0.0);
    });
  });
}
