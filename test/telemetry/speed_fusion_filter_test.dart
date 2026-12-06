import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:voltrev/audio/engine_audio_controller.dart';
import 'package:voltrev/physics/telemetry_frame.dart';
import 'package:voltrev/routing/audio_route_classifier.dart';
import 'package:voltrev/routing/audio_route_monitor.dart';
import 'package:voltrev/routing/audio_route_state.dart';
import 'package:voltrev/telemetry/live_sensor_telemetry_source.dart';
import 'package:voltrev/telemetry/mount_calibrator.dart';
import 'package:voltrev/telemetry/speed_fusion_filter.dart';
import 'package:voltrev/telemetry/telemetry_source.dart';
import 'package:voltrev/telemetry/vec3.dart';
import 'package:voltrev/ui/app_controller.dart';

import '../audio/engine_audio_controller_test.dart';
import '../routing/audio_route_classifier_test.dart';

class FakeSensorPlatformAdapter implements SensorPlatformAdapter {
  FakeSensorPlatformAdapter({
    this.locationAccess = LocationAccessResult.granted,
  });

  LocationAccessResult locationAccess;
  final StreamController<ImuSample> accelController =
      StreamController<ImuSample>.broadcast();
  final StreamController<ImuSample> gyroController =
      StreamController<ImuSample>.broadcast();
  final StreamController<GpsFix> gpsController =
      StreamController<GpsFix>.broadcast();

  @override
  Stream<ImuSample> accelerometerStream({required Duration samplingPeriod}) =>
      accelController.stream;

  @override
  Stream<ImuSample> gyroscopeStream({required Duration samplingPeriod}) =>
      gyroController.stream;

  @override
  Future<LocationAccessResult> ensureLocationAccess() async => locationAccess;

  @override
  Stream<GpsFix> gpsFixStream() => gpsController.stream;

  Future<void> dispose() async {
    await accelController.close();
    await gyroController.close();
    await gpsController.close();
  }
}

class _FakeGeolocatorPlatform extends GeolocatorPlatform {
  _FakeGeolocatorPlatform(this.positions);
  final List<Position> positions;

  @override
  Stream<Position> getPositionStream({LocationSettings? locationSettings}) {
    return Stream<Position>.fromIterable(positions);
  }
}

