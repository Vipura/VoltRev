import 'dart:async';
import 'dart:typed_data';

import 'package:audio_session/audio_session.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/engine_audio_controller.dart';
import 'package:voltrev/audio/procedural_synth_backend.dart';
import 'package:voltrev/audio/soloud_gateway.dart';
import 'package:voltrev/physics/physics_state.dart';
import 'package:voltrev/physics/simulation_constants.dart';
import 'package:voltrev/profiles/built_in_profiles.dart';
import 'package:voltrev/profiles/engine_profile.dart';
import 'package:voltrev/routing/audio_route_monitor.dart';
import 'package:voltrev/routing/audio_route_state.dart';
import 'package:voltrev/ui/app_controller.dart';

import '../routing/audio_route_classifier_test.dart';

class FakeAudioSessionBridge implements AudioSessionBridge {
  final List<String> callLog = <String>[];
  final StreamController<AudioInterruptionEvent> interruptionController =
      StreamController<AudioInterruptionEvent>.broadcast();
  final StreamController<void> becomingNoisyController =
      StreamController<void>.broadcast();

  bool isActive = false;

  @override
  Stream<AudioInterruptionEvent> get interruptionEvents =>
      interruptionController.stream;

  @override
  Stream<void> get becomingNoisyEvents => becomingNoisyController.stream;

  @override
  Future<void> configurePlaybackSession() async {
    callLog.add('session.configure');
  }

  @override
  Future<bool> setActive(bool active) async {
    isActive = active;
    callLog.add('session.setActive($active)');
    return true;
  }

  Future<void> dispose() async {
    await interruptionController.close();
    await becomingNoisyController.close();
  }
}

class FakeAudioEngineGateway implements AudioEngineGateway {
  FakeAudioEngineGateway({List<String>? sharedLog})
    : callLog = sharedLog ?? <String>[];

  final List<String> callLog;
  bool _initialized = false;
  int _nextId = 1;

  int? initSampleRate;
  int? initBufferSize;
  bool? initLowLatency;
  double lastGlobalVolume = 1.0;
  int playCount = 0;

  final Map<int, double> voiceVolumes = <int, double>{};
  final Map<int, bool> voicePaused = <int, bool>{};
  final Map<int, ({Duration start, Duration? end})> voiceLoopRegions =
      <int, ({Duration start, Duration? end})>{};
  final List<int> playedSourceIds = <int>[];
  final Map<int, double> waveformFreqs = <int, double>{};
  final Map<int, double> busCutoffHz = <int, double>{};
  final Set<int> activeSources = <int>{};
  final Set<int> activeBuses = <int>{};

  @override
  bool get isInitialized => _initialized;

  @override
  Future<void> init({
    int sampleRate = SimulationConstants.audioSampleRateHz,
    int bufferSize = SimulationConstants.audioBufferSizeFrames,
    bool lowLatency = true,
  }) async {
    _initialized = true;
    initSampleRate = sampleRate;
    initBufferSize = bufferSize;
    initLowLatency = lowLatency;
    callLog.add('soloud.init($sampleRate,$bufferSize,$lowLatency)');
  }

  @override
  Future<void> deinit() async {
    _initialized = false;
    activeSources.clear();
    activeBuses.clear();
    callLog.add('soloud.deinit');
  }

  @override
  void setGlobalVolume(double volume) {
    lastGlobalVolume = volume;
    callLog.add('soloud.setGlobalVolume(${volume.toStringAsFixed(2)})');
  }

  @override
  int createAndStartBus({String name = ''}) {
    final id = _nextId++;
    activeBuses.add(id);
    return id;
  }

  @override
  void activateBusLowPass(
    int busId, {
    required double cutoffHz,
    required double resonance,
  }) {
    busCutoffHz[busId] = cutoffHz;
  }

  @override
  void setBusLowPass(
    int busId, {
    required double cutoffHz,
    required double resonance,
  }) {
    busCutoffHz[busId] = cutoffHz;
  }

  @override
  void activateBusWaveShaper(int busId, {required double amount}) {}

  @override
  void setBusWaveShaper(int busId, {required double amount}) {}

  @override
  void activateBusBassBoost(int busId, {required double boost}) {}

  @override
  void disposeBus(int busId) {
    activeBuses.remove(busId);
  }

  @override
  Future<int> loadWaveform({
    required SynthWaveformKind waveform,
    required bool superWave,
    required double scale,
    required double detune,
  }) async {
    final id = _nextId++;
    activeSources.add(id);
    return id;
  }

  @override
  Future<int> loadMemoryWav(String key, Uint8List wavBytes) async {
    final id = _nextId++;
    activeSources.add(id);
    return id;
  }

  @override
  Future<int> loadAssetWav(String assetPath) async {
    final id = _nextId++;
    activeSources.add(id);
    return id;
  }

  @override
  void setWaveformFreq(int sourceId, double freqHz) {
    waveformFreqs[sourceId] = freqHz;
  }

