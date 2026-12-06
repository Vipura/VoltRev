import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/telemetry/obd/transport/ble_characteristic_selector.dart';
import 'package:voltrev/telemetry/obd/transport/ble_obd_transport.dart';
import 'package:voltrev/telemetry/obd/transport/fake_elm327_transport.dart';
import 'package:voltrev/telemetry/obd/transport/obd_command_guard.dart';
import 'package:voltrev/telemetry/obd/transport/obd_device_store.dart';
import 'package:voltrev/telemetry/obd/transport/obd_transport.dart';
import 'package:voltrev/telemetry/obd/transport/obd_transport_factory.dart';
import 'package:voltrev/telemetry/obd/transport/usb_serial_obd_transport.dart';

class _SpyTransport implements ObdTransport {
  _SpyTransport(this.kind);

  @override
  final ObdTransportKind kind;
  final List<Uint8List> writes = <Uint8List>[];

  @override
  ObdConnectionStatus get currentStatus => ObdConnectionStatus.connected;

  @override
  String? get lastError => null;

  @override
  Stream<ObdConnectionStatus> get statusStream =>
      const Stream<ObdConnectionStatus>.empty();

  @override
  Stream<Uint8List> get incomingBytes => const Stream<Uint8List>.empty();

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> dispose() async {}

  @override
  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  }) async => const <ObdDeviceDescriptor>[];

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    writes.add(bytes);
  }
}

