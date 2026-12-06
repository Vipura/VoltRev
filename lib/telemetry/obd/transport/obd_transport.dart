import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'obd_command_guard.dart';

/// Physical transport channel used for OBD-II / ELM327 communication.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
///
/// Notice: NO Bluetooth Classic (SPP/RFCOMM) and NO Wi-Fi ELM327 transports.
enum ObdTransportKind { usbSerial, ble, fake }

/// Lifecycle state of an [ObdTransport] connection.
enum ObdConnectionStatus {
  disconnected,
  scanning,
  connecting,
  initializing,
  connected,
  reconnecting,
  error,
}

/// Discovered USB-serial or BLE OBD-II adapter candidate shown in the picker.
class ObdDeviceDescriptor {
  const ObdDeviceDescriptor({
    required this.id,
    required this.name,
    required this.transportKind,
    this.rssi,
    this.vendorId,
    this.productId,
    this.isLikelyObdAdapter = false,
  });

  /// Stable transport-specific identifier (Android USB deviceId or iOS BLE UUID).
  final String id;

  /// Human-readable adapter name (e.g. "OBDLink EX", "Veepeak BLE").
  final String name;

  final ObdTransportKind transportKind;

  /// Signal strength in dBm (BLE only).
  final int? rssi;

  /// USB Vendor / Product IDs (USB-serial only).
  final int? vendorId;
  final int? productId;

  /// Heuristic flag highlighting known OBD adapter names / USB-UART chips.
  final bool isLikelyObdAdapter;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'name': name,
    'transportKind': transportKind.name,
    'vendorId': vendorId,
    'productId': productId,
    'isLikelyObdAdapter': isLikelyObdAdapter,
  };

  static ObdDeviceDescriptor? fromJson(Map<String, Object?> map) {
    final id = map['id'];
    final name = map['name'];
    final kindName = map['transportKind'];
    if (id is! String || id.isEmpty || name is! String || kindName is! String) {
      return null;
    }
    ObdTransportKind? kind;
    for (final k in ObdTransportKind.values) {
      if (k.name == kindName) {
        kind = k;
        break;
      }
    }
    if (kind == null) return null;
    return ObdDeviceDescriptor(
      id: id,
      name: name,
      transportKind: kind,
      vendorId: map['vendorId'] is int ? map['vendorId']! as int : null,
      productId: map['productId'] is int ? map['productId']! as int : null,
      isLikelyObdAdapter: map['isLikelyObdAdapter'] == true,
    );
  }
}

/// Shared transport interface implemented by `UsbSerialObdTransport` (Android),
/// `BleObdTransport` (iOS), and `FakeElm327Transport` (host tests).
abstract class ObdTransport {
  ObdTransportKind get kind;

  /// Current connection status stream (broadcast).
  Stream<ObdConnectionStatus> get statusStream;

  /// Synchronous snapshot of current connection status.
  ObdConnectionStatus get currentStatus;

  /// Optional human-readable error or diagnostic detail.
  String? get lastError;

  /// Raw incoming byte chunks from the adapter (may be arbitrarily fragmented,
  /// e.g. 20-byte BLE ATT notifications).
  Stream<Uint8List> get incomingBytes;

  /// Discovers available adapters for this transport.
  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  });

  /// Connects the physical transport to [device] (and negotiates UART/GATT).
  Future<void> connect(ObdDeviceDescriptor device);

  /// Cleanly closes the active connection without disposing the transport.
  Future<void> disconnect();

  /// Writes raw validated ASCII bytes (`command + '\r'`) to the adapter.
  /// Always call through [GuardedObdTransport.sendCommand] so the single shared
  /// allow-list is enforced for every transport.
  Future<void> writeBytes(Uint8List bytes);

  /// Permanently releases streams and platform resources.
  Future<void> dispose();
}

/// Optional capability interface for serial transports (e.g. Android USB-OTG)
/// that support runtime baud-rate probing without exposing raw write access.
abstract class BaudConfigurableObdTransport implements ObdTransport {
  List<int> get candidateBaudRates;
  Future<void> reconfigureBaudRate(int nextBaud);
}

/// Single shared security gate wrapping EVERY [ObdTransport] implementation.
/// Enforces [ObdCommandGuard.validateAndNormalize] before any byte can reach
/// the physical adapter. Never exposes the raw underlying transport.
class GuardedObdTransport {
  GuardedObdTransport(this._inner);

  final ObdTransport _inner;

  ObdTransportKind get kind => _inner.kind;
  Stream<ObdConnectionStatus> get statusStream => _inner.statusStream;
  ObdConnectionStatus get currentStatus => _inner.currentStatus;
  String? get lastError => _inner.lastError;
  Stream<Uint8List> get incomingBytes => _inner.incomingBytes;

  bool get supportsBaudReconfiguration =>
      _inner is BaudConfigurableObdTransport;

  List<int> get candidateBaudRates {
    final target = _inner;
    if (target is BaudConfigurableObdTransport) {
      return target.candidateBaudRates;
    }
    return const <int>[];
  }

  /// Safe pass-through for USB serial baud probing without exposing raw writes.
  Future<void> reconfigureBaudRate(int nextBaud) async {
    final target = _inner;
    if (target is BaudConfigurableObdTransport) {
      await target.reconfigureBaudRate(nextBaud);
    }
  }

  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  }) => _inner.scanDevices(
    timeout: timeout,
    includeAllDevices: includeAllDevices,
  );

  Future<void> connect(ObdDeviceDescriptor device) => _inner.connect(device);

  Future<void> disconnect() => _inner.disconnect();

  /// Validates [command] through [ObdCommandGuard] and transmits `<CMD>\r`
  /// strictly as ASCII bytes. Throws [ObdCommandNotAllowedException] if blocked.
  Future<String> sendCommand(String command) async {
    final safe = ObdCommandGuard.validateAndNormalize(command);
    final bytes = Uint8List.fromList(ascii.encode('$safe\r'));
    await _inner.writeBytes(bytes);
    return safe;
  }

  Future<void> dispose() => _inner.dispose();
}
