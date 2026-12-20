import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import 'ble_characteristic_selector.dart';
import 'obd_transport.dart';

/// Wireless Bluetooth LE GATT OBD-II transport (iOS & Android) backed by
/// `flutter_reactive_ble ^5.5.0` (BSD-3-Clause).
///
/// Discovers UART-style write+notify characteristics generically across
/// heterogeneous BLE OBD adapters, monitors live Bluetooth radio/permission
/// states (`poweredOff`, `unauthorized`, `unsupported`), prefers
/// `writeWithoutResponse` for lowest latency, and chunks writes cleanly for
/// 20-byte ATT payloads.
class BleObdTransport implements ObdTransport {
  BleObdTransport({
    FlutterReactiveBle? ble,
    Future<bool> Function()? ensurePermissions,
  }) : _ble = ble ?? FlutterReactiveBle(),
       _ensurePermissions = ensurePermissions {
    _bleStatusSub = _ble.statusStream.listen(_onBleRadioStatus);
  }

  static const MethodChannel _permissionsChannel = MethodChannel(
    'com.voltrev/ble_permissions',
  );

  static const int defaultAttPayloadBytes = 20;
  static const int requestedMtuBytes = 185;

  static const List<String> _obdNameHints = <String>[
    'OBD',
    'OBDLINK',
    'VEEPEAK',
    'VGATE',
    'ICAR',
    'VLINKER',
    'ELM',
    'CARISTA',
    'IOS-VLINK',
    'KONNWEI',
  ];

  final FlutterReactiveBle _ble;
  final Future<bool> Function()? _ensurePermissions;

  final StreamController<ObdConnectionStatus> _statusController =
      StreamController<ObdConnectionStatus>.broadcast();
  final StreamController<Uint8List> _rxController =
      StreamController<Uint8List>.broadcast();

  ObdConnectionStatus _status = ObdConnectionStatus.disconnected;
  String? _lastError;
  bool _isDisposed = false;
  int _connectGeneration = 0;
  int _scanGeneration = 0;

  StreamSubscription<BleStatus>? _bleStatusSub;
  StreamSubscription<DiscoveredDevice>? _scanSub;
  Completer<void>? _activeScanCompleter;
  StreamSubscription<ConnectionStateUpdate>? _connSub;
  StreamSubscription<List<int>>? _rxSub;

  Characteristic? _txCharacteristic;
  bool _preferWriteWithoutResponse = false;
  int _maxWriteChunkBytes = defaultAttPayloadBytes;

  @override
  ObdTransportKind get kind => ObdTransportKind.ble;

  @override
  Stream<ObdConnectionStatus> get statusStream => _statusController.stream;

  @override
  ObdConnectionStatus get currentStatus => _status;

  @override
  String? get lastError => _lastError;

  @override
  Stream<Uint8List> get incomingBytes => _rxController.stream;

  void _setStatus(ObdConnectionStatus next, {String? error}) {
    _status = next;
    _lastError = error;
    if (!_statusController.isClosed) {
      _statusController.add(next);
    }
  }

  /// Maps CoreBluetooth / platform [BleStatus] values into clear user guidance.
  static String? messageForBleStatus(BleStatus status) => switch (status) {
    BleStatus.poweredOff =>
      'Bluetooth is OFF — keep Bluetooth ON for your BLE OBD-II adapter while car audio stays wired.',
    BleStatus.unauthorized =>
      'Bluetooth permission denied — allow Bluetooth in Settings so VoltRev can read your BLE OBD-II adapter.',
    BleStatus.unsupported =>
      'Bluetooth Low Energy is not supported on this device.',
    BleStatus.locationServicesDisabled =>
      'Location services are disabled — enable Location to scan BLE adapters.',
    BleStatus.ready || BleStatus.unknown => null,
  };

