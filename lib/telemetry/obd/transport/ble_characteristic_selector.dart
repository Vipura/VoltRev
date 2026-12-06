/// Pure-Dart descriptor of a discovered BLE GATT characteristic.
/// No Flutter, `dart:ui`, or `dart:io` imports.
class BleGattCharacteristicDescriptor {
  const BleGattCharacteristicDescriptor({
    required this.uuid,
    required this.isWritableWithResponse,
    required this.isWritableWithoutResponse,
    required this.isNotifiable,
    required this.isIndicatable,
  });

  final String uuid;
  final bool isWritableWithResponse;
  final bool isWritableWithoutResponse;
  final bool isNotifiable;
  final bool isIndicatable;

  bool get canWrite => isWritableWithoutResponse || isWritableWithResponse;
  bool get canNotify => isNotifiable || isIndicatable;
}

/// Pure-Dart descriptor of a discovered BLE GATT service and its characteristics.
class BleGattServiceDescriptor {
  const BleGattServiceDescriptor({
    required this.uuid,
    required this.characteristics,
  });

  final String uuid;
  final List<BleGattCharacteristicDescriptor> characteristics;
}

/// Selected TX (write) and RX (notify/indicate) GATT endpoints for a BLE
/// UART-style OBD-II adapter.
class BleUartEndpoints {
  const BleUartEndpoints({
    required this.serviceUuid,
    required this.writeCharacteristicUuid,
    required this.notifyCharacteristicUuid,
    required this.preferWriteWithoutResponse,
  });

  final String serviceUuid;
  final String writeCharacteristicUuid;
  final String notifyCharacteristicUuid;

  /// True when the selected TX characteristic supports `writeWithoutResponse`
  /// (halves BLE round-trip latency by skipping ATT write acknowledgments).
  final bool preferWriteWithoutResponse;
}

/// Pure-Dart generic UART characteristic discovery for heterogeneous BLE OBD-II
/// adapters (never hardcoded to a single vendor UUID).
abstract final class BleCharacteristicSelector {
  /// Standard GATT profile services that are never OBD UART tunnels (lowercase).
  static const Set<String> _standardNonUartShortUuids = <String>{
    '1800', // Generic Access
    '1801', // Generic Attribute
    '180a', // Device Information
    '180f', // Battery Service
  };

  /// Common OBD-II / BLE UART service UUID prefixes tried first before the
  /// fully generic vendor-service fallback.
  static const List<String> _preferredServiceMatchers = <String>[
    'fff0',
    'ffe0',
    '18f0',
    'e7810a71',
    '6e400001', // Nordic UART Service (NUS)
    '49535343', // Microchip Transparent UART
  ];

  /// Selects the best UART-style `(write, notify)` characteristic pair across
  /// [services], or returns `null` if no compatible service exists.
  ///
  /// Search priority:
  /// 1. Known OBD/UART service UUIDs exposing both a writable and a
  ///    notifiable/indicatable characteristic (either separate TX/RX or a
  ///    single dual-property characteristic).
  /// 2. Any non-standard-GATT vendor service exposing both write and notify.
  static BleUartEndpoints? select(List<BleGattServiceDescriptor> services) {
    // Pass 1: Preferred known OBD / BLE UART service UUIDs.
    for (final matcher in _preferredServiceMatchers) {
      for (final service in services) {
        if (_matchesShortOrPrefix(service.uuid, matcher)) {
          final endpoints = _extractEndpoints(service);
          if (endpoints != null) return endpoints;
        }
      }
    }

    // Pass 2: Generic vendor service fallback (skipping standard GATT services).
    for (final service in services) {
      if (_isStandardNonUartService(service.uuid)) continue;
      final endpoints = _extractEndpoints(service);
      if (endpoints != null) return endpoints;
    }

    return null;
  }

  static BleUartEndpoints? _extractEndpoints(BleGattServiceDescriptor service) {
    BleGattCharacteristicDescriptor? bestWrite;
    BleGattCharacteristicDescriptor? bestNotify;

    for (final c in service.characteristics) {
      if (c.canWrite) {
        if (bestWrite == null ||
            (!bestWrite.isWritableWithoutResponse &&
                c.isWritableWithoutResponse)) {
          bestWrite = c;
        }
      }
      if (c.canNotify) {
        if (bestNotify == null ||
            (!bestNotify.isNotifiable && c.isNotifiable)) {
          bestNotify = c;
        }
      }
    }

    // If both picked the same dual-purpose characteristic, check if a dedicated
    // notify-only characteristic exists alongside it.
    if (bestWrite != null &&
        bestNotify != null &&
        bestWrite.uuid == bestNotify.uuid) {
      for (final c in service.characteristics) {
        if (c.uuid != bestWrite.uuid && c.canNotify && !c.canWrite) {
          bestNotify = c;
          break;
        }
      }
    }

    if (bestWrite == null || bestNotify == null) return null;

    return BleUartEndpoints(
      serviceUuid: service.uuid,
      writeCharacteristicUuid: bestWrite.uuid,
      notifyCharacteristicUuid: bestNotify.uuid,
      preferWriteWithoutResponse: bestWrite.isWritableWithoutResponse,
    );
  }

  static bool _isStandardNonUartService(String uuid) {
    final short = _extractShort16BitUuid(uuid);
    return short != null && _standardNonUartShortUuids.contains(short);
  }

  static bool _matchesShortOrPrefix(String uuid, String matcher) {
    final clean = uuid.toLowerCase().replaceAll('-', '');
    if (matcher.length == 4) {
      final short = _extractShort16BitUuid(uuid);
      if (short == matcher) return true;
    }
    return clean.startsWith(matcher);
  }

  static String? _extractShort16BitUuid(String uuid) {
    final clean = uuid.toLowerCase().replaceAll('-', '');
    if (clean.length == 4) return clean;
    if (clean.length == 32 &&
        clean.startsWith('0000') &&
        clean.endsWith('00001000800000805f9b34fb')) {
      return clean.substring(4, 8);
    }
    return null;
  }
}
