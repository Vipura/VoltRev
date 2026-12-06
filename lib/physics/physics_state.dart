/// Discrete physical events emitted on a simulation tick for one-shot audio.
enum PhysicsEvent {
  ignition,
  shiftUp,
  shiftDown,
  decelCrackle,
  limiterCut,
  turboBlowOff,
  wastegateFlutter,
}

/// Manual shift command queued from UI paddles.
enum ShiftCommand { none, up, down, neutral }

/// Immutable output snapshot of the engine simulation for audio & HUD.
/// Pure Dart: no Flutter imports.
class EnginePhysicsState {
  const EnginePhysicsState({
    required this.rpm,
    required this.rpmNormalized,
    required this.gear,
    required this.speedKmh,
    required this.throttle,
    required this.load,
    required this.boostPsi,
    required this.isRevLimiting,
    this.events = const <PhysicsEvent>[],
  });

  const EnginePhysicsState.idle({
    required double idleRpm,
    this.gear = 0,
    this.events = const <PhysicsEvent>[],
  }) : rpm = idleRpm,
       rpmNormalized = 0.0,
       speedKmh = 0.0,
       throttle = 0.0,
       load = 0.0,
       boostPsi = 0.0,
       isRevLimiting = false;

  /// Instantaneous crankshaft speed in RPM.
  final double rpm;

  /// Normalized RPM in `[0.0, 1.0]` spanning `[idleRpm, limiterRpm]`.
  final double rpmNormalized;

  /// Active gear: `0` = Neutral (`N`), `1..6` = forward gears.
  final int gear;

  /// Vehicle speed in km/h.
  final double speedKmh;

  /// Smoothed effective throttle opening (`0.0..1.0`).
  final double throttle;

  /// Signed engine load in `[-1.0, 1.0]` (`< 0` coast/overrun, `> 0` under load).
  final double load;

  /// Turbo boost pressure in PSI (`0.0` for naturally aspirated profiles).
  final double boostPsi;

  /// True while soft fuel-cut rev limiter is actively pulsing.
  final bool isRevLimiting;

  /// One-shot events triggered during the most recent physics step(s).
  final List<PhysicsEvent> events;

  String get gearLabel => gear <= 0 ? 'N' : '$gear';
}
