import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/engine_audio_controller.dart';
import 'package:voltrev/audio/engine_sound_backend.dart';
import 'package:voltrev/audio/multi_loop_crossfade_backend.dart';
import 'package:voltrev/audio/sound_pack_loader.dart';
import 'package:voltrev/audio/sound_pack_manifest.dart';
import 'package:voltrev/physics/physics_state.dart';
import 'package:voltrev/profiles/built_in_profiles.dart';

import 'engine_audio_controller_test.dart';

class _TrackingWavGateway extends FakeAudioEngineGateway {
  _TrackingWavGateway({this.failAssetLoad = false});

  final bool failAssetLoad;
  final Map<int, double> voiceSpeeds = <int, double>{};
  final Map<int, String> sourcePaths = <int, String>{};
  final List<String> loadedAssets = <String>[];

  @override
  Future<int> loadAssetWav(String assetPath) async {
    if (failAssetLoad) {
      throw StateError('Simulated missing WAV asset: $assetPath');
    }
    loadedAssets.add(assetPath);
    final id = await super.loadAssetWav(assetPath);
    sourcePaths[id] = assetPath;
    return id;
  }

  @override
  void setRelativePlaySpeed(int handleId, double speed) {
    voiceSpeeds[handleId] = speed;
  }
}

class _InMemoryAssetBundle extends CachingAssetBundle {
  _InMemoryAssetBundle(this.strings);
  final Map<String, String> strings;

  @override
  Future<ByteData> load(String key) async {
    throw FlutterError('Binary asset not found: $key');
  }

  @override
  Future<String> loadString(String key, {bool cache = true}) async {
    final value = strings[key];
    if (value == null) throw FlutterError('Asset not found: $key');
    return value;
  }
}

