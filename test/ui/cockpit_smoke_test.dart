import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/app.dart';
import 'package:voltrev/audio/engine_audio_controller.dart';
import 'package:voltrev/routing/audio_route_classifier.dart';
import 'package:voltrev/routing/audio_route_monitor.dart';
import 'package:voltrev/routing/audio_route_state.dart';
import 'package:voltrev/telemetry/live_sensor_telemetry_source.dart';
import 'package:voltrev/telemetry/obd/transport/fake_elm327_transport.dart';
import 'package:voltrev/telemetry/obd/transport/obd_device_store.dart';
import 'package:voltrev/telemetry/obd_telemetry_source.dart';
import 'package:voltrev/telemetry/vec3.dart';
import 'package:voltrev/ui/app_controller.dart';

import '../audio/engine_audio_controller_test.dart';
import '../routing/audio_route_classifier_test.dart';
import '../telemetry/speed_fusion_filter_test.dart';

void main() {
  testWidgets(
    'Cockpit HUD renders route guardrail, Bench/Live modes, calibration, presets, and mutes',
    (tester) async {
      final session = FakeAudioSessionBridge();
      final gateway = FakeAudioEngineGateway();
      final sensorAdapter = FakeSensorPlatformAdapter();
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
      final liveSource = LiveSensorTelemetrySource(
        adapter: sensorAdapter,
        calibrationDuration: const Duration(milliseconds: 20),
      );
      final audioController = EngineAudioController(
        gateway: gateway,
        sessionBridge: session,
      );
      final obdSource = ObdTelemetrySource(
        transport: FakeElm327Transport(),
        deviceStore: InMemoryObdDeviceStore(),
      );
      final appController = AppController(
        audioController: audioController,
        liveSource: liveSource,
        obdSource: obdSource,
        routeMonitor: AudioRouteMonitor(probe: routeProbe),
      );

      await tester.pumpWidget(VoltRevApp(controller: appController));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(find.text('VOLTREV'), findsOneWidget);
      expect(find.text('Wired Low-Latency Ready'), findsOneWidget);
      expect(find.text('V10 Supercar'), findsOneWidget);
      expect(find.text('V8 Muscle'), findsOneWidget);
      expect(find.text('Turbo Inline-4'), findsOneWidget);
      expect(find.text('HOLD TO REV'), findsOneWidget);

      // Live route transition to Bluetooth triggers amber warning banner.
      routeProbe.emitRoute(
        const RawRouteProbeResult(
          platform: AudioRoutePlatform.android,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'Car Bluetooth',
              androidDeviceType: AudioRouteClassifier.androidTypeBluetoothA2dp,
            ),
          ],
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Wireless / Bluetooth Latency Detected'),
        findsOneWidget,
      );

      // Tap banner opens the per-platform wired checklist bottom sheet.
      await tester.tap(find.text('Wireless / Bluetooth Latency Detected'));
      await tester.pumpAndSettle();
      expect(find.text('WIRED LOW-LATENCY CHECKLIST'), findsOneWidget);
      Navigator.of(
        tester.element(find.text('WIRED LOW-LATENCY CHECKLIST')),
      ).pop();
      await tester.pumpAndSettle();

      // Tap Latency Test click fires a one-shot play call immediately.
      final playsBeforeClick = gateway.playCount;
      await tester.tap(find.text('TAP TEST'));
      await tester.pump();
      expect(gateway.playCount, playsBeforeClick + 1);

      // Switch to LIVE mode -> 1-tap Calibrate Mount control appears & calibrates.
      await tester.tap(find.text('LIVE'));
      await tester.pump();
      expect(find.text('CALIBRATE MOUNT (STOPPED)'), findsOneWidget);

      await tester.tap(find.text('CALIBRATE MOUNT (STOPPED)'));
      await tester.pump();
      for (var i = 0; i < 20; i++) {
        sensorAdapter.accelController.add(
          ImuSample(
            vector: const Vec3(0.0, 9.81, 0.0),
            timestamp: DateTime.fromMillisecondsSinceEpoch(
              1000 + i * 10,
              isUtc: true,
            ),
          ),
        );
      }
      await tester.pump(const Duration(milliseconds: 30));
      expect(find.text('RECALIBRATE MOUNT'), findsOneWidget);

      // Switch back to BENCH and select Turbo Inline-4 -> Boost metric appears.
      await tester.tap(find.text('BENCH'));
      await tester.pump();
      await tester.tap(find.text('Turbo Inline-4'));
      await tester.pump();
      expect(find.text('BOOST'), findsOneWidget);

      // Switch to OBD mode -> OBD control card renders cleanly.
      await tester.tap(find.text('OBD'));
      await tester.pump();
      expect(find.text('SELECT USB OBD-II'), findsOneWidget);

      // Open the ALL (15) preset browser sheet -> Stock, Tuned, and Electric groups listed.
      await tester.tap(find.text('ALL (15)'));
      await tester.pumpAndSettle();
      expect(find.text('ENGINE PRESETS (15)'), findsOneWidget);
      expect(find.text('STOCK'), findsOneWidget);
      expect(find.text('TUNED'), findsOneWidget);
      expect(find.text('ELECTRIC'), findsOneWidget);
      Navigator.of(tester.element(find.text('ENGINE PRESETS (15)'))).pop();
      await tester.pumpAndSettle();

      // Toggle mute sets global volume to 0.0.
      await tester.tap(find.byIcon(Icons.volume_up_rounded));
      await tester.pump();
      expect(gateway.lastGlobalVolume, 0.0);

      // Unmount tree before disposing controller notifiers inside runAsync.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() async {
        await appController.dispose();
        await sensorAdapter.dispose();
        await session.dispose();
      });
    },
  );
}
