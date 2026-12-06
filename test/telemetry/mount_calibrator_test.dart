import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/telemetry/mount_calibrator.dart';
import 'package:voltrev/telemetry/vec3.dart';

void _expectOrthonormal(MountCalibration cal) {
  expect(cal.upAxis.length, closeTo(1.0, 1e-6));
  expect(cal.forwardAxis.length, closeTo(1.0, 1e-6));
  expect(cal.rightAxis.length, closeTo(1.0, 1e-6));
  expect(cal.upAxis.dot(cal.forwardAxis), closeTo(0.0, 1e-6));
  expect(cal.upAxis.dot(cal.rightAxis), closeTo(0.0, 1e-6));
  expect(cal.forwardAxis.dot(cal.rightAxis), closeTo(0.0, 1e-6));
}

void main() {
  const g = 9.80665;

  group('MountCalibrator', () {
    test('isolates forward accel accurately across arbitrary pitch tilts', () {
      for (final pitchDeg in <double>[0.0, 25.0, 45.0, 65.0]) {
        final rad = pitchDeg * math.pi / 180.0;
        // Phone tilted back by `pitchDeg` (top leaned toward windshield).
        // World UP in phone body coords: (0, cos, sin)
        // World FORWARD in phone body coords: (0, sin, -cos)
        final worldUp = Vec3(0.0, math.cos(rad), math.sin(rad));
        final worldForward = Vec3(0.0, math.sin(rad), -math.cos(rad));
        final restAccel = worldUp * g;

        final calibrator = MountCalibrator();
        for (var i = 0; i < 30; i++) {
          calibrator.addSample(restAccel);
        }

        final result = calibrator.finalize();
        expect(result.isSuccess, isTrue);
        final cal = result.calibration!;
        _expectOrthonormal(cal);
        expect(cal.isForwardRefined, isFalse);

        // Apply +4.0 m/s^2 forward acceleration and -5.2 m/s^2 braking.
        final accelReading = restAccel + worldForward * 4.0;
        final brakeReading = restAccel + worldForward * -5.2;

        expect(cal.projectForwardAccel(accelReading), closeTo(4.0, 1e-5));
        expect(cal.projectForwardAccel(brakeReading), closeTo(-5.2, 1e-5));
        expect(cal.projectLateralAccel(accelReading), closeTo(0.0, 1e-5));
        expect(cal.projectVerticalAccel(accelReading), closeTo(0.0, 1e-5));
      }
    });

    test('supports landscape sideways mount (90 deg roll facing driver)', () {
      // Phone rotated 90 deg CCW so -X points UP and -Z still points forward.
      final restAccel = const Vec3(-1.0, 0.0, 0.0) * g;
      final calibrator = MountCalibrator();
      for (var i = 0; i < 25; i++) {
        calibrator.addSample(restAccel);
      }

      final result = calibrator.finalize();
      expect(result.isSuccess, isTrue);
      final cal = result.calibration!;
      _expectOrthonormal(cal);

      // Car accelerates along -Z at +3.2 m/s^2.
      final reading = restAccel + const Vec3(0.0, 0.0, -3.2);
      expect(cal.projectForwardAccel(reading), closeTo(3.2, 1e-5));
    });

    test(
      'supports negative pitch tilt, 90 deg CW landscape, and combined roll+pitch mounts',
      () {
        // 1) Negative pitch tilts (top leaned toward driver): -15 deg and -35 deg.
        for (final pitchDeg in <double>[-15.0, -35.0]) {
          final rad = pitchDeg * math.pi / 180.0;
          final worldUp = Vec3(0.0, math.cos(rad), math.sin(rad));
          final worldForward = Vec3(0.0, math.sin(rad), -math.cos(rad));
          final restAccel = worldUp * g;

          final cal = MountCalibrator();
          for (var i = 0; i < 25; i++) {
            cal.addSample(restAccel);
          }
          final res = cal.finalize();
          expect(res.isSuccess, isTrue);
          _expectOrthonormal(res.calibration!);
          expect(
            res.calibration!.projectForwardAccel(
              restAccel + worldForward * 3.5,
            ),
            closeTo(3.5, 1e-5),
          );
          expect(
            res.calibration!.projectForwardAccel(
              restAccel - worldForward * 4.0,
            ),
            closeTo(-4.0, 1e-5),
          );
        }

        // 2) 90 deg CW landscape (+X points UP, -Z points forward).
        final cwRest = const Vec3(1.0, 0.0, 0.0) * g;
        final cwCal = MountCalibrator();
        for (var i = 0; i < 25; i++) {
          cwCal.addSample(cwRest);
        }
        final cwRes = cwCal.finalize();
        expect(cwRes.isSuccess, isTrue);
        _expectOrthonormal(cwRes.calibration!);
        expect(
          cwRes.calibration!.projectForwardAccel(
            cwRest + const Vec3(0.0, 0.0, -2.8),
          ),
          closeTo(2.8, 1e-5),
        );

        // 3) Combined roll (90 deg CCW landscape) + 30 deg pitch back.
        const pitchRad = 30.0 * math.pi / 180.0;
        final comboUp = Vec3(-math.cos(pitchRad), 0.0, math.sin(pitchRad));
        final comboForward = Vec3(
          -math.sin(pitchRad),
          0.0,
          -math.cos(pitchRad),
        );
        final comboRest = comboUp * g;
        final comboCal = MountCalibrator();
        for (var i = 0; i < 25; i++) {
          comboCal.addSample(comboRest);
        }
        final comboRes = comboCal.finalize();
        expect(comboRes.isSuccess, isTrue);
        _expectOrthonormal(comboRes.calibration!);
        expect(
          comboRes.calibration!.projectForwardAccel(
            comboRest + comboForward * 4.2,
          ),
          closeTo(4.2, 1e-5),
        );
        expect(
          comboRes.calibration!.projectLateralAccel(
            comboRest + comboForward * 4.2,
          ),
          closeTo(0.0, 1e-5),
        );
      },
    );

    test(
      'rejects nearly-flat face-up, face-down, and 82-deg tilted mounts',
      () {
        final flatCases = <Vec3>[
          const Vec3(0.0, 0.0, 1.0) * g, // Face-up flat on console
          const Vec3(0.0, 0.0, -1.0) * g, // Face-down flat
          Vec3(
                0.0,
                math.cos(82.0 * math.pi / 180.0),
                math.sin(82.0 * math.pi / 180.0),
              ) *
              g, // Nearly flat at 82 deg
        ];

        for (final restAccel in flatCases) {
          final calibrator = MountCalibrator();
          for (var i = 0; i < 25; i++) {
            calibrator.addSample(restAccel);
          }

          final result = calibrator.finalize();
          expect(result.isSuccess, isFalse);
          expect(result.calibration, isNull);
          expect(result.errorMessage?.toLowerCase(), contains('flat'));
        }
      },
    );

    test('rejects unstable shaky capture and insufficient samples', () {
      final tooFew = MountCalibrator();
      for (var i = 0; i < 5; i++) {
        tooFew.addSample(const Vec3(0.0, g, 0.0));
      }
      expect(tooFew.finalize().isSuccess, isFalse);

      final shaky = MountCalibrator();
      for (var i = 0; i < 30; i++) {
        final shake = i.isEven ? 1.8 : -1.8;
        shaky.addSample(Vec3(shake, g, -shake));
      }
      final shakyRes = shaky.finalize();
      expect(shakyRes.isSuccess, isFalse);
      expect(shakyRes.errorMessage, isNotNull);
    });
  });

  group('ForwardAxisRefiner', () {
    test(
      'refines 30-deg yawed dash mount on first straight GPS acceleration',
      () {
        const yawRad = 30.0 * math.pi / 180.0;
        const initialCal = MountCalibration.defaultUpright;
        // Car true forward is rotated 30 deg toward +X relative to phone -Z.
        final trueCarForward = Vec3(math.sin(yawRad), 0.0, -math.cos(yawRad));

        final refiner = ForwardAxisRefiner();
        expect(
          refiner.onGpsSpeed(
            gpsSpeedMps: 0.0,
            timestampSec: 0.0,
            currentCalibration: initialCal,
          ),
          isNull,
        );

        // Simulate 1.5 s straight acceleration at +4.0 m/s^2 (50 Hz).
        for (var i = 0; i < 75; i++) {
          refiner.addImuSample(
            rawAccel: initialCal.gravityRest + trueCarForward * 4.0,
            calibration: initialCal,
            gyroRateRadPerSec: 0.02,
          );
        }

        final refined = refiner.onGpsSpeed(
          gpsSpeedMps: 6.0,
          timestampSec: 1.5,
          currentCalibration: initialCal,
        );

        expect(refined, isNotNull);
        expect(refined!.isForwardRefined, isTrue);
        _expectOrthonormal(refined);
        expect(refined.forwardAxis.dot(trueCarForward), greaterThan(0.999));
      },
    );

    test('does not refine during cornering with high gyro yaw rate', () {
      const initialCal = MountCalibration.defaultUpright;
      final refiner = ForwardAxisRefiner();
      refiner.onGpsSpeed(
        gpsSpeedMps: 4.0,
        timestampSec: 0.0,
        currentCalibration: initialCal,
      );

      for (var i = 0; i < 50; i++) {
        refiner.addImuSample(
          rawAccel: initialCal.gravityRest + const Vec3(2.0, 0.0, -3.5),
          calibration: initialCal,
          gyroRateRadPerSec: 0.85, // Hard turn exceeds maxGyroRateRadPerSec
        );
      }

      final result = refiner.onGpsSpeed(
        gpsSpeedMps: 8.5,
        timestampSec: 1.2,
        currentCalibration: initialCal,
      );
      expect(result, isNull);
      expect(refiner.isRefined, isFalse);
    });
  });

  group('DynamicGravityTracker', () {
    test(
      'tracks slow mount roll shift on vertical/lateral only while gyro is quiet, preserves calibrated magnitude, and never alters forwardAxis',
      () {
        const cal = MountCalibration.defaultUpright;
        final tracker = DynamicGravityTracker(cal);
        final originalForward = cal.forwardAxis;

        // Phone mount shifts slowly by 18 deg roll (+X/Y plane) while driving straight.
        const rollRad = 18.0 * math.pi / 180.0;
        final shiftedGravity = Vec3(
          math.sin(rollRad) * g,
          math.cos(rollRad) * g,
          0.0,
        );

        // With active gyro (> 0.25 rad/s), gravity tracker must NOT adapt.
        for (var i = 0; i < 200; i++) {
          tracker.update(
            rawAccel: shiftedGravity,
            dtSec: 0.01,
            gyroRateRadPerSec: 0.8,
          );
        }
        expect(
          tracker.projectLateralAccel(shiftedGravity, cal).abs(),
          greaterThan(2.5),
        );

        // With quiet gyro (<= 0.25 rad/s), tracker slowly adapts over ~12 s
        // while keeping |currentGravity| locked to calibrated g.
        for (var i = 0; i < 1200; i++) {
          tracker.update(
            rawAccel: shiftedGravity,
            dtSec: 0.01,
            gyroRateRadPerSec: 0.02,
          );
        }
        expect(tracker.currentGravity.length, closeTo(g, 1e-6));
        expect(
          tracker.projectLateralAccel(shiftedGravity, cal).abs(),
          lessThan(0.35),
        );
        expect(
          tracker.projectVerticalAccel(shiftedGravity, cal).abs(),
          lessThan(0.35),
        );

        // Forward axis and forward projection remain completely unaffected.
        expect(cal.forwardAxis.x, originalForward.x);
        expect(cal.forwardAxis.y, originalForward.y);
        expect(cal.forwardAxis.z, originalForward.z);
        expect(
          cal.projectForwardAccel(shiftedGravity + const Vec3(0.0, 0.0, -3.5)),
          closeTo(3.5, 1e-5),
        );
      },
    );
  });
}
