import 'package:flutter/foundation.dart';

import 'ble_obd_transport.dart';
import 'obd_transport.dart';
import 'usb_serial_obd_transport.dart';

/// Single platform factory choosing the sanctioned OBD-II transport:
/// - Android -> wired [UsbSerialObdTransport] (default) or wireless BLE [BleObdTransport]
/// - iOS     -> wireless BLE [BleObdTransport]
///
/// Never constructs Bluetooth Classic or Wi-Fi OBD transports.
abstract final class ObdTransportFactory {
  /// Returns a [GuardedObdTransport] enforcing the single shared command
  /// allow-list above the selected platform transport.
  static GuardedObdTransport createGuarded({
    ObdTransport? transportOverride,
    TargetPlatform? platformOverride,
    ObdTransportKind? preferredKind,
  }) {
    final transport =
        transportOverride ??
        createRaw(
          platformOverride: platformOverride,
          preferredKind: preferredKind,
        );
    return GuardedObdTransport(transport);
  }

  /// Creates the underlying [ObdTransport] for the target platform.
  static ObdTransport createRaw({
    TargetPlatform? platformOverride,
    ObdTransportKind? preferredKind,
  }) {
    final platform = platformOverride ?? defaultTargetPlatform;
    if (!kIsWeb && platform == TargetPlatform.iOS) {
      return BleObdTransport();
    }
    if (!kIsWeb && preferredKind == ObdTransportKind.ble) {
      return BleObdTransport();
    }
    return UsbSerialObdTransport();
  }
}
