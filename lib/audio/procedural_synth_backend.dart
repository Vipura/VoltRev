import '../physics/physics_state.dart';
import '../profiles/engine_profile.dart';
import 'audio_math.dart';
import 'engine_sound_backend.dart';
import 'soloud_gateway.dart';

class _SynthVoice {
  _SynthVoice({
    required this.config,
    required this.sourceId,
    required this.handleId,
    required this.currentFreqHz,
    required this.currentVolume,
  });

  final SynthLayerConfig config;
  final int sourceId;
  final int handleId;
  double currentFreqHz;
  double currentVolume;
}

/// Zero-asset procedural multi-harmonic engine synthesizer running natively in
/// SoLoud C++ via stacked waveform oscillators routed through a filtered bus.
class ProceduralSynthBackend implements EngineSoundBackend {
  ProceduralSynthBackend(this._gateway);

  /// Smoothing time constant (seconds) for frequency & filter sweeps (no steps).
  static const double freqSmoothTauSec = 0.025;

  /// Smoothing time constant (seconds) for per-layer gain changes (no clicks).
  static const double volumeSmoothTauSec = 0.035;

  /// Smoothing time constant (seconds) for bus filter cutoff & drive.
  static const double filterSmoothTauSec = 0.04;

  /// Rev-limiter gain multipliers per [LimiterStyle].
  static const double softBounceAttenuation = 0.55;
  static const double hardCutAttenuation = 0.12;
  static const double bangsAttenuation = 0.18;

  /// Speed window (km/h) over which EV motor whine fades up from standstill.
  static const double electricStandstillFadeSpeedKmh = 3.5;
  static const double electricMinIdleGain = 0.04;

  /// Rasp modulation scalars on filter resonance and saturation drive.
  static const double raspResonanceGain = 1.4;
  static const double raspWaveShaperGain = 0.22;

  final AudioEngineGateway _gateway;

  EngineProfile? _profile;
  int? _busId;
  final List<_SynthVoice> _voices = <_SynthVoice>[];
  bool _isPaused = false;

  double _currentCutoffHz = 350.0;
  double _currentResonance = 1.5;
  double _currentWaveShaper = 0.1;

  @override
  ActiveAudioBackendKind get kind => ActiveAudioBackendKind.proceduralSynth;

  @override
  Future<void> load(EngineProfile profile) async {
    await dispose();
    _profile = profile;
    final cfg = profile.synthConfig;
    final exhaust = profile.exhaustCharacter;

    final busId = _gateway.createAndStartBus(name: 'engine_${profile.id}');
    _busId = busId;

    _currentCutoffHz = exhaust.minCutoffHz;
    _currentResonance = exhaust.resonance;
    _currentWaveShaper = cfg.minWaveShaperAmount;

    _gateway.activateBusLowPass(
      busId,
      cutoffHz: _currentCutoffHz,
      resonance: _currentResonance,
    );
    _gateway.activateBusWaveShaper(busId, amount: _currentWaveShaper);
    if (cfg.bassBoostGain > 0.0) {
      _gateway.activateBusBassBoost(busId, boost: cfg.bassBoostGain);
    }

    final isElectric = profile.soundKind == EngineSoundKind.electric;
    final idleFireHz = profile.firingFrequencyHz(profile.idleRpm);
    final baseElectricHz = isElectric ? profile.electricPitchHz(0.0) : 0.0;

    for (final layer in cfg.layers) {
      final sourceId = await _gateway.loadWaveform(
        waveform: layer.waveform,
        superWave: layer.superWave,
        scale: layer.superWaveScale,
        detune: layer.superWaveDetune,
      );

      final double initialFreq;
      if (isElectric) {
        initialFreq = (baseElectricHz * layer.harmonicOrder).clamp(
          cfg.minVoiceFreqHz,
          cfg.maxVoiceFreqHz,
        );
      } else if (layer.isTurboSpool) {
        initialFreq = cfg.turboMinFreqHz;
      } else {
        initialFreq = (idleFireHz * layer.harmonicOrder).clamp(
          cfg.minVoiceFreqHz,
          cfg.maxVoiceFreqHz,
        );
      }
      _gateway.setWaveformFreq(sourceId, initialFreq);

      // Start voices at 0.0 volume so `update()` smoothly ramps them up via
      // `volumeSmoothTauSec` without a launch or profile-switch pop.
      const initialVol = 0.0;
      final handleId = _gateway.play(
        sourceId,
        busId: busId,
        volume: initialVol,
        paused: _isPaused,
        looping: true,
        protectVoice: true,
      );

      _voices.add(
        _SynthVoice(
          config: layer,
          sourceId: sourceId,
          handleId: handleId,
          currentFreqHz: initialFreq,
          currentVolume: initialVol,
        ),
      );
    }
  }

