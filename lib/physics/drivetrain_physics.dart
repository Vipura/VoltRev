import 'dart:math' as math;

import '../profiles/engine_profile.dart';
import 'physics_state.dart';
import 'simulation_constants.dart';
import 'telemetry_frame.dart';

/// Deterministic fixed-timestep drivetrain & engine simulation.
///
/// Pure Dart: contains NO Flutter, `dart:ui`, or `dart:io` imports, never calls
/// `DateTime.now()`, and uses an explicit seeded [math.Random] for crackle
/// timing jitter so identical inputs produce bit-identical outputs.
class DrivetrainPhysics {
  DrivetrainPhysics({
    required EngineProfile profile,
    int initialGear = 1,
    int randomSeed = defaultRandomSeed,
  }) : _profile = profile,
       _gear = initialGear.clamp(0, profile.gearRatios.length),
       _rpm = profile.idleRpm,
       _rng = math.Random(randomSeed);

  /// Default deterministic PRNG seed for exhaust crackle cadence.
  static const int defaultRandomSeed = 42019;

  /// Speed (m/s) at which the launch clutch is fully locked in 1st gear.
  static const double clutchFullLockSpeedMps = 5.5;

  /// Additional free-slip RPM added during standing-start launches in 1st gear.
  static const double launchSlipRpmSpan = 2100.0;

  /// Minimum time (s) between automatic gear changes to prevent hunting.
  static const double autoShiftCooldownSec = 0.38;

  /// Minimum time (s) between manual paddle shifts.
  static const double manualShiftCooldownSec = 0.14;

  /// Safety fraction of [EngineProfile.limiterRpm] guarding manual downshifts
  /// against mechanical over-rev.
  static const double downshiftOverRevGuardFraction = 0.96;

  /// Auto-downshift safety ceiling fraction of [EngineProfile.limiterRpm].
  static const double autoDownshiftSafetyFraction = 0.90;

  /// Duration (s) of the lift-off overrun window eligible for exhaust crackles.
  static const double crackleWindowDurationSec = 0.70;

  /// Minimum throttle drop threshold to arm the lift-off crackle window.
  static const double crackleLiftFromThrottle = 0.42;

  /// Maximum throttle level considered closed for overrun crackles.
  static const double crackleClosedThrottle = 0.12;

  /// Minimum normalized RPM required to trigger overrun exhaust crackles.
  static const double crackleMinRpmNorm = 0.38;

  /// Duration (s) of a rev-match throttle blip after downshifting.
  static const double downshiftBlipDurationSec = 0.16;

  /// Rev-limiter fuel-cut frequencies (Hz) per [LimiterStyle].
  static const double softBounceCutFrequencyHz = 14.0;
  static const double hardCutFrequencyHz = 9.0;
  static const double bangsCutFrequencyHz = 7.5;

  /// Rev-limiter RPM drop rates (RPM/s) per [LimiterStyle].
  static const double softBounceDropRpmPerSec = 260.0;
  static const double hardCutDropRpmPerSec = 520.0;
  static const double bangsDropRpmPerSec = 680.0;

  /// Idle chop frequency (Hz) and peak amplitude (RPM) at `idleLumpiness == 1`.
  static const double idleLopeFrequencyHz = 2.4;
  static const double maxIdleLumpinessRpm = 72.0;

  /// Speed below which auto-mode drops back to 1st gear if in a higher gear.
  static const double standstillDownshiftSpeedMps = 0.35;

  /// Turbo spool, blow-off & vent cooldown constants (seconds / PSI).
  static const double turboSpoolTauSec = 0.22;
  static const double turboDumpTauSec = 0.10;
  static const double turboLiftBoostThresholdPsi = 6.0;
  static const double turboVentCooldownSec = 0.35;

  EngineProfile _profile;
  final math.Random _rng;

