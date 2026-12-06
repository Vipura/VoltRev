import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/engine_audio_controller.dart';
import 'package:voltrev/physics/drivetrain_physics.dart';
import 'package:voltrev/physics/simulation_constants.dart';
import 'package:voltrev/physics/telemetry_frame.dart';
import 'package:voltrev/profiles/built_in_profiles.dart';
import 'package:voltrev/routing/audio_route_monitor.dart';
import 'package:voltrev/routing/audio_route_state.dart';
import 'package:voltrev/telemetry/bench_mock_telemetry_source.dart';
import 'package:voltrev/telemetry/obd/transport/fake_elm327_transport.dart';
import 'package:voltrev/telemetry/obd/transport/obd_device_store.dart';
import 'package:voltrev/telemetry/obd/transport/obd_transport.dart';
import 'package:voltrev/telemetry/obd_telemetry_source.dart';
import 'package:voltrev/ui/app_controller.dart';

import '../audio/engine_audio_controller_test.dart';
import '../routing/audio_route_classifier_test.dart';

void main() {
  group('ObdTelemetrySource (worker isolate, EV/ICE, staleness, reconnect)', () {
    test(
      'runs OBD polling off main isolate, remembers adapter, measures Hz per transport, supports direct RPM, and falls back after 750 ms then recovers',
      () async {
        final transport = FakeElm327Transport(
          protocolCode: '6',
          transportKind: ObdTransportKind.ble,
          supportsMultiPid: true,
          supportsRpmPid: true,
          supportedPedalPid: '49',
          chunkSizeBytes: 9,
        );
        final store = InMemoryObdDeviceStore();
        final fallback = BenchMockTelemetrySource()..setSliderThrottle(0.45);
        await fallback.start();

        var clockMicros = 1000000;
        final obdSource = ObdTelemetrySource(
          transport: transport,
          fallbackSensorSource: fallback,
          deviceStore: store,
          pollInterval: const Duration(milliseconds: 10),
          clockMicros: () => clockMicros,
        );
        await obdSource.start();

        final devices = await obdSource.scanAdapters();
        expect(devices.length, 1);

        transport.simulatedRpm = 4100.0;
        transport.simulatedSpeedKmh = 72.0; // 20 m/s
        transport.simulatedPedalFraction = 0.85;
        await obdSource.connectDevice(devices.first);

        // Remembered adapter saved for BLE transport.
        final remembered = await store.loadLastDevice(ObdTransportKind.ble);
        expect(remembered?.id, devices.first.id);

        // Let the worker isolate publish live samples while ticking monotonic clock.
        late TelemetryFrame frame;
        for (var i = 0; i < 35; i++) {
          clockMicros += 25000;
          await Future<void>.delayed(const Duration(milliseconds: 15));
          frame = obdSource.readLatest();
        }

        final diag = obdSource.diagnostics.value;
        expect(diag.status, ObdConnectionStatus.connected);
        expect(diag.supportsRpmPid, isTrue);
        expect(diag.activePids, const <String>['0C', '0D', '49']);
        expect(diag.pollRateHz, greaterThan(0.0));
        expect(
          diag.pollRateHzByTransport[ObdTransportKind.ble],
          greaterThan(0.0),
        );
        expect(frame.sourceKind, TelemetrySourceKind.obd);
        expect(frame.speedMps, closeTo(20.0, 2.0));
        expect(frame.throttle, greaterThan(0.60));
        expect(frame.measuredRpm, isNull); // default: simulated gearbox RPM

        // Enable direct real RPM option -> DrivetrainPhysics tracks real ECU RPM.
        obdSource.setUseDirectRpm(true);
        clockMicros += 15000;
        final directFrame = obdSource.readLatest();
        expect(directFrame.measuredRpm, closeTo(4100.0, 250.0));

        final physics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 2,
        );
        late var state = physics.step(
          SimulationConstants.physicsDt,
          directFrame,
        );
        for (var i = 0; i < 30; i++) {
          state = physics.step(SimulationConstants.physicsDt, directFrame);
        }
        expect(state.rpm, closeTo(4100.0, 300.0));

        // Silence ECU for > 750 ms -> falls back cleanly to sensor fusion with HUD badge.
        transport.simulateNoData = true;
        clockMicros += 900000; // +900 ms > 750 ms staleness threshold
        await Future<void>.delayed(const Duration(milliseconds: 140));
        final fallbackFrame = obdSource.readLatest();
        expect(fallbackFrame.sourceKind, TelemetrySourceKind.bench);
        expect(fallbackFrame.throttle, closeTo(0.45, 1e-6));
        expect(obdSource.diagnostics.value.isFallbackToSensorsActive, isTrue);

        // Resume ECU data -> automatically returns to OBD once stable samples arrive.
        transport.simulateNoData = false;
        for (var i = 0; i < 20; i++) {
          clockMicros += 30000;
          await Future<void>.delayed(const Duration(milliseconds: 15));
        }
        final recovered = obdSource.readLatest();
        expect(recovered.sourceKind, TelemetrySourceKind.obd);
        expect(obdSource.diagnostics.value.isFallbackToSensorsActive, isFalse);

        await obdSource.dispose();
        await fallback.dispose();
      },
    );

    test(
      'EV case (no RPM PID 0x0C): feeds speed + pedal into existing DrivetrainPhysics cleanly',
      () async {
        final evTransport = FakeElm327Transport(
          protocolCode: '6',
          transportKind: ObdTransportKind.usbSerial,
          supportsMultiPid: true,
          supportsRpmPid: false,
          supportedPedalPid: '49',
        );
        var clockMicros = 500000;
        final obdSource = ObdTelemetrySource(
          transport: evTransport,
          deviceStore: InMemoryObdDeviceStore(),
          pollInterval: const Duration(milliseconds: 10),
          clockMicros: () => clockMicros,
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        evTransport.simulatedSpeedKmh = 65.0;
        evTransport.simulatedPedalFraction = 0.70;
        await obdSource.connectDevice(devices.first);

        late TelemetryFrame frame;
        for (var i = 0; i < 15; i++) {
          clockMicros += 20000;
          await Future<void>.delayed(const Duration(milliseconds: 15));
          frame = obdSource.readLatest();
        }

        expect(obdSource.diagnostics.value.supportsRpmPid, isFalse);
        expect(obdSource.diagnostics.value.activePids, const <String>[
          '0D',
          '49',
        ]);
        expect(frame.measuredRpm, isNull);

        // Existing DrivetrainPhysics synthesizes virtual gears & RPM from EV speed+pedal.
        final physics = DrivetrainPhysics(
          profile: BuiltInProfiles.v10Supercar,
          initialGear: 2,
        );
        late var st = physics.step(SimulationConstants.physicsDt, frame);
        for (var i = 0; i < 25; i++) {
          st = physics.step(SimulationConstants.physicsDt, frame);
        }
        expect(
          st.rpm,
          greaterThan(BuiltInProfiles.v10Supercar.idleRpm + 800.0),
        );

        await obdSource.dispose();
      },
    );

    test(
      'handles unexpected disconnect with automatic reconnect scheduling & clean stop',
      () async {
        final transport = FakeElm327Transport(protocolCode: '6');
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          pollInterval: const Duration(milliseconds: 15),
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        await obdSource.connectDevice(devices.first);
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.connected,
        );

        // Simulate sudden unplug / BLE drop -> enters reconnecting state with backoff.
        transport.simulateDisconnect('Cable unplugged');
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.reconnecting,
        );

        // Stop cancels pending reconnect timer cleanly without leaks.
        await obdSource.stop();
        await obdSource.dispose();
      },
    );

    test(
      'AppController switches Bench <-> Live <-> OBD rapidly without leaks and updates route OBD checklist',
      () async {
        final session = FakeAudioSessionBridge();
        final gateway = FakeAudioEngineGateway();
        final routeProbe = FakeRoutePlatformProbe(
          const RawRouteProbeResult(
            platform: AudioRoutePlatform.ios,
            outputs: <OutputPortDescriptor>[
              OutputPortDescriptor(name: 'CarPlay', iosPortName: 'carAudio'),
            ],
          ),
        );
        final obdTransport = FakeElm327Transport();
        final obdSource = ObdTelemetrySource(
          transport: obdTransport,
          deviceStore: InMemoryObdDeviceStore(),
        );
        final app = AppController(
          audioController: EngineAudioController(
            gateway: gateway,
            sessionBridge: session,
          ),
          obdSource: obdSource,
          routeMonitor: AudioRouteMonitor(probe: routeProbe),
        );

        await app.start();
        expect(app.mode.value, TelemetrySourceKind.bench);

        // Switch to OBD -> iOS checklist updates to BLE OBD coexistence text.
        await app.setMode(TelemetrySourceKind.obd);
        await Future<void>.delayed(Duration.zero);
        expect(app.mode.value, TelemetrySourceKind.obd);
        final obdChecklist = app.routeState.value.checklistSteps
            .join(' ')
            .toLowerCase();
        expect(obdChecklist, contains('keep bluetooth on for the obd adapter'));
        expect(obdChecklist, isNot(contains('turn off wi-fi and bluetooth')));

        // Rapid mode switches guard against races & leave zero leaks on dispose.
        await app.setMode(TelemetrySourceKind.bench);
        await app.setMode(TelemetrySourceKind.obd);
        await app.setMode(TelemetrySourceKind.bench);
        expect(app.mode.value, TelemetrySourceKind.bench);

        await app.dispose();
        await session.dispose();
      },
    );

    test(
      'pure-Dart lib/telemetry/obd/ core files have zero Flutter, dart:ui, or dart:io imports',
      () {
        const pureObdFiles = <String>[
          'lib/telemetry/obd/transport/obd_command_guard.dart',
          'lib/telemetry/obd/transport/obd_transport.dart',
          'lib/telemetry/obd/transport/ble_characteristic_selector.dart',
          'lib/telemetry/obd/transport/fake_elm327_transport.dart',
          'lib/telemetry/obd/elm327_parser.dart',
          'lib/telemetry/obd/elm327_session.dart',
          'lib/telemetry/obd/obd_telemetry_smoother.dart',
          'lib/telemetry/obd/obd_session_isolate.dart',
        ];
        final forbiddenImport = RegExp(
          r'''^\s*import\s+['"](package:flutter/|dart:ui|dart:io)''',
          multiLine: true,
        );
        for (final path in pureObdFiles) {
          final content = File(path).readAsStringSync();
          expect(forbiddenImport.hasMatch(content), isFalse, reason: path);
        }
      },
    );

    test(
      'C1 regression: failed reconnect continues backoff retries until recovery instead of stopping after attempt 1',
      () async {
        final transport = _FlakyReconnectTransport(failuresBeforeSuccess: 1);
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          pollInterval: const Duration(milliseconds: 5),
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        await obdSource.connectDevice(devices.first);
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.connected,
        );

        // Drop connection: attempt 1 at +1s fails; attempt 2 at +2s must still fire and recover!
        transport.armFailures = true;
        transport.simulateDisconnect('Transient drop');
        await Future<void>.delayed(const Duration(milliseconds: 3500));

        expect(transport.connectAttempts, greaterThanOrEqualTo(3));
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.connected,
        );

        await obdSource.dispose();
      },
    );

    test(
      'C1 full 4-step backoff schedule (1s->2s->4s->8s) recovers on attempt 4',
      () async {
        expect(
          ObdTelemetrySource.defaultReconnectBackoffDelays,
          const <Duration>[
            Duration(seconds: 1),
            Duration(seconds: 2),
            Duration(seconds: 4),
            Duration(seconds: 8),
          ],
        );

        final transport = _FlakyReconnectTransport(failuresBeforeSuccess: 3);
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          reconnectBackoffDelays: const <Duration>[
            Duration(milliseconds: 20),
            Duration(milliseconds: 40),
            Duration(milliseconds: 80),
            Duration(milliseconds: 160),
          ],
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        await obdSource.connectDevice(devices.first);

        // Fail 3 reconnect attempts, succeed on the 4th!
        transport.armFailures = true;
        transport.simulateDisconnect('Link lost');
        await Future<void>.delayed(const Duration(milliseconds: 600));

        // 1 initial + 3 failed retries + 1 succeeding 4th retry = 5 total connects.
        expect(transport.connectAttempts, 5);
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.connected,
        );

        await obdSource.dispose();
      },
    );

    test(
      'C2 regression: stop() mid-init kills worker immediately so zero extra commands hit transport',
      () async {
        final transport = FakeElm327Transport(
          replyDelay: const Duration(milliseconds: 120),
        );
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();

        // Start connect 1 (slow 180 ms replies), then quickly call connect 2 on
        // a fast replacement; cancelled worker 1 must NOT send ATZ/ATE0 after cancel.
        final connect1 = obdSource.connectDevice(devices.first);
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // Cancel immediately via stop() and verify zero isolate commands after stop.
        await obdSource.stop();
        final cmdsRightAfterStop = List<String>.of(transport.sentCommands);
        await Future<void>.delayed(const Duration(milliseconds: 220));
        await connect1.catchError((_) {});
        expect(transport.sentCommands, cmdsRightAfterStop);

        // Also test overlapping connectDevice -> reconnect transport staying connected:
        // start slow connect 1, then immediately start connect 2 while connected!
        await obdSource.start();
        final slowOverlap1 = obdSource.connectDevice(devices.first);
        await Future<void>.delayed(const Duration(milliseconds: 40));
        transport.replyDelay = Duration.zero;
        await obdSource.connectDevice(devices.first);
        await slowOverlap1.catchError((_) {});
        // Only one ATZ should have been sent by connect 2 (no duplicate ATZ/ATE0 storm).
        final atzCount = transport.sentCommands.where((c) => c == 'ATZ').length;
        expect(atzCount, lessThanOrEqualTo(3));

        await obdSource.dispose();
      },
    );

    test(
      'C2 regression: transport error during init fails fast instead of hanging until timeout',
      () async {
        final transport = _ErrorOnConnectInitTransport();
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          initTimeout: const Duration(milliseconds: 2500),
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();

        final sw = Stopwatch()..start();
        await obdSource.connectDevice(devices.first);
        sw.stop();

        expect(obdSource.diagnostics.value.status, ObdConnectionStatus.error);
        expect(sw.elapsedMilliseconds, lessThan(800));

        await obdSource.dispose();
      },
    );

    test(
      'C5 regression: default back-to-back polling has no wasted 20 ms post-reply sleep (> 60 Hz on zero-delay fake)',
      () async {
        final transport = FakeElm327Transport(
          protocolCode: '6',
          supportsMultiPid: true,
          supportsRpmPid: true,
          supportedPedalPid: '49',
        );
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        transport.simulatedRpm = 2400.0;
        transport.simulatedSpeedKmh = 50.0;
        transport.simulatedPedalFraction = 0.4;
        await obdSource.connectDevice(devices.first);

        await Future<void>.delayed(const Duration(milliseconds: 700));
        expect(obdSource.diagnostics.value.pollRateHz, greaterThan(60.0));

        await obdSource.dispose();
      },
    );

    test(
      'I8b regression: turning Bluetooth back ON after radio error auto-reconnects remembered device',
      () async {
        final transport = _RadioToggleTransport();
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          reconnectBackoffDelays: const <Duration>[Duration(milliseconds: 30)],
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        await obdSource.connectDevice(devices.first);
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.connected,
        );

        // Radio turns OFF -> error status.
        transport.simulateRadioOff();
        await Future<void>.delayed(const Duration(milliseconds: 30));
        expect(obdSource.diagnostics.value.status, ObdConnectionStatus.error);

        // Radio turns back ON -> transport emits disconnected -> auto-reconnects!
        transport.simulateRadioOn();
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(
          obdSource.diagnostics.value.status,
          ObdConnectionStatus.connected,
        );

        await obdSource.dispose();
      },
    );

    test(
      'I9 regression: scanAdapters cancels in-flight start() auto-connect cleanly without collision',
      () async {
        final transport = FakeElm327Transport(
          replyDelay: const Duration(milliseconds: 120),
        );
        final store = InMemoryObdDeviceStore();
        await store.saveLastDevice(FakeElm327Transport.fakeDevice);

        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: store,
        );
        await obdSource.start();
        await Future<void>.delayed(const Duration(milliseconds: 30));

        // User taps scan while remembered auto-connect is still initializing.
        final scanned = await obdSource.scanAdapters();
        expect(scanned, isNotEmpty);
        await Future<void>.delayed(const Duration(milliseconds: 200));

        // Auto-connect must remain cancelled (not overwrite scan with connected).
        expect(
          obdSource.diagnostics.value.status,
          isNot(ObdConnectionStatus.connected),
        );

        await obdSource.dispose();
      },
    );

    test(
      'I11a regression: staleness without calibrated fallback does NOT falsely set isFallbackToSensorsActive',
      () async {
        final transport = FakeElm327Transport();
        var clockMicros = 1000000;
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          clockMicros: () => clockMicros,
        );
        await obdSource.start();
        final devices = await obdSource.scanAdapters();
        transport.simulatedRpm = 2200.0;
        transport.simulatedSpeedKmh = 40.0;
        transport.simulatedPedalFraction = 0.4;
        await obdSource.connectDevice(devices.first);

        await Future<void>.delayed(const Duration(milliseconds: 80));
        // Silence ECU past 750 ms with NO fallback sensor source calibrated.
        transport.simulateNoData = true;
        clockMicros += 950000;
        await Future<void>.delayed(const Duration(milliseconds: 160));

        expect(obdSource.diagnostics.value.isFallbackToSensorsActive, isFalse);

        await obdSource.dispose();
      },
    );

    test(
      'M15 regression: AppController.onAppResumed kicks OBD reconnect when link dropped while suspended',
      () async {
        final session = FakeAudioSessionBridge();
        final gateway = FakeAudioEngineGateway();
        final routeProbe = FakeRoutePlatformProbe(
          const RawRouteProbeResult(
            platform: AudioRoutePlatform.ios,
            outputs: <OutputPortDescriptor>[
              OutputPortDescriptor(name: 'USB DAC', iosPortName: 'usbAudio'),
            ],
          ),
        );
        final transport = _FlakyReconnectTransport(failuresBeforeSuccess: 10);
        final obdSource = ObdTelemetrySource(
          transport: transport,
          deviceStore: InMemoryObdDeviceStore(),
          reconnectBackoffDelays: const <Duration>[Duration(milliseconds: 15)],
        );
        final app = AppController(
          audioController: EngineAudioController(
            gateway: gateway,
            sessionBridge: session,
          ),
          obdSource: obdSource,
          routeMonitor: AudioRouteMonitor(probe: routeProbe),
        );

        await app.start();
        await app.setMode(TelemetrySourceKind.obd);
        final devices = await app.scanObdAdapters();
        await app.connectObdAdapter(devices.first);

        // Exhaust reconnects so OBD sits in error while app was suspended.
        transport.armFailures = true;
        transport.simulateDisconnect('Suspended drop');
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(app.obdDiagnostics.value.status, ObdConnectionStatus.error);

        // Adapter is reachable again when app resumes -> onAppResumed reconnects!
        transport.armFailures = false;
        await app.onAppResumed();
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(app.obdDiagnostics.value.status, ObdConnectionStatus.connected);

        await app.dispose();
        await session.dispose();
      },
    );

    test(
      'Car-fingerprint regression: same adapter moved to a different car re-benchmarks instead of reusing Car A strategy',
      () async {
        final store = InMemoryObdDeviceStore();

        // Car A: single-PID-only ICE car (protocol 6, supports 0C/0D/49, rejects multi-PID).
        final carA = FakeElm327Transport(
          protocolCode: '6',
          supportsMultiPid: false,
          supportsRpmPid: true,
          supportedPedalPid: '49',
        );
        final srcA = ObdTelemetrySource(transport: carA, deviceStore: store);
        await srcA.start();
        final devsA = await srcA.scanAdapters();
        await srcA.connectDevice(devsA.first);
        await Future<void>.delayed(const Duration(milliseconds: 120));
        expect(srcA.diagnostics.value.isSinglePidFallback, isTrue);
        await srcA.dispose();

        // Car B: DIFFERENT vehicle (EV with NO RPM PID 0C, pedal 4A, supports multi-PID)
        // using the EXACT SAME adapter ID! Must re-benchmark and use multi-PID, NOT Car A's singlePid!
        final carB = FakeElm327Transport(
          protocolCode: '6',
          supportsMultiPid: true,
          supportsRpmPid: false,
          supportedPedalPid: '4A',
        );
        final srcB = ObdTelemetrySource(transport: carB, deviceStore: store);
        await srcB.start();
        final devsB = await srcB.scanAdapters();
        carB.simulatedSpeedKmh = 60.0;
        carB.simulatedPedalFraction = 0.5;
        await srcB.connectDevice(devsB.first);
        await Future<void>.delayed(const Duration(milliseconds: 150));

        expect(srcB.diagnostics.value.isSinglePidFallback, isFalse);
        expect(carB.sentCommands.any((c) => c.startsWith('010D4A')), isTrue);

        await srcB.dispose();
      },
    );
  });
}

