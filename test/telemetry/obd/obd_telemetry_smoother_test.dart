import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/physics/telemetry_frame.dart';
import 'package:voltrev/telemetry/obd/elm327_parser.dart';
import 'package:voltrev/telemetry/obd/obd_telemetry_smoother.dart';

void main() {
  group('ObdTelemetrySmoother', () {
    test(
      'triggers staleness fallback at 750 ms and recovers automatically only after 3 stable samples',
      () {
        final smoother = ObdTelemetrySmoother();
        smoother.ingestSample(
          const ObdPidReading(speedMps: 25.0, throttle: 0.85, rpm: 3600.0),
          1.0,
        );
        smoother.sampleAt(1.0);

        expect(smoother.freshnessAt(1.20), ObdFreshness.fresh);
        expect(smoother.isStaleFallbackActiveAt(1.20), isFalse);
        expect(smoother.freshnessAt(1.50), ObdFreshness.degraded);
        expect(smoother.isStaleFallbackActiveAt(1.50), isFalse);

        // > 750 ms without valid data -> stale fallback activates.
        expect(smoother.freshnessAt(1.80), ObdFreshness.stale);
        expect(smoother.isStaleFallbackActiveAt(1.80), isTrue);

        // Single stray sample does NOT exit fallback (prevents flapping).
        smoother.ingestSample(
          const ObdPidReading(speedMps: 24.0, throttle: 0.7),
          2.0,
        );
        expect(smoother.isStaleFallbackActiveAt(2.02), isTrue);

        // Second consecutive sample still stabilizing.
        smoother.ingestSample(
          const ObdPidReading(speedMps: 24.2, throttle: 0.72),
          2.1,
        );
        expect(smoother.isStaleFallbackActiveAt(2.12), isTrue);

        // Third consecutive stable sample returns automatically to OBD.
        smoother.ingestSample(
          const ObdPidReading(speedMps: 24.5, throttle: 0.75),
          2.2,
        );
        expect(smoother.isStaleFallbackActiveAt(2.22), isFalse);
        expect(smoother.freshnessAt(2.22), ObdFreshness.fresh);
      },
    );

    test(
      'adapts smoothing time constants to measured update rate (slower BLE vs fast USB) and interpolates smoothly',
      () {
        final fastUsb = ObdTelemetrySmoother();
        final slowBle = ObdTelemetrySmoother();

        // Feed fast 45 Hz USB updates vs slow 8 Hz BLE updates with a throttle step.
        for (var i = 0; i < 10; i++) {
          fastUsb.ingestSample(
            ObdPidReading(speedMps: 10.0 + i * 0.1, throttle: 0.2),
            1.0 + i * 0.022,
            measuredRateHz: 45.0,
          );
          slowBle.ingestSample(
            ObdPidReading(speedMps: 10.0 + i * 0.5, throttle: 0.2),
            1.0 + i * 0.125,
            measuredRateHz: 8.0,
          );
        }

        // Slow/jittery BLE uses a noticeably longer smoothing time constant than fast USB.
        expect(
          slowBle.currentThrottleSmoothTauSec,
          greaterThan(fastUsb.currentThrottleSmoothTauSec * 2.0),
        );
        expect(
          slowBle.currentSpeedSmoothTauSec,
          greaterThan(fastUsb.currentSpeedSmoothTauSec * 2.0),
        );

        // Step throttle to 1.0 and verify smooth 100 Hz ticks with bounded per-tick steps.
        final tFast = 1.0 + 10 * 0.022;
        final tSlow = 1.0 + 10 * 0.125;
        fastUsb.sampleAt(tFast);
        slowBle.sampleAt(tSlow);
        fastUsb.ingestSample(
          const ObdPidReading(speedMps: 12.0, throttle: 1.0),
          tFast + 0.022,
          measuredRateHz: 45.0,
        );
        slowBle.ingestSample(
          const ObdPidReading(speedMps: 16.0, throttle: 1.0),
          tSlow + 0.125,
          measuredRateHz: 8.0,
        );

        var prevFast = fastUsb.sampleAt(tFast + 0.022);
        var prevSlow = slowBle.sampleAt(tSlow + 0.125);
        for (var tick = 1; tick <= 15; tick++) {
          final nextFast = fastUsb.sampleAt(tFast + 0.022 + tick * 0.01);
          final nextSlow = slowBle.sampleAt(tSlow + 0.125 + tick * 0.01);
          expect(
            nextFast.throttle,
            greaterThanOrEqualTo(prevFast.throttle - 1e-6),
          );
          expect(
            nextSlow.throttle,
            greaterThanOrEqualTo(prevSlow.throttle - 1e-6),
          );
          // Slow BLE smooths step jumps more gently per 10 ms tick than fast USB.
          expect((nextSlow.throttle - prevSlow.throttle).abs(), lessThan(0.18));
          prevFast = nextFast;
          prevSlow = nextSlow;
        }
      },
    );

    test(
      'emits smoothed measuredRpm only when useDirectRpm is enabled and RPM PID exists',
      () {
        final iceSmoother = ObdTelemetrySmoother();
        iceSmoother.ingestSample(
          const ObdPidReading(speedMps: 18.0, throttle: 0.6, rpm: 3200.0),
          1.0,
        );
        final simulatedFrame = iceSmoother.sampleAt(1.02, useDirectRpm: false);
        expect(simulatedFrame.measuredRpm, isNull);

        final directFrame = iceSmoother.sampleAt(1.03, useDirectRpm: true);
        expect(directFrame.measuredRpm, closeTo(3200.0, 50.0));

        // EV (no RPM PID) -> measuredRpm stays null even if useDirectRpm is true.
        final evSmoother = ObdTelemetrySmoother();
        evSmoother.ingestSample(
          const ObdPidReading(speedMps: 18.0, throttle: 0.6),
          1.0,
        );
        final evFrame = evSmoother.sampleAt(1.02, useDirectRpm: true);
        expect(evFrame.measuredRpm, isNull);
        expect(evFrame.sourceKind, TelemetrySourceKind.obd);
      },
    );

    test(
      'decays smoothly toward idle when stale without sensor fallback (never freezes)',
      () {
        final smoother = ObdTelemetrySmoother();
        smoother.ingestSample(
          const ObdPidReading(speedMps: 28.0, throttle: 0.9),
          1.0,
        );
        for (var i = 0; i < 20; i++) {
          smoother.sampleAt(1.0 + i * 0.01);
        }

        var frame = smoother.sampleAt(2.0); // > 750 ms stale
        for (var i = 1; i <= 40; i++) {
          frame = smoother.sampleAt(2.0 + i * 0.1);
        }
        expect(frame.throttle, lessThan(0.10));
        expect(frame.speedMps, lessThan(2.0));
        expect(frame.isCalibrated, isFalse);
      },
    );

    test(
      'I10: worker-measured sampleDtSec prevents main-isolate UI jank from distorting acceleration',
      () {
        final smoother = ObdTelemetrySmoother();
        smoother.ingestSample(
          const ObdPidReading(speedMps: 10.0, throttle: 0.7),
          1.00,
        );
        // True vehicle acceleration is +4.0 m/s^2 over 0.05 s (+0.20 m/s),
        // even though main-isolate arrival was delayed by 0.25 s of UI jank.
        smoother.ingestSample(
          const ObdPidReading(speedMps: 10.2, throttle: 0.7),
          1.25,
          sampleDtSec: 0.05,
        );
        smoother.ingestSample(
          const ObdPidReading(speedMps: 10.4, throttle: 0.7),
          1.30,
          sampleDtSec: 0.05,
        );
        final frame = smoother.sampleAt(1.31);
        expect(frame.forwardAccelMps2, greaterThan(2.0));
      },
    );
  });
}