  int _gear;
  double _rpm;
  double _smoothedThrottle = 0.0;
  double _prevThrottle = 0.0;
  double _boostPsi = 0.0;
  double _simTimeSec = 0.0;
  double _shiftCooldownRemainingSec = 0.0;
  double _blipRemainingSec = 0.0;
  double _upshiftCutRemainingSec = 0.0;
  double _crackleWindowRemainingSec = 0.0;
  double _nextCrackleTimerSec = 0.0;
  double _turboVentCooldownRemainingSec = 0.0;
  bool _pendingIgnitionEvent = false;
  bool _wasLimiterPulse = false;
  final List<PhysicsEvent> _tickEvents = <PhysicsEvent>[];

  EngineProfile get profile => _profile;
  int get gear => _gear;
  double get rpm => _rpm;

  /// Replaces the active [EngineProfile] cleanly while preserving safe gear
  /// bounds and clamping RPM into the new profile's operating window.
  void setProfile(EngineProfile nextProfile) {
    _profile = nextProfile;
    _gear = _gear.clamp(0, nextProfile.gearRatios.length);
    _rpm = _rpm.clamp(nextProfile.idleRpm, nextProfile.limiterRpm);
    if (!nextProfile.hasTurbo) {
      _boostPsi = 0.0;
    }
    _shiftCooldownRemainingSec = 0.0;
    _crackleWindowRemainingSec = 0.0;
    _turboVentCooldownRemainingSec = 0.0;
    _wasLimiterPulse = false;
  }

  /// Queues a deterministic ignition bark flare on the next [step] call.
  void triggerIgnition() {
    _pendingIgnitionEvent = true;
    final flareRpm = math.min(
      _profile.redlineRpm * 0.65,
      _profile.idleRpm + 2300.0,
    );
    if (_rpm < flareRpm) {
      _rpm = flareRpm;
    }
  }

  /// Computes the mechanically wheel-coupled engine RPM for [speedMps] in
  /// forward [gear] (`1..gearRatios.length`). Returns `0.0` for neutral.
  double wheelCoupledRpm(double speedMps, int gear) {
    if (gear <= 0 || gear > _profile.gearRatios.length) return 0.0;
    final safeSpeed = speedMps > 0.0 ? speedMps : 0.0;
    final wheelCircumference = 2.0 * math.pi * _profile.wheelRadiusMeters;
    final wheelRpm = (safeSpeed / wheelCircumference) * 60.0;
    return wheelRpm * _profile.gearRatios[gear - 1] * _profile.finalDriveRatio;
  }