  @override
  int play(
    int sourceId, {
    int? busId,
    double volume = 1.0,
    bool paused = false,
    bool looping = false,
    Duration loopingStartAt = Duration.zero,
    Duration? loopingEndAt,
    bool protectVoice = false,
  }) {
    playCount++;
    playedSourceIds.add(sourceId);
    final handle = _nextId++;
    voiceVolumes[handle] = volume;
    voicePaused[handle] = paused;
    voiceLoopRegions[handle] = (start: loopingStartAt, end: loopingEndAt);
    return handle;
  }

  @override
  void setVolume(int handleId, double volume) {
    voiceVolumes[handleId] = volume;
  }

  @override
  void setRelativePlaySpeed(int handleId, double speed) {}

  @override
  void setPause(int handleId, bool paused) {
    voicePaused[handleId] = paused;
  }

  @override
  Future<void> stop(int handleId) async {
    voiceVolumes.remove(handleId);
    voicePaused.remove(handleId);
  }

  @override
  Future<void> disposeSource(int sourceId) async {
    activeSources.remove(sourceId);
  }
}

void main() {
  test(
    'configures and activates AudioSession strictly before SoLoud.init at 48kHz',
    () async {
      final session = FakeAudioSessionBridge();
      final gateway = FakeAudioEngineGateway(sharedLog: session.callLog);
      final controller = EngineAudioController(
        gateway: gateway,
        sessionBridge: session,
      );

      await controller.initialize(BuiltInProfiles.v10Supercar);

      expect(session.callLog.take(3).toList(), <String>[
        'session.configure',
        'session.setActive(true)',
        'soloud.init(48000,512,true)',
      ]);
      expect(gateway.initSampleRate, 48000);
      expect(gateway.initBufferSize, 512);
      expect(gateway.initLowLatency, isTrue);

      await controller.dispose();
      await session.dispose();
    },
  );

  test(
    'updates synth without creating voices and controls master volume globally',
    () async {
      final session = FakeAudioSessionBridge();
      final gateway = FakeAudioEngineGateway();
      final controller = EngineAudioController(
        gateway: gateway,
        sessionBridge: session,
      );

      await controller.initialize(BuiltInProfiles.v8Muscle);
      final playsAfterInit = gateway.playCount;

      const state = EnginePhysicsState(
        rpm: 4800,
        rpmNormalized: 0.72,
        gear: 2,
        speedKmh: 65,
        throttle: 0.85,
        load: 0.85,
        boostPsi: 0.0,
        isRevLimiting: false,
      );

      for (var i = 0; i < 30; i++) {
        controller.onPhysicsTick(state, 1 / 60);
      }

      // No voices created or destroyed inside the real-time update path.
      expect(gateway.playCount, playsAfterInit);

      final volumesSnapshot = Map<int, double>.of(gateway.voiceVolumes);
      controller.setMasterVolume(0.5);
      expect(gateway.lastGlobalVolume, closeTo(0.5, 1e-6));
      controller.setMuted(true);
      expect(gateway.lastGlobalVolume, 0.0);
      // Individual voice volumes untouched by master volume/mute.
      expect(gateway.voiceVolumes, equals(volumesSnapshot));

      await controller.dispose();
      expect(gateway.activeSources, isEmpty);
      expect(gateway.activeBuses, isEmpty);
      await session.dispose();
    },
  );

  test(
    'pauses/resumes cleanly on interruptions and mutes on becomingNoisy',
    () async {
      final session = FakeAudioSessionBridge();
      final gateway = FakeAudioEngineGateway();
      final controller = EngineAudioController(
        gateway: gateway,
        sessionBridge: session,
      );

      await controller.initialize(BuiltInProfiles.turboInline4);

      session.interruptionController.add(
        AudioInterruptionEvent(true, AudioInterruptionType.pause),
      );
      await Future<void>.delayed(Duration.zero);
      expect(gateway.voicePaused.values.every((p) => p), isTrue);

      session.interruptionController.add(
        AudioInterruptionEvent(false, AudioInterruptionType.pause),
      );
      await Future<void>.delayed(Duration.zero);
      expect(gateway.voicePaused.values.every((p) => !p), isTrue);

      session.becomingNoisyController.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(controller.isMuted, isTrue);
      expect(gateway.lastGlobalVolume, 0.0);

      await controller.dispose();
      await session.dispose();
    },
  );

  test('rate-limits rapid one-shot triggers with cooldowns', () async {
    final session = FakeAudioSessionBridge();
    final gateway = FakeAudioEngineGateway();
    final controller = EngineAudioController(
      gateway: gateway,
      sessionBridge: session,
    );

    await controller.initialize(BuiltInProfiles.v10Supercar);
    final playsBefore = gateway.playCount;

    const shiftState = EnginePhysicsState(
      rpm: 7800,
      rpmNormalized: 0.9,
      gear: 3,
      speedKmh: 120,
      throttle: 1.0,
      load: 1.0,
      boostPsi: 0.0,
      isRevLimiting: false,
      events: <PhysicsEvent>[PhysicsEvent.shiftUp],
    );

    // 5 ticks spanning ~83 ms (< 180 ms shift cooldown) should trigger only once.
    for (var i = 0; i < 5; i++) {
      controller.onPhysicsTick(shiftState, 1 / 60);
    }
    expect(gateway.playCount, playsBefore + 1);

    // Advance beyond 180 ms cooldown -> triggers a second time.
    controller.onPhysicsTick(shiftState, 0.25);
    expect(gateway.playCount, playsBefore + 2);

    await controller.dispose();
    await session.dispose();
  });

  test(
    'becomingNoisy syncs AppController.isMuted ValueListenable to true',
    () async {
      final session = FakeAudioSessionBridge();
      final gateway = FakeAudioEngineGateway();
      final routeProbe = FakeRoutePlatformProbe(
        const RawRouteProbeResult(
          platform: AudioRoutePlatform.ios,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'USB DAC', iosPortName: 'usbAudio'),
          ],
        ),
      );
      final audio = EngineAudioController(
        gateway: gateway,
        sessionBridge: session,
      );
      final app = AppController(
        audioController: audio,
        routeMonitor: AudioRouteMonitor(probe: routeProbe),
      );

      await app.start();
      expect(app.isMuted.value, isFalse);

      session.becomingNoisyController.add(null);
      await Future<void>.delayed(Duration.zero);

      expect(audio.isMuted, isTrue);
      expect(app.isMuted.value, isTrue);

      await app.dispose();
      await session.dispose();
    },
  );

  test(
    'concurrent loadProfile / selectProfile calls dispose losing backend with zero leaked sources',
    () async {
      final session = FakeAudioSessionBridge();
      final slowGateway = _DelayedWaveformGateway();
      final controller = EngineAudioController(
        gateway: slowGateway,
        sessionBridge: session,
      );
      await controller.initialize(BuiltInProfiles.v10Supercar);
      final baselineSources = slowGateway.activeSources.length;
      final baselineBuses = slowGateway.activeBuses.length;

      // Fire two overlapping profile switches concurrently.
      final f1 = controller.loadProfile(BuiltInProfiles.v8Muscle);
      final f2 = controller.loadProfile(BuiltInProfiles.turboInline4);
      await Future.wait(<Future<void>>[f1, f2]);

      expect(slowGateway.activeSources.length, baselineSources);
      expect(slowGateway.activeBuses.length, baselineBuses);

      await controller.dispose();
      expect(slowGateway.activeSources, isEmpty);
      expect(slowGateway.activeBuses, isEmpty);
      await session.dispose();
    },
  );

  test(
    'ProceduralSynthBackend starts voices at 0.0 volume to prevent startup pop',
    () async {
      final gateway = FakeAudioEngineGateway();
      await gateway.init();
      final synth = ProceduralSynthBackend(gateway);
      await synth.load(BuiltInProfiles.v8Muscle);

      expect(gateway.voiceVolumes, isNotEmpty);
      for (final vol in gateway.voiceVolumes.values) {
        expect(vol, 0.0);
      }

      await synth.dispose();
    },
  );

  test(
    'AppController reactivates AudioSession when wired route is hot-plugged',
    () async {
      final session = FakeAudioSessionBridge();
      final gateway = FakeAudioEngineGateway();
      final routeProbe = FakeRoutePlatformProbe(
        const RawRouteProbeResult(
          platform: AudioRoutePlatform.ios,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'Speaker',
              iosPortName: 'builtInSpeaker',
            ),
          ],
        ),
      );
      final audio = EngineAudioController(
        gateway: gateway,
        sessionBridge: session,
      );
      final app = AppController(
        audioController: audio,
        routeMonitor: AudioRouteMonitor(probe: routeProbe),
      );

      await app.start();
      final activatesBefore = session.callLog
          .where((e) => e == 'session.setActive(true)')
          .length;

      // Hot-plug a wired USB DAC -> AudioRouteMonitor notifies AppController ->
      // AudioSession re-activates cleanly.
      routeProbe.emitRoute(
        const RawRouteProbeResult(
          platform: AudioRoutePlatform.ios,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'USB DAC', iosPortName: 'usbAudio'),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);

      final activatesAfter = session.callLog
          .where((e) => e == 'session.setActive(true)')
          .length;
      expect(activatesAfter, greaterThan(activatesBefore));

      await app.dispose();
      await session.dispose();
    },
  );
}

class _DelayedWaveformGateway extends FakeAudioEngineGateway {
  @override
  Future<int> loadWaveform({
    required SynthWaveformKind waveform,
    required bool superWave,
    required double scale,
    required double detune,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return super.loadWaveform(
      waveform: waveform,
      superWave: superWave,
      scale: scale,
      detune: detune,
    );
  }
}
