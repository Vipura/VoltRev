import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/telemetry/obd/transport/ble_obd_transport.dart';
import 'package:voltrev/telemetry/obd/transport/obd_command_guard.dart';
import 'package:voltrev/telemetry/obd/transport/obd_transport.dart';

class _FakeCharacteristic extends Fake implements Characteristic {
  _FakeCharacteristic({
    required this.id,
    required this.isWritableWithResponse,
    required this.isWritableWithoutResponse,
    required this.isNotifiable,
    required this.isIndicatable,
    required this.onSubscribeListen,
    required this.onSubscribeCancel,
    required this.onWrite,
  });

  @override
  final Uuid id;

  @override
  final bool isWritableWithResponse;

  @override
  final bool isWritableWithoutResponse;

  @override
  final bool isNotifiable;

  @override
  final bool isIndicatable;

  final void Function() onSubscribeListen;
  final void Function() onSubscribeCancel;
  final void Function(List<int> value, bool withResponse) onWrite;

  final StreamController<List<int>> _controller =
      StreamController<List<int>>.broadcast();

  @override
  Stream<List<int>> subscribe() {
    onSubscribeListen();
    late StreamController<List<int>> proxy;
    StreamSubscription<List<int>>? sub;
    proxy = StreamController<List<int>>(
      onListen: () {
        sub = _controller.stream.listen(proxy.add, onError: proxy.addError);
      },
      onCancel: () {
        onSubscribeCancel();
        return sub?.cancel();
      },
    );
    return proxy.stream;
  }

  @override
  Future<void> write(List<int> value, {bool withResponse = true}) async {
    onWrite(value, withResponse);
  }

  Future<void> close() => _controller.close();
}

class _FakeService extends Fake implements Service {
  _FakeService({required this.id, required this.characteristics});

  @override
  final Uuid id;

  @override
  final List<Characteristic> characteristics;
}

class _FakeReactiveBle extends Fake implements FlutterReactiveBle {
  BleStatus _status = BleStatus.ready;
  final StreamController<BleStatus> statusController =
      StreamController<BleStatus>.broadcast();

  int activeScanListeners = 0;
  int activeConnectionListeners = 0;
  int activeNotifyListeners = 0;
  bool throwIfScanWhileUnknown = false;
  final List<({List<int> bytes, bool withResponse})> writes =
      <({List<int> bytes, bool withResponse})>[];

  late final _FakeCharacteristic rxChar = _FakeCharacteristic(
    id: Uuid.parse('0000fff1-0000-1000-8000-00805f9b34fb'),
    isWritableWithResponse: false,
    isWritableWithoutResponse: false,
    isNotifiable: true,
    isIndicatable: false,
    onSubscribeListen: () => activeNotifyListeners++,
    onSubscribeCancel: () => activeNotifyListeners--,
    onWrite: (_, _) {},
  );

  late final _FakeCharacteristic txChar = _FakeCharacteristic(
    id: Uuid.parse('0000fff2-0000-1000-8000-00805f9b34fb'),
    isWritableWithResponse: true,
    isWritableWithoutResponse: true,
    isNotifiable: false,
    isIndicatable: false,
    onSubscribeListen: () {},
    onSubscribeCancel: () {},
    onWrite: (v, withResp) => writes.add((bytes: v, withResponse: withResp)),
  );

  void emitStatus(BleStatus next) {
    _status = next;
    statusController.add(next);
  }

  @override
  BleStatus get status => _status;

  @override
  Stream<BleStatus> get statusStream => statusController.stream;

  @override
  Stream<DiscoveredDevice> scanForDevices({
    required List<Uuid> withServices,
    ScanMode scanMode = ScanMode.balanced,
    bool requireLocationServicesEnabled = true,
  }) {
    if (throwIfScanWhileUnknown && _status == BleStatus.unknown) {
      return Stream<DiscoveredDevice>.error(
        StateError('CoreBluetooth not ready yet (BleStatus.unknown)'),
      );
    }
    late StreamController<DiscoveredDevice> ctrl;
    ctrl = StreamController<DiscoveredDevice>(
      onListen: () {
        activeScanListeners++;
        scheduleMicrotask(() {
          if (!ctrl.isClosed) {
            ctrl.add(
              DiscoveredDevice(
                id: 'BLE-OBD-1',
                name: 'Veepeak BLE+',
                serviceData: const <Uuid, Uint8List>{},
                manufacturerData: Uint8List(0),
                rssi: -50,
                serviceUuids: <Uuid>[
                  Uuid.parse('0000fff0-0000-1000-8000-00805f9b34fb'),
                ],
              ),
            );
          }
        });
      },
      onCancel: () {
        activeScanListeners--;
      },
    );
    return ctrl.stream;
  }

  @override
  Stream<ConnectionStateUpdate> connectToDevice({
    required String id,
    Map<Uuid, List<Uuid>>? servicesWithCharacteristicsToDiscover,
    Duration? connectionTimeout,
  }) {
    late StreamController<ConnectionStateUpdate> ctrl;
    ctrl = StreamController<ConnectionStateUpdate>(
      onListen: () {
        activeConnectionListeners++;
        scheduleMicrotask(() {
          if (!ctrl.isClosed) {
            ctrl.add(
              ConnectionStateUpdate(
                deviceId: id,
                connectionState: DeviceConnectionState.connected,
                failure: null,
              ),
            );
          }
        });
      },
      onCancel: () {
        activeConnectionListeners--;
      },
    );
    return ctrl.stream;
  }

