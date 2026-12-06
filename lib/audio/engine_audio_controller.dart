import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import '../physics/physics_state.dart';
import '../physics/simulation_constants.dart';
import '../profiles/engine_profile.dart';
import 'engine_sound_backend.dart';
import 'multi_loop_crossfade_backend.dart';
import 'one_shot_controller.dart';
import 'procedural_synth_backend.dart';
import 'soloud_gateway.dart';
import 'sound_pack_loader.dart';

/// Abstraction over `audio_session` so host unit/widget tests can inject a
/// no-op session adapter while real devices configure `AVAudioSession` and
/// Android `AudioManager`.
abstract class AudioSessionBridge {
  Stream<AudioInterruptionEvent> get interruptionEvents;
  Stream<void> get becomingNoisyEvents;

  Future<void> configurePlaybackSession();
  Future<bool> setActive(bool active);
}

/// Production `audio_session 0.2.4` bridge enforcing `AGENTS.md` invariants:
/// iOS `.playback` + `.defaultMode` ONLY (never `.playAndRecord` / voice modes).
class PlatformAudioSessionBridge implements AudioSessionBridge {
  AudioSession? _session;

  Future<AudioSession> _ensureSession() async {
    return _session ??= await AudioSession.instance;
  }

  @override
  Stream<AudioInterruptionEvent> get interruptionEvents =>
      _session?.interruptionEventStream ??
      const Stream<AudioInterruptionEvent>.empty();

  @override
  Stream<void> get becomingNoisyEvents =>
      _session?.becomingNoisyEventStream ?? const Stream<void>.empty();

  @override
  Future<void> configurePlaybackSession() async {
    final session = await _ensureSession();
    await session.configure(
      const AudioSessionConfiguration(
        avAudioSessionCategory: AVAudioSessionCategory.playback,
        avAudioSessionCategoryOptions: AVAudioSessionCategoryOptions.none,
        avAudioSessionMode: AVAudioSessionMode.defaultMode,
        avAudioSessionRouteSharingPolicy:
            AVAudioSessionRouteSharingPolicy.defaultPolicy,
        avAudioSessionSetActiveOptions: AVAudioSessionSetActiveOptions.none,
        androidAudioAttributes: AndroidAudioAttributes(
          contentType: AndroidAudioContentType.music,
          flags: AndroidAudioFlags.none,
          usage: AndroidAudioUsage.media,
        ),
        androidAudioFocusGainType: AndroidAudioFocusGainType.gain,
        androidWillPauseWhenDucked: false,
      ),
    );
  }

  @override
  Future<bool> setActive(bool active) async {
    final session = await _ensureSession();
    return session.setActive(active);
  }
}

/// Coordinates `AudioSession`, `SoLoudAudioGateway`, active sound backend
/// (dual-mode: WAV loop pack with automatic fallback to procedural synth),
/// one-shots, master volume/mute, and OS audio interruptions.
class EngineAudioController {
  EngineAudioController({
    AudioEngineGateway? gateway,
    AudioSessionBridge? sessionBridge,
    SoundPackLoader? packLoader,
    void Function(String message)? logWarning,
  }) : _gateway = gateway ?? SoLoudAudioGateway(),
       _sessionBridge = sessionBridge ?? PlatformAudioSessionBridge(),
       _logWarning = logWarning ?? _defaultLog,
       _packLoader = packLoader ?? SoundPackLoader(logWarning: logWarning) {
    _oneShots = OneShotController(_gateway, logWarning: _logWarning);
  }

  static const double _duckVolumeMultiplier = 0.30;

  static void _defaultLog(String message) => debugPrint(message);

  final AudioEngineGateway _gateway;
  final AudioSessionBridge _sessionBridge;
  final SoundPackLoader _packLoader;
  final void Function(String message) _logWarning;
  final Set<String> _loggedFallbackProfiles = <String>{};
  late final OneShotController _oneShots;

  EngineSoundBackend? _activeBackend;
  StreamSubscription<AudioInterruptionEvent>? _interruptionSub;
  StreamSubscription<void>? _becomingNoisySub;

  bool _isReady = false;
  bool _isDisposed = false;
  bool _isInterrupted = false;
  bool _isDucked = false;
  bool _isMuted = false;
  double _masterVolume = 0.85;
  int _loadGeneration = 0;