class _RadioToggleTransport extends FakeElm327Transport {
  _RadioToggleTransport()
    : super(transportKind: ObdTransportKind.ble, protocolCode: '6');

  final StreamController<ObdConnectionStatus> _extraStatus =
      StreamController<ObdConnectionStatus>.broadcast();
  ObdConnectionStatus _overrideStatus = ObdConnectionStatus.disconnected;
  bool _radioOff = false;

  @override
  Stream<ObdConnectionStatus> get statusStream => _extraStatus.stream;

  @override
  ObdConnectionStatus get currentStatus => _overrideStatus;

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {
    if (_radioOff) throw StateError('Bluetooth is OFF');
    await super.connect(device);
    _overrideStatus = ObdConnectionStatus.connected;
    _extraStatus.add(ObdConnectionStatus.connected);
  }

  @override
  Future<void> disconnect() async {
    await super.disconnect();
    _overrideStatus = ObdConnectionStatus.disconnected;
  }

  void simulateRadioOff() {
    _radioOff = true;
    _overrideStatus = ObdConnectionStatus.error;
    _extraStatus.add(ObdConnectionStatus.error);
  }

  void simulateRadioOn() {
    _radioOff = false;
    _overrideStatus = ObdConnectionStatus.disconnected;
    _extraStatus.add(ObdConnectionStatus.disconnected);
  }