  /// Advances the drivetrain simulation by a fixed timestep [dtSec] (e.g. 0.01 s).
  EnginePhysicsState step(
    double dtSec,
    TelemetryFrame frame, {
    ShiftCommand shiftCommand = ShiftCommand.none,
    bool autoShift = true,
  }) {
    final safeDt = dtSec > 0.0 && dtSec.isFinite
        ? dtSec
        : SimulationConstants.physicsDt;
    _simTimeSec += safeDt;

    _tickEvents.clear();
    if (_pendingIgnitionEvent) {
      _pendingIgnitionEvent = false;
      _tickEvents.add(PhysicsEvent.ignition);
    }

    // Decrement internal timers.
    _shiftCooldownRemainingSec = math.max(
      0.0,
      _shiftCooldownRemainingSec - safeDt,
    );
    _blipRemainingSec = math.max(0.0, _blipRemainingSec - safeDt);
    _upshiftCutRemainingSec = math.max(0.0, _upshiftCutRemainingSec - safeDt);
    _crackleWindowRemainingSec = math.max(
      0.0,
      _crackleWindowRemainingSec - safeDt,
    );
    _turboVentCooldownRemainingSec = math.max(
      0.0,
      _turboVentCooldownRemainingSec - safeDt,
    );

    final speedMps = frame.speedMps.isFinite && frame.speedMps > 0.0
        ? frame.speedMps
        : 0.0;
    final rawThrottle = frame.throttle.clamp(0.0, 1.0);
    final rawBrake = frame.brake.clamp(0.0, 1.0);
    final isElectric = _profile.soundKind == EngineSoundKind.electric;

    // Smooth throttle with profile-specific response rate.
    final throttleAlpha =
        1.0 - math.exp(-safeDt * _profile.throttleResponseRate);
    _smoothedThrottle += (rawThrottle - _smoothedThrottle) * throttleAlpha;

    // Detect sharp throttle lift-off at elevated RPM to arm exhaust crackles
    // and vent high manifold boost through the BOV / wastegate.
    final currentRpmNorm = _profile.normalizeRpm(_rpm);
    final crackleIntensity = isElectric
        ? 0.0
        : _profile.crackleIntensity.clamp(0.0, 1.0);
    final sharpLiftOff =
        _prevThrottle >= crackleLiftFromThrottle &&
        rawThrottle <= crackleClosedThrottle;
    if (sharpLiftOff &&
        crackleIntensity > 0.0 &&
        currentRpmNorm >= crackleMinRpmNorm) {
      // Higher crackleIntensity extends the overrun window slightly.
      _crackleWindowRemainingSec =
          crackleWindowDurationSec * (0.65 + 0.70 * crackleIntensity);
      _nextCrackleTimerSec = 0.05 + _rng.nextDouble() * 0.07;
    }
    final turboCfg = _profile.turbo;
    if (!isElectric &&
        turboCfg != null &&
        sharpLiftOff &&
        _boostPsi >= turboLiftBoostThresholdPsi &&
        _turboVentCooldownRemainingSec <= 0.0) {
      if (turboCfg.wastegateFlutter &&
          (!turboCfg.blowOff || _boostPsi >= turboCfg.maxBoostPsi * 0.7)) {
        _tickEvents.add(PhysicsEvent.wastegateFlutter);
        _turboVentCooldownRemainingSec = turboVentCooldownSec;
      } else if (turboCfg.blowOff) {
        _tickEvents.add(PhysicsEvent.turboBlowOff);
        _turboVentCooldownRemainingSec = turboVentCooldownSec;
      }
    }
    _prevThrottle = rawThrottle;

    // 1) Process manual shift command first.
    final directRpm =
        (!isElectric &&
            frame.measuredRpm != null &&
            frame.measuredRpm!.isFinite)
        ? frame.measuredRpm!.clamp(0.0, _profile.limiterRpm)
        : null;

    if (directRpm != null) {
      // Direct OBD RPM mode: track real crankshaft RPM smoothly and infer the
      // nearest displayed gear from speed/RPM without synthetic shift cuts.
      const directRpmTauSec = 0.025;
      final rpmAlpha = 1.0 - math.exp(-safeDt / directRpmTauSec);
      _rpm += (directRpm - _rpm) * rpmAlpha;
      _rpm = _rpm.clamp(0.0, _profile.limiterRpm);
      _gear = _estimateGearFromSpeedAndRpm(speedMps, _rpm);
    } else {
      final shiftedManually = _handleManualShift(
        shiftCommand,
        speedMps: speedMps,
        events: _tickEvents,
      );

      // 2) Process automatic shifting (with hysteresis & cooldown) if enabled.
      if (!shiftedManually && autoShift) {
        _handleAutoShift(
          speedMps: speedMps,
          brake: rawBrake,
          events: _tickEvents,
        );
      }
    }

    // 3) Integrate engine RPM based on neutral vs. in-gear coupling.
    final effectiveThrottle = _upshiftCutRemainingSec > 0.0
        ? 0.0
        : (_blipRemainingSec > 0.0
              ? math.max(_smoothedThrottle, 0.55)
              : _smoothedThrottle);

    if (directRpm == null) {
      if (_gear == 0) {
        _integrateNeutralRpm(safeDt, effectiveThrottle);
      } else {
        _integrateInGearRpm(safeDt, speedMps, effectiveThrottle, rawBrake);
      }
    }

    // 4) Rev limiter bounce / cut shaped by profile.limiterStyle.
    final double cutFreqHz;
    final double cutDropRate;
    switch (_profile.limiterStyle) {
      case LimiterStyle.softBounce:
        cutFreqHz = softBounceCutFrequencyHz;
        cutDropRate = softBounceDropRpmPerSec;
      case LimiterStyle.hardCut:
        cutFreqHz = hardCutFrequencyHz;
        cutDropRate = hardCutDropRpmPerSec;
      case LimiterStyle.bangs:
        cutFreqHz = bangsCutFrequencyHz;
        cutDropRate = bangsDropRpmPerSec;
    }
    final atLimiter = _rpm >= _profile.limiterRpm - 35.0;
    final limiterPulse =
        atLimiter &&
        ((_simTimeSec * cutFreqHz).floor() % 2 == 0) &&
        effectiveThrottle > 0.15;
    if (limiterPulse) {
      _rpm = (_rpm - cutDropRate * safeDt).clamp(
        _profile.idleRpm,
        _profile.limiterRpm,
      );
      if (!_wasLimiterPulse) {
        _tickEvents.add(PhysicsEvent.limiterCut);
        if (!isElectric &&
            _profile.limiterStyle == LimiterStyle.bangs &&
            crackleIntensity > 0.0) {
          _tickEvents.add(PhysicsEvent.decelCrackle);
        }
      }
    }
    _wasLimiterPulse = limiterPulse;

    // 5) Overrun exhaust crackle cadence (modulated by profile.crackleIntensity).
    if (!isElectric &&
        crackleIntensity > 0.0 &&
        _crackleWindowRemainingSec > 0.0 &&
        rawThrottle <= crackleClosedThrottle &&
        _profile.normalizeRpm(_rpm) >= crackleMinRpmNorm) {
      _nextCrackleTimerSec -= safeDt;
      if (_nextCrackleTimerSec <= 0.0) {
        _tickEvents.add(PhysicsEvent.decelCrackle);
        // Denser cadence for high-crackle tuned presets while preserving >= 0.13 s cooldown.
        final cadenceScale = 1.25 - 0.50 * crackleIntensity;
        _nextCrackleTimerSec = (0.14 + _rng.nextDouble() * 0.12) * cadenceScale;
        if (_nextCrackleTimerSec < 0.13) {
          _nextCrackleTimerSec = 0.13;
        }
      }
    } else if (rawThrottle > crackleClosedThrottle) {
      _crackleWindowRemainingSec = 0.0;
    }

    // 6) Compute idle micro-lope (2-harmonic chop), signed engine load, and boost.
    final lumpiness = isElectric ? 0.0 : _profile.idleLumpiness.clamp(0.0, 1.0);
    final double idleLope;
    if (!isElectric &&
        lumpiness > 0.0 &&
        effectiveThrottle < 0.04 &&
        speedMps < 0.5) {
      final phase = _simTimeSec * 2.0 * math.pi * idleLopeFrequencyHz;
      final wave = 0.70 * math.sin(phase) + 0.30 * math.sin(2.0 * phase + 0.5);
      idleLope = wave * maxIdleLumpinessRpm * lumpiness;
    } else {
      idleLope = 0.0;
    }
    final outputRpm = (_rpm + idleLope).clamp(
      _profile.idleRpm * 0.9,
      _profile.limiterRpm,
    );
    final rpmNorm = _profile.normalizeRpm(outputRpm);

    final double load;
    if (_upshiftCutRemainingSec > 0.0 || limiterPulse) {
      load = -0.15;
    } else if (effectiveThrottle > 0.06) {
      load = effectiveThrottle;
    } else {
      // Negative load proportional to RPM & engine braking coefficient on coast.
      load = -(_profile.engineBrakingCoeff * (0.25 + 0.75 * rpmNorm)).clamp(
        0.0,
        1.0,
      );
    }

    if (_profile.hasTurbo) {
      final targetBoost = (effectiveThrottle > 0.12 && !limiterPulse)
          ? (effectiveThrottle * (0.25 + 0.75 * rpmNorm) * _profile.maxBoostPsi)
                .clamp(0.0, _profile.maxBoostPsi)
          : 0.0;
      final boostTau = targetBoost >= _boostPsi
          ? turboSpoolTauSec
          : turboDumpTauSec;
      final boostAlpha = 1.0 - math.exp(-safeDt / boostTau);
      _boostPsi += (targetBoost - _boostPsi) * boostAlpha;
    } else {
      _boostPsi = 0.0;
    }

    return EnginePhysicsState(
      rpm: outputRpm,
      rpmNormalized: rpmNorm,
      gear: _gear,
      speedKmh: speedMps * SimulationConstants.mpsToKmh,
      throttle: _smoothedThrottle,
      load: load.clamp(-1.0, 1.0),
      boostPsi: _boostPsi,
      isRevLimiting: limiterPulse,
      events: _tickEvents.isEmpty
          ? const <PhysicsEvent>[]
          : List<PhysicsEvent>.unmodifiable(_tickEvents),
    );
  }