void main() {
  const fiveBandJson = '''
  {
    "schemaVersion": 1,
    "profileId": "v10_supercar",
    "displayName": "V10 Supercar",
    "sampleRate": 48000,
    "channels": 2,
    "loops": {
      "on": [
        { "rpm": 1000, "file": "on_1000.wav", "loopStartSamples": 0, "loopEndSamples": 96000 },
        { "rpm": 2500, "file": "on_2500.wav" },
        { "rpm": 4000, "file": "on_4000.wav" },
        { "rpm": 6000, "file": "on_6000.wav" },
        { "rpm": 8000, "file": "on_8000.wav" }
      ],
      "off": [
        { "rpm": 1000, "file": "off_1000.wav" },
        { "rpm": 2500, "file": "off_2500.wav" },
        { "rpm": 4000, "file": "off_4000.wav" },
        { "rpm": 6000, "file": "off_6000.wav" },
        { "rpm": 8000, "file": "off_8000.wav" }
      ]
    },
    "oneShots": {
      "ignition": ["ignition_01.wav"],
      "shift": ["shift_01.wav", "shift_02.wav"],
      "crackle": ["crackle_01.wav", "crackle_02.wav"],
      "tapTest": ["click.wav"]
    },
    "tuning": {
      "minSpeedRatio": 0.6,
      "maxSpeedRatio": 1.6,
      "crossfadeCurve": "equalPower",
      "onOffBlendSmoothingMs": 80
    }
  }
  ''';

  test(
    'MultiLoopCrossfadeBackend keeps <= 2 bands active per layer, enforces equal-power & speed clamp, forwards loop bounds, and has zero voice churn',
    () async {
      final gateway = _TrackingWavGateway();
      final manifest = SoundPackManifest.parseJson(
        fiveBandJson,
        assetDirectory: 'assets/engines/v10_supercar',
      );
      final backend = MultiLoopCrossfadeBackend(gateway, manifest);

      await backend.load(BuiltInProfiles.v10Supercar);
      expect(gateway.loadedAssets.length, 10);
      final playsAfterLoad = gateway.playCount;
      expect(playsAfterLoad, 10);

      // Verify loopStartSamples/loopEndSamples converted to Duration and forwarded.
      final firstLoopRegion = gateway.voiceLoopRegions.values.first;
      expect(firstLoopRegion.start, Duration.zero);
      expect(firstLoopRegion.end, const Duration(seconds: 2));

      // Steady RPM = 3250 (exact midpoint between 2500 and 4000) at WOT (load = 1.0).
      for (var i = 0; i < 80; i++) {
        backend.update(
          const EnginePhysicsState(
            rpm: 3250.0,
            rpmNormalized: 0.3,
            gear: 2,
            speedKmh: 50,
            throttle: 1.0,
            load: 1.0,
            boostPsi: 0.0,
            isRevLimiting: false,
          ),
          1 / 60,
        );
      }

      // Strictly zero voice creation inside the update path.
      expect(gateway.playCount, playsAfterLoad);

      final activeHandles = gateway.voicePaused.entries
          .where((e) => !e.value)
          .map((e) => e.key)
          .toList();
      // Only the 2 nearest on-load bands (2500 & 4000) should be unpaused at load = 1.0.
      expect(activeHandles.length, 2);

      // Equal-power energy conservation across the 2 active bands: v0^2 + v1^2 ≈ 1.0.
      final activeVolumes = activeHandles
          .map((h) => gateway.voiceVolumes[h] ?? 0.0)
          .toList();
      final energy =
          activeVolumes[0] * activeVolumes[0] +
          activeVolumes[1] * activeVolumes[1];
      expect(energy, closeTo(1.0, 0.02));

      // Verify exact relative play speed ratios (3250/2500 = 1.30, 3250/4000 = 0.8125).
      final activeSpeeds =
          activeHandles.map((h) => gateway.voiceSpeeds[h] ?? 0.0).toList()
            ..sort();
      expect(activeSpeeds[0], closeTo(3250.0 / 4000.0, 0.01));
      expect(activeSpeeds[1], closeTo(3250.0 / 2500.0, 0.01));

      // Extreme RPMs must clamp strictly to [0.6, 1.6] per manifest tuning.
      for (final extremeRpm in <double>[300.0, 18000.0]) {
        for (var i = 0; i < 30; i++) {
          backend.update(
            EnginePhysicsState(
              rpm: extremeRpm,
              rpmNormalized: 0.5,
              gear: 2,
              speedKmh: 50,
              throttle: 1.0,
              load: 1.0,
              boostPsi: 0.0,
              isRevLimiting: false,
            ),
            1 / 60,
          );
        }
        for (final speed in gateway.voiceSpeeds.values) {
          expect(speed, inInclusiveRange(0.6, 1.6));
        }
      }

      // Mid-load (0.0) blends both on and off layers -> <= 4 total unpaused (<= 2 per state).
      for (var i = 0; i < 40; i++) {
        backend.update(
          const EnginePhysicsState(
            rpm: 5000.0,
            rpmNormalized: 0.55,
            gear: 3,
            speedKmh: 90,
            throttle: 0.5,
            load: 0.0,
            boostPsi: 0.0,
            isRevLimiting: false,
          ),
          1 / 60,
        );
      }
      final midUnpausedCount = gateway.voicePaused.values
          .where((paused) => !paused)
          .length;
      expect(midUnpausedCount, lessThanOrEqualTo(4));

      await backend.dispose();
      expect(gateway.activeSources, isEmpty);
      expect(gateway.activeBuses, isEmpty);
    },
  );

  test(
    'MultiLoopCrossfadeBackend fades out deactivated bands smoothly without a 1-tick step to 0.0',
    () async {
      final gateway = _TrackingWavGateway();
      final manifest = SoundPackManifest.parseJson(
        fiveBandJson,
        assetDirectory: 'assets/engines/v10_supercar',
      );
      final backend = MultiLoopCrossfadeBackend(gateway, manifest);
      await backend.load(BuiltInProfiles.v10Supercar);

      // Settle at 2500 RPM WOT so band 2500 is the sole active band (~1.0 volume).
      for (var i = 0; i < 60; i++) {
        backend.update(
          const EnginePhysicsState(
            rpm: 2500.0,
            rpmNormalized: 0.2,
            gear: 2,
            speedKmh: 40,
            throttle: 1.0,
            load: 1.0,
            boostPsi: 0.0,
            isRevLimiting: false,
          ),
          1 / 60,
        );
      }

      final activeAt2500 = gateway.voicePaused.entries
          .where((e) => !e.value)
          .map((e) => e.key)
          .toList();
      expect(activeAt2500.length, 1);
      final band2500Handle = activeAt2500.first;
      final volBeforeJump = gateway.voiceVolumes[band2500Handle]!;
      expect(volBeforeJump, greaterThan(0.9));

      // Abruptly jump RPM to 6000 (simulating sudden shift across bands) for 1 tick.
      backend.update(
        const EnginePhysicsState(
          rpm: 6000.0,
          rpmNormalized: 0.7,
          gear: 3,
          speedKmh: 110,
          throttle: 1.0,
          load: 1.0,
          boostPsi: 0.0,
          isRevLimiting: false,
        ),
        1 / 60,
      );

      // Must ramp down smoothly rather than hard-stepping to 0.0 in 1 tick.
      final volAfterOneTick = gateway.voiceVolumes[band2500Handle]!;
      expect(volAfterOneTick, greaterThan(0.35));
      expect(volAfterOneTick, lessThan(volBeforeJump));
      expect(gateway.voicePaused[band2500Handle], isFalse);

      // After ~25 ticks (~0.42 s), band 2500 must be fully faded to 0.0 and paused.
      for (var i = 0; i < 25; i++) {
        backend.update(
          const EnginePhysicsState(
            rpm: 6000.0,
            rpmNormalized: 0.7,
            gear: 3,
            speedKmh: 110,
            throttle: 1.0,
            load: 1.0,
            boostPsi: 0.0,
            isRevLimiting: false,
          ),
          1 / 60,
        );
      }
      expect(gateway.voiceVolumes[band2500Handle], 0.0);
      expect(gateway.voicePaused[band2500Handle], isTrue);

      final activeAfterFade = gateway.voicePaused.values
          .where((paused) => !paused)
          .length;
      expect(activeAfterFade, lessThanOrEqualTo(2));

      await backend.dispose();
    },
  );

  test(
    'MultiLoopCrossfadeBackend reuses on-loops with bus low-pass & lower gain when loops.off is omitted',
    () async {
      const singleLayerJson = '''
      {
        "schemaVersion": 1,
        "profileId": "turbo_i4",
        "displayName": "Turbo Inline-4",
        "sampleRate": 48000,
        "channels": 2,
        "loops": {
          "on": [
            { "rpm": 1000, "file": "on_1000.wav" },
            { "rpm": 3000, "file": "on_3000.wav" },
            { "rpm": 6000, "file": "on_6000.wav" }
          ]
        }
      }
      ''';

      final gateway = _TrackingWavGateway();
      final manifest = SoundPackManifest.parseJson(
        singleLayerJson,
        assetDirectory: 'assets/engines/turbo_i4',
      );
      final backend = MultiLoopCrossfadeBackend(gateway, manifest);

      await backend.load(BuiltInProfiles.turboInline4);
      expect(gateway.loadedAssets.length, 3);
      expect(gateway.busCutoffHz, isNotEmpty);
      // Initial bus low-pass cutoff must match initial _smoothedLoadBlend (0.5),
      // avoiding a tick-1 step jump from 14000 Hz down to ~7325 Hz.
      final initialCutoff = gateway.busCutoffHz.values.first;
      expect(initialCutoff, closeTo((650.0 + 14000.0) * 0.5, 50.0));

      // Coast (load = -1.0) lowers bus low-pass cutoff and reduces gain.
      for (var i = 0; i < 60; i++) {
        backend.update(
          const EnginePhysicsState(
            rpm: 3000.0,
            rpmNormalized: 0.4,
            gear: 3,
            speedKmh: 70,
            throttle: 0.0,
            load: -1.0,
            boostPsi: 0.0,
            isRevLimiting: false,
          ),
          1 / 60,
        );
      }
      final coastCutoff = gateway.busCutoffHz.values.first;
      final coastMaxVol = gateway.voiceVolumes.values.reduce(
        (a, b) => a > b ? a : b,
      );

      // Full load (load = +1.0) opens bus low-pass cutoff and increases gain.
      for (var i = 0; i < 60; i++) {
        backend.update(
          const EnginePhysicsState(
            rpm: 3000.0,
            rpmNormalized: 0.4,
            gear: 3,
            speedKmh: 70,
            throttle: 1.0,
            load: 1.0,
            boostPsi: 12.0,
            isRevLimiting: false,
          ),
          1 / 60,
        );
      }
      final loadCutoff = gateway.busCutoffHz.values.first;
      final loadMaxVol = gateway.voiceVolumes.values.reduce(
        (a, b) => a > b ? a : b,
      );

      expect(coastCutoff, lessThan(2000.0));
      expect(loadCutoff, greaterThan(10000.0));
      expect(coastMaxVol, lessThan(loadMaxVol));

      await backend.dispose();
    },
  );

  test(
    'EngineAudioController uses WAV pack + multi-variant one-shots + tapTest override, and logs ONCE on fallback',
    () async {
      final bundle = _InMemoryAssetBundle(<String, String>{
        BuiltInProfiles.v10Supercar.manifestAssetPath: fiveBandJson,
        BuiltInProfiles.v8Muscle.manifestAssetPath: '{ "schemaVersion": 99 }',
      });

      // 1) Valid WAV load -> activates wavLoopPack + multi-variant shift & tapTest overrides.
      final sessionOk = FakeAudioSessionBridge();
      final gatewayOk = _TrackingWavGateway(failAssetLoad: false);
      final controllerOk = EngineAudioController(
        gateway: gatewayOk,
        sessionBridge: sessionOk,
        packLoader: SoundPackLoader(assetBundle: bundle),
      );
      await controllerOk.initialize(BuiltInProfiles.v10Supercar);
      expect(
        controllerOk.activeBackendKind.value,
        ActiveAudioBackendKind.wavLoopPack,
      );

      // Tap Latency Test triggers pre-loaded manifest click.wav synchronously.
      controllerOk.triggerLatencyClick();
      expect(
        gatewayOk.sourcePaths[gatewayOk.playedSourceIds.last],
        'assets/engines/v10_supercar/click.wav',
      );

      // Shift events cycle round-robin across shift_01.wav and shift_02.wav.
      const shiftState = EnginePhysicsState(
        rpm: 7500,
        rpmNormalized: 0.85,
        gear: 3,
        speedKmh: 120,
        throttle: 1.0,
        load: 1.0,
        boostPsi: 0.0,
        isRevLimiting: false,
        events: <PhysicsEvent>[PhysicsEvent.shiftUp],
      );
      controllerOk.onPhysicsTick(shiftState, 0.25);
      final firstShiftPath =
          gatewayOk.sourcePaths[gatewayOk.playedSourceIds.last];
      controllerOk.onPhysicsTick(shiftState, 0.25);
      final secondShiftPath =
          gatewayOk.sourcePaths[gatewayOk.playedSourceIds.last];
      expect(firstShiftPath, 'assets/engines/v10_supercar/shift_01.wav');
      expect(secondShiftPath, 'assets/engines/v10_supercar/shift_02.wav');

      await controllerOk.dispose();
      await sessionOk.dispose();

      // 2) Missing WAV file -> logs ONCE even across repeated loads, falls back cleanly to synth.
      final wavFallbackLogs = <String>[];
      final sessionFallback = FakeAudioSessionBridge();
      final gatewayFallback = _TrackingWavGateway(failAssetLoad: true);
      final controllerFallback = EngineAudioController(
        gateway: gatewayFallback,
        sessionBridge: sessionFallback,
        packLoader: SoundPackLoader(
          assetBundle: bundle,
          logWarning: wavFallbackLogs.add,
        ),
        logWarning: wavFallbackLogs.add,
      );
      await controllerFallback.initialize(BuiltInProfiles.v10Supercar);
      expect(
        controllerFallback.activeBackendKind.value,
        ActiveAudioBackendKind.proceduralSynth,
      );
      // Reloading the same failing profile must NOT log a second time.
      await controllerFallback.loadProfile(BuiltInProfiles.v10Supercar);
      expect(wavFallbackLogs.length, 1);

      // 3) Invalid manifest JSON -> logs ONCE, never crashes, stays on proceduralSynth.
      await controllerFallback.loadProfile(BuiltInProfiles.v8Muscle);
      await controllerFallback.loadProfile(BuiltInProfiles.v8Muscle);
      expect(
        controllerFallback.activeBackendKind.value,
        ActiveAudioBackendKind.proceduralSynth,
      );
      expect(wavFallbackLogs.length, 2);

      await controllerFallback.dispose();
      await sessionFallback.dispose();
    },
  );
}
