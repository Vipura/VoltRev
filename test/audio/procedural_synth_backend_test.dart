import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/procedural_synth_backend.dart';
import 'package:voltrev/physics/physics_state.dart';
import 'package:voltrev/profiles/built_in_profiles.dart';
import 'package:voltrev/profiles/engine_profile.dart';

import 'engine_audio_controller_test.dart';

void main() {
  group('ProceduralSynthBackend', () {
    test(
      'produces distinct firing frequencies and filter cutoffs across V10, V8, and Turbo I4',
      () async {
        Future<({double fundamentalHz, double cutoffHz})> sampleAt3000Rpm(
          EngineProfile profile,
        ) async {
          final gateway = FakeAudioEngineGateway();
          await gateway.init();
          final synth = ProceduralSynthBackend(gateway);
          await synth.load(profile);

          const state = EnginePhysicsState(
            rpm: 3000.0,
            rpmNormalized: 0.45,
            gear: 2,
            speedKmh: 60.0,
            throttle: 0.8,
            load: 0.8,
            boostPsi: 12.0,
            isRevLimiting: false,
          );
          for (var i = 0; i < 60; i++) {
            synth.update(state, 1 / 60);
          }

          // Layer index 1 is the primary firing fundamental across all 3 presets.
          final freqs = gateway.waveformFreqs.values.toList();
          final fundamentalHz = freqs[1];
          final cutoffHz = gateway.busCutoffHz.values.first;
          await synth.dispose();
          return (fundamentalHz: fundamentalHz, cutoffHz: cutoffHz);
        }

        final v10 = await sampleAt3000Rpm(BuiltInProfiles.v10Supercar);
        final v8 = await sampleAt3000Rpm(BuiltInProfiles.v8Muscle);
        final i4 = await sampleAt3000Rpm(BuiltInProfiles.turboInline4);

        // Exact rpm * pulses / 60 firing fundamentals at 3000 RPM:
        // V10 = 250 Hz, V8 = 200 Hz, I4 = 100 Hz.
        expect(v10.fundamentalHz, closeTo(250.0, 2.0));
        expect(v8.fundamentalHz, closeTo(200.0, 2.0));
        expect(i4.fundamentalHz, closeTo(100.0, 2.0));

        // All 3 profiles have distinct low-pass brightness ceilings.
        expect(v10.cutoffHz, greaterThan(i4.cutoffHz));
        expect(i4.cutoffHz, greaterThan(v8.cutoffHz));
      },
    );

    test(
      'ramps frequency, volume, and filter cutoff smoothly on pedal press and release without steps',
      () async {
        final gateway = FakeAudioEngineGateway();
        await gateway.init();
        final synth = ProceduralSynthBackend(gateway);
        await synth.load(BuiltInProfiles.v10Supercar);

        // Starts at 0.0 volume (click-free startup).
        for (final v in gateway.voiceVolumes.values) {
          expect(v, 0.0);
        }

        const highLoadState = EnginePhysicsState(
          rpm: 6500.0,
          rpmNormalized: 0.72,
          gear: 2,
          speedKmh: 95.0,
          throttle: 1.0,
          load: 1.0,
          boostPsi: 0.0,
          isRevLimiting: false,
        );

        synth.update(highLoadState, 1 / 60);
        final firstTickCutoff = gateway.busCutoffHz.values.first;
        final firstTickFreq = gateway.waveformFreqs.values.toList()[1];
        expect(
          firstTickFreq,
          lessThan(400.0),
        ); // target is 6500*5/60 = 541.7 Hz

        var prevCutoff = firstTickCutoff;
        for (var i = 0; i < 40; i++) {
          synth.update(highLoadState, 1 / 60);
          final nextCutoff = gateway.busCutoffHz.values.first;
          expect(nextCutoff, greaterThanOrEqualTo(prevCutoff - 1e-6));
          prevCutoff = nextCutoff;
        }
        final peakCutoff = prevCutoff;

        // Release pedal to coast at idle -> filter cutoff decays smoothly.
        const idleCoastState = EnginePhysicsState(
          rpm: 950.0,
          rpmNormalized: 0.0,
          gear: 2,
          speedKmh: 20.0,
          throttle: 0.0,
          load: -0.5,
          boostPsi: 0.0,
          isRevLimiting: false,
        );
        synth.update(idleCoastState, 1 / 60);
        final firstReleaseCutoff = gateway.busCutoffHz.values.first;
        expect(firstReleaseCutoff, lessThan(peakCutoff));
        expect(
          firstReleaseCutoff,
          greaterThan(
            BuiltInProfiles.v10Supercar.exhaustCharacter.minCutoffHz + 200.0,
          ),
        );

        for (var i = 0; i < 60; i++) {
          synth.update(idleCoastState, 1 / 60);
        }
        expect(
          gateway.busCutoffHz.values.first,
          closeTo(
            BuiltInProfiles.v10Supercar.exhaustCharacter.minCutoffHz,
            25.0,
          ),
        );

        await synth.dispose();
      },
    );

    test(
      'drives Electric Futuristic pitch from speed, respects turbo spoolWhine, and loads all 15 presets cleanly',
      () async {
        // 1) Electric Futuristic scales pitch by speed and quiets near standstill.
        final evGateway = FakeAudioEngineGateway();
        await evGateway.init();
        final evSynth = ProceduralSynthBackend(evGateway);
        await evSynth.load(BuiltInProfiles.electricFuturistic);

        for (var i = 0; i < 45; i++) {
          evSynth.update(
            const EnginePhysicsState(
              rpm: 0.0,
              rpmNormalized: 0.0,
              gear: 1,
              speedKmh: 0.0,
              throttle: 0.0,
              load: 0.0,
              boostPsi: 0.0,
              isRevLimiting: false,
            ),
            1 / 60,
          );
        }
        final standstillVol = evGateway.voiceVolumes.values.first;
        final standstillFreq = evGateway.waveformFreqs.values.first;
        expect(standstillVol, lessThan(0.03));

        for (var i = 0; i < 60; i++) {
          evSynth.update(
            const EnginePhysicsState(
              rpm: 9500.0,
              rpmNormalized: 0.65,
              gear: 1,
              speedKmh: 160.0,
              throttle: 0.9,
              load: 0.9,
              boostPsi: 0.0,
              isRevLimiting: false,
            ),
            1 / 60,
          );
        }
        final fastVol = evGateway.voiceVolumes.values.first;
        final fastFreq = evGateway.waveformFreqs.values.first;
        expect(fastFreq, greaterThan(standstillFreq * 2.5));
        expect(fastVol, greaterThan(standstillVol * 5.0));
        await evSynth.dispose();

        // 2) Turbo spoolWhine + limiterStyle hardCut vs softBounce attenuation.
        final turboGateway = FakeAudioEngineGateway();
        await turboGateway.init();
        final turboSynth = ProceduralSynthBackend(turboGateway);
        await turboSynth.load(BuiltInProfiles.inline6TurboTuned);
        for (var i = 0; i < 60; i++) {
          turboSynth.update(
            const EnginePhysicsState(
              rpm: 6200.0,
              rpmNormalized: 0.78,
              gear: 3,
              speedKmh: 120.0,
              throttle: 1.0,
              load: 1.0,
              boostPsi: 24.0,
              isRevLimiting: false,
            ),
            1 / 60,
          );
        }
        final spoolFreq = turboGateway.waveformFreqs.values.last;
        final spoolVol = turboGateway.voiceVolumes.values.last;
        expect(spoolFreq, greaterThan(3000.0));
        expect(spoolVol, greaterThan(0.10));
        await turboSynth.dispose();

        // 3) All 15 presets load, update with zero extra voice creations, and dispose leak-free.
        for (final profile in BuiltInProfiles.all) {
          final gateway = FakeAudioEngineGateway();
          await gateway.init();
          final synth = ProceduralSynthBackend(gateway);
          await synth.load(profile);
          final playsAfterLoad = gateway.playCount;

          for (var i = 0; i < 15; i++) {
            synth.update(
              EnginePhysicsState(
                rpm: (profile.idleRpm + profile.redlineRpm) * 0.5,
                rpmNormalized: 0.5,
                gear: 1,
                speedKmh: 65.0,
                throttle: 0.75,
                load: 0.75,
                boostPsi: profile.maxBoostPsi * 0.6,
                isRevLimiting: false,
              ),
              1 / 60,
            );
          }

          expect(
            gateway.playCount,
            playsAfterLoad,
            reason: '${profile.id} must not spawn voices in update()',
          );
          expect(gateway.busCutoffHz.values.first, greaterThan(0.0));
          await synth.dispose();
          expect(gateway.activeBuses, isEmpty, reason: profile.id);
          expect(gateway.activeSources, isEmpty, reason: profile.id);
        }
      },
    );

    test(
      'I12b regression: legacy custom profile omitting exhaustCharacter uses synthConfig filter cutoff range',
      () async {
        final legacyProfile = EngineProfile(
          id: 'legacy_cutoff_test',
          displayName: 'Legacy Filter Test',
          subtitle: 'Old schema custom synthConfig',
          cylinders: 6,
          firingEventsPerRev: 3.0,
          idleRpm: 800.0,
          redlineRpm: 7000.0,
          limiterRpm: 7200.0,
          shiftUpRpm: 6800.0,
          shiftDownRpm: 2400.0,
          gearRatios: const <double>[3.5, 2.2, 1.5, 1.1, 0.85],
          finalDriveRatio: 3.9,
          wheelRadiusMeters: 0.33,
          revUpRateRpmPerSec: 7000.0,
          revDownRateRpmPerSec: 4500.0,
          drivetrainInertia: 0.9,
          engineBrakingCoeff: 0.4,
          throttleResponseRate: 15.0,
          manifestAssetPath: 'assets/engines/legacy/manifest.json',
          synthConfig: ProceduralSynthConfig(
            minFilterCutoffHz: 650.0,
            maxFilterCutoffHz: 6400.0,
            filterResonance: 2.1,
            minWaveShaperAmount: 0.1,
            maxWaveShaperAmount: 0.5,
            bassBoostGain: 1.5,
            minVoiceFreqHz: 20.0,
            maxVoiceFreqHz: 2500.0,
            layers: BuiltInProfiles.v8Muscle.synthConfig.layers,
          ),
        );

        final gateway = FakeAudioEngineGateway();
        await gateway.init();
        final synth = ProceduralSynthBackend(gateway);
        await synth.load(legacyProfile);

        // Initial cutoff must honor synthConfig.minFilterCutoffHz (650 Hz), not default 220 Hz.
        expect(gateway.busCutoffHz.values.first, closeTo(650.0, 1e-6));
        await synth.dispose();
      },
    );
  });
}