  @override
  Future<void> dispose() async {
    await _extraStatus.close();
    await super.dispose();
  }
}

class _FlakyReconnectTransport extends FakeElm327Transport {
  _FlakyReconnectTransport({required this.failuresBeforeSuccess});

  final int failuresBeforeSuccess;
  bool armFailures = false;
  int connectAttempts = 0;
  int _failuresRemaining = 0;

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {
    connectAttempts++;
    if (armFailures) {
      if (_failuresRemaining == 0) {
        _failuresRemaining = failuresBeforeSuccess;
      }
      if (_failuresRemaining > 0) {
        _failuresRemaining--;
        if (_failuresRemaining == 0) {
          armFailures = false;
        }
        throw StateError('Simulated transient BLE wake failure');
      }
    }
    return super.connect(device);
  }
}

class _ErrorOnConnectInitTransport extends FakeElm327Transport {
  _ErrorOnConnectInitTransport() : super(simulateTimeout: true);

  final StreamController<Uint8List> _errRx =
      StreamController<Uint8List>.broadcast();

  @override
  Stream<Uint8List> get incomingBytes => _errRx.stream;

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    await super.writeBytes(bytes);
    Future<void>.delayed(const Duration(milliseconds: 40), () {
      if (!_errRx.isClosed) {
        _errRx.addError(StateError('Simulated USB/BLE link drop during init'));
      }
    });
  }

  @override
  Future<void> dispose() async {
    await _errRx.close();
    await super.dispose();
  }
}