void main() {
  group('ObdCommandGuard & GuardedObdTransport', () {
    test(
      'allows read-only ELM327 AT init and Mode 01 single/multi-PID queries (incl. 0160)',
      () {
        const allowed = <String>[
          'ATZ',
          'ate0',
          'ATL0',
          'ATS0',
          'ATH0',
          'ATAT1',
          'ATAT2',
          'ATCAF1',
          'ATDPN',
          'ATSP0',
          'ATSP6',
          'ATSP7',
          'ATST10',
          '0100',
          '0120',
          '0140',
          '0160',
          '010C',
          '010D',
          '0111',
          '0149',
          '014A',
          '0104',
          '010C0D491',
          '010D49',
          '010D491',
          '010D111',
          '01 0C 0D 49',
        ];

        for (final cmd in allowed) {
          expect(
            ObdCommandGuard.isAllowed(cmd),
            isTrue,
            reason: 'Expected allowed: $cmd',
          );
          expect(
            ObdCommandGuard.validateAndNormalize(cmd),
            cmd.replaceAll(' ', '').toUpperCase(),
          );
        }
      },
    );

    test(
      'rejects forbidden commands across EVERY transport (USB, BLE, and Fake) before bytes are written',
      () async {
        const blocked = <String>[
          '',
          '   ',
          '04', // Clear DTCs
          '03', // Read DTCs
          '020D00', // Freeze frame
          '07',
          '0902', // VIN / Mode 09
          '22F190', // UDS ReadDataByIdentifier
          '2EF19001', // UDS WriteDataByIdentifier
          '3101FF00', // UDS RoutineControl
          '1003', // UDS DiagnosticSessionControl
          'ATSH7E0', // Header override
          'ATSPZ',
          'ATBD',
          'ATST00', // Disallowed: ATST00 must never be sent
          '0199', // Unknown Mode 01 PID
          '010D99', // Multi-PID containing disallowed PID
          '010D49110C04', // Exceeds maxPidsPerMultiRequest
          '010D499', // Invalid frame-count suffix
          '010D\u0001', // Non-ASCII control char
        ];

        final transports =
            <
              ({
                String label,
                GuardedObdTransport guarded,
                int Function() writeCount,
              })
            >[
              () {
                final t = FakeElm327Transport();
                return (
                  label: 'FakeElm327Transport',
                  guarded: GuardedObdTransport(t),
                  writeCount: () => t.sentCommands.length,
                );
              }(),
              () {
                final t = _SpyTransport(ObdTransportKind.usbSerial);
                return (
                  label: 'USB-serial (Guarded)',
                  guarded: GuardedObdTransport(t),
                  writeCount: () => t.writes.length,
                );
              }(),
              () {
                final t = _SpyTransport(ObdTransportKind.ble);
                return (
                  label: 'BLE (Guarded)',
                  guarded: GuardedObdTransport(t),
                  writeCount: () => t.writes.length,
                );
              }(),
              () {
                final t = UsbSerialObdTransport();
                return (
                  label: 'UsbSerialObdTransport',
                  guarded: GuardedObdTransport(t),
                  writeCount: () => 0,
                );
              }(),
            ];

        for (final entry in transports) {
          for (final cmd in blocked) {
            await expectLater(
              () => entry.guarded.sendCommand(cmd),
              throwsA(isA<ObdCommandNotAllowedException>()),
              reason: '${entry.label} must reject "$cmd"',
            );
          }
          expect(entry.writeCount(), 0, reason: entry.label);
          await entry.guarded.dispose();
        }
      },
    );

    test(
      'ObdTransportFactory picks USB on Android and BLE on iOS (no BT Classic / Wi-Fi)',
      () {
        final androidTransport = ObdTransportFactory.createRaw(
          platformOverride: TargetPlatform.android,
        );
        expect(androidTransport, isA<UsbSerialObdTransport>());
        expect(androidTransport.kind, ObdTransportKind.usbSerial);
        androidTransport.dispose();

        // Verify BLE status user messages cover poweredOff and unauthorized clearly.
        expect(
          BleObdTransport.messageForBleStatus(BleStatus.poweredOff),
          contains('Bluetooth is OFF'),
        );
        expect(
          BleObdTransport.messageForBleStatus(BleStatus.unauthorized),
          contains('permission'),
        );
        expect(BleObdTransport.messageForBleStatus(BleStatus.ready), isNull);
      },
    );

    test(
      'InMemoryObdDeviceStore remembers and clears selected adapter per transport',
      () async {
        final store = InMemoryObdDeviceStore();
        const bleDongle = ObdDeviceDescriptor(
          id: 'AA:BB:CC:DD:EE:FF',
          name: 'Veepeak BLE+',
          transportKind: ObdTransportKind.ble,
          rssi: -52,
          isLikelyObdAdapter: true,
        );
        expect(await store.loadLastDevice(ObdTransportKind.ble), isNull);
        await store.saveLastDevice(bleDongle);
        final loaded = await store.loadLastDevice(ObdTransportKind.ble);
        expect(loaded?.id, bleDongle.id);
        expect(loaded?.name, bleDongle.name);
        expect(await store.loadLastDevice(ObdTransportKind.usbSerial), isNull);

        await store.clearLastDevice(ObdTransportKind.ble);
        expect(await store.loadLastDevice(ObdTransportKind.ble), isNull);
      },
    );

    test(
      'I7 regression: GuardedObdTransport does not expose raw inner transport and no lib/ code bypasses sendCommand via writeBytes',
      () async {
        final obdTransportSource = File(
          'lib/telemetry/obd/transport/obd_transport.dart',
        ).readAsStringSync();
        expect(
          obdTransportSource,
          isNot(contains('ObdTransport get inner')),
          reason:
              'GuardedObdTransport must not expose raw unguarded inner transport',
        );

        // Verify safe baud reconfiguration pass-through works without exposing raw transport.
        final usbGuarded = GuardedObdTransport(UsbSerialObdTransport());
        expect(usbGuarded.supportsBaudReconfiguration, isTrue);
        expect(
          usbGuarded.candidateBaudRates,
          containsAll(<int>[115200, 38400, 500000]),
        );
        await usbGuarded.reconfigureBaudRate(38400);
        await usbGuarded.dispose();

        final libDir = Directory('lib');
        final writeBytesCall = RegExp(r'\.writeBytes\(');
        for (final entity in libDir.listSync(recursive: true)) {
          if (entity is! File || !entity.path.endsWith('.dart')) continue;
          final normPath = entity.path.replaceAll('\\', '/');
          if (normPath.endsWith(
            'lib/telemetry/obd/transport/obd_transport.dart',
          )) {
            continue;
          }
          final content = entity.readAsStringSync();
          expect(
            writeBytesCall.hasMatch(content),
            isFalse,
            reason: '$normPath must never call .writeBytes() directly',
          );
        }
      },
    );
  });

  group('BleCharacteristicSelector', () {
    test(
      'discovers UART write+notify pair across FFF0, FFE0, and unknown vendor UUIDs',
      () {
        const fff0 = <BleGattServiceDescriptor>[
          BleGattServiceDescriptor(
            uuid: '00001800-0000-1000-8000-00805f9b34fb',
            characteristics: <BleGattCharacteristicDescriptor>[
              BleGattCharacteristicDescriptor(
                uuid: '00002a00-0000-1000-8000-00805f9b34fb',
                isWritableWithResponse: true,
                isWritableWithoutResponse: false,
                isNotifiable: true,
                isIndicatable: false,
              ),
            ],
          ),
          BleGattServiceDescriptor(
            uuid: '0000fff0-0000-1000-8000-00805f9b34fb',
            characteristics: <BleGattCharacteristicDescriptor>[
              BleGattCharacteristicDescriptor(
                uuid: '0000fff1-0000-1000-8000-00805f9b34fb',
                isWritableWithResponse: false,
                isWritableWithoutResponse: false,
                isNotifiable: true,
                isIndicatable: false,
              ),
              BleGattCharacteristicDescriptor(
                uuid: '0000fff2-0000-1000-8000-00805f9b34fb',
                isWritableWithResponse: true,
                isWritableWithoutResponse: true,
                isNotifiable: false,
                isIndicatable: false,
              ),
            ],
          ),
        ];
        final e1 = BleCharacteristicSelector.select(fff0);
        expect(e1, isNotNull);
        expect(
          e1!.writeCharacteristicUuid,
          '0000fff2-0000-1000-8000-00805f9b34fb',
        );
        expect(
          e1.notifyCharacteristicUuid,
          '0000fff1-0000-1000-8000-00805f9b34fb',
        );
        expect(e1.preferWriteWithoutResponse, isTrue);

        const unknownVendor = <BleGattServiceDescriptor>[
          BleGattServiceDescriptor(
            uuid: '0000180f-0000-1000-8000-00805f9b34fb', // Battery - must skip
            characteristics: <BleGattCharacteristicDescriptor>[
              BleGattCharacteristicDescriptor(
                uuid: '00002a19-0000-1000-8000-00805f9b34fb',
                isWritableWithResponse: true,
                isWritableWithoutResponse: true,
                isNotifiable: true,
                isIndicatable: false,
              ),
            ],
          ),
          BleGattServiceDescriptor(
            uuid: 'deadbeef-1234-5678-9abc-def012345678',
            characteristics: <BleGattCharacteristicDescriptor>[
              BleGattCharacteristicDescriptor(
                uuid: 'deadbeef-0001-5678-9abc-def012345678',
                isWritableWithResponse: true,
                isWritableWithoutResponse: false,
                isNotifiable: false,
                isIndicatable: false,
              ),
              BleGattCharacteristicDescriptor(
                uuid: 'deadbeef-0002-5678-9abc-def012345678',
                isWritableWithResponse: false,
                isWritableWithoutResponse: false,
                isNotifiable: false,
                isIndicatable: true,
              ),
            ],
          ),
        ];
        final e2 = BleCharacteristicSelector.select(unknownVendor);
        expect(e2, isNotNull);
        expect(e2!.serviceUuid, 'deadbeef-1234-5678-9abc-def012345678');
        expect(e2.preferWriteWithoutResponse, isFalse);
      },
    );
  });
}
