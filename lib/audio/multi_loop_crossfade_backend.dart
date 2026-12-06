import '../physics/physics_state.dart';
import '../profiles/engine_profile.dart';
import 'audio_math.dart';
import 'engine_sound_backend.dart';
import 'soloud_gateway.dart';
import 'sound_pack_manifest.dart';

class _LoopVoice {
  _LoopVoice({
    required this.entry,
    required this.sourceId,
    required this.handleId,
    required this.currentVolume,
    required this.currentSpeed,
    required this.isPaused,
  });

  final RpmLoopEntry entry;
  final int sourceId;
  final int handleId;
  double currentVolume;
  double currentSpeed;
  bool isPaused;
}

/// Multi-band uncompressed 48 kHz PCM `.wav` crossfade engine.
///
/// Enforces every `AGENTS.md` real-time audio invariant:
/// - All `.wav` loops are preloaded into RAM (`LoadMode.memory`).
/// - All loop voices are started once gaplessly (`looping: true`, protected,
///   with optional `loopStartSamples`/`loopEndSamples` bounds) and kept alive;
///   zero voice creation/destruction inside [update].
/// - Only the 2 nearest RPM loops per state (`on` and optional `off`) are
///   audible; all other voices are muted and paused.
/// - Equal-power (`cos`/`sin`) crossfade across both RPM bands and on/off load.
/// - When `loops.off` is omitted from the manifest, reuses `loops.on` with
///   smoothed coast attenuation and a dynamic bus biquad low-pass filter.
/// - Every volume and relative play speed parameter is exponentially smoothed
///   and clamped to `tuning.minSpeedRatio..tuning.maxSpeedRatio`.
class MultiLoopCrossfadeBackend implements EngineSoundBackend {
  MultiLoopCrossfadeBackend(this._gateway, this._manifest);

  /// Audibility gate below which an inactive band is muted and paused.
  static const double audibleThreshold = 0.002;

  /// Exponential smoothing constants (seconds) preventing step clicks.
  static const double volumeSmoothTauSec = 0.03;
  static const double speedSmoothTauSec = 0.025;

  /// Fallback off-throttle shaping when `loops.off` is omitted in the manifest.
  static const double _reusedOffMinGain = 0.52;
  static const double _reusedOffMinCutoffHz = 650.0;
  static const double _reusedOffMaxCutoffHz = 14000.0;
  static const double _reusedOffResonance = 0.85;

  final AudioEngineGateway _gateway;
  final SoundPackManifest _manifest;

  int? _busId;
  final List<_LoopVoice> _onVoices = <_LoopVoice>[];
  final List<_LoopVoice> _offVoices = <_LoopVoice>[];
  final List<double> _onBandRpms = <double>[];
  final List<double> _offBandRpms = <double>[];

  bool _globallyPaused = false;
  double _smoothedLoadBlend = 0.5;

  @override
  ActiveAudioBackendKind get kind => ActiveAudioBackendKind.wavLoopPack;

  @override
  Future<void> load(EngineProfile profile) async {
    await dispose();

    final busId = _gateway.createAndStartBus(name: 'wav_${profile.id}');
    _busId = busId;

    try {
      await _preloadLayer(
        entries: _manifest.onLoops,
        targetVoices: _onVoices,
        targetRpms: _onBandRpms,
        busId: busId,
      );
      if (_manifest.hasOffLayer) {
        await _preloadLayer(
          entries: _manifest.offLoops,
          targetVoices: _offVoices,
          targetRpms: _offBandRpms,
          busId: busId,
        );
      } else {
        // When `loops.off` is omitted, reuse `on` voices with a smooth bus
        // low-pass filter aligned to initial `_smoothedLoadBlend` (no tick-1 step).
        final initialCutoffHz = AudioMath.lerpClamped(
          _reusedOffMinCutoffHz,
          _reusedOffMaxCutoffHz,
          _smoothedLoadBlend,
        );
        _gateway.activateBusLowPass(
          busId,
          cutoffHz: initialCutoffHz,
          resonance: _reusedOffResonance,
        );
      }
    } catch (_) {
      await dispose();
      rethrow;
    }
  }

  Future<void> _preloadLayer({
    required List<RpmLoopEntry> entries,
    required List<_LoopVoice> targetVoices,
    required List<double> targetRpms,
    required int busId,
  }) async {
    for (final entry in entries) {
      final sourceId = await _gateway.loadAssetWav(entry.assetPath);
      final handleId = _gateway.play(
        sourceId,
        busId: busId,
        volume: 0.0,
        paused: true,
        looping: true,
        loopingStartAt: entry.loopingStartAt(_manifest.sampleRate),
        loopingEndAt: entry.loopingEndAt(_manifest.sampleRate),
        protectVoice: true,
      );
      if (handleId == 0) {
        throw StateError('Failed to allocate voice for ${entry.assetPath}');
      }
      targetVoices.add(
        _LoopVoice(
          entry: entry,
          sourceId: sourceId,
          handleId: handleId,
          currentVolume: 0.0,
          currentSpeed: 1.0,
          isPaused: true,
        ),
      );
      targetRpms.add(entry.rpm);
    }
  }

