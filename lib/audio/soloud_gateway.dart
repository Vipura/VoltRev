import 'package:flutter/foundation.dart';
import 'package:flutter_soloud/flutter_soloud.dart';

import '../physics/simulation_constants.dart';
import '../profiles/engine_profile.dart';

/// Thin mockable gateway over `flutter_soloud` so real-time audio logic and UI
/// can be verified on host tests without loading native audio hardware.
abstract class AudioEngineGateway {
  bool get isInitialized;

  Future<void> init({
    int sampleRate = SimulationConstants.audioSampleRateHz,
    int bufferSize = SimulationConstants.audioBufferSizeFrames,
    bool lowLatency = true,
  });

  Future<void> deinit();

  /// Master output volume (`0.0..1.0`) applied globally in SoLoud C++ mixer.
  void setGlobalVolume(double volume);

  /// Creates and starts a mixing bus on the engine, returning its opaque ID.
  int createAndStartBus({String name = ''});

  /// Activates a low-pass biquad filter on [busId].
  void activateBusLowPass(
    int busId, {
    required double cutoffHz,
    required double resonance,
  });

  /// Updates low-pass cutoff and resonance on [busId] synchronously.
  void setBusLowPass(
    int busId, {
    required double cutoffHz,
    required double resonance,
  });

  /// Activates a wave-shaper saturation filter on [busId].
  void activateBusWaveShaper(int busId, {required double amount});

  /// Updates wave-shaper amount (`-1.0..1.0`) on [busId] synchronously.
  void setBusWaveShaper(int busId, {required double amount});

  /// Activates a bass-boost filter on [busId].
  void activateBusBassBoost(int busId, {required double boost});

  /// Disposes a mixing bus created with [createAndStartBus].
  void disposeBus(int busId);

  /// Loads a procedural waveform oscillator, returning its opaque source ID.
  Future<int> loadWaveform({
    required SynthWaveformKind waveform,
    required bool superWave,
    required double scale,
    required double detune,
  });

  /// Loads an uncompressed PCM WAV byte buffer directly into RAM.
  Future<int> loadMemoryWav(String key, Uint8List wavBytes);

  /// Loads a bundled PCM WAV asset into RAM (`LoadMode.memory`).
  Future<int> loadAssetWav(String assetPath);

  /// Updates the frequency (Hz) of a loaded waveform source synchronously.
  void setWaveformFreq(int sourceId, double freqHz);

  /// Starts playing a loaded source synchronously (optionally on [busId]).
  /// When [looping] is true, optional [loopingStartAt] / [loopingEndAt] bound
  /// the half-open sample loop region in SoLoud.
  int play(
    int sourceId, {
    int? busId,
    double volume = 1.0,
    bool paused = false,
    bool looping = false,
    Duration loopingStartAt = Duration.zero,
    Duration? loopingEndAt,
    bool protectVoice = false,
  });

  void setVolume(int handleId, double volume);
  void setRelativePlaySpeed(int handleId, double speed);
  void setPause(int handleId, bool paused);

  Future<void> stop(int handleId);
  Future<void> disposeSource(int sourceId);
}

/// Production implementation backed directly by `SoLoud.instance` (FFI/miniaudio).
class SoLoudAudioGateway implements AudioEngineGateway {
  SoLoudAudioGateway({SoLoud? soloud}) : _soloud = soloud ?? SoLoud.instance;

  final SoLoud _soloud;
  int _nextId = 1;

  final Map<int, AudioSource> _sources = <int, AudioSource>{};
  final Map<int, SoundHandle> _handles = <int, SoundHandle>{};
  final Map<int, Bus> _buses = <int, Bus>{};

  @override
  bool get isInitialized => _soloud.isInitialized;

