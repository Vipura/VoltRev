import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:usb_serial/usb_serial.dart';

import 'obd_transport.dart';

/// Android wired USB-OTG serial OBD-II transport backed by `usb_serial ^0.6.0`
/// (BSD-3-Clause / embedded `mik3y/usb-serial-for-android` MIT).
///
/// Supports FTDI, Silicon Labs CP210x, WCH CH34x, Prolific PL2303, and CDC-ACM
/// USB-UART bridges. Guards connect/disconnect races with a generation counter.
class UsbSerialObdTransport implements BaudConfigurableObdTransport {
  UsbSerialObdTransport({this.baudRate = defaultBaudRate});

  /// Default ELM327 / STN USB baud rate (115,200 bps).
  static const int defaultBaudRate = 115200;

  /// Fallback baud rates probed during initialization.
  static const List<int> defaultCandidateBaudRates = <int>[
    115200,
    38400,
    500000,
  ];

  @override
  List<int> get candidateBaudRates => defaultCandidateBaudRates;

  /// Known USB-UART bridge Vendor IDs used by OBD-II adapters.
  static const Set<int> _knownObdVendorIds = <int>{
    0x0403, // FTDI
    0x10C4, // Silicon Labs CP210x
    0x1A86, // WCH CH340 / CH341
    0x067B, // Prolific PL2303
    0x04D8, // Microchip / STN
  };

  int baudRate;

  final StreamController<ObdConnectionStatus> _statusController =
      StreamController<ObdConnectionStatus>.broadcast();
  final StreamController<Uint8List> _rxController =
      StreamController<Uint8List>.broadcast();

  ObdConnectionStatus _status = ObdConnectionStatus.disconnected;
  String? _lastError;
  bool _isDisposed = false;
  int _connectGeneration = 0;

  UsbPort? _port;
  int? _activeDeviceId;
  StreamSubscription<Uint8List>? _portRxSub;
  StreamSubscription<UsbEvent>? _usbEventSub;

  @override
  ObdTransportKind get kind => ObdTransportKind.usbSerial;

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

