/// Pure-Dart waveform selector mapped to SoLoud waveforms in `lib/audio/`.
enum SynthWaveformKind {
  sine,
  triangle,
  saw,
  fourierSaw,
  square,
  fourierSquare,
  humps,
}

/// Primary sound synthesis family for an engine preset.
enum EngineSoundKind {
  /// Internal combustion (piston or rotary) firing-order synthesis.
  combustion,

  /// Electric traction motor + inverter whine driven by vehicle speed.
  electric,
}

/// Rev-limiter acoustic and fuel-cut behavior.
enum LimiterStyle {
  /// Smooth high-frequency fuel-cut bounce around limiter RPM.
  softBounce,

  /// Sharp aggressive ignition cut with crisp pause before recovery.
  hardCut,

  /// Violent spark-cut bangs and afterfire pops on the limiter.
  bangs,
}

/// UI preset grouping for the preset browser.
enum PresetGroup { stock, tuned, electric }

/// Exception thrown when an [EngineProfile] fails schema validation.
class EngineProfileValidationException implements Exception {
  const EngineProfileValidationException(this.profileId, this.reason);

  final String profileId;
  final String reason;

  @override
  String toString() => 'EngineProfileValidationException($profileId): $reason';
}

/// Named validation bounds for [EngineProfile.validate] (no magic numbers).
abstract final class ProfileValidationBounds {
  static const double minCombustionIdleRpm = 350.0;
  static const double maxRedlineRpm = 15000.0;
  static const double minPulsesPerCrankRev = 0.0;
  static const double maxPulsesPerCrankRev = 12.0;
  static const double minFilterCutoffHz = 60.0;
  static const double maxFilterCutoffHz = 18000.0;
  static const double minResonance = 0.1;
  static const double maxResonance = 12.0;
  static const double minUnit = 0.0;
  static const double maxUnit = 1.0;
  static const double minHarmonicWeight = 0.0;
  static const double maxHarmonicWeight = 3.0;
  static const double minGearRatio = 0.2;
  static const double maxGearRatio = 8.0;
  static const double minFinalDrive = 1.0;
  static const double maxFinalDrive = 15.0;
  static const double minWheelRadiusMeters = 0.15;
  static const double maxWheelRadiusMeters = 0.70;
  static const int minShiftCutMs = 0;
  static const int maxShiftCutMs = 500;
  static const double minMaxBoostPsi = 0.0;
  static const double maxBoostPsiCeiling = 60.0;
}

/// Exhaust resonance and filter-shaping character for a preset.
class ExhaustCharacter {
  const ExhaustCharacter({
    this.minCutoffHz = 220.0,
    this.maxCutoffHz = 2600.0,
    this.resonance = 1.2,
    this.rasp = 0.25,
  });

  /// Filter cutoff frequency at idle / light coast (Hz).
  final double minCutoffHz;

  /// Filter cutoff frequency under wide-open throttle near redline (Hz).
  final double maxCutoffHz;

  /// Biquad resonant Q factor (`0.1..12.0`).
  final double resonance;

  /// Exhaust edge / metallic rasp intensity (`0.0..1.0`).
  final double rasp;
}

/// Forced-induction sound and boost configuration for turbocharged presets.
class TurboConfig {
  const TurboConfig({
    this.blowOff = true,
    this.wastegateFlutter = false,
    this.spoolWhine = 0.65,
    this.maxBoostPsi = 18.0,
  });

  /// Emits a sharp blow-off valve chirp when lifting off significant boost.
  final bool blowOff;

  /// Emits multi-pulse compressor surge / wastegate flutter on lift-off.
  final bool wastegateFlutter;

  /// Continuous compressor spool whistle gain (`0.0..1.0`).
  final double spoolWhine;

  /// Peak manifold boost pressure in PSI.
  final double maxBoostPsi;
}

/// Configuration for a single harmonic voice in the procedural engine synth.
class SynthLayerConfig {
  const SynthLayerConfig({
    required this.name,
    required this.waveform,
    required this.harmonicOrder,
    required this.baseGain,
    required this.loadGainBoost,
    required this.rpmGainSlope,
    this.superWave = false,
    this.superWaveScale = 0.0,
    this.superWaveDetune = 0.0,
    this.isTurboSpool = false,
  });

  /// Human-readable voice label for diagnostics.
  final String name;

  /// Oscillator waveform shape.
  final SynthWaveformKind waveform;

  /// Multiplier applied to the engine firing frequency (Hz).
  /// For turbo spool or electric motor layers, scales the whine harmonic.
  final double harmonicOrder;