  @override
  Future<int> requestMtu({required String deviceId, required int mtu}) async =>
      23;

  @override
  Future<void> discoverAllServices(String deviceId) async {}

  @override
  Future<List<Service>> getDiscoveredServices(String deviceId) async =>
      <Service>[
        _FakeService(
          id: Uuid.parse('0000fff0-0000-1000-8000-00805f9b34fb'),
          characteristics: <Characteristic>[rxChar, txChar],
        ),
      ];

  Future<void> close() async {
    await statusController.close();
    await rxChar.close();
    await txChar.close();
  }
}

void main() {
  group('BleObdTransport lifecycle & guard', () {
    test(
      'C3 regression: poweredOff mid-session cancels active BLE connection and notify subscriptions',
      () async {
        final fakeBle = _FakeReactiveBle();
        final transport = BleObdTransport(ble: fakeBle);
        const device = ObdDeviceDescriptor(
          id: 'BLE-OBD-1',
          name: 'Veepeak BLE+',
          transportKind: ObdTransportKind.ble,
        );

        await transport.connect(device);
        expect(fakeBle.activeConnectionListeners, 1);
        expect(fakeBle.activeNotifyListeners, 1);

        // Radio powered OFF mid-session must close subscriptions immediately.
        fakeBle.emitStatus(BleStatus.poweredOff);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(transport.currentStatus, ObdConnectionStatus.error);
        expect(fakeBle.activeConnectionListeners, 0);
        expect(fakeBle.activeNotifyListeners, 0);

        await transport.dispose();
        await fakeBle.close();
      },
    );

    test(
      'C3 regression: overlapping scanDevices calls do not let scan 1 timer cancel scan 2',
      () async {
        final fakeBle = _FakeReactiveBle();
        final transport = BleObdTransport(ble: fakeBle);

        final scan1 = transport.scanDevices(
          timeout: const Duration(milliseconds: 50),
        );
        await Future<void>.delayed(const Duration(milliseconds: 10));
        final scan2 = transport.scanDevices(
          timeout: const Duration(milliseconds: 150),
        );

        // Wait past scan1's 50 ms timeout while scan2 (150 ms) is still running.
        await Future<void>.delayed(const Duration(milliseconds: 70));
        expect(fakeBle.activeScanListeners, 1);

        final results = await Future.wait(<Future<List<ObdDeviceDescriptor>>>[
          scan1,
          scan2,
        ]);
        expect(results[1], isNotEmpty);
        expect(fakeBle.activeScanListeners, 0);

        await transport.dispose();
        await fakeBle.close();
      },
    );

    test(
      'GuardedObdTransport(BleObdTransport) rejects forbidden commands before tx.write()',
      () async {
        final fakeBle = _FakeReactiveBle();
        final guarded = GuardedObdTransport(BleObdTransport(ble: fakeBle));
        await guarded.connect(
          const ObdDeviceDescriptor(
            id: 'BLE-OBD-1',
            name: 'Veepeak BLE+',
            transportKind: ObdTransportKind.ble,
          ),
        );

        await expectLater(
          () => guarded.sendCommand('04'),
          throwsA(isA<ObdCommandNotAllowedException>()),
        );
        await expectLater(
          () => guarded.sendCommand('ATSH7E0'),
          throwsA(isA<ObdCommandNotAllowedException>()),
        );
        expect(fakeBle.writes, isEmpty);

        await guarded.sendCommand('010D491');
        expect(fakeBle.writes.length, 1);
        expect(fakeBle.writes.first.withResponse, isFalse);

        await guarded.dispose();
        await fakeBle.close();
      },
    );

    test(
      'I8a regression: scanDevices waits for BleStatus.unknown to settle to ready on iOS cold start',
      () async {
        final fakeBle = _FakeReactiveBle()
          .._status = BleStatus.unknown
          ..throwIfScanWhileUnknown = true;
        final transport = BleObdTransport(ble: fakeBle);

        Future<void>.delayed(const Duration(milliseconds: 50), () {
          fakeBle.emitStatus(BleStatus.ready);
        });

        final devices = await transport.scanDevices(
          timeout: const Duration(milliseconds: 120),
        );
        expect(devices, isNotEmpty);
        expect(devices.first.name, 'Veepeak BLE+');

        await transport.dispose();
        await fakeBle.close();
      },
    );

    test(
      'denies scan and connect cleanly when Android BLE runtime permissions are refused',
      () async {
        final fakeBle = _FakeReactiveBle();
        final transport = BleObdTransport(
          ble: fakeBle,
          ensurePermissions: () async => false,
        );

        final found = await transport.scanDevices(
          timeout: const Duration(milliseconds: 50),
        );
        expect(found, isEmpty);
        expect(transport.currentStatus, ObdConnectionStatus.error);
        expect(transport.lastError, contains('Bluetooth permission denied'));

        await expectLater(
          () => transport.connect(
            const ObdDeviceDescriptor(
              id: 'BLE-OBD-1',
              name: 'Veepeak BLE+',
              transportKind: ObdTransportKind.ble,
            ),
          ),
          throwsA(isA<StateError>()),
        );
        expect(fakeBle.activeConnectionListeners, 0);

        await transport.dispose();
        await fakeBle.close();
      },
    );
  });
}
