import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/physics/drivetrain_physics.dart';
import 'package:voltrev/physics/physics_state.dart';
import 'package:voltrev/physics/simulation_constants.dart';
import 'package:voltrev/physics/telemetry_frame.dart';
import 'package:voltrev/profiles/built_in_profiles.dart';
import 'package:voltrev/profiles/engine_profile.dart';
import 'package:voltrev/telemetry/bench_mock_telemetry_source.dart';

void main() {
  group('DrivetrainPhysics', () {
    test('is bit-for-bit deterministic for identical inputs and seed', () {
      final a = DrivetrainPhysics(
        profile: BuiltInProfiles.v10Supercar,
        randomSeed: 777,
      );
      final b = DrivetrainPhysics(
        profile: BuiltInProfiles.v10Supercar,
        randomSeed: 777,
      );

      for (var i = 0; i < 400; i++) {
        final throttle = i < 200 ? 1.0 : 0.0;
        final speed = i < 200 ? i * 0.22 : (400 - i) * 0.15;
        final frame = TelemetryFrame(
          speedMps: speed,
          forwardAccelMps2: i < 200 ? 6.0 : -3.0,
          throttle: throttle,
          brake: i >= 200 ? 0.3 : 0.0,
          isStationary: speed < 0.2,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.bench,
        );
        final sa = a.step(SimulationConstants.physicsDt, frame);
        final sb = b.step(SimulationConstants.physicsDt, frame);

        expect(sa.rpm, sb.rpm);
        expect(sa.gear, sb.gear);
        expect(sa.load, sb.load);
        expect(sa.boostPsi, sb.boostPsi);
        expect(sa.isRevLimiting, sb.isRevLimiting);
        expect(sa.events, orderedEquals(sb.events));
      }
    });

    test('maintains stable warm idle at standstill', () {
      const profile = BuiltInProfiles.v8Muscle;
      final physics = DrivetrainPhysics(profile: profile, initialGear: 1);
      const idleFrame = TelemetryFrame.idle();

      EnginePhysicsState? last;
      for (var i = 0; i < 300; i++) {
        last = physics.step(SimulationConstants.physicsDt, idleFrame);
      }

      expect(last!.gear, 1);
      expect(
        last.rpm,
        inInclusiveRange(profile.idleRpm - 30.0, profile.idleRpm + 30.0),
      );
      expect(last.isRevLimiting, isFalse);
    });

    test(
      'free-revs in Neutral, hits soft rev limiter, and returns to idle',
      () {
        const profile = BuiltInProfiles.v10Supercar;
        final physics = DrivetrainPhysics(profile: profile, initialGear: 0);
        var sawLimiter = false;

        const wotFrame = TelemetryFrame(
          speedMps: 0.0,
          forwardAccelMps2: 0.0,
          throttle: 1.0,
          brake: 0.0,
          isStationary: true,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.bench,
        );

        for (var i = 0; i < 220; i++) {
          final state = physics.step(
            SimulationConstants.physicsDt,
            wotFrame,
            autoShift: false,
          );
          if (state.isRevLimiting ||
              state.events.contains(PhysicsEvent.limiterCut)) {
            sawLimiter = true;
          }
        }
        expect(sawLimiter, isTrue);
        expect(physics.gear, 0);

        // Release throttle -> settles smoothly back to warm idle.
        EnginePhysicsState? settled;
        for (var i = 0; i < 350; i++) {
          settled = physics.step(
            SimulationConstants.physicsDt,
            const TelemetryFrame.idle(),
            autoShift: false,
          );
        }
        expect(
          settled!.rpm,
          inInclusiveRange(profile.idleRpm - 30.0, profile.idleRpm + 30.0),
        );
      },
    );

    test(
      'accelerates through gears 1..6 without gear hunting and downshifts on braking',
      () {
        final bench = BenchMockTelemetrySource()..setPedalHeld(true);
        final physics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 1,
        );

        final gearHistory = <int>[physics.gear];
        var upshiftEvents = 0;
        var downshiftEvents = 0;
        var lastShiftStep = -1000;

        // 22 seconds WOT pull through gears.
        for (var step = 0; step < 2200; step++) {
          bench.step(SimulationConstants.physicsDt);
          final state = physics.step(
            SimulationConstants.physicsDt,
            bench.readLatest(),
          );
          if (state.events.contains(PhysicsEvent.shiftUp)) {
            upshiftEvents++;
            // Hysteresis + cooldown guarantee no rapid hunting.
            expect(step - lastShiftStep, greaterThanOrEqualTo(35));
            lastShiftStep = step;
          }
          if (state.gear != gearHistory.last) {
            gearHistory.add(state.gear);
          }
        }

        expect(upshiftEvents, greaterThanOrEqualTo(3));
        expect(gearHistory.last, greaterThanOrEqualTo(4));
        expect(bench.speedMps, greaterThan(45.0));

        // Release gas and hold brake until standstill -> returns to 1st gear.
        bench
          ..setPedalHeld(false)
          ..setBrakeHeld(true);
        EnginePhysicsState? stopped;
        for (var step = 0; step < 1200; step++) {
          bench.step(SimulationConstants.physicsDt);
          stopped = physics.step(
            SimulationConstants.physicsDt,
            bench.readLatest(),
          );
          if (stopped.events.contains(PhysicsEvent.shiftDown)) {
            downshiftEvents++;
          }
        }

        expect(downshiftEvents, greaterThanOrEqualTo(2));
        expect(stopped!.gear, 1);
        expect(stopped.speedKmh, closeTo(0.0, 0.5));
        bench.dispose();
      },
    );

    test('protects manual downshifts against mechanical over-rev', () {
      const profile = BuiltInProfiles.v10Supercar;
      final physics = DrivetrainPhysics(profile: profile, initialGear: 3);

      // Compute a speed where 2nd gear exceeds limiterRpm (> 96% limiter).
      const highSpeedMps = 55.0; // ~198 km/h
      expect(
        physics.wheelCoupledRpm(highSpeedMps, 2),
        greaterThan(profile.limiterRpm),
      );

      final fastFrame = TelemetryFrame(
        speedMps: highSpeedMps,
        forwardAccelMps2: 0.0,
        throttle: 0.2,
        brake: 0.0,
        isStationary: false,
        isCalibrated: true,
        sourceKind: TelemetrySourceKind.live,
      );

      final rejected = physics.step(
        SimulationConstants.physicsDt,
        fastFrame,
        shiftCommand: ShiftCommand.down,
        autoShift: false,
      );
      expect(rejected.gear, 3);
      expect(rejected.events, isNot(contains(PhysicsEvent.shiftDown)));

      // At safe speed (~22 m/s), manual downshift 3 -> 2 succeeds.
      const safeFrame = TelemetryFrame(
        speedMps: 22.0,
        forwardAccelMps2: 0.0,
        throttle: 0.0,
        brake: 0.2,
        isStationary: false,
        isCalibrated: true,
        sourceKind: TelemetrySourceKind.live,
      );
      final accepted = physics.step(
        SimulationConstants.physicsDt,
        safeFrame,
        shiftCommand: ShiftCommand.down,
        autoShift: false,
      );
      expect(accepted.gear, 2);
      expect(accepted.events, contains(PhysicsEvent.shiftDown));
    });

    test(
      'emits overrun negative load, crackles on lift-off, and turbo boost',
      () {
        final turboPhysics = DrivetrainPhysics(
          profile: BuiltInProfiles.turboInline4,
          initialGear: 2,
        );
        final naPhysics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 2,
        );

        const pullFrame = TelemetryFrame(
          speedMps: 24.0,
          forwardAccelMps2: 4.5,
          throttle: 1.0,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );

        EnginePhysicsState? turboLoad;
        EnginePhysicsState? naLoad;
        for (var i = 0; i < 80; i++) {
          turboLoad = turboPhysics.step(
            SimulationConstants.physicsDt,
            pullFrame,
            autoShift: false,
          );
          naLoad = naPhysics.step(
            SimulationConstants.physicsDt,
            pullFrame,
            autoShift: false,
          );
        }

        expect(turboLoad!.boostPsi, greaterThan(5.0));
        expect(naLoad!.boostPsi, 0.0);

        // Abrupt throttle lift at elevated RPM -> negative load + decel crackles.
        const liftFrame = TelemetryFrame(
          speedMps: 24.0,
          forwardAccelMps2: -1.5,
          throttle: 0.0,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );

        var sawCrackle = false;
        var sawNegativeLoad = false;
        EnginePhysicsState? afterLift;
        for (var i = 0; i < 60; i++) {
          afterLift = turboPhysics.step(
            SimulationConstants.physicsDt,
            liftFrame,
            autoShift: false,
          );
          if (afterLift.load < 0.0) sawNegativeLoad = true;
          if (afterLift.events.contains(PhysicsEvent.decelCrackle)) {
            sawCrackle = true;
          }
        }

        expect(sawNegativeLoad, isTrue);
        expect(sawCrackle, isTrue);
        expect(afterLift!.boostPsi, lessThan(turboLoad.boostPsi * 0.25));
      },
    );

    test(
      'wheelCoupledRpm matches exact mechanical gearing formula across all profiles',
      () {
        for (final profile in BuiltInProfiles.all) {
          final physics = DrivetrainPhysics(profile: profile, initialGear: 1);
          expect(physics.wheelCoupledRpm(25.0, 0), 0.0);

          for (var gear = 1; gear <= profile.gearRatios.length; gear++) {
            const speedMps = 22.5;
            final expected =
                (speedMps *
                    profile.gearRatios[gear - 1] *
                    profile.finalDriveRatio *
                    60.0) /
                (2.0 * math.pi * profile.wheelRadiusMeters);
            expect(
              physics.wheelCoupledRpm(speedMps, gear),
              closeTo(expected, 1e-9),
              reason: '${profile.id} gear $gear',
            );
          }
        }
      },
    );

    test(
      'converges smoothly via flywheel inertia without step jumps or overshoot',
      () {
        final v10 = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 2,
        );
        final v8 = DrivetrainPhysics(
          profile: BuiltInProfiles.v8Muscle,
          initialGear: 2,
        );

        const stepSpeedFrame = TelemetryFrame(
          speedMps: 20.0,
          forwardAccelMps2: 0.0,
          throttle: 0.5,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );

        final v10Target = v10.wheelCoupledRpm(20.0, 2);
        final v8Target = v8.wheelCoupledRpm(20.0, 2);

        final v10First = v10.step(
          SimulationConstants.physicsDt,
          stepSpeedFrame,
          autoShift: false,
        );
        final v8First = v8.step(
          SimulationConstants.physicsDt,
          stepSpeedFrame,
          autoShift: false,
        );

        // First 10 ms tick must not jump straight to coupled RPM.
        expect(v10First.rpm, lessThan(v10Target * 0.65));
        expect(v8First.rpm, lessThan(v8Target * 0.65));

        // Heavier V8 flywheel converges slower (smaller initial fractional progress).
        final v10Frac =
            (v10First.rpm - BuiltInProfiles.v10Supercar.idleRpm) /
            (v10Target - BuiltInProfiles.v10Supercar.idleRpm);
        final v8Frac =
            (v8First.rpm - BuiltInProfiles.v8Muscle.idleRpm) /
            (v8Target - BuiltInProfiles.v8Muscle.idleRpm);
        expect(v8Frac, lessThan(v10Frac));

        // Monotonic convergence without overshoot over 0.6 s.
        var prevV10Rpm = v10First.rpm;
        for (var i = 0; i < 60; i++) {
          final next = v10.step(
            SimulationConstants.physicsDt,
            stepSpeedFrame,
            autoShift: false,
          );
          expect(next.rpm, greaterThanOrEqualTo(prevV10Rpm - 1e-6));
          expect(next.rpm, lessThanOrEqualTo(v10Target + 1.0));
          prevV10Rpm = next.rpm;
        }
        expect(prevV10Rpm, closeTo(v10Target, 5.0));
      },
    );

    test(
      'prevents gear hunting under steady speed and throttle near shift point',
      () {
        const profile = BuiltInProfiles.v10Supercar;
        final physics = DrivetrainPhysics(profile: profile, initialGear: 2);

        // Compute speed right near steady-throttle 2nd-gear upshift point.
        const throttle = 0.50;
        final upshiftRpm =
            profile.idleRpm +
            (profile.shiftUpRpm - profile.idleRpm) * (0.45 + 0.55 * throttle);
        final wheelCirc = 2.0 * math.pi * profile.wheelRadiusMeters;
        final boundarySpeedMps =
            (upshiftRpm * wheelCirc) /
            (60.0 * profile.gearRatios[1] * profile.finalDriveRatio);

        final steadyFrame = TelemetryFrame(
          speedMps: boundarySpeedMps,
          forwardAccelMps2: 0.0,
          throttle: throttle,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );

        var transitions = 0;
        var lastGear = physics.gear;
        for (var i = 0; i < 500; i++) {
          final state = physics.step(
            SimulationConstants.physicsDt,
            steadyFrame,
          );
          if (state.gear != lastGear) {
            transitions++;
            lastGear = state.gear;
          }
        }

        // Hysteresis allows at most the single upshift (no back-and-forth hunting).
        expect(transitions, lessThanOrEqualTo(1));
      },
    );

    test(
      'emits one event per occurrence for limiterCut, shifts, and gates overrun crackles',
      () {
        const profile = BuiltInProfiles.v10Supercar;
        final physics = DrivetrainPhysics(profile: profile, initialGear: 0);

        const wotNeutral = TelemetryFrame(
          speedMps: 0.0,
          forwardAccelMps2: 0.0,
          throttle: 1.0,
          brake: 0.0,
          isStationary: true,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.bench,
        );

        var prevWasLimiterCut = false;
        var limiterEventCount = 0;
        for (var i = 0; i < 300; i++) {
          final state = physics.step(
            SimulationConstants.physicsDt,
            wotNeutral,
            autoShift: false,
          );
          final hasCut = state.events.contains(PhysicsEvent.limiterCut);
          if (hasCut) {
            // Never fire limiterCut on two consecutive 10 ms ticks.
            expect(prevWasLimiterCut, isFalse);
            limiterEventCount++;
          }
          prevWasLimiterCut = hasCut;
        }
        expect(limiterEventCount, greaterThanOrEqualTo(2));

        // Verify strictly 1 shiftUp event per gear change during a bench pull.
        final bench = BenchMockTelemetrySource()..setPedalHeld(true);
        final pullPhysics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 1,
        );
        var gearBefore = pullPhysics.gear;
        for (var i = 0; i < 1800; i++) {
          bench.step(SimulationConstants.physicsDt);
          final s = pullPhysics.step(
            SimulationConstants.physicsDt,
            bench.readLatest(),
          );
          final upshiftCount = s.events
              .where((e) => e == PhysicsEvent.shiftUp)
              .length;
          if (s.gear > gearBefore) {
            expect(upshiftCount, 1);
          } else {
            expect(upshiftCount, 0);
          }
          gearBefore = s.gear;
        }
        bench.dispose();

        // Low-RPM / gradual throttle release must NOT trigger overrun crackles.
        final lowRpmPhysics = DrivetrainPhysics(
          profile: BuiltInProfiles.turboInline4,
          initialGear: 2,
        );
        const gentleLowFrame = TelemetryFrame(
          speedMps: 5.0,
          forwardAccelMps2: 0.2,
          throttle: 0.25,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        for (var i = 0; i < 60; i++) {
          lowRpmPhysics.step(
            SimulationConstants.physicsDt,
            gentleLowFrame,
            autoShift: false,
          );
        }
        const closedLowFrame = TelemetryFrame(
          speedMps: 5.0,
          forwardAccelMps2: -0.2,
          throttle: 0.0,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        for (var i = 0; i < 60; i++) {
          final s = lowRpmPhysics.step(
            SimulationConstants.physicsDt,
            closedLowFrame,
            autoShift: false,
          );
          expect(s.events, isNot(contains(PhysicsEvent.decelCrackle)));
        }

        // High-RPM abrupt lift triggers crackles with >= 13 steps (0.13 s) cooldown.
        final cracklePhysics = DrivetrainPhysics(
          profile: BuiltInProfiles.turboInline4,
          initialGear: 2,
        );
        const highPull = TelemetryFrame(
          speedMps: 24.0,
          forwardAccelMps2: 4.0,
          throttle: 1.0,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        for (var i = 0; i < 80; i++) {
          cracklePhysics.step(
            SimulationConstants.physicsDt,
            highPull,
            autoShift: false,
          );
        }
        const abruptLift = TelemetryFrame(
          speedMps: 24.0,
          forwardAccelMps2: -1.5,
          throttle: 0.0,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        final crackleSteps = <int>[];
        for (var i = 0; i < 70; i++) {
          final s = cracklePhysics.step(
            SimulationConstants.physicsDt,
            abruptLift,
            autoShift: false,
          );
          if (s.events.contains(PhysicsEvent.decelCrackle)) {
            crackleSteps.add(i);
          }
        }
        expect(crackleSteps, isNotEmpty);
        for (var i = 1; i < crackleSteps.length; i++) {
          expect(
            crackleSteps[i] - crackleSteps[i - 1],
            greaterThanOrEqualTo(13),
          );
        }
      },
    );

    test('remains timestep-independent between 60 Hz and 100 Hz', () {
      EnginePhysicsState runAtRate(int hz, double totalSec) {
        final physics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 1,
        );
        final dt = 1.0 / hz;
        final steps = (totalSec * hz).round();
        late EnginePhysicsState last;
        for (var i = 0; i < steps; i++) {
          final t = (i + 1) * dt;
          final throttle = t < 2.2 ? 0.9 : 0.15;
          final speedMps = t < 2.2
              ? 6.0 + t * 14.0
              : 6.0 + 2.2 * 14.0 - (t - 2.2) * 3.0;
          last = physics.step(
            dt,
            TelemetryFrame(
              speedMps: speedMps,
              forwardAccelMps2: t < 2.2 ? 5.0 : -1.5,
              throttle: throttle,
              brake: 0.0,
              isStationary: false,
              isCalibrated: true,
              sourceKind: TelemetrySourceKind.live,
            ),
          );
        }
        return last;
      }

      final state60 = runAtRate(60, 3.0);
      final state100 = runAtRate(100, 3.0);

      expect(state60.gear, state100.gear);
      expect((state60.rpm - state100.rpm).abs(), lessThan(120.0));
      expect((state60.load - state100.load).abs(), lessThan(0.08));
    });

    test(
      'shapes idle chop, limiter bangs, turbo BOV/flutter, and EV invariants',
      () {
        // 1) Lumpy cam V8 produces stronger idle fluctuation than smooth V12 GT.
        final lumpy = DrivetrainPhysics(
          profile: BuiltInProfiles.bigCamMuscleV8,
        );
        final smooth = DrivetrainPhysics(
          profile: BuiltInProfiles.v12GrandTourer,
        );
        const idleFrame = TelemetryFrame(
          speedMps: 0.0,
          forwardAccelMps2: 0.0,
          throttle: 0.0,
          brake: 0.0,
          isStationary: true,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        var lumpySpread = 0.0;
        var smoothSpread = 0.0;
        for (var i = 0; i < 60; i++) {
          final l = lumpy.step(SimulationConstants.physicsDt, idleFrame);
          final s = smooth.step(SimulationConstants.physicsDt, idleFrame);
          lumpySpread = math.max(
            lumpySpread,
            (l.rpm - BuiltInProfiles.bigCamMuscleV8.idleRpm).abs(),
          );
          smoothSpread = math.max(
            smoothSpread,
            (s.rpm - BuiltInProfiles.v12GrandTourer.idleRpm).abs(),
          );
        }
        expect(lumpySpread, greaterThan(smoothSpread * 4.0));

        // 2) LimiterStyle.bangs emits decelCrackle alongside limiterCut.
        final wankel = DrivetrainPhysics(
          profile: BuiltInProfiles.twoRotorWankel,
          initialGear: 0,
        );
        const wotFrame = TelemetryFrame(
          speedMps: 0.0,
          forwardAccelMps2: 0.0,
          throttle: 1.0,
          brake: 0.0,
          isStationary: true,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        var sawLimiterBang = false;
        for (var i = 0; i < 200; i++) {
          final s = wankel.step(
            SimulationConstants.physicsDt,
            wotFrame,
            autoShift: false,
          );
          if (s.events.contains(PhysicsEvent.limiterCut) &&
              s.events.contains(PhysicsEvent.decelCrackle)) {
            sawLimiterBang = true;
            break;
          }
        }
        expect(sawLimiterBang, isTrue);

        // 3) Turbo lift-off triggers blow-off vs wastegate flutter by preset config.
        Future<bool> sawVentEvent(
          EngineProfile p,
          PhysicsEvent expected,
        ) async {
          final dp = DrivetrainPhysics(profile: p, initialGear: 2);
          const pull = TelemetryFrame(
            speedMps: 24.0,
            forwardAccelMps2: 4.0,
            throttle: 1.0,
            brake: 0.0,
            isStationary: false,
            isCalibrated: true,
            sourceKind: TelemetrySourceKind.live,
          );
          for (var i = 0; i < 90; i++) {
            dp.step(SimulationConstants.physicsDt, pull, autoShift: false);
          }
          const lift = TelemetryFrame(
            speedMps: 24.0,
            forwardAccelMps2: -1.0,
            throttle: 0.0,
            brake: 0.0,
            isStationary: false,
            isCalibrated: true,
            sourceKind: TelemetrySourceKind.live,
          );
          final res = dp.step(
            SimulationConstants.physicsDt,
            lift,
            autoShift: false,
          );
          return res.events.contains(expected);
        }

        expect(
          sawVentEvent(
            BuiltInProfiles.inline6TurboTuned,
            PhysicsEvent.turboBlowOff,
          ),
          completion(isTrue),
        );
        expect(
          sawVentEvent(
            BuiltInProfiles.turboI4RallyAntiLag,
            PhysicsEvent.wastegateFlutter,
          ),
          completion(isTrue),
        );

        // 4) Electric Futuristic produces zero idle lope, zero boost, zero crackle.
        final ev = DrivetrainPhysics(
          profile: BuiltInProfiles.electricFuturistic,
        );
        final evIdle = ev.step(SimulationConstants.physicsDt, idleFrame);
        expect(evIdle.rpm, 0.0);
        expect(evIdle.boostPsi, 0.0);
        expect(evIdle.events, isEmpty);
      },
    );

    test(
      'shapes idle chop, limiter bangs, turbo BOV/flutter, and EV invariants',
      () {
        // 1) Lumpy cam V8 produces stronger idle fluctuation than smooth V12 GT.
        final lumpy = DrivetrainPhysics(
          profile: BuiltInProfiles.bigCamMuscleV8,
        );
        final smooth = DrivetrainPhysics(
          profile: BuiltInProfiles.v12GrandTourer,
        );
        const idleFrame = TelemetryFrame(
          speedMps: 0.0,
          forwardAccelMps2: 0.0,
          throttle: 0.0,
          brake: 0.0,
          isStationary: true,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        var lumpySpread = 0.0;
        var smoothSpread = 0.0;
        for (var i = 0; i < 60; i++) {
          final l = lumpy.step(SimulationConstants.physicsDt, idleFrame);
          final s = smooth.step(SimulationConstants.physicsDt, idleFrame);
          lumpySpread = math.max(
            lumpySpread,
            (l.rpm - BuiltInProfiles.bigCamMuscleV8.idleRpm).abs(),
          );
          smoothSpread = math.max(
            smoothSpread,
            (s.rpm - BuiltInProfiles.v12GrandTourer.idleRpm).abs(),
          );
        }
        expect(lumpySpread, greaterThan(smoothSpread * 4.0));

        // 2) LimiterStyle.bangs emits decelCrackle alongside limiterCut.
        final wankel = DrivetrainPhysics(
          profile: BuiltInProfiles.twoRotorWankel,
          initialGear: 0,
        );
        const wotFrame = TelemetryFrame(
          speedMps: 0.0,
          forwardAccelMps2: 0.0,
          throttle: 1.0,
          brake: 0.0,
          isStationary: true,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.live,
        );
        var sawLimiterBang = false;
        for (var i = 0; i < 200; i++) {
          final s = wankel.step(
            SimulationConstants.physicsDt,
            wotFrame,
            autoShift: false,
          );
          if (s.events.contains(PhysicsEvent.limiterCut) &&
              s.events.contains(PhysicsEvent.decelCrackle)) {
            sawLimiterBang = true;
            break;
          }
        }
        expect(sawLimiterBang, isTrue);

        // 3) Turbo lift-off triggers blow-off vs wastegate flutter by preset config.
        bool sawVentEvent(EngineProfile p, PhysicsEvent expected) {
          final dp = DrivetrainPhysics(profile: p, initialGear: 2);
          const pull = TelemetryFrame(
            speedMps: 24.0,
            forwardAccelMps2: 4.0,
            throttle: 1.0,
            brake: 0.0,
            isStationary: false,
            isCalibrated: true,
            sourceKind: TelemetrySourceKind.live,
          );
          for (var i = 0; i < 90; i++) {
            dp.step(SimulationConstants.physicsDt, pull, autoShift: false);
          }
          const lift = TelemetryFrame(
            speedMps: 24.0,
            forwardAccelMps2: -1.0,
            throttle: 0.0,
            brake: 0.0,
            isStationary: false,
            isCalibrated: true,
            sourceKind: TelemetrySourceKind.live,
          );
          final res = dp.step(
            SimulationConstants.physicsDt,
            lift,
            autoShift: false,
          );
          return res.events.contains(expected);
        }

        expect(
          sawVentEvent(
            BuiltInProfiles.inline6TurboTuned,
            PhysicsEvent.turboBlowOff,
          ),
          isTrue,
        );
        expect(
          sawVentEvent(
            BuiltInProfiles.turboI4RallyAntiLag,
            PhysicsEvent.wastegateFlutter,
          ),
          isTrue,
        );

        // 4) Electric Futuristic produces zero idle lope, zero boost, zero crackle.
        final ev = DrivetrainPhysics(
          profile: BuiltInProfiles.electricFuturistic,
        );
        final evIdle = ev.step(SimulationConstants.physicsDt, idleFrame);
        expect(evIdle.rpm, 0.0);
        expect(evIdle.boostPsi, 0.0);
        expect(evIdle.events, isEmpty);
      },
    );

    test(
      'BenchMockTelemetrySource applies engine braking off-throttle in gear and AUTO upshifts off redline at 0% throttle',
      () {
        final bench = BenchMockTelemetrySource()..setPedalHeld(true);
        for (var i = 0; i < 400; i++) {
          bench.step(SimulationConstants.physicsDt);
        }
        expect(bench.speedMps, greaterThan(22.0));

        // Releasing pedal in gear must decelerate back near standstill within ~8 s.
        bench.setPedalHeld(false);
        for (var i = 0; i < 800; i++) {
          bench.step(SimulationConstants.physicsDt);
        }
        expect(bench.speedMps, lessThan(2.0));

        // If vehicle is rolling fast in 1st gear with 0% throttle, AUTO upshifts
        // out of redline instead of staying pinned in 1st gear.
        final physics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 1,
        );
        const fastZeroThrottle = TelemetryFrame(
          speedMps: 28.0,
          forwardAccelMps2: -3.2,
          throttle: 0.0,
          brake: 0.0,
          isStationary: false,
          isCalibrated: true,
          sourceKind: TelemetrySourceKind.bench,
        );
        for (var i = 0; i < 80; i++) {
          physics.step(SimulationConstants.physicsDt, fastZeroThrottle);
        }
        expect(physics.gear, greaterThan(1));
        bench.dispose();
      },
    );
  });
}