  /// Baseline linear gain at idle/coast (`0.0..1.0`).
  final double baseGain;

  /// Additional gain added as positive engine load approaches `1.0`.
  final double loadGainBoost;

  /// Additional gain scaled by normalized RPM (`0.0..1.0`).
  final double rpmGainSlope;

  /// Whether SoLoud's superWave chorus/unison mode is enabled.
  final bool superWave;

  /// SuperWave scale parameter (number/spread of stacked oscillators).
  final double superWaveScale;

  /// SuperWave detune parameter.
  final double superWaveDetune;

  /// If true, voice tracks turbo boost & high-frequency spool whine instead
  /// of cylinder firing frequency.
  final bool isTurboSpool;
}

/// Procedural DSP configuration for a specific engine character.
class ProceduralSynthConfig {
  const ProceduralSynthConfig({
    required this.layers,
    required this.minFilterCutoffHz,
    required this.maxFilterCutoffHz,
    required this.filterResonance,
    required this.minWaveShaperAmount,
    required this.maxWaveShaperAmount,
    required this.bassBoostGain,
    required this.minVoiceFreqHz,
    required this.maxVoiceFreqHz,
    this.turboMinFreqHz = 950.0,
    this.turboMaxFreqHz = 3600.0,
    this.electricBaseFreqHz = 95.0,
    this.electricTopFreqHz = 620.0,
    this.electricReferenceSpeedKmh = 200.0,
  });

  /// Ordered harmonic oscillator layers routed through the engine mixing bus.
  final List<SynthLayerConfig> layers;

  /// Biquad low-pass filter cutoff at idle/coast (Hz).
  final double minFilterCutoffHz;

  /// Biquad low-pass filter cutoff at wide-open throttle near redline (Hz).
  final double maxFilterCutoffHz;

  /// Biquad resonant Q factor (`0.1..12.0`).
  final double filterResonance;

  /// WaveShaper saturation amount at coast (`-1.0..1.0`).
  final double minWaveShaperAmount;

  /// WaveShaper saturation amount under full load (`-1.0..1.0`).
  final double maxWaveShaperAmount;

  /// Optional bass boost filter level (`0.0` disables bass boost).
  final double bassBoostGain;

  /// Safe lower frequency clamp for engine oscillators (Hz).
  final double minVoiceFreqHz;

  /// Safe upper frequency clamp for engine oscillators (Hz).
  final double maxVoiceFreqHz;

  /// Turbo spool floor frequency (Hz) when `isTurboSpool` layer is present.
  final double turboMinFreqHz;

  /// Turbo spool peak frequency (Hz) at full boost.
  final double turboMaxFreqHz;

  /// Electric motor base whine frequency (Hz) at low rolling speed.
  final double electricBaseFreqHz;

  /// Electric motor peak whine frequency (Hz) at [electricReferenceSpeedKmh].
  final double electricTopFreqHz;

  /// Speed (km/h) where electric traction pitch reaches [electricTopFreqHz].
  final double electricReferenceSpeedKmh;
}

/// Declarative engine + drivetrain + audio preset.
/// Pure Dart: contains all tunable parameters with zero magic numbers in logic.
class EngineProfile {
  const EngineProfile({
    required this.id,
    required this.displayName,
    required this.subtitle,
    required this.cylinders,
    required this.idleRpm,
    required this.redlineRpm,
    required this.limiterRpm,
    required this.shiftUpRpm,
    required this.shiftDownRpm,
    required this.gearRatios,
    required this.finalDriveRatio,
    required this.wheelRadiusMeters,
    required this.revUpRateRpmPerSec,
    required this.revDownRateRpmPerSec,
    required this.drivetrainInertia,
    required this.engineBrakingCoeff,
    required this.throttleResponseRate,
    required this.manifestAssetPath,
    required this.synthConfig,
    double? pulsesPerCrankRev,
    double? firingEventsPerRev,
    bool hasTurbo = false,
    double maxBoostPsi = 0.0,
    this.harmonicWeights = const <double>[1.0, 0.72, 0.48, 0.28],
    ExhaustCharacter? exhaustCharacter,
    this.idleLumpiness = 0.25,
    this.crackleIntensity = 0.35,
    this.turbo,
    this.shiftCutMs = 90,
    this.limiterStyle = LimiterStyle.softBounce,
    this.soundKind = EngineSoundKind.combustion,
    this.isTuned = false,
    this.tuningTag,
  }) : pulsesPerCrankRev =
           pulsesPerCrankRev ?? firingEventsPerRev ?? (cylinders * 0.5),
       firingEventsPerRev =
           pulsesPerCrankRev ?? firingEventsPerRev ?? (cylinders * 0.5),
       _hasTurbo = hasTurbo,
       _maxBoostPsi = maxBoostPsi,
       _exhaustCharacter = exhaustCharacter;