  bool _handleManualShift(
    ShiftCommand command, {
    required double speedMps,
    required List<PhysicsEvent> events,
  }) {
    if (command == ShiftCommand.none) return false;
    if (_shiftCooldownRemainingSec > 0.0 && command != ShiftCommand.neutral) {
      return false;
    }

    final maxGear = _profile.gearRatios.length;
    switch (command) {
      case ShiftCommand.none:
        return false;
      case ShiftCommand.neutral:
        if (_gear != 0) {
          _gear = 0;
          _shiftCooldownRemainingSec = manualShiftCooldownSec;
          return true;
        }
        return false;
      case ShiftCommand.up:
        if (_gear < maxGear) {
          final wasNeutral = _gear == 0;
          _gear++;
          _shiftCooldownRemainingSec = manualShiftCooldownSec;
          if (!wasNeutral) {
            _upshiftCutRemainingSec = _profile.shiftCutMs / 1000.0;
            events.add(PhysicsEvent.shiftUp);
          }
          return true;
        }
        return false;
      case ShiftCommand.down:
        if (_gear <= 1) return false;
        final nextGear = _gear - 1;
        final projectedRpm = wheelCoupledRpm(speedMps, nextGear);
        if (projectedRpm >
            _profile.limiterRpm * downshiftOverRevGuardFraction) {
          // Over-rev guard: reject unsafe downshift.
          return false;
        }
        _gear = nextGear;
        _shiftCooldownRemainingSec = manualShiftCooldownSec;
        _blipRemainingSec = downshiftBlipDurationSec;
        if (projectedRpm > _rpm) {
          _rpm = math.min(
            _profile.limiterRpm,
            _rpm + (projectedRpm - _rpm) * 0.35,
          );
        }
        events.add(PhysicsEvent.shiftDown);
        return true;
    }
  }