  final ValueNotifier<ActiveAudioBackendKind> activeBackendKind =
      ValueNotifier<ActiveAudioBackendKind>(
        ActiveAudioBackendKind.proceduralSynth,
      );
  final ValueNotifier<bool> _isMutedNotifier = ValueNotifier<bool>(false);

  bool get isReady => _isReady;
  bool get isMuted => _isMuted;
  ValueListenable<bool> get isMutedListenable => _isMutedNotifier;
  double get masterVolume => _masterVolume;

  /// Initializes AudioSession BEFORE SoLoud (required on iOS because
  /// `flutter_soloud` disables miniaudio's automatic session activation),
  /// preloads one-shots, and loads [initialProfile].
  Future<void> initialize(EngineProfile initialProfile) async {
    if (_isReady || _isDisposed) return;

    await _sessionBridge.configurePlaybackSession();
    if (_isDisposed) return;
    await _sessionBridge.setActive(true);
    if (_isDisposed) return;

    _interruptionSub = _sessionBridge.interruptionEvents.listen(
      _handleInterruption,
    );
    _becomingNoisySub = _sessionBridge.becomingNoisyEvents.listen((_) {
      _handleBecomingNoisy();
    });

    await _gateway.init(
      sampleRate: SimulationConstants.audioSampleRateHz,
      bufferSize: SimulationConstants.audioBufferSizeFrames,
      lowLatency: true,
    );
    if (_isDisposed) {
      await _gateway.deinit();
      return;
    }

    _applyEffectiveGlobalVolume();
    await _oneShots.preloadDefaults();
    if (_isDisposed) {
      await _oneShots.dispose();
      await _gateway.deinit();
      return;
    }
    await loadProfile(initialProfile);
    if (_isDisposed) return;

    _isReady = true;
  }

  /// Switches the active engine profile outside the hot tick.
  /// Serialized via a monotonic generation counter so overlapping rapid
  /// profile taps never leak SoLoud voices or buses.
  Future<void> loadProfile(EngineProfile profile) async {
    if (_isDisposed) return;
    final generation = ++_loadGeneration;

    final previous = _activeBackend;
    _activeBackend = null;
    if (previous != null) {
      await previous.dispose();
    }
    if (_isDisposed || generation != _loadGeneration) return;

    EngineSoundBackend? backend;
    final manifest = await _packLoader.loadManifest(profile);
    if (_isDisposed || generation != _loadGeneration) return;

    if (manifest != null && manifest.hasLoopPack) {
      final wavBackend = MultiLoopCrossfadeBackend(_gateway, manifest);
      try {
        await wavBackend.load(profile);
        if (_isDisposed || generation != _loadGeneration) {
          await wavBackend.dispose();
          return;
        }
        await _oneShots.applyManifestOverrides(manifest.oneShots);
        if (_isDisposed || generation != _loadGeneration) {
          await wavBackend.dispose();
          return;
        }
        backend = wavBackend;
      } catch (e) {
        if (_loggedFallbackProfiles.add(profile.id)) {
          _logWarning(
            'VoltRev: WAV pack load failed for ${profile.id}, falling back to synth: $e',
          );
        }
        await wavBackend.dispose();
        if (_isDisposed || generation != _loadGeneration) return;
      }
    }

    if (backend == null) {
      await _oneShots.applyManifestOverrides(null);
      if (_isDisposed || generation != _loadGeneration) return;
      final synthBackend = ProceduralSynthBackend(_gateway);
      await synthBackend.load(profile);
      if (_isDisposed || generation != _loadGeneration) {
        await synthBackend.dispose();
        return;
      }
      backend = synthBackend;
    }

    // Dispose any backend that slipped in before committing this generation.
    final displaced = _activeBackend;
    _activeBackend = backend;
    if (displaced != null && !identical(displaced, backend)) {
      await displaced.dispose();
    }
    if (_isDisposed || generation != _loadGeneration) {
      if (identical(_activeBackend, backend)) {
        _activeBackend = null;
      }
      await backend.dispose();
      return;
    }

    if (_isInterrupted) {
      backend.setPaused(true);
    }
    activeBackendKind.value = backend.kind;
  }

