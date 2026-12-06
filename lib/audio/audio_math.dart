import 'dart:math' as math;

/// Result of selecting the 2 nearest RPM loops for equal-power crossfading.
class BandCrossfadeSelection {
  const BandCrossfadeSelection({
    required this.lowerIndex,
    required this.upperIndex,
    required this.lowerGain,
    required this.upperGain,
    required this.lowerSpeed,
    required this.upperSpeed,
  });

  /// Index of the lower-or-equal RPM band.
  final int lowerIndex;

  /// Index of the upper-or-equal RPM band (equals [lowerIndex] at extremes).
  final int upperIndex;

  /// Equal-power gain for [lowerIndex] in `[0.0, 1.0]`.
  final double lowerGain;

  /// Equal-power gain for [upperIndex] in `[0.0, 1.0]`.
  final double upperGain;

  /// Clamped relative playback speed for [lowerIndex].
  final double lowerSpeed;

  /// Clamped relative playback speed for [upperIndex].
  final double upperSpeed;
}

/// Pure-Dart real-time DSP math helpers (equal-power crossfade, band selection,
/// speed clamping, and exponential parameter smoothing).
abstract final class AudioMath {
  /// Safe relative playback speed lower bound for pitched loop playback.
  static const double minRelativePlaySpeed = 0.5;

  /// Safe relative playback speed upper bound for pitched loop playback.
  static const double maxRelativePlaySpeed = 2.0;

  /// Computes constant-power (`cos` / `sin`) crossfade gains for `t` in `[0, 1]`.
  /// Satisfies `lower^2 + upper^2 == 1.0` across the entire fade range.
  static ({double lower, double upper}) equalPowerGains(double t) {
    final clamped = t.clamp(0.0, 1.0);
    final angle = clamped * (math.pi * 0.5);
    return (lower: math.cos(angle), upper: math.sin(angle));
  }

  /// Clamps a relative play speed ratio to a safe range for SoLoud playback.
  static double clampRelativePlaySpeed(
    double speed, {
    double minSpeed = minRelativePlaySpeed,
    double maxSpeed = maxRelativePlaySpeed,
  }) {
    if (!speed.isFinite || speed <= 0.0) {
      return minSpeed;
    }
    return speed.clamp(minSpeed, maxSpeed);
  }

  /// Selects at most the 2 nearest RPM bands in a sorted ascending [bandRpms]
  /// list and computes equal-power gains + clamped relative play speeds.
  static BandCrossfadeSelection selectTwoNearestBands(
    double rpm,
    List<double> bandRpms, {
    double minSpeed = minRelativePlaySpeed,
    double maxSpeed = maxRelativePlaySpeed,
  }) {
    assert(bandRpms.isNotEmpty, 'bandRpms must not be empty');
    final safeRpm = rpm.isFinite && rpm > 0.0 ? rpm : bandRpms.first;

    if (bandRpms.length == 1 || safeRpm <= bandRpms.first) {
      final speed = clampRelativePlaySpeed(
        safeRpm / bandRpms.first,
        minSpeed: minSpeed,
        maxSpeed: maxSpeed,
      );
      return BandCrossfadeSelection(
        lowerIndex: 0,
        upperIndex: 0,
        lowerGain: 1.0,
        upperGain: 0.0,
        lowerSpeed: speed,
        upperSpeed: speed,
      );
    }

    final lastIndex = bandRpms.length - 1;
    if (safeRpm >= bandRpms[lastIndex]) {
      final speed = clampRelativePlaySpeed(
        safeRpm / bandRpms[lastIndex],
        minSpeed: minSpeed,
        maxSpeed: maxSpeed,
      );
      return BandCrossfadeSelection(
        lowerIndex: lastIndex,
        upperIndex: lastIndex,
        lowerGain: 1.0,
        upperGain: 0.0,
        lowerSpeed: speed,
        upperSpeed: speed,
      );
    }

    var lowerIndex = 0;
    for (var i = 0; i < lastIndex; i++) {
      if (safeRpm >= bandRpms[i] && safeRpm <= bandRpms[i + 1]) {
        lowerIndex = i;
        break;
      }
    }
    final upperIndex = lowerIndex + 1;
    final lowerRpm = bandRpms[lowerIndex];
    final upperRpm = bandRpms[upperIndex];
    final span = upperRpm - lowerRpm;
    final t = span > 0.0 ? ((safeRpm - lowerRpm) / span).clamp(0.0, 1.0) : 0.0;
    final gains = equalPowerGains(t);

    return BandCrossfadeSelection(
      lowerIndex: lowerIndex,
      upperIndex: upperIndex,
      lowerGain: gains.lower,
      upperGain: gains.upper,
      lowerSpeed: clampRelativePlaySpeed(
        safeRpm / lowerRpm,
        minSpeed: minSpeed,
        maxSpeed: maxSpeed,
      ),
      upperSpeed: clampRelativePlaySpeed(
        safeRpm / upperRpm,
        minSpeed: minSpeed,
        maxSpeed: maxSpeed,
      ),
    );
  }

  /// First-order frame-rate-independent exponential smoothing.
  /// [timeConstantSec] is the RC time constant (seconds to reach ~63.2%).
  static double expSmooth(
    double current,
    double target,
    double dtSec,
    double timeConstantSec,
  ) {
    if (dtSec <= 0.0 || !dtSec.isFinite) return current;
    if (timeConstantSec <= 0.0 || !timeConstantSec.isFinite) return target;
    final alpha = 1.0 - math.exp(-dtSec / timeConstantSec);
    return current + (target - current) * alpha;
  }

  /// Linear interpolation clamped to `[0.0, 1.0]`.
  static double lerpClamped(double a, double b, double t) {
    final clamped = t.clamp(0.0, 1.0);
    return a + (b - a) * clamped;
  }
}
