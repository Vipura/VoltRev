import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/profiles/built_in_profiles.dart';
import 'package:voltrev/profiles/engine_profile.dart';

void main() {
  group('EngineProfile schema and BuiltInProfiles', () {
    test('matches firing formula for piston, 2-rotor Wankel, and electric', () {
      for (final profile in BuiltInProfiles.all) {
        if (profile.soundKind == EngineSoundKind.electric) {
          expect(profile.pulsesPerCrankRev, 0.0);
          expect(profile.firingFrequencyHz(3000.0), 0.0);
          continue;
        }
        for (final rpm in <double>[
          profile.idleRpm,
          2400.0,
          4500.0,
          6000.0,
          profile.redlineRpm,
        ]) {
          final expectedHz = (rpm / 60.0) * profile.pulsesPerCrankRev;
          expect(
            profile.firingFrequencyHz(rpm),
            closeTo(expectedHz, 1e-9),
            reason: '${profile.id} at $rpm RPM',
          );
        }
      }

      // 2-Rotor Wankel specifically uses pulsesPerCrankRev = 2.0 (200 Hz @ 6k).
      expect(BuiltInProfiles.twoRotorWankel.pulsesPerCrankRev, 2.0);
      expect(
        BuiltInProfiles.twoRotorWankel.firingFrequencyHz(6000.0),
        closeTo(200.0, 1e-9),
      );
    });

    test('computes monotonic speed-driven pitch for Electric Futuristic', () {
      const ev = BuiltInProfiles.electricFuturistic;
      expect(ev.soundKind, EngineSoundKind.electric);
      final p0 = ev.electricPitchHz(0.0);
      final p50 = ev.electricPitchHz(50.0);
      final p150 = ev.electricPitchHz(150.0);
      expect(p50, greaterThan(p0));
      expect(p150, greaterThan(p50));
    });

    test(
      'produces distinct fundamental frequencies across V10, V8, and I4',
      () {
        const testRpm = 6000.0;
        expect(BuiltInProfiles.v10Supercar.firingFrequencyHz(testRpm), 500.0);
        expect(BuiltInProfiles.v8Muscle.firingFrequencyHz(testRpm), 400.0);
        expect(BuiltInProfiles.turboInline4.firingFrequencyHz(testRpm), 200.0);
      },
    );

    test('normalizes RPM within [0, 1] across idle..limiter range', () {
      const v10 = BuiltInProfiles.v10Supercar;
      expect(v10.normalizeRpm(0.0), 0.0);
      expect(v10.normalizeRpm(v10.idleRpm), 0.0);
      expect(v10.normalizeRpm(v10.limiterRpm), 1.0);
      expect(v10.normalizeRpm(v10.limiterRpm + 2000.0), 1.0);

      final midRpm = (v10.idleRpm + v10.limiterRpm) * 0.5;
      expect(v10.normalizeRpm(midRpm), closeTo(0.5, 1e-9));
    });

    test(
      'ships all 15 presets (3 original + 12 new, >= 6 tuned, 1 EV) with zero trademarks and valid schema',
      () {
        expect(BuiltInProfiles.all.length, 15);
        expect(BuiltInProfiles.tunedProfiles.length, greaterThanOrEqualTo(6));
        expect(BuiltInProfiles.stockProfiles.length, 7);
        expect(BuiltInProfiles.electricProfiles.length, 1);

        final bannedWords = <String>[
          'ferrari',
          'lamborghini',
          'porsche',
          'bmw',
          'subaru',
          'mazda',
          'ford',
          'chevrolet',
          'dodge',
          'hellcat',
          'tesla',
          'cummins',
          'audi',
          'nissan',
          'honda',
          'vtec',
          'rx-7',
          'gt3',
        ];

        final seenIds = <String>{};
        for (final p in BuiltInProfiles.all) {
          expect(seenIds.add(p.id), isTrue, reason: 'Duplicate id ${p.id}');
          p.validate();
          expect(BuiltInProfiles.byId(p.id).id, p.id);

          final text =
              '${p.id} ${p.displayName} ${p.subtitle} ${p.tuningTag ?? ''}'
                  .toLowerCase();
          for (final word in bannedWords) {
            expect(
              text.contains(word),
              isFalse,
              reason: '${p.id} contains brand/trademark "$word"',
            );
          }
        }
      },
    );

    test(
      'preserves backward-compatible defaults for legacy minimal EngineProfile',
      () {
        final legacy = EngineProfile(
          id: 'legacy_test',
          displayName: 'Legacy Engine',
          subtitle: 'Old schema test',
          cylinders: 6,
          firingEventsPerRev: 3.0,
          idleRpm: 750.0,
          redlineRpm: 6800.0,
          limiterRpm: 7000.0,
          shiftUpRpm: 6500.0,
          shiftDownRpm: 2200.0,
          gearRatios: <double>[3.5, 2.1, 1.4, 1.0, 0.8],
          finalDriveRatio: 3.9,
          wheelRadiusMeters: 0.33,
          revUpRateRpmPerSec: 7000.0,
          revDownRateRpmPerSec: 4500.0,
          drivetrainInertia: 0.9,
          engineBrakingCoeff: 0.4,
          throttleResponseRate: 14.0,
          hasTurbo: true,
          maxBoostPsi: 16.0,
          manifestAssetPath: 'assets/engines/legacy_test/manifest.json',
          synthConfig: BuiltInProfiles.v8Muscle.synthConfig,
        );

        legacy.validate();
        expect(legacy.pulsesPerCrankRev, 3.0);
        expect(legacy.firingFrequencyHz(4000.0), closeTo(200.0, 1e-9));
        expect(legacy.soundKind, EngineSoundKind.combustion);
        expect(legacy.limiterStyle, LimiterStyle.softBounce);
        expect(legacy.harmonicWeights, isNotEmpty);
        expect(legacy.shiftCutMs, 90);
      },
    );

    test(
      'validate() throws EngineProfileValidationException on invalid fields',
      () {
        final invalidLumpiness = EngineProfile(
          id: 'bad_lumpiness',
          displayName: 'Bad',
          subtitle: 'Bad',
          cylinders: 4,
          idleRpm: 800.0,
          redlineRpm: 6500.0,
          limiterRpm: 6800.0,
          shiftUpRpm: 6200.0,
          shiftDownRpm: 2000.0,
          gearRatios: <double>[3.4, 2.0, 1.3, 1.0, 0.8],
          finalDriveRatio: 4.0,
          wheelRadiusMeters: 0.33,
          revUpRateRpmPerSec: 7000.0,
          revDownRateRpmPerSec: 4500.0,
          drivetrainInertia: 0.9,
          engineBrakingCoeff: 0.4,
          throttleResponseRate: 14.0,
          manifestAssetPath: 'assets/engines/bad/manifest.json',
          synthConfig: BuiltInProfiles.turboInline4.synthConfig,
          idleLumpiness: 1.5,
        );
        expect(
          invalidLumpiness.validate,
          throwsA(isA<EngineProfileValidationException>()),
        );

        final invalidCutoff = EngineProfile(
          id: 'bad_cutoff',
          displayName: 'Bad Cutoff',
          subtitle: 'Bad',
          cylinders: 4,
          idleRpm: 800.0,
          redlineRpm: 6500.0,
          limiterRpm: 6800.0,
          shiftUpRpm: 6200.0,
          shiftDownRpm: 2000.0,
          gearRatios: <double>[3.4, 2.0, 1.3, 1.0, 0.8],
          finalDriveRatio: 4.0,
          wheelRadiusMeters: 0.33,
          revUpRateRpmPerSec: 7000.0,
          revDownRateRpmPerSec: 4500.0,
          drivetrainInertia: 0.9,
          engineBrakingCoeff: 0.4,
          throttleResponseRate: 14.0,
          manifestAssetPath: 'assets/engines/bad/manifest.json',
          synthConfig: BuiltInProfiles.turboInline4.synthConfig,
          exhaustCharacter: ExhaustCharacter(
            minCutoffHz: 5000.0,
            maxCutoffHz: 2000.0,
          ),
        );
        expect(
          invalidCutoff.validate,
          throwsA(isA<EngineProfileValidationException>()),
        );

        final invalidElectricPulses = EngineProfile(
          id: 'bad_ev',
          displayName: 'Bad EV',
          subtitle: 'Bad',
          cylinders: 0,
          pulsesPerCrankRev: 2.0,
          idleRpm: 0.0,
          redlineRpm: 12000.0,
          limiterRpm: 12500.0,
          shiftUpRpm: 11800.0,
          shiftDownRpm: 1000.0,
          gearRatios: <double>[1.0],
          finalDriveRatio: 8.5,
          wheelRadiusMeters: 0.34,
          revUpRateRpmPerSec: 12000.0,
          revDownRateRpmPerSec: 9000.0,
          drivetrainInertia: 0.5,
          engineBrakingCoeff: 0.4,
          throttleResponseRate: 20.0,
          soundKind: EngineSoundKind.electric,
          manifestAssetPath: 'assets/engines/bad_ev/manifest.json',
          synthConfig: BuiltInProfiles.electricFuturistic.synthConfig,
        );
        expect(
          invalidElectricPulses.validate,
          throwsA(isA<EngineProfileValidationException>()),
        );
      },
    );
  });
}
