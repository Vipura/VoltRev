import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/audio_math.dart';

void main() {
  group('AudioMath.equalPowerGains', () {
    test('preserves constant power across [0, 1]', () {
      for (var i = 0; i <= 20; i++) {
        final t = i / 20.0;
        final gains = AudioMath.equalPowerGains(t);
        final energy = gains.lower * gains.lower + gains.upper * gains.upper;
        expect(energy, closeTo(1.0, 1e-9));
      }
    });

    test('matches exact endpoints and equal-power midpoint', () {
      final start = AudioMath.equalPowerGains(0.0);
      expect(start.lower, closeTo(1.0, 1e-9));
      expect(start.upper, closeTo(0.0, 1e-9));

      final mid = AudioMath.equalPowerGains(0.5);
      expect(mid.lower, closeTo(math.sqrt(0.5), 1e-9));
      expect(mid.upper, closeTo(math.sqrt(0.5), 1e-9));

      final end = AudioMath.equalPowerGains(1.0);
      expect(end.lower, closeTo(0.0, 1e-9));
      expect(end.upper, closeTo(1.0, 1e-9));
    });
  });

  group('AudioMath.selectTwoNearestBands', () {
    const bands = <double>[1000, 2000, 3500, 5000, 7000];

    test('clamps to lowest band below minimum RPM with safe play speed', () {
      final sel = AudioMath.selectTwoNearestBands(300, bands);
      expect(sel.lowerIndex, 0);
      expect(sel.upperIndex, 0);
      expect(sel.lowerGain, 1.0);
      expect(sel.upperGain, 0.0);
      expect(sel.lowerSpeed, AudioMath.minRelativePlaySpeed);
    });

    test('clamps to highest band above maximum RPM with safe play speed', () {
      final sel = AudioMath.selectTwoNearestBands(20000, bands);
      expect(sel.lowerIndex, bands.length - 1);
      expect(sel.upperIndex, bands.length - 1);
      expect(sel.lowerGain, 1.0);
      expect(sel.upperGain, 0.0);
      expect(sel.lowerSpeed, AudioMath.maxRelativePlaySpeed);
    });

    test('crossfades adjacent bands with equal power and accurate ratios', () {
      final sel = AudioMath.selectTwoNearestBands(2750, bands);
      expect(sel.lowerIndex, 1);
      expect(sel.upperIndex, 2);
      expect(sel.lowerGain, closeTo(math.sqrt(0.5), 1e-9));
      expect(sel.upperGain, closeTo(math.sqrt(0.5), 1e-9));
      expect(sel.lowerSpeed, closeTo(2750 / 2000, 1e-9));
      expect(sel.upperSpeed, closeTo(2750 / 3500, 1e-9));
    });
  });

  group('AudioMath.expSmooth', () {
    test('moves monotonically toward target without overshoot', () {
      var value = 0.0;
      for (var i = 0; i < 100; i++) {
        final next = AudioMath.expSmooth(value, 100.0, 0.01, 0.05);
        expect(next, greaterThan(value));
        expect(next, lessThanOrEqualTo(100.0));
        value = next;
      }
      expect(value, greaterThan(99.9));
    });

    test('handles zero dt and zero tau safely', () {
      expect(AudioMath.expSmooth(10.0, 50.0, 0.0, 0.05), 10.0);
      expect(AudioMath.expSmooth(10.0, 50.0, 0.01, 0.0), 50.0);
    });
  });
}