  /// Stable profile identifier (matches `assets/engines/<id>/`).
  final String id;

  /// Short cockpit display name (e.g., "V10 Supercar").
  final String displayName;

  /// Brief character description shown in profile selector.
  final String subtitle;

  /// Nominal cylinder or rotor-equivalent count (`0` for electric).
  final int cylinders;

  /// Acoustic firing pulses per crankshaft revolution:
  /// - 4-stroke piston engines = `cylinders / 2`
  /// - 2-rotor Wankel = `2.0`
  /// - Electric = `0.0`
  final double pulsesPerCrankRev;

  /// Legacy alias for [pulsesPerCrankRev] preserved for compatibility.
  final double firingEventsPerRev;

  /// Target warm idle speed (RPM).
  final double idleRpm;

  /// Tachometer redline start (RPM).
  final double redlineRpm;

  /// Rev limiter ceiling (RPM).
  final double limiterRpm;

  /// Automatic upshift RPM threshold at high load.
  final double shiftUpRpm;

  /// Automatic downshift RPM threshold.
  final double shiftDownRpm;

  /// Forward gear ratios for gears 1..N (index 0 = 1st gear).
  final List<double> gearRatios;

  /// Differential final drive ratio.
  final double finalDriveRatio;

  /// Driven tire rolling radius in meters.
  final double wheelRadiusMeters;

  /// Free-rev acceleration responsiveness (RPM/s at WOT in neutral).
  final double revUpRateRpmPerSec;

  /// Free-rev deceleration responsiveness (RPM/s at zero throttle).
  final double revDownRateRpmPerSec;

  /// Relative rotational inertia scalar (lower = snappier rev response).
  final double drivetrainInertia;

  /// Engine braking deceleration scalar when off-throttle in gear.
  final double engineBrakingCoeff;

  /// First-order throttle pedal smoothing rate (1/s).
  final double throttleResponseRate;

  final bool _hasTurbo;
  final double _maxBoostPsi;

  /// Whether this engine produces turbo boost and spool whistle.
  bool get hasTurbo => _hasTurbo || turbo != null;

  /// Peak boost pressure in PSI (`0.0` for naturally aspirated / electric).
  double get maxBoostPsi => turbo?.maxBoostPsi ?? _maxBoostPsi;

  /// Asset path for optional WAV loop pack manifest.
  final String manifestAssetPath;

  /// Zero-asset procedural synthesis tuning.
  final ProceduralSynthConfig synthConfig;

  /// Per-layer relative harmonic weights matching oscillator layers.
  final List<double> harmonicWeights;

  final ExhaustCharacter? _exhaustCharacter;

  /// Exhaust resonance, filter cutoff range, and metallic rasp profile.
  /// Legacy profiles that omit `exhaustCharacter` automatically inherit their
  /// `synthConfig` cutoff range and filter resonance.
  ExhaustCharacter get exhaustCharacter =>
      _exhaustCharacter ??
      ExhaustCharacter(
        minCutoffHz: synthConfig.minFilterCutoffHz,
        maxCutoffHz: synthConfig.maxFilterCutoffHz,
        resonance: synthConfig.filterResonance,
      );

  /// Idle speed chop / cam irregularity (`0.0` silky .. `1.0` heavy cam lope).
  final double idleLumpiness;

  /// Overrun exhaust crackle/pop intensity (`0.0` off .. `1.0` heavy pops).
  final double crackleIntensity;

  /// Optional turbocharger BOV, flutter, and spool configuration.
  final TurboConfig? turbo;

  /// Spark/torque cut duration on shifts in milliseconds (`0..500`).
  final int shiftCutMs;

  /// Acoustic & cut pattern when hitting [limiterRpm].
  final LimiterStyle limiterStyle;

  /// Combustion firing synthesis vs speed-driven electric traction synthesis.
  final EngineSoundKind soundKind;

  /// Whether this preset represents an aftermarket / race-tuned build.
  final bool isTuned;

  /// Optional short badge (e.g., "Stage 2", "Anti-Lag", "EV").
  final String? tuningTag;