  @override
  void update(EnginePhysicsState state, double dtSec) {
    if (_globallyPaused || _onVoices.isEmpty) return;

    // Map signed load [-1, 1] -> crossfade parameter t in [0, 1] (0 = off, 1 = on).
    final targetLoadT = ((state.load + 1.0) * 0.5).clamp(0.0, 1.0);
    _smoothedLoadBlend = AudioMath.expSmooth(
      _smoothedLoadBlend,
      targetLoadT,
      dtSec,
      _manifest.tuning.onOffBlendSmoothingSec,
    );
    final limiterAttenuation = state.isRevLimiting ? 0.55 : 1.0;

    if (_offVoices.isNotEmpty) {
      final layerGains = AudioMath.equalPowerGains(_smoothedLoadBlend);
      _updateLayer(
        voices: _onVoices,
        bandRpms: _onBandRpms,
        rpm: state.rpm,
        layerGain: layerGains.upper * limiterAttenuation,
        dtSec: dtSec,
      );
      _updateLayer(
        voices: _offVoices,
        bandRpms: _offBandRpms,
        rpm: state.rpm,
        layerGain: layerGains.lower * limiterAttenuation,
        dtSec: dtSec,
      );
    } else {
      // Single-layer mode (`loops.off` omitted): shape coast tone via lower
      // gain and a smooth low-pass filter on the engine mixing bus.
      final busId = _busId;
      if (busId != null) {
        final cutoffHz = AudioMath.lerpClamped(
          _reusedOffMinCutoffHz,
          _reusedOffMaxCutoffHz,
          _smoothedLoadBlend,
        );
        _gateway.setBusLowPass(
          busId,
          cutoffHz: cutoffHz,
          resonance: _reusedOffResonance,
        );
      }
      final shapedGain = AudioMath.lerpClamped(
        _reusedOffMinGain,
        1.0,
        _smoothedLoadBlend,
      );
      _updateLayer(
        voices: _onVoices,
        bandRpms: _onBandRpms,
        rpm: state.rpm,
        layerGain: shapedGain * limiterAttenuation,
        dtSec: dtSec,
      );
    }
  }

  void _updateLayer({
    required List<_LoopVoice> voices,
    required List<double> bandRpms,
    required double rpm,
    required double layerGain,
    required double dtSec,
  }) {
    final sel = AudioMath.selectTwoNearestBands(
      rpm,
      bandRpms,
      minSpeed: _manifest.tuning.minSpeedRatio,
      maxSpeed: _manifest.tuning.maxSpeedRatio,
    );

    for (var i = 0; i < voices.length; i++) {
      final voice = voices[i];
      double targetGain = 0.0;
      double targetSpeed = voice.currentSpeed;

      if (i == sel.lowerIndex) {
        targetGain = sel.lowerGain * layerGain * voice.entry.gainTrim;
        targetSpeed = sel.lowerSpeed;
      } else if (i == sel.upperIndex) {
        targetGain = sel.upperGain * layerGain * voice.entry.gainTrim;
        targetSpeed = sel.upperSpeed;
      }

      final clampedTargetGain = targetGain.clamp(0.0, 1.0);
      final targetActive = clampedTargetGain > audibleThreshold;

      if (!targetActive) {
        if (voice.isPaused) {
          continue;
        }
        // Smoothly ramp outgoing voice to zero before pausing (no step pop).
        voice.currentVolume = AudioMath.expSmooth(
          voice.currentVolume,
          0.0,
          dtSec,
          volumeSmoothTauSec,
        );
        if (voice.currentVolume <= audibleThreshold) {
          voice.currentVolume = 0.0;
          _gateway.setVolume(voice.handleId, 0.0);
          voice.isPaused = true;
          _gateway.setPause(voice.handleId, true);
        } else {
          _gateway.setVolume(voice.handleId, voice.currentVolume);
        }
        continue;
      }

      if (voice.isPaused) {
        // Pre-position speed before unpausing to prevent pitch chirp.
        voice.currentSpeed = targetSpeed;
        _gateway.setRelativePlaySpeed(voice.handleId, voice.currentSpeed);
        voice.isPaused = false;
        _gateway.setPause(voice.handleId, false);
      }

      voice.currentSpeed = AudioMath.expSmooth(
        voice.currentSpeed,
        targetSpeed,
        dtSec,
        speedSmoothTauSec,
      );
      voice.currentVolume = AudioMath.expSmooth(
        voice.currentVolume,
        clampedTargetGain,
        dtSec,
        volumeSmoothTauSec,
      );

      _gateway.setRelativePlaySpeed(voice.handleId, voice.currentSpeed);
      _gateway.setVolume(voice.handleId, voice.currentVolume);
    }
  }

  @override
  void setPaused(bool paused) {
    _globallyPaused = paused;
    if (paused) {
      for (var i = 0; i < _onVoices.length; i++) {
        if (!_onVoices[i].isPaused) {
          _onVoices[i].isPaused = true;
          _gateway.setPause(_onVoices[i].handleId, true);
        }
      }
      for (var i = 0; i < _offVoices.length; i++) {
        if (!_offVoices[i].isPaused) {
          _offVoices[i].isPaused = true;
          _gateway.setPause(_offVoices[i].handleId, true);
        }
      }
    }
    // On unpause, the next `update()` tick resumes strictly the <= 2 active bands per layer.
  }

  @override
  Future<void> dispose() async {
    final allVoices = <_LoopVoice>[..._onVoices, ..._offVoices];
    _onVoices.clear();
    _offVoices.clear();
    _onBandRpms.clear();
    _offBandRpms.clear();

    for (final voice in allVoices) {
      await _gateway.stop(voice.handleId);
      await _gateway.disposeSource(voice.sourceId);
    }

    final busId = _busId;
    _busId = null;
    if (busId != null) {
      _gateway.disposeBus(busId);
    }
  }
}