  @override
  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  }) async {
    if (_isDisposed) return const <ObdDeviceDescriptor>[];
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      _setStatus(
        ObdConnectionStatus.error,
        error: 'Wired USB-serial OBD is supported on Android only.',
      );
      return const <ObdDeviceDescriptor>[];
    }

    _setStatus(ObdConnectionStatus.scanning);
    try {
      final devices = await UsbSerial.listDevices();
      if (_isDisposed) return const <ObdDeviceDescriptor>[];
      final descriptors = <ObdDeviceDescriptor>[];
      for (final d in devices) {
        final likely =
            (d.vid != null && _knownObdVendorIds.contains(d.vid)) ||
            _looksLikeObdName(d.productName ?? '');
        if (!includeAllDevices && !likely && devices.length > 1) {
          continue;
        }
        final label =
            (d.productName != null && d.productName!.trim().isNotEmpty)
            ? d.productName!.trim()
            : 'USB Serial (${d.vid?.toRadixString(16) ?? '?'}:${d.pid?.toRadixString(16) ?? '?'})';
        descriptors.add(
          ObdDeviceDescriptor(
            id: '${d.deviceId ?? d.deviceName}',
            name: label,
            transportKind: ObdTransportKind.usbSerial,
            vendorId: d.vid,
            productId: d.pid,
            isLikelyObdAdapter: likely,
          ),
        );
      }
      _setStatus(
        _port != null
            ? ObdConnectionStatus.connected
            : ObdConnectionStatus.disconnected,
      );
      return descriptors;
    } catch (e) {
      _setStatus(ObdConnectionStatus.error, error: 'USB scan failed: $e');
      return const <ObdDeviceDescriptor>[];
    }
  }

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {
    if (_isDisposed) return;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      throw UnsupportedError('USB-serial OBD requires Android');
    }

    final gen = ++_connectGeneration;
    await _closeActivePort();
    if (_isDisposed || gen != _connectGeneration) return;
    _setStatus(ObdConnectionStatus.connecting);

    UsbPort? openedPort;
    try {
      final devices = await UsbSerial.listDevices();
      if (_isDisposed || gen != _connectGeneration) return;

      UsbDevice? target;
      for (final d in devices) {
        if ('${d.deviceId ?? d.deviceName}' == device.id) {
          target = d;
          break;
        }
      }
      if (target == null) {
        _setStatus(
          ObdConnectionStatus.error,
          error: 'USB adapter "${device.name}" is no longer attached.',
        );
        throw StateError('USB device ${device.id} not found');
      }

      final port = await target.create();
      if (_isDisposed || gen != _connectGeneration) {
        await port?.close();
        return;
      }
      if (port == null) {
        _setStatus(
          ObdConnectionStatus.error,
          error: 'USB permission denied or unsupported serial chip.',
        );
        throw StateError('Failed to create UsbPort for ${device.name}');
      }

      final opened = await port.open();
      if (!opened) {
        await port.close();
        _setStatus(
          ObdConnectionStatus.error,
          error: 'Could not open USB serial port.',
        );
        throw StateError('UsbPort.open() returned false');
      }
      openedPort = port;
      if (_isDisposed || gen != _connectGeneration) {
        await port.close();
        return;
      }

      await port.setDTR(true);
      await port.setRTS(true);
      await port.setPortParameters(
        baudRate,
        UsbPort.DATABITS_8,
        UsbPort.STOPBITS_1,
        UsbPort.PARITY_NONE,
      );
      if (_isDisposed || gen != _connectGeneration) {
        await port.close();
        return;
      }

      _port = port;
      _activeDeviceId = target.deviceId;

      _portRxSub = port.inputStream?.listen(
        (Uint8List chunk) {
          if (!_rxController.isClosed && chunk.isNotEmpty) {
            _rxController.add(chunk);
          }
        },
        onError: (Object err) {
          debugPrint('VoltRev OBD USB read error: $err');
          unawaited(_handleDetached('USB OBD-II read error: $err'));
        },
      );

      _usbEventSub ??= UsbSerial.usbEventStream?.listen((UsbEvent event) {
        if (event.event == UsbEvent.ACTION_USB_DETACHED &&
            _activeDeviceId != null &&
            event.device?.deviceId == _activeDeviceId) {
          debugPrint('VoltRev OBD USB adapter detached');
          unawaited(_handleDetached('USB OBD-II adapter unplugged.'));
        }
      });

      _setStatus(ObdConnectionStatus.connected);
    } catch (e) {
      if (openedPort != null && _port == null) {
        try {
          await openedPort.close();
        } catch (_) {}
      }
      if (!_isDisposed &&
          gen == _connectGeneration &&
          _status != ObdConnectionStatus.error) {
        _setStatus(ObdConnectionStatus.error, error: 'USB connect error: $e');
      }
      rethrow;
    }
  }

  /// Updates baud rate on an already-open port (e.g., fallback from 115200 to 38400).
  @override
  Future<void> reconfigureBaudRate(int nextBaud) async {
    baudRate = nextBaud;
    final port = _port;
    if (port == null || _isDisposed) return;
    await port.setPortParameters(
      nextBaud,
      UsbPort.DATABITS_8,
      UsbPort.STOPBITS_1,
      UsbPort.PARITY_NONE,
    );
  }

  Future<void> _handleDetached(String reason) async {
    _connectGeneration++;
    await _closeActivePort();
    if (!_isDisposed) {
      _setStatus(ObdConnectionStatus.disconnected, error: reason);
    }
  }

  Future<void> _closeActivePort() async {
    await _portRxSub?.cancel();
    _portRxSub = null;
    final port = _port;
    _port = null;
    _activeDeviceId = null;
    if (port != null) {
      try {
        await port.close();
      } catch (_) {}
    }
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final port = _port;
    if (port == null || _isDisposed) {
      throw StateError('USB serial port is not open');
    }
    await port.write(bytes);
  }

  @override
  Future<void> disconnect() async {
    _connectGeneration++;
    await _closeActivePort();
    if (!_isDisposed && _status != ObdConnectionStatus.error) {
      _setStatus(ObdConnectionStatus.disconnected);
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _connectGeneration++;
    await _usbEventSub?.cancel();
    _usbEventSub = null;
    await _closeActivePort();
    await _statusController.close();
    await _rxController.close();
  }

  static bool _looksLikeObdName(String name) {
    final upper = name.toUpperCase();
    return upper.contains('OBD') ||
        upper.contains('ELM') ||
        upper.contains('STN') ||
        upper.contains('FT232') ||
        upper.contains('VLINKER') ||
        upper.contains('UART') ||
        upper.contains('SERIAL');
  }
}