  /// Real-time audio tick (`<= 60 Hz`), invoked synchronously by the physics
  /// simulation loop. Never awaits, allocates minimally, never logs.
  void onPhysicsTick(EnginePhysicsState state, double dtSec) {
    if (!_isReady || _isInterrupted) return;
    _activeBackend?.update(state, dtSec);
    _oneShots.processEvents(state.events, dtSec);
  }

  /// Plays the sharp 48 kHz latency click immediately for the Tap Latency Test.
  void triggerLatencyClick() {
    if (!_isReady || _isInterrupted) return;
    _oneShots.triggerLatencyClick();
  }

  /// Plays the ignition bark one-shot immediately.
  void triggerIgnition() {
    if (!_isReady || _isInterrupted) return;
    _oneShots.triggerIgnition();
  }

  /// Sets master volume (`0.0..1.0`) via SoLoud global volume only.
  void setMasterVolume(double volume) {
    _masterVolume = volume.clamp(0.0, 1.0);
    _applyEffectiveGlobalVolume();
  }

  /// Toggles global mute via SoLoud global volume only.
  void setMuted(bool muted) {
    _isMuted = muted;
    if (!_isDisposed) {
      _isMutedNotifier.value = muted;
    }
    _applyEffectiveGlobalVolume();
  }

  /// Re-activates session and resumes voices when returning to foreground if
  /// not interrupted.
  Future<void> onAppResumed() async {
    if (!_isReady || _isDisposed || _isInterrupted) return;
    try {
      await _sessionBridge.setActive(true);
      if (_isDisposed || _isInterrupted) return;
      _activeBackend?.setPaused(false);
    } catch (e) {
      debugPrint('VoltRev: failed to reactivate audio session on resume: $e');
    }
  }

  /// Re-activates the OS playback session after an external route change
  /// (e.g., hot-plugging Data USB, 3.5 mm AUX, or wired CarPlay).
  Future<void> onRouteChanged() async {
    if (!_isReady || _isDisposed || _isInterrupted) return;
    try {
      await _sessionBridge.setActive(true);
      if (_isDisposed || _isInterrupted) return;
      _activeBackend?.setPaused(false);
      _applyEffectiveGlobalVolume();
    } catch (e) {
      debugPrint(
        'VoltRev: failed to reactivate audio session on route change: $e',
      );
    }
  }

  void _handleInterruption(AudioInterruptionEvent event) {
    if (event.begin) {
      switch (event.type) {
        case AudioInterruptionType.duck:
          _isDucked = true;
          _applyEffectiveGlobalVolume();
        case AudioInterruptionType.pause:
        case AudioInterruptionType.unknown:
          _isInterrupted = true;
          _activeBackend?.setPaused(true);
      }
    } else {
      switch (event.type) {
        case AudioInterruptionType.duck:
          _isDucked = false;
          _applyEffectiveGlobalVolume();
        case AudioInterruptionType.pause:
        case AudioInterruptionType.unknown:
          _isInterrupted = false;
          unawaited(_resumeAfterInterruption());
      }
    }
  }

  Future<void> _resumeAfterInterruption() async {
    if (!_isReady || _isInterrupted) return;
    try {
      final activated = await _sessionBridge.setActive(true);
      if (activated && !_isInterrupted) {
        _activeBackend?.setPaused(false);
        _applyEffectiveGlobalVolume();
      }
    } catch (e) {
      debugPrint('VoltRev: failed to resume after interruption: $e');
    }
  }

  void _handleBecomingNoisy() {
    // E.g. wired AUX/USB cable unplugged: mute cleanly to avoid sudden speaker blast
    // and publish via `isMutedListenable` so the HUD stays in sync.
    setMuted(true);
  }

  void _applyEffectiveGlobalVolume() {
    if (!_gateway.isInitialized) return;
    final effective = _isMuted
        ? 0.0
        : _masterVolume * (_isDucked ? _duckVolumeMultiplier : 1.0);
    _gateway.setGlobalVolume(effective);
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _isReady = false;
    _loadGeneration++;
    await _interruptionSub?.cancel();
    await _becomingNoisySub?.cancel();
    _interruptionSub = null;
    _becomingNoisySub = null;

    await _activeBackend?.dispose();
    _activeBackend = null;
    await _oneShots.dispose();
    await _gateway.deinit();
    try {
      await _sessionBridge.setActive(false);
    } catch (_) {}
    activeBackendKind.dispose();
    _isMutedNotifier.dispose();
  }
}