void main() {
  group('SpeedFusionFilter', () {
    test('responds rapidly (< 0.15 s) to forward acceleration pulse', () {
      final filter = SpeedFusionFilter();

      // 15 samples at 100 Hz = 0.15 s of +4.0 m/s^2 acceleration.
      for (var i = 0; i < 15; i++) {
        filter.predictImu(4.0, 0.01);
      }

      expect(filter.speedMps, greaterThan(0.35));
      expect(filter.throttle, greaterThan(0.55));
      expect(filter.brake, closeTo(0.0, 1e-6));
    });

    test('fuses 100 Hz IMU with 1 Hz GPS and learns constant grade bias', () {
      final filter = SpeedFusionFilter();
      const trueSpeed = 20.0; // steady 72 km/h cruise
      const gradeBias = 1.1; // +1.1 m/s^2 residual tilt/uphill gravity bias

      // 12 seconds at 100 Hz IMU + 1 Hz GPS reporting steady 20 m/s.
      for (var sec = 0; sec < 12; sec++) {
        for (var i = 0; i < 100; i++) {
          filter.predictImu(gradeBias, 0.01);
        }
        filter.updateGps(
          speedMps: trueSpeed,
          hasSpeed: true,
          speedAccuracyMps: 0.5,
          hasSpeedAccuracy: true,
          horizontalAccuracyM: 6.0,
        );
      }

      expect(filter.speedMps, closeTo(trueSpeed, 1.0));
      // Filter should converge bias toward the true +1.1 m/s^2 offset.
      expect(filter.accelBiasMps2, closeTo(gradeBias, 0.35));
    });

    test(
      'dead-reckons speed smoothly between 1 Hz GPS fixes and corrects on fix arrival',
      () {
        final filter = SpeedFusionFilter();
        filter.updateGps(
          speedMps: 10.0,
          hasSpeed: true,
          speedAccuracyMps: 0.4,
          hasSpeedAccuracy: true,
          horizontalAccuracyM: 5.0,
        );

        // 1.0 s of +3.0 m/s^2 acceleration with no GPS fixes -> dead-reckons ~13 m/s.
        for (var i = 0; i < 100; i++) {
          filter.predictImu(3.0, 0.01);
        }
        final deadReckoned = filter.speedMps;
        expect(deadReckoned, inInclusiveRange(12.2, 13.4));

        // GPS fix arrives reporting 12.0 m/s -> pulls estimate smoothly toward 12.0.
        filter.updateGps(
          speedMps: 12.0,
          hasSpeed: true,
          speedAccuracyMps: 0.4,
          hasSpeedAccuracy: true,
          horizontalAccuracyM: 5.0,
        );
        expect(filter.speedMps, lessThan(deadReckoned));
        expect(filter.speedMps, greaterThan(11.8));
      },
    );

    test('clamps stationary speed to zero via ZUPT without drift', () {
      final filter = SpeedFusionFilter();

      // Small uncalibrated accel drift (+0.15 m/s^2) while GPS says stopped.
      for (var sec = 0; sec < 3; sec++) {
        filter.updateGps(
          speedMps: 0.0,
          hasSpeed: true,
          speedAccuracyMps: 0.3,
          hasSpeedAccuracy: true,
          horizontalAccuracyM: 5.0,
        );
        for (var i = 0; i < 100; i++) {
          filter.predictImu(0.15, 0.01);
        }
      }

      expect(filter.speedMps, closeTo(0.0, 0.1));
      expect(filter.isStationary, isTrue);
      expect(filter.throttle, closeTo(0.0, 0.05));
    });

    test(
      'preserves IMU-only steady cruise speed when GPS has not locked yet (ZUPT must not slam to 0)',
      () {
        final filter = SpeedFusionFilter();

        // Accelerate in IMU-only mode (no GPS fixes) for 2.5 s -> ~10 m/s.
        for (var i = 0; i < 250; i++) {
          filter.predictImu(4.0, 0.01);
        }
        final peakSpeed = filter.speedMps;
        expect(peakSpeed, greaterThan(8.5));

        // Cruise steadily at 0 m/s^2 for 1.0 s with still no GPS fix.
        for (var i = 0; i < 100; i++) {
          filter.predictImu(0.0, 0.01);
        }
        expect(filter.speedMps, greaterThan(7.5));
        expect(filter.isStationary, isFalse);
      },
    );

    test('ignores low-accuracy GPS fixes and detects braking cleanly', () {
      final filter = SpeedFusionFilter();
      filter.updateGps(
        speedMps: 25.0,
        hasSpeed: true,
        horizontalAccuracyM: 8.0,
      );
      final speedAfterGoodFix = filter.speedMps;

      // Bogus 80 m/s jump with 90 m horizontal inaccuracy must be rejected.
      filter.updateGps(
        speedMps: 80.0,
        hasSpeed: true,
        horizontalAccuracyM: 90.0,
        hasHorizontalAccuracy: true,
      );
      expect(filter.speedMps, closeTo(speedAfterGoodFix, 1e-6));

      // Hard braking (-4.5 m/s^2 for 0.3 s) produces strong brake & zero throttle.
      for (var i = 0; i < 30; i++) {
        filter.predictImu(-4.5, 0.01);
      }
      expect(filter.brake, greaterThan(0.5));
      expect(filter.throttle, closeTo(0.0, 1e-4));
    });

    test('rejects lateral G and vertical pothole bumps without fake throttle', () {
      const cal = MountCalibration.defaultUpright;
      final filter = SpeedFusionFilter();

      // Pure 0.7 G lateral cornering produces 0 longitudinal projection.
      final cornerAccel = cal.gravityRest + const Vec3(6.8, 0.0, 0.0);
      expect(cal.projectForwardAccel(cornerAccel), closeTo(0.0, 1e-6));

      // Simulate pothole bump: 12 m/s^2 vertical + 5 m/s^2 brief forward jolt.
      for (var i = 0; i < 5; i++) {
        filter.predictImu(
          5.0,
          0.01,
          lateralAccelMps2: 0.5,
          verticalAccelMps2: 12.0,
        );
      }
      // Also simulate hard cornering lateral G with spurious forward component.
      for (var i = 0; i < 10; i++) {
        filter.predictImu(
          3.0,
          0.01,
          lateralAccelMps2: 6.0,
          verticalAccelMps2: 0.2,
        );
      }

      expect(filter.throttle, lessThan(0.25));
      expect(filter.speedMps, lessThan(0.15));
    });

    test(
      'preserves cruise throttle during pothole and sweeping corner at 20 m/s instead of collapsing to 0.0',
      () {
        final filter = SpeedFusionFilter();
        filter.updateGps(
          speedMps: 20.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        // Settle at steady 20 m/s cruise -> baseline road-load throttle > 0.08.
        for (var i = 0; i < 60; i++) {
          filter.predictImu(0.0, 0.01);
        }
        final baselineThrottle = filter.throttle;
        expect(baselineThrottle, greaterThan(0.08));

        // 0.2 s pothole while cruising at 20 m/s must hold throttle (not cut to 0).
        for (var i = 0; i < 20; i++) {
          filter.predictImu(
            4.5,
            0.01,
            lateralAccelMps2: 0.4,
            verticalAccelMps2: 12.0,
          );
        }
        expect(filter.throttle, greaterThan(baselineThrottle * 0.65));

        // 0.5 s sweeping highway ramp (lateral G = 5.0 m/s^2) must NOT drop to 0.
        for (var i = 0; i < 50; i++) {
          filter.predictImu(
            0.0,
            0.01,
            lateralAccelMps2: 5.0,
            verticalAccelMps2: 0.1,
          );
        }
        expect(filter.throttle, greaterThan(baselineThrottle * 0.50));
      },
    );

    test(
      'decays stale gyro magnitude over time so a stalled gyro spike does not permanently latch throttle to 0',
      () {
        final filter = SpeedFusionFilter();
        // Single transient gyro spike above highGyroRateRadPerSec (1.2 rad/s),
        // followed by no further gyro callbacks.
        filter.updateGyroMagnitude(2.8);

        for (var i = 0; i < 80; i++) {
          filter.predictImu(4.0, 0.01);
        }
        expect(filter.throttle, greaterThan(0.50));
      },
    );

    test(
      'rejects a single GPS jump outlier but recovers smoothly on a second consistent fix',
      () {
        final filter = SpeedFusionFilter();
        filter.updateGps(
          speedMps: 10.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        // 1st fix at 28 m/s (+18 m/s jump) is rejected as a potential outlier.
        filter.predictImu(0.0, 0.01);
        filter.updateGps(
          speedMps: 28.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        expect(filter.speedMps, closeTo(10.0, 1.0));

        // 2nd consistent fix 0.5 s later confirms real speed -> must move toward 28 m/s
        // without stalling for the full 3 s stale threshold.
        for (var i = 0; i < 50; i++) {
          filter.predictImu(0.0, 0.01);
        }
        filter.updateGps(
          speedMps: 28.5,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        expect(filter.speedMps, greaterThan(15.0));
      },
    );

    test(
      'handles GPS jump glitches, dropout decay, steady-cruise throttle baseline, and [0,1] bounds',
      () {
        final filter = SpeedFusionFilter();
        filter.updateGps(
          speedMps: 15.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );

        // Unrealistic single-fix jump from 15 -> 45 m/s must be clamped/rejected.
        filter.updateGps(
          speedMps: 45.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        expect(filter.speedMps, closeTo(15.0, 1.0));

        // Establish steady 30 m/s cruise -> speed-dependent road-load yields
        // positive baseline throttle (not zero!).
        filter.reset();
        filter.updateGps(
          speedMps: 30.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        for (var i = 0; i < 40; i++) {
          filter.predictImu(0.0, 0.01);
        }
        final cruiseFrame = filter.toTelemetryFrame(isCalibrated: true);
        expect(cruiseFrame.throttle, inInclusiveRange(0.10, 0.40));
        expect(cruiseFrame.gpsConfidence, 1.0);

        // 6-second GPS dropout -> confidence decays cleanly without NaN/runaway.
        for (var i = 0; i < 600; i++) {
          filter.predictImu(0.0, 0.01);
        }
        final dropoutFrame = filter.toTelemetryFrame(isCalibrated: true);
        expect(dropoutFrame.gpsConfidence, lessThan(0.55));
        expect(dropoutFrame.speedMps, lessThan(30.0));
        expect(dropoutFrame.speedMps, greaterThan(5.0));

        // Extreme inputs keep throttle & brake strictly clamped to [0, 1].
        for (var i = 0; i < 50; i++) {
          filter.predictImu(50.0, 0.01);
          final highFrame = filter.toTelemetryFrame(isCalibrated: true);
          expect(highFrame.throttle, inInclusiveRange(0.0, 1.0));
          expect(highFrame.brake, inInclusiveRange(0.0, 1.0));
        }
        for (var i = 0; i < 50; i++) {
          filter.predictImu(-50.0, 0.01);
          final lowFrame = filter.toTelemetryFrame(isCalibrated: true);
          expect(lowFrame.throttle, inInclusiveRange(0.0, 1.0));
          expect(lowFrame.brake, inInclusiveRange(0.0, 1.0));
        }
      },
    );
  });

  group('LiveSensorTelemetrySource', () {
    test(
      'handles denied location & missing gyro gracefully, calibrates, and refines yaw',
      () async {
        final adapter = FakeSensorPlatformAdapter(
          locationAccess: LocationAccessResult.denied,
        );
        var fakeClockMicros = 0;
        final source = LiveSensorTelemetrySource(
          adapter: adapter,
          calibrationDuration: const Duration(milliseconds: 30),
          clockMicros: () => fakeClockMicros,
        );

        await source.start();
        expect(source.sensorNotice.value, isNotNull);

        // Simulate missing gyroscope error — must not crash.
        adapter.gyroController.addError(StateError('No gyro'));

        // Start 1-tap calibration and stream 20 stationary upright samples.
        final calFuture = source.calibrate();
        for (var i = 0; i < 20; i++) {
          fakeClockMicros += 10000;
          adapter.accelController.add(
            ImuSample(
              vector: const Vec3(0.0, 9.81, 0.0),
              timestamp: DateTime.fromMicrosecondsSinceEpoch(
                fakeClockMicros,
                isUtc: true,
              ),
            ),
          );
        }
        await calFuture;

        expect(
          source.calibrationState.value.status,
          CalibrationStatus.calibrated,
        );

        // Stream 250 ms (25 x 10 ms) of forward acceleration (-Z = forward).
        for (var i = 0; i < 25; i++) {
          fakeClockMicros += 10000;
          adapter.accelController.add(
            ImuSample(
              vector: const Vec3(0.0, 9.81, -4.0),
              timestamp: DateTime.fromMicrosecondsSinceEpoch(
                fakeClockMicros,
                isUtc: true,
              ),
            ),
          );
          await Future<void>.delayed(Duration.zero);
        }

        final frame = source.readLatest();
        expect(frame.isCalibrated, isTrue);
        expect(frame.forwardAccelMps2, greaterThan(2.5));
        expect(frame.throttle, greaterThan(0.4));

        await source.dispose();
        await adapter.dispose();
      },
    );

    test(
      'mode switching between Bench and Live is leak-free with zero dangling listeners',
      () async {
        final session = FakeAudioSessionBridge();
        final gateway = FakeAudioEngineGateway();
        final sensorAdapter = FakeSensorPlatformAdapter(
          locationAccess: LocationAccessResult.granted,
        );
        final routeProbe = FakeRoutePlatformProbe(
          const RawRouteProbeResult(
            platform: AudioRoutePlatform.android,
            outputs: <OutputPortDescriptor>[
              OutputPortDescriptor(
                name: 'USB-C DAC',
                androidDeviceType: AudioRouteClassifier.androidTypeUsbDevice,
              ),
            ],
          ),
        );
        final liveSource = LiveSensorTelemetrySource(adapter: sensorAdapter);
        final audioController = EngineAudioController(
          gateway: gateway,
          sessionBridge: session,
        );
        final appController = AppController(
          audioController: audioController,
          liveSource: liveSource,
          routeMonitor: AudioRouteMonitor(probe: routeProbe),
        );

        await appController.start();
        // Initially in Bench mode -> zero sensor listeners.
        expect(sensorAdapter.accelController.hasListener, isFalse);
        expect(sensorAdapter.gyroController.hasListener, isFalse);
        expect(sensorAdapter.gpsController.hasListener, isFalse);

        // Switch Bench -> Live -> Bench -> Live -> Bench repeatedly.
        await appController.setMode(TelemetrySourceKind.live);
        expect(sensorAdapter.accelController.hasListener, isTrue);
        expect(sensorAdapter.gyroController.hasListener, isTrue);
        expect(sensorAdapter.gpsController.hasListener, isTrue);

        await appController.setMode(TelemetrySourceKind.bench);
        expect(sensorAdapter.accelController.hasListener, isFalse);
        expect(sensorAdapter.gyroController.hasListener, isFalse);
        expect(sensorAdapter.gpsController.hasListener, isFalse);

        await appController.setMode(TelemetrySourceKind.live);
        expect(sensorAdapter.accelController.hasListener, isTrue);

        await appController.dispose();
        expect(sensorAdapter.accelController.hasListener, isFalse);
        expect(sensorAdapter.gyroController.hasListener, isFalse);
        expect(sensorAdapter.gpsController.hasListener, isFalse);

        await sensorAdapter.dispose();
        await session.dispose();
      },
    );

    test(
      'DeviceSensorPlatformAdapter ignores Android placeholder speed 0.0 when hasSpeed is false',
      () async {
        final previous = GeolocatorPlatform.instance;
        GeolocatorPlatform.instance = _FakeGeolocatorPlatform(<Position>[
          Position(
            longitude: 0.0,
            latitude: 0.0,
            timestamp: DateTime.fromMillisecondsSinceEpoch(1000, isUtc: true),
            accuracy: 6.0,
            altitude: 0.0,
            altitudeAccuracy: 0.0,
            heading: 0.0,
            headingAccuracy: 0.0,
            speed: 0.0,
            speedAccuracy: 0.0,
            hasAccuracy: true,
            hasSpeed: false,
            hasSpeedAccuracy: false,
          ),
        ]);
        addTearDown(() => GeolocatorPlatform.instance = previous);

        final adapter = DeviceSensorPlatformAdapter();
        final fix = await adapter.gpsFixStream().first;
        expect(fix.hasSpeed, isFalse);

        final filter = SpeedFusionFilter();
        filter.updateGps(
          speedMps: 25.0,
          hasSpeed: true,
          horizontalAccuracyM: 5.0,
        );
        filter.updateGps(
          speedMps: fix.speedMps,
          hasSpeed: fix.hasSpeed,
          speedAccuracyMps: fix.speedAccuracyMps,
          hasSpeedAccuracy: fix.hasSpeedAccuracy,
          horizontalAccuracyM: fix.horizontalAccuracyM,
          hasHorizontalAccuracy: fix.hasHorizontalAccuracy,
        );
        expect(filter.speedMps, closeTo(25.0, 1e-6));
      },
    );

    test(
      'batched and non-uniform sensor timestamps drive dt accurately even with frozen arrival clock',
      () async {
        final adapter = FakeSensorPlatformAdapter(
          locationAccess: LocationAccessResult.denied,
        );
        // Freeze wall-clock arrival time at 1_000_000 us to simulate a platform
        // channel delivering buffered IMU samples in one burst.
        final source = LiveSensorTelemetrySource(
          adapter: adapter,
          calibrationDuration: const Duration(milliseconds: 20),
          clockMicros: () => 1000000,
        );
        await source.start();

        // Non-uniform hardware sample intervals summing to 250 ms (5, 15, 8, 12 ms).
        const deltasUs = <int>[5000, 15000, 8000, 12000];
        var sensorTimeUs = 5000000;
        for (var i = 0; i < 25; i++) {
          sensorTimeUs += deltasUs[i % deltasUs.length];
          adapter.accelController.add(
            ImuSample(
              vector: const Vec3(0.0, 9.81, -4.0),
              timestamp: DateTime.fromMicrosecondsSinceEpoch(
                sensorTimeUs,
                isUtc: true,
              ),
            ),
          );
        }
        await Future<void>.delayed(Duration.zero);

        final frame = source.readLatest();
        expect(frame.speedMps, greaterThan(0.55));
        expect(frame.forwardAccelMps2, greaterThan(2.5));

        await source.dispose();
        await adapter.dispose();
      },
    );

    test(
      'keeps IMU boot-time timestamps and GPS UTC timestamps in separate clock domains during speed fusion and yaw refinement',
      () async {
        final adapter = FakeSensorPlatformAdapter(
          locationAccess: LocationAccessResult.granted,
        );
        var wallMicros = 0;
        final source = LiveSensorTelemetrySource(
          adapter: adapter,
          calibrationDuration: const Duration(milliseconds: 20),
          clockMicros: () => wallMicros,
        );
        await source.start();

        // IMU runs on boot-relative timestamps (~100 s since 1970 epoch),
        // while GPS reports 2026 UTC timestamps (~1.7965e9 s — 56-year offset!).
        var imuBootUs = 100 * 1000000;
        const gpsUtcBaseUs = 1796500000 * 1000000;

        // 1) Calibrate upright stationary mount.
        final calFuture = source.calibrate();
        for (var i = 0; i < 20; i++) {
          imuBootUs += 10000;
          wallMicros += 10000;
          adapter.accelController.add(
            ImuSample(
              vector: const Vec3(0.0, 9.80665, 0.0),
              timestamp: DateTime.fromMicrosecondsSinceEpoch(
                imuBootUs,
                isUtc: true,
              ),
            ),
          );
        }
        await calFuture;
        expect(source.activeCalibration.isForwardRefined, isFalse);

        // 2) Send initial GPS fix at t = 0 (UTC 2026) with speed = 0 m/s.
        adapter.gpsController.add(
          GpsFix(
            speedMps: 0.0,
            hasSpeed: true,
            speedAccuracyMps: 0.4,
            hasSpeedAccuracy: true,
            horizontalAccuracyM: 5.0,
            hasHorizontalAccuracy: true,
            timestamp: DateTime.fromMicrosecondsSinceEpoch(
              gpsUtcBaseUs,
              isUtc: true,
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // 3) Straight acceleration for 1.5 s at +4.0 m/s^2 along a 30-deg yawed car forward.
        const yawRad = 30.0 * math.pi / 180.0;
        final trueCarForward = Vec3(math.sin(yawRad), 0.0, -math.cos(yawRad));
        for (var i = 0; i < 75; i++) {
          imuBootUs += 20000;
          wallMicros += 20000;
          adapter.accelController.add(
            ImuSample(
              vector: const Vec3(0.0, 9.80665, 0.0) + trueCarForward * 4.0,
              timestamp: DateTime.fromMicrosecondsSinceEpoch(
                imuBootUs,
                isUtc: true,
              ),
            ),
          );
        }
        await Future<void>.delayed(Duration.zero);

        // 4) Second GPS fix 1.5 s later in UTC 2026 domain reporting 6.0 m/s.
        adapter.gpsController.add(
          GpsFix(
            speedMps: 6.0,
            hasSpeed: true,
            speedAccuracyMps: 0.4,
            hasSpeedAccuracy: true,
            horizontalAccuracyM: 5.0,
            hasHorizontalAccuracy: true,
            timestamp: DateTime.fromMicrosecondsSinceEpoch(
              gpsUtcBaseUs + 1500000,
              isUtc: true,
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);

        expect(source.activeCalibration.isForwardRefined, isTrue);
        expect(
          source.activeCalibration.forwardAxis.dot(trueCarForward),
          greaterThan(0.99),
        );
        expect(source.readLatest().speedMps, closeTo(6.0, 1.5));

        await source.dispose();
        await adapter.dispose();
      },
    );

    test(
      'rapid start/stop/start during delayed location permission does not leak GPS subscriptions',
      () async {
        final gate1 = Completer<LocationAccessResult>();
        final gate2 = Completer<LocationAccessResult>();
        var callIndex = 0;
        final adapter = _GatedLocationAdapter(
          onRequest: () {
            callIndex++;
            return callIndex == 1 ? gate1.future : gate2.future;
          },
        );
        final source = LiveSensorTelemetrySource(adapter: adapter);

        final s1 = source.start();
        await source.stop();
        final s2 = source.start();

        // Resolve stale first permission request after second start began.
        gate1.complete(LocationAccessResult.granted);
        await s1;
        expect(adapter.gpsSubscribeCount, 0);

        // Resolve current second permission request -> exactly 1 GPS subscription.
        gate2.complete(LocationAccessResult.granted);
        await s2;
        expect(adapter.gpsSubscribeCount, 1);

        await source.dispose();
        await adapter.dispose();
      },
    );
  });
}

class _GatedLocationAdapter extends FakeSensorPlatformAdapter {
  _GatedLocationAdapter({required this.onRequest});

  final Future<LocationAccessResult> Function() onRequest;
  int gpsSubscribeCount = 0;

  @override
  Future<LocationAccessResult> ensureLocationAccess() => onRequest();

  @override
  Stream<GpsFix> gpsFixStream() {
    gpsSubscribeCount++;
    return super.gpsFixStream();
  }
}