  void _handleAutoShift({
    required double speedMps,
    required double brake,
    required List<PhysicsEvent> events,
  }) {
    final maxGear = _profile.gearRatios.length;

    // Auto-engage 1st gear if vehicle begins rolling while in neutral.
    if (_gear == 0) {
      if (speedMps > 0.8) {
        _gear = 1;
        _shiftCooldownRemainingSec = autoShiftCooldownSec;
      }
      return;
    }

    // Drop smoothly to 1st gear at standstill.
    if (speedMps < standstillDownshiftSpeedMps && _gear > 1) {
      _gear = 1;
      _shiftCooldownRemainingSec = autoShiftCooldownSec;
      return;
    }

    if (_shiftCooldownRemainingSec > 0.0) return;

    // Load-modulated upshift point: early shift at light cruise, redline hold at WOT.
    final rpmRange = _profile.shiftUpRpm - _profile.idleRpm;
    final upshiftRpm =
        _profile.idleRpm + rpmRange * (0.45 + 0.55 * _smoothedThrottle);

    if (_gear < maxGear &&
        ((_rpm >= upshiftRpm && _smoothedThrottle > 0.08) ||
            _rpm >= _profile.redlineRpm)) {
      _gear++;
      _shiftCooldownRemainingSec = autoShiftCooldownSec;
      _upshiftCutRemainingSec = _profile.shiftCutMs / 1000.0;
      events.add(PhysicsEvent.shiftUp);
      return;
    }

    // Downshift with hysteresis: higher threshold under braking or heavy kickdown.
    final kickdownBias = (_smoothedThrottle > 0.78 || brake > 0.25)
        ? 1.25
        : 1.0;
    final downshiftRpm = math.min(
      _profile.shiftDownRpm * kickdownBias,
      upshiftRpm * 0.72,
    );

    if (_gear > 1 && _rpm <= downshiftRpm) {
      final projectedRpm = wheelCoupledRpm(speedMps, _gear - 1);
      if (projectedRpm <= _profile.limiterRpm * autoDownshiftSafetyFraction) {
        _gear--;
        _shiftCooldownRemainingSec = autoShiftCooldownSec;
        _blipRemainingSec = downshiftBlipDurationSec;
        events.add(PhysicsEvent.shiftDown);
      }
    }
  }