  @override
  void update(EnginePhysicsState state, double dtSec) {
    final profile = _profile;
    final busId = _busId;
    if (profile == null || busId == null || _isPaused) return;

    final cfg = profile.synthConfig;
    final exhaust = profile.exhaustCharacter;
    final isElectric = profile.soundKind == EngineSoundKind.electric;
    final fireHz = profile.firingFrequencyHz(state.rpm);
    final positiveLoad = state.load.clamp(0.0, 1.0);
    final coastAmount = (-state.load).clamp(0.0, 1.0);
    final rpmNorm = state.rpmNormalized.clamp(0.0, 1.0);
    final boostNorm = profile.hasTurbo && profile.maxBoostPsi > 0.0
        ? (state.boostPsi / profile.maxBoostPsi).clamp(0.0, 1.0)
        : 0.0;

    final double limiterAttenuation;
    if (!state.isRevLimiting || isElectric) {
      limiterAttenuation = 1.0;
    } else {
      switch (profile.limiterStyle) {
        case LimiterStyle.softBounce:
          limiterAttenuation = softBounceAttenuation;
        case LimiterStyle.hardCut:
          limiterAttenuation = hardCutAttenuation;
        case LimiterStyle.bangs:
          limiterAttenuation = bangsAttenuation;
      }
    }

    final baseElectricHz = isElectric
        ? profile.electricPitchHz(state.speedKmh)
        : 0.0;
    final speedFade = isElectric
        ? (state.speedKmh.abs() / electricStandstillFadeSpeedKmh).clamp(
            0.0,
            1.0,
          )
        : 0.0;
    final electricMotionGain =
        electricMinIdleGain + (1.0 - electricMinIdleGain) * speedFade;
    final electricSpeedNorm = isElectric && cfg.electricReferenceSpeedKmh > 0.0
        ? (state.speedKmh.abs() / cfg.electricReferenceSpeedKmh).clamp(0.0, 1.0)
        : 0.0;
    final turboSpoolGain = profile.turbo?.spoolWhine.clamp(0.0, 1.0) ?? 0.72;

    for (var i = 0; i < _voices.length; i++) {
      final voice = _voices[i];
      final layer = voice.config;
      final weight = profile.harmonicWeightAt(i).clamp(0.0, 2.5);

      final double targetFreq;
      final double targetVol;
      if (isElectric) {
        targetFreq = (baseElectricHz * layer.harmonicOrder).clamp(
          cfg.minVoiceFreqHz,
          cfg.maxVoiceFreqHz,
        );
        targetVol =
            ((layer.baseGain +
                        positiveLoad * layer.loadGainBoost +
                        electricSpeedNorm * layer.rpmGainSlope) *
                    weight *
                    electricMotionGain)
                .clamp(0.0, 0.85);
      } else if (layer.isTurboSpool) {
        targetFreq = AudioMath.lerpClamped(
          cfg.turboMinFreqHz,
          cfg.turboMaxFreqHz,
          boostNorm * 0.75 + rpmNorm * 0.25,
        );
        targetVol =
            (boostNorm *
                    (layer.loadGainBoost + rpmNorm * layer.rpmGainSlope) *
                    turboSpoolGain *
                    weight)
                .clamp(0.0, 0.42);
      } else {
        targetFreq = (fireHz * layer.harmonicOrder).clamp(
          cfg.minVoiceFreqHz,
          cfg.maxVoiceFreqHz,
        );
        // Coasting softens upper harmonics while keeping sub/fundamental rumble.
        final coastFactor = layer.harmonicOrder > 1.0
            ? (1.0 - 0.35 * coastAmount)
            : 1.0;
        targetVol =
            ((layer.baseGain +
                        positiveLoad * layer.loadGainBoost +
                        rpmNorm * layer.rpmGainSlope) *
                    weight *
                    coastFactor *
                    limiterAttenuation)
                .clamp(0.0, 0.85);
      }

      voice.currentFreqHz = AudioMath.expSmooth(
        voice.currentFreqHz,
        targetFreq,
        dtSec,
        freqSmoothTauSec,
      );
      voice.currentVolume = AudioMath.expSmooth(
        voice.currentVolume,
        targetVol,
        dtSec,
        volumeSmoothTauSec,
      );

      _gateway.setWaveformFreq(voice.sourceId, voice.currentFreqHz);
      _gateway.setVolume(voice.handleId, voice.currentVolume);
    }

    // Throttle + RPM (or speed for EV) open the exhaust low-pass filter smoothly.
    final toneDrive = isElectric ? electricSpeedNorm : rpmNorm;
    final filterOpen = (toneDrive * 0.62 + positiveLoad * 0.38).clamp(0.0, 1.0);
    final targetCutoff = AudioMath.lerpClamped(
      exhaust.minCutoffHz,
      exhaust.maxCutoffHz,
      filterOpen,
    );
    _currentCutoffHz = AudioMath.expSmooth(
      _currentCutoffHz,
      targetCutoff,
      dtSec,
      filterSmoothTauSec,
    );

    final targetResonance =
        (exhaust.resonance + exhaust.rasp * raspResonanceGain * positiveLoad)
            .clamp(0.1, 20.0);
    _currentResonance = AudioMath.expSmooth(
      _currentResonance,
      targetResonance,
      dtSec,
      filterSmoothTauSec,
    );
    _gateway.setBusLowPass(
      busId,
      cutoffHz: _currentCutoffHz,
      resonance: _currentResonance,
    );

    // Load + exhaust rasp drive WaveShaper saturation smoothly.
    final baseShaper = AudioMath.lerpClamped(
      cfg.minWaveShaperAmount,
      cfg.maxWaveShaperAmount,
      (positiveLoad * 0.75 + toneDrive * 0.25).clamp(0.0, 1.0),
    );
    final targetShaper =
        (baseShaper + exhaust.rasp * raspWaveShaperGain * positiveLoad).clamp(
          -1.0,
          1.0,
        );
    _currentWaveShaper = AudioMath.expSmooth(
      _currentWaveShaper,
      targetShaper,
      dtSec,
      filterSmoothTauSec,
    );
    _gateway.setBusWaveShaper(busId, amount: _currentWaveShaper);
  }

  @override
  void setPaused(bool paused) {
    _isPaused = paused;
    for (var i = 0; i < _voices.length; i++) {
      _gateway.setPause(_voices[i].handleId, paused);
    }
  }

  @override
  Future<void> dispose() async {
    final voicesCopy = List<_SynthVoice>.of(_voices);
    _voices.clear();

    for (final voice in voicesCopy) {
      await _gateway.stop(voice.handleId);
      await _gateway.disposeSource(voice.sourceId);
    }

    final busId = _busId;
    _busId = null;
    if (busId != null) {
      _gateway.disposeBus(busId);
    }
    _profile = null;
  }
}