  /// UI group bucket (`Stock`, `Tuned`, `Electric`).
  PresetGroup get presetGroup {
    if (soundKind == EngineSoundKind.electric) return PresetGroup.electric;
    return isTuned ? PresetGroup.tuned : PresetGroup.stock;
  }

  /// Effective harmonic weight for oscillator [layerIndex], defaulting to `1.0`
  /// when [harmonicWeights] omits a trailing layer.
  double harmonicWeightAt(int layerIndex) {
    if (layerIndex < 0 || layerIndex >= harmonicWeights.length) {
      return 1.0;
    }
    return harmonicWeights[layerIndex];
  }

  /// Primary combustion firing frequency in Hz at a given [rpm].
  /// Returns `0.0` for [EngineSoundKind.electric] or zero-pulse profiles.
  double firingFrequencyHz(double rpm) {
    if (soundKind == EngineSoundKind.electric || pulsesPerCrankRev <= 0.0) {
      return 0.0;
    }
    return (rpm / 60.0) * pulsesPerCrankRev;
  }

  /// Speed-driven fundamental motor whine frequency (Hz) for electric presets.
  double electricPitchHz(double speedKmh) {
    final absSpeed = speedKmh.abs();
    final ref = synthConfig.electricReferenceSpeedKmh > 0.0
        ? synthConfig.electricReferenceSpeedKmh
        : 200.0;
    final ratio = (absSpeed / ref).clamp(0.0, 1.4);
    final base = synthConfig.electricBaseFreqHz;
    final span = synthConfig.electricTopFreqHz - base;
    return (base + span * ratio).clamp(
      synthConfig.minVoiceFreqHz,
      synthConfig.maxVoiceFreqHz,
    );
  }

  /// Normalized RPM in `[0.0, 1.0]` spanning `[idleRpm, limiterRpm]`.
  double normalizeRpm(double rpm) {
    final span = limiterRpm - idleRpm;
    if (span <= 0) return 0.0;
    return ((rpm - idleRpm) / span).clamp(0.0, 1.0);
  }