  @override
  Future<void> init({
    int sampleRate = SimulationConstants.audioSampleRateHz,
    int bufferSize = SimulationConstants.audioBufferSizeFrames,
    bool lowLatency = true,
  }) async {
    if (_soloud.isInitialized) return;

    await _soloud.init(
      sampleRate: sampleRate,
      bufferSize: bufferSize,
      channels: Channels.stereo,
      lowLatency: lowLatency,
      automaticCleanup: false,
    );

    _soloud.setMaxActiveVoiceCount(SimulationConstants.maxActiveVoices);

    // Protect speakers against clipping when multiple harmonics + one-shots sum.
    try {
      final limiter = _soloud.filters.limiterFilter;
      if (!limiter.isActive) {
        limiter.activate();
      }
      limiter.wet.value = 1.0;
      limiter.threshold.value = -2.0;
      limiter.outputCeiling.value = -0.8;
      limiter.kneeWidth.value = 3.0;
      limiter.attackTime.value = 1.0;
      limiter.releaseTime.value = 60.0;
    } catch (e) {
      debugPrint('VoltRev: failed to configure global limiter: $e');
    }
  }

  @override
  Future<void> deinit() async {
    if (!_soloud.isInitialized) return;
    for (final bus in _buses.values.toList()) {
      try {
        bus.dispose();
      } catch (_) {}
    }
    _buses.clear();
    _handles.clear();
    _sources.clear();
    await _soloud.deinitAsync();
  }

  @override
  void setGlobalVolume(double volume) {
    if (!_soloud.isInitialized) return;
    _soloud.setGlobalVolume(volume.clamp(0.0, 1.0));
  }

  @override
  int createAndStartBus({String name = ''}) {
    final bus = _soloud.createMixingBus(name: name);
    final busHandle = bus.playOnEngine(volume: 1.0, paused: false);
    _soloud.setProtectVoice(busHandle, true);
    final id = _nextId++;
    _buses[id] = bus;
    return id;
  }

  @override
  void activateBusLowPass(
    int busId, {
    required double cutoffHz,
    required double resonance,
  }) {
    final bus = _buses[busId];
    if (bus == null || !_soloud.isInitialized) return;
    final lp = bus.filters.biquadFilter;
    if (!lp.isActive) {
      lp.activate();
    }
    lp.wet().value = 1.0;
    lp.type().value = 0.0; // LOWPASS
    lp.frequency().value = cutoffHz.clamp(10.0, 16000.0);
    lp.resonance().value = resonance.clamp(0.1, 20.0);
  }

  @override
  void setBusLowPass(
    int busId, {
    required double cutoffHz,
    required double resonance,
  }) {
    final bus = _buses[busId];
    if (bus == null || !_soloud.isInitialized) return;
    final lp = bus.filters.biquadFilter;
    lp.frequency().value = cutoffHz.clamp(10.0, 16000.0);
    lp.resonance().value = resonance.clamp(0.1, 20.0);
  }

  @override
  void activateBusWaveShaper(int busId, {required double amount}) {
    final bus = _buses[busId];
    if (bus == null || !_soloud.isInitialized) return;
    final shaper = bus.filters.waveShaperFilter;
    if (!shaper.isActive) {
      shaper.activate();
    }
    shaper.wet().value = 1.0;
    shaper.amount().value = amount.clamp(-1.0, 1.0);
  }

  @override
  void setBusWaveShaper(int busId, {required double amount}) {
    final bus = _buses[busId];
    if (bus == null || !_soloud.isInitialized) return;
    bus.filters.waveShaperFilter.amount().value = amount.clamp(-1.0, 1.0);
  }

  @override
  void activateBusBassBoost(int busId, {required double boost}) {
    final bus = _buses[busId];
    if (bus == null || !_soloud.isInitialized) return;
    final bb = bus.filters.bassBoostFilter;
    if (!bb.isActive) {
      bb.activate();
    }
    bb.wet().value = 1.0;
    bb.boost().value = boost.clamp(0.0, 10.0);
  }