  void _onBleRadioStatus(BleStatus radioStatus) {
    if (_isDisposed) return;
    final msg = messageForBleStatus(radioStatus);
    if (msg != null) {
      _connectGeneration++;
      _scanGeneration++;
      _completeActiveScan();
      unawaited(_closeLink());
      _setStatus(ObdConnectionStatus.error, error: msg);
    } else if (radioStatus == BleStatus.ready &&
        _status == ObdConnectionStatus.error) {
      _setStatus(ObdConnectionStatus.disconnected);
    }
  }

  void _completeActiveScan() {
    final pending = _activeScanCompleter;
    _activeScanCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete();
    }
  }

  Future<bool> _requestAndroidBlePermissionsIfNeeded() async {
    final override = _ensurePermissions;
    if (override != null) {
      return override();
    }
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return true;
    }
    try {
      final granted = await _permissionsChannel.invokeMethod<bool>(
        'ensureBlePermissions',
      );
      return granted ?? true;
    } on MissingPluginException {
      return true;
    } on FlutterError {
      // Headless unit test without ServicesBinding initialized.
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Waits briefly when CoreBluetooth starts in [BleStatus.unknown] on iOS
  /// cold launch so scan/connect calls do not fail before the radio settles.
  Future<BleStatus> _waitForSettledBleStatus({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final current = _ble.status;
    if (current != BleStatus.unknown) return current;
    try {
      return await _ble.statusStream
          .firstWhere((s) => s != BleStatus.unknown)
          .timeout(timeout);
    } catch (_) {
      return _ble.status;
    }
  }

  @override
  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  }) async {
    if (_isDisposed) return const <ObdDeviceDescriptor>[];

    final scanGen = ++_scanGeneration;
    _completeActiveScan();
    await _scanSub?.cancel();
    _scanSub = null;
    if (_isDisposed || scanGen != _scanGeneration) {
      return const <ObdDeviceDescriptor>[];
    }

    final hasPermissions = await _requestAndroidBlePermissionsIfNeeded();
    if (_isDisposed || scanGen != _scanGeneration) {
      return const <ObdDeviceDescriptor>[];
    }
    if (!hasPermissions) {
      _setStatus(
        ObdConnectionStatus.error,
        error: messageForBleStatus(BleStatus.unauthorized),
      );
      return const <ObdDeviceDescriptor>[];
    }

    final settledStatus = await _waitForSettledBleStatus();
    if (_isDisposed || scanGen != _scanGeneration) {
      return const <ObdDeviceDescriptor>[];
    }
    final statusError = messageForBleStatus(settledStatus);
    if (statusError != null) {
      _setStatus(ObdConnectionStatus.error, error: statusError);
      return const <ObdDeviceDescriptor>[];
    }

    _setStatus(ObdConnectionStatus.scanning);
    final found = <String, ObdDeviceDescriptor>{};

    final completer = Completer<void>();
    _activeScanCompleter = completer;
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete();
    });

    final sub = _ble
        .scanForDevices(
          withServices: const <Uuid>[],
          scanMode: ScanMode.lowLatency,
          requireLocationServicesEnabled: false,
        )
        .listen(
          (DiscoveredDevice d) {
            if (_isDisposed || scanGen != _scanGeneration) return;
            final cleanName = d.name.trim();
            final isLikely = _looksLikeObdAdapter(cleanName, d.serviceUuids);
            if (!includeAllDevices && !isLikely) {
              return;
            }
            found[d.id] = ObdDeviceDescriptor(
              id: d.id,
              name: cleanName.isEmpty ? 'BLE Device (${d.id})' : cleanName,
              transportKind: ObdTransportKind.ble,
              rssi: d.rssi,
              isLikelyObdAdapter: isLikely,
            );
          },
          onError: (Object err) {
            debugPrint('VoltRev BLE scan error: $err');
            if (!completer.isCompleted) completer.complete();
          },
        );
    _scanSub = sub;

    await completer.future;
    timer.cancel();
    await sub.cancel();
    if (identical(_scanSub, sub)) {
      _scanSub = null;
    }
    if (identical(_activeScanCompleter, completer)) {
      _activeScanCompleter = null;
    }

    if (!_isDisposed &&
        scanGen == _scanGeneration &&
        _status == ObdConnectionStatus.scanning) {
      _setStatus(
        _txCharacteristic != null
            ? ObdConnectionStatus.connected
            : ObdConnectionStatus.disconnected,
      );
    }

    final list = found.values.toList()
      ..sort((a, b) {
        if (a.isLikelyObdAdapter != b.isLikelyObdAdapter) {
          return a.isLikelyObdAdapter ? -1 : 1;
        }
        return (b.rssi ?? -120).compareTo(a.rssi ?? -120);
      });
    return list;
  }

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {
    if (_isDisposed) return;

    final gen = ++_connectGeneration;
    final hasPermissions = await _requestAndroidBlePermissionsIfNeeded();
    if (_isDisposed || gen != _connectGeneration) return;
    if (!hasPermissions) {
      final err = messageForBleStatus(BleStatus.unauthorized)!;
      _setStatus(ObdConnectionStatus.error, error: err);
      throw StateError(err);
    }

    final settledStatus = await _waitForSettledBleStatus();
    if (_isDisposed || gen != _connectGeneration) return;
    final statusError = messageForBleStatus(settledStatus);
    if (statusError != null) {
      _setStatus(ObdConnectionStatus.error, error: statusError);
      throw StateError(statusError);
    }

    await _closeLink();
    if (_isDisposed || gen != _connectGeneration) return;
    _setStatus(ObdConnectionStatus.connecting);

    final connectedCompleter = Completer<void>();
    _connSub = _ble
        .connectToDevice(
          id: device.id,
          connectionTimeout: const Duration(seconds: 8),
        )
        .listen(
          (ConnectionStateUpdate update) {
            if (_isDisposed || gen != _connectGeneration) return;
            switch (update.connectionState) {
              case DeviceConnectionState.connected:
                if (!connectedCompleter.isCompleted) {
                  connectedCompleter.complete();
                }
              case DeviceConnectionState.disconnected:
                if (!connectedCompleter.isCompleted) {
                  connectedCompleter.completeError(
                    StateError(
                      'BLE adapter disconnected during connect: ${update.failure}',
                    ),
                  );
                } else {
                  _txCharacteristic = null;
                  _setStatus(
                    ObdConnectionStatus.disconnected,
                    error: 'BLE OBD-II adapter disconnected.',
                  );
                }
              case DeviceConnectionState.connecting:
              case DeviceConnectionState.disconnecting:
                break;
            }
          },
          onError: (Object err) {
            if (_isDisposed || gen != _connectGeneration) return;
            if (!connectedCompleter.isCompleted) {
              connectedCompleter.completeError(err);
            } else {
              _txCharacteristic = null;
              _setStatus(
                ObdConnectionStatus.error,
                error: 'BLE connection error: $err',
              );
            }
          },
        );

    try {
      await connectedCompleter.future.timeout(const Duration(seconds: 10));
      if (_isDisposed || gen != _connectGeneration) return;

      _maxWriteChunkBytes = defaultAttPayloadBytes;
      try {
        final mtu = await _ble.requestMtu(
          deviceId: device.id,
          mtu: requestedMtuBytes,
        );
        if (mtu > 23) {
          _maxWriteChunkBytes = math.min(mtu - 3, 180);
        }
      } catch (_) {
        _maxWriteChunkBytes = defaultAttPayloadBytes;
      }
      if (_isDisposed || gen != _connectGeneration) return;

      await _ble.discoverAllServices(device.id);
      final services = await _ble.getDiscoveredServices(device.id);
      if (_isDisposed || gen != _connectGeneration) return;

      final descriptors = services
          .map(
            (s) => BleGattServiceDescriptor(
              uuid: s.id.toString(),
              characteristics: s.characteristics
                  .map(
                    (c) => BleGattCharacteristicDescriptor(
                      uuid: c.id.toString(),
                      isWritableWithResponse: c.isWritableWithResponse,
                      isWritableWithoutResponse: c.isWritableWithoutResponse,
                      isNotifiable: c.isNotifiable,
                      isIndicatable: c.isIndicatable,
                    ),
                  )
                  .toList(growable: false),
            ),
          )
          .toList(growable: false);

      final endpoints = BleCharacteristicSelector.select(descriptors);
      if (endpoints == null) {
        await _closeLink();
        _setStatus(
          ObdConnectionStatus.error,
          error: 'No UART write+notify GATT service found on "${device.name}".',
        );
        throw StateError('No compatible OBD UART GATT endpoints found');
      }

      Characteristic? txChar;
      Characteristic? rxChar;
      for (final s in services) {
        if (s.id.toString() != endpoints.serviceUuid) continue;
        for (final c in s.characteristics) {
          if (txChar == null &&
              c.id.toString() == endpoints.writeCharacteristicUuid) {
            txChar = c;
          }
          if (rxChar == null &&
              c.id.toString() == endpoints.notifyCharacteristicUuid) {
            rxChar = c;
          }
        }
      }
      if (txChar == null || rxChar == null) {
        await _closeLink();
        throw StateError('Selected BLE characteristics could not be resolved');
      }

      _txCharacteristic = txChar;
      _preferWriteWithoutResponse = endpoints.preferWriteWithoutResponse;

      _rxSub = rxChar.subscribe().listen(
        (List<int> data) {
          if (!_rxController.isClosed &&
              gen == _connectGeneration &&
              data.isNotEmpty) {
            _rxController.add(Uint8List.fromList(data));
          }
        },
        onError: (Object err) {
          debugPrint('VoltRev BLE notification error: $err');
        },
      );

      _setStatus(ObdConnectionStatus.connected);
    } catch (e) {
      if (!_isDisposed &&
          gen == _connectGeneration &&
          _status != ObdConnectionStatus.error) {
        _setStatus(ObdConnectionStatus.error, error: 'BLE connect failed: $e');
      }
      if (gen == _connectGeneration) {
        await _closeLink();
      }
      rethrow;
    }
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final tx = _txCharacteristic;
    if (tx == null || _isDisposed) {
      throw StateError('BLE OBD transport is not connected');
    }

    final chunkSize = _maxWriteChunkBytes > 0
        ? _maxWriteChunkBytes
        : defaultAttPayloadBytes;
    for (var offset = 0; offset < bytes.length; offset += chunkSize) {
      final end = math.min(offset + chunkSize, bytes.length);
      final slice = bytes.sublist(offset, end);
      await tx.write(slice, withResponse: !_preferWriteWithoutResponse);
    }
  }

  Future<void> _closeLink() async {
    _completeActiveScan();
    await _scanSub?.cancel();
    _scanSub = null;
    await _rxSub?.cancel();
    _rxSub = null;
    await _connSub?.cancel();
    _connSub = null;
    _txCharacteristic = null;
  }

  @override
  Future<void> disconnect() async {
    _connectGeneration++;
    await _closeLink();
    if (!_isDisposed && _status != ObdConnectionStatus.error) {
      _setStatus(ObdConnectionStatus.disconnected);
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _connectGeneration++;
    await _bleStatusSub?.cancel();
    _bleStatusSub = null;
    await _closeLink();
    await _statusController.close();
    await _rxController.close();
  }

  static bool _looksLikeObdAdapter(String name, List<Uuid> serviceUuids) {
    final upper = name.toUpperCase();
    for (final hint in _obdNameHints) {
      if (upper.contains(hint)) return true;
    }
    for (final uuid in serviceUuids) {
      final short = uuid.toString().toLowerCase();
      if (short.contains('fff0') ||
          short.contains('ffe0') ||
          short.contains('18f0')) {
        return true;
      }
    }
    return false;
  }
}