  void _integrateNeutralRpm(double dt, double throttle) {
    final inertiaScale = 1.0 / math.max(0.35, _profile.drivetrainInertia);
    if (throttle > 0.02) {
      final targetRpm =
          _profile.idleRpm +
          (_profile.limiterRpm - _profile.idleRpm) * throttle;
      final delta = targetRpm - _rpm;
      final maxRate =
          (delta >= 0.0
              ? _profile.revUpRateRpmPerSec
              : _profile.revDownRateRpmPerSec) *
          inertiaScale;
      final step = maxRate * dt;
      if (delta.abs() <= step) {
        _rpm = targetRpm;
      } else {
        _rpm += delta.sign * step;
      }
    } else {
      // Idle PID pull-back toward warm idle speed.
      final decayStep = _profile.revDownRateRpmPerSec * inertiaScale * dt;
      final error = _profile.idleRpm - _rpm;
      if (error.abs() <= decayStep) {
        _rpm = _profile.idleRpm;
      } else {
        _rpm += error.sign * decayStep;
      }
    }
    _rpm = _rpm.clamp(_profile.idleRpm * 0.92, _profile.limiterRpm);
  }

  void _integrateInGearRpm(
    double dt,
    double speedMps,
    double throttle,
    double brake,
  ) {
    final coupled = wheelCoupledRpm(speedMps, _gear);
    final clutchEngagement = _gear == 1
        ? (speedMps / clutchFullLockSpeedMps).clamp(0.0, 1.0)
        : 1.0;

    final launchSlipRpm =
        _profile.idleRpm + throttle * launchSlipRpmSpan * (1.0 - brake * 0.7);
    final targetRpm = math.max(
      _profile.idleRpm,
      coupled * clutchEngagement +
          math.max(coupled, launchSlipRpm) * (1.0 - clutchEngagement),
    );

    // Drivetrain compliance smoothing: fast enough for crisp shift snaps,
    // smooth enough to avoid instantaneous step discontinuities.
    final complianceTau = (0.045 * _profile.drivetrainInertia).clamp(
      0.02,
      0.09,
    );
    final alpha = 1.0 - math.exp(-dt / complianceTau);
    _rpm += (targetRpm - _rpm) * alpha;
    _rpm = _rpm.clamp(_profile.idleRpm * 0.92, _profile.limiterRpm);
  }

  int _estimateGearFromSpeedAndRpm(double speedMps, double rpm) {
    if (speedMps < standstillDownshiftSpeedMps || rpm < 200.0) {
      return 1;
    }
    var bestGear = 1;
    var bestErr = double.infinity;
    for (var g = 1; g <= _profile.gearRatios.length; g++) {
      final err = (wheelCoupledRpm(speedMps, g) - rpm).abs();
      if (err < bestErr) {
        bestErr = err;
        bestGear = g;
      }
    }
    return bestGear;
  }
}