  @override
  void disposeBus(int busId) {
    final bus = _buses.remove(busId);
    if (bus == null || !_soloud.isInitialized) return;
    try {
      bus.dispose();
    } catch (_) {}
  }

  @override
  Future<int> loadWaveform({
    required SynthWaveformKind waveform,
    required bool superWave,
    required double scale,
    required double detune,
  }) async {
    final source = await _soloud.loadWaveform(
      _mapWaveform(waveform),
      superWave,
      scale,
      detune,
    );
    final id = _nextId++;
    _sources[id] = source;
    return id;
  }

  @override
  Future<int> loadMemoryWav(String key, Uint8List wavBytes) async {
    final source = await _soloud.loadMem(key, wavBytes, mode: LoadMode.memory);
    final id = _nextId++;
    _sources[id] = source;
    return id;
  }

  @override
  Future<int> loadAssetWav(String assetPath) async {
    final source = await _soloud.loadAsset(assetPath, mode: LoadMode.memory);
    final id = _nextId++;
    _sources[id] = source;
    return id;
  }

  @override
  void setWaveformFreq(int sourceId, double freqHz) {
    final source = _sources[sourceId];
    if (source == null || !_soloud.isInitialized) return;
    _soloud.setWaveformFreq(source, freqHz.clamp(10.0, 12000.0));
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
    final source = _sources[sourceId];
    if (source == null || !_soloud.isInitialized) return 0;

    final nativeBusId = busId != null ? (_buses[busId]?.busId ?? 0) : 0;
    final handle = _soloud.play(
      source,
      busId: nativeBusId,
      volume: volume.clamp(0.0, 1.0),
      paused: paused,
      looping: looping,
      loopingStartAt: loopingStartAt,
      loopingEndAt: loopingEndAt,
    );
    if (handle.isError) return 0;

    if (protectVoice) {
      _soloud.setProtectVoice(handle, true);
    }

    final id = _nextId++;
    _handles[id] = handle;
    return id;
  }

  @override
  void setVolume(int handleId, double volume) {
    final handle = _handles[handleId];
    if (handle == null || !_soloud.isInitialized) return;
    _soloud.setVolume(handle, volume.clamp(0.0, 1.0));
  }

  @override
  void setRelativePlaySpeed(int handleId, double speed) {
    final handle = _handles[handleId];
    if (handle == null || !_soloud.isInitialized) return;
    _soloud.setRelativePlaySpeed(handle, speed.clamp(0.05, 4.0));
  }

  @override
  void setPause(int handleId, bool paused) {
    final handle = _handles[handleId];
    if (handle == null || !_soloud.isInitialized) return;
    try {
      _soloud.setPause(handle, paused);
    } on SoLoudAudioDeviceFailedToStartCppException {
      // OS audio interruption still holds the hardware device; ignore cleanly.
    } on SoLoudSoundHandleNotFoundCppException {
      _handles.remove(handleId);
    }
  }

  @override
  Future<void> stop(int handleId) async {
    final handle = _handles.remove(handleId);
    if (handle == null || !_soloud.isInitialized) return;
    await _soloud.stop(handle);
  }

  @override
  Future<void> disposeSource(int sourceId) async {
    final source = _sources.remove(sourceId);
    if (source == null || !_soloud.isInitialized) return;
    await _soloud.disposeSource(source);
  }

  static WaveForm _mapWaveform(SynthWaveformKind kind) => switch (kind) {
    SynthWaveformKind.sine => WaveForm.sin,
    SynthWaveformKind.triangle => WaveForm.triangle,
    SynthWaveformKind.saw => WaveForm.saw,
    SynthWaveformKind.fourierSaw => WaveForm.fSaw,
    SynthWaveformKind.square => WaveForm.square,
    SynthWaveformKind.fourierSquare => WaveForm.fSquare,
    SynthWaveformKind.humps => WaveForm.humps,
  };
}
