import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/telemetry/obd/transport/obd_transport.dart';
import 'package:voltrev/telemetry/obd_telemetry_source.dart';
import 'package:voltrev/ui/theme/cockpit_theme.dart';
import 'package:voltrev/ui/widgets/obd_controls.dart';

void main() {
  group('ObdControls widget', () {
    testWidgets(
      'C3 regression: opening adapter picker triggers onScanAdapters exactly once (no double scan)',
      (tester) async {
        var scanCount = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: CockpitTheme.buildThemeData(),
            home: Scaffold(
              body: ObdControls(
                diagnostics: const ObdDiagnostics(
                  status: ObdConnectionStatus.disconnected,
                  transportKind: ObdTransportKind.usbSerial,
                ),
                discoveredDevices: const <ObdDeviceDescriptor>[],
                autoShiftEnabled: true,
                onScanAdapters: ({bool includeAllDevices = false}) async {
                  scanCount++;
                  return const <ObdDeviceDescriptor>[];
                },
                onConnectAdapter: (_) {},
                onDisconnectAdapter: () {},
                onToggleDirectRpm: (_) {},
                onShiftDown: () {},
                onShiftUp: () {},
                onToggleAutoShift: () {},
              ),
            ),
          ),
        );

        await tester.tap(find.text('SELECT USB OBD-II'));
        await tester.pumpAndSettle();

        expect(scanCount, 1);
      },
    );

    testWidgets(
      'renders connected BLE/USB HUD state: transport, status, protocol, Hz, PIDs, REAL RPM toggle, EV badge, and SENSOR FALLBACK',
      (tester) async {
        var directRpmToggledTo = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: CockpitTheme.buildThemeData(),
            home: Scaffold(
              body: ObdControls(
                diagnostics: const ObdDiagnostics(
                  status: ObdConnectionStatus.connected,
                  transportKind: ObdTransportKind.ble,
                  connectedDevice: ObdDeviceDescriptor(
                    id: 'ble-1',
                    name: 'Veepeak BLE+',
                    transportKind: ObdTransportKind.ble,
                  ),
                  protocolName: 'ISO 15765-4 CAN (11-bit 500k)',
                  activePids: <String>['0C', '0D', '49'],
                  supportsRpmPid: true,
                  useDirectRpm: false,
                  pollRateHz: 28.4,
                  isFallbackToSensorsActive: true,
                  statusMessage: 'Connected',
                ),
                discoveredDevices: const <ObdDeviceDescriptor>[],
                autoShiftEnabled: true,
                onScanAdapters: ({bool includeAllDevices = false}) async =>
                    const <ObdDeviceDescriptor>[],
                onConnectAdapter: (_) {},
                onDisconnectAdapter: () {},
                onToggleDirectRpm: (next) => directRpmToggledTo = next,
                onShiftDown: () {},
                onShiftUp: () {},
                onToggleAutoShift: () {},
              ),
            ),
          ),
        );

        expect(find.text('BLE'), findsOneWidget);
        expect(find.text('CONNECTED'), findsOneWidget);
        expect(find.text('SENSOR FALLBACK'), findsOneWidget);
        expect(find.text('28.4 Hz'), findsOneWidget);
        expect(find.text('ISO 15765-4 CAN (11-bit 500k)'), findsOneWidget);
        expect(find.text('PIDs 0C,0D,49'), findsOneWidget);
        expect(find.text('SIM RPM'), findsOneWidget);
        expect(find.text('Veepeak BLE+'), findsOneWidget);

        await tester.tap(find.text('SIM RPM'));
        expect(directRpmToggledTo, isTrue);

        // EV mode (no RPM PID) hides REAL RPM toggle and shows EV badge.
        await tester.pumpWidget(
          MaterialApp(
            theme: CockpitTheme.buildThemeData(),
            home: Scaffold(
              body: ObdControls(
                diagnostics: const ObdDiagnostics(
                  status: ObdConnectionStatus.connected,
                  transportKind: ObdTransportKind.usbSerial,
                  connectedDevice: ObdDeviceDescriptor(
                    id: 'usb-1',
                    name: 'OBDLink EX',
                    transportKind: ObdTransportKind.usbSerial,
                  ),
                  protocolName: 'ISO 15765-4 CAN (11-bit 500k)',
                  activePids: <String>['0D', '49'],
                  supportsRpmPid: false,
                  pollRateHz: 48.0,
                ),
                discoveredDevices: const <ObdDeviceDescriptor>[],
                autoShiftEnabled: true,
                onScanAdapters: ({bool includeAllDevices = false}) async =>
                    const <ObdDeviceDescriptor>[],
                onConnectAdapter: (_) {},
                onDisconnectAdapter: () {},
                onToggleDirectRpm: (_) {},
                onShiftDown: () {},
                onShiftUp: () {},
                onToggleAutoShift: () {},
              ),
            ),
          ),
        );

        expect(find.text('USB'), findsOneWidget);
        expect(find.text('EV'), findsOneWidget);
        expect(find.text('PIDs 0D,49'), findsOneWidget);
        expect(find.text('SIM RPM'), findsNothing);
      },
    );

    testWidgets(
      'Android USB/BLE transport toggle lets user switch to BLE OBD-II mode',
      (tester) async {
        ObdTransportKind? selectedKind;
        await tester.pumpWidget(
          MaterialApp(
            theme: CockpitTheme.buildThemeData(),
            home: Scaffold(
              body: ObdControls(
                diagnostics: const ObdDiagnostics(
                  status: ObdConnectionStatus.disconnected,
                  transportKind: ObdTransportKind.usbSerial,
                ),
                discoveredDevices: const <ObdDeviceDescriptor>[],
                autoShiftEnabled: true,
                onScanAdapters: ({bool includeAllDevices = false}) async =>
                    const <ObdDeviceDescriptor>[],
                onConnectAdapter: (_) {},
                onDisconnectAdapter: () {},
                onToggleDirectRpm: (_) {},
                onShiftDown: () {},
                onShiftUp: () {},
                onToggleAutoShift: () {},
                onSelectTransportKind: (kind) => selectedKind = kind,
              ),
            ),
          ),
        );

        expect(find.text('USB'), findsOneWidget);
        expect(find.text('BLE'), findsOneWidget);

        await tester.tap(find.text('BLE'));
        await tester.pump();
        expect(selectedKind, ObdTransportKind.ble);
      },
    );
  });
}