  /// Validates all numeric invariants against [ProfileValidationBounds].
  /// Throws [EngineProfileValidationException] on any invalid field.
  void validate() {
    if (id.trim().isEmpty) {
      throw const EngineProfileValidationException('<empty>', 'id is empty');
    }
    if (displayName.trim().isEmpty) {
      throw EngineProfileValidationException(id, 'displayName is empty');
    }
    if (soundKind == EngineSoundKind.combustion) {
      if (idleRpm < ProfileValidationBounds.minCombustionIdleRpm) {
        throw EngineProfileValidationException(
          id,
          'combustion idleRpm ($idleRpm) below '
          '${ProfileValidationBounds.minCombustionIdleRpm}',
        );
      }
      if (pulsesPerCrankRev <= 0.0 ||
          pulsesPerCrankRev > ProfileValidationBounds.maxPulsesPerCrankRev) {
        throw EngineProfileValidationException(
          id,
          'pulsesPerCrankRev ($pulsesPerCrankRev) must be in '
          '(0, ${ProfileValidationBounds.maxPulsesPerCrankRev}]',
        );
      }
    } else {
      if (idleRpm < 0.0 || pulsesPerCrankRev != 0.0) {
        throw EngineProfileValidationException(
          id,
          'electric profile requires idleRpm >= 0 and pulsesPerCrankRev == 0',
        );
      }
    }
    if (redlineRpm <= idleRpm ||
        redlineRpm > ProfileValidationBounds.maxRedlineRpm) {
      throw EngineProfileValidationException(
        id,
        'redlineRpm ($redlineRpm) invalid relative to idle ($idleRpm)',
      );
    }
    if (limiterRpm < redlineRpm ||
        limiterRpm > ProfileValidationBounds.maxRedlineRpm + 1000.0) {
      throw EngineProfileValidationException(
        id,
        'limiterRpm ($limiterRpm) must be >= redlineRpm ($redlineRpm)',
      );
    }
    if (shiftUpRpm <= shiftDownRpm || shiftUpRpm > limiterRpm) {
      throw EngineProfileValidationException(
        id,
        'shiftUpRpm ($shiftUpRpm) / shiftDownRpm ($shiftDownRpm) invalid',
      );
    }
    if (gearRatios.isEmpty) {
      throw EngineProfileValidationException(id, 'gearRatios is empty');
    }
    for (var i = 0; i < gearRatios.length; i++) {
      final ratio = gearRatios[i];
      if (ratio < ProfileValidationBounds.minGearRatio ||
          ratio > ProfileValidationBounds.maxGearRatio) {
        throw EngineProfileValidationException(
          id,
          'gearRatios[$i] ($ratio) out of bounds',
        );
      }
      if (i > 0 && ratio >= gearRatios[i - 1]) {
        throw EngineProfileValidationException(
          id,
          'gearRatios must strictly decrease across higher gears',
        );
      }
    }
    if (finalDriveRatio < ProfileValidationBounds.minFinalDrive ||
        finalDriveRatio > ProfileValidationBounds.maxFinalDrive) {
      throw EngineProfileValidationException(
        id,
        'finalDriveRatio ($finalDriveRatio) out of bounds',
      );
    }
    if (wheelRadiusMeters < ProfileValidationBounds.minWheelRadiusMeters ||
        wheelRadiusMeters > ProfileValidationBounds.maxWheelRadiusMeters) {
      throw EngineProfileValidationException(
        id,
        'wheelRadiusMeters ($wheelRadiusMeters) out of bounds',
      );
    }
    if (idleLumpiness < ProfileValidationBounds.minUnit ||
        idleLumpiness > ProfileValidationBounds.maxUnit) {
      throw EngineProfileValidationException(
        id,
        'idleLumpiness ($idleLumpiness) must be within 0..1',
      );
    }
    if (crackleIntensity < ProfileValidationBounds.minUnit ||
        crackleIntensity > ProfileValidationBounds.maxUnit) {
      throw EngineProfileValidationException(
        id,
        'crackleIntensity ($crackleIntensity) must be within 0..1',
      );
    }
    if (shiftCutMs < ProfileValidationBounds.minShiftCutMs ||
        shiftCutMs > ProfileValidationBounds.maxShiftCutMs) {
      throw EngineProfileValidationException(
        id,
        'shiftCutMs ($shiftCutMs) must be within '
        '${ProfileValidationBounds.minShiftCutMs}..'
        '${ProfileValidationBounds.maxShiftCutMs}',
      );
    }
    if (exhaustCharacter.minCutoffHz <
            ProfileValidationBounds.minFilterCutoffHz ||
        exhaustCharacter.maxCutoffHz >
            ProfileValidationBounds.maxFilterCutoffHz ||
        exhaustCharacter.minCutoffHz >= exhaustCharacter.maxCutoffHz) {
      throw EngineProfileValidationException(
        id,
        'exhaustCharacter cutoff range '
        '(${exhaustCharacter.minCutoffHz}..${exhaustCharacter.maxCutoffHz}) '
        'invalid',
      );
    }
    if (exhaustCharacter.resonance < ProfileValidationBounds.minResonance ||
        exhaustCharacter.resonance > ProfileValidationBounds.maxResonance) {
      throw EngineProfileValidationException(
        id,
        'exhaustCharacter.resonance (${exhaustCharacter.resonance}) out of '
        'bounds',
      );
    }
    if (exhaustCharacter.rasp < ProfileValidationBounds.minUnit ||
        exhaustCharacter.rasp > ProfileValidationBounds.maxUnit) {
      throw EngineProfileValidationException(
        id,
        'exhaustCharacter.rasp (${exhaustCharacter.rasp}) must be within 0..1',
      );
    }
    if (turbo != null) {
      final t = turbo!;
      if (t.spoolWhine < ProfileValidationBounds.minUnit ||
          t.spoolWhine > ProfileValidationBounds.maxUnit) {
        throw EngineProfileValidationException(
          id,
          'turbo.spoolWhine (${t.spoolWhine}) must be within 0..1',
        );
      }
      if (t.maxBoostPsi < ProfileValidationBounds.minMaxBoostPsi ||
          t.maxBoostPsi > ProfileValidationBounds.maxBoostPsiCeiling) {
        throw EngineProfileValidationException(
          id,
          'turbo.maxBoostPsi (${t.maxBoostPsi}) out of bounds',
        );
      }
    }
    if (synthConfig.layers.isEmpty) {
      throw EngineProfileValidationException(
        id,
        'synthConfig.layers must not be empty',
      );
    }
    for (var i = 0; i < harmonicWeights.length; i++) {
      final w = harmonicWeights[i];
      if (w < ProfileValidationBounds.minHarmonicWeight ||
          w > ProfileValidationBounds.maxHarmonicWeight) {
        throw EngineProfileValidationException(
          id,
          'harmonicWeights[$i] ($w) out of bounds',
        );
      }
    }
  }
}
