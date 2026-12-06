import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'obd_transport.dart';

/// Deterministic pure-Dart fake ELM327 / ECU transport for host unit tests.
///
/// Simulates protocol negotiation (`ATDPN` / `ATSP6`), supported-PID bitmasks
/// (`0100`, `0120`, `0140`, `0160`), ICE vs EV (no RPM PID `0x0C`), multi-PID
/// vs single-PID-only ECUs, arbitrary chunk fragmentation (e.g. 20-byte or
/// 1-byte BLE packets), `SEARCHING...`, `BUS INIT`, `NO DATA`,
/// `UNABLE TO CONNECT`, `BUFFER FULL`, timeouts, and sudden disconnects.
class FakeElm327Transport implements ObdTransport {
  FakeElm327Transport({
    this.protocolCode = '6',
    this.transportKind = ObdTransportKind.fake,
    this.supportsMultiPid = true,
    this.supportsRpmPid = true,
    this.supportsSpeedPid = true,
    this.supportedPedalPid = '49',
    this.supportsPid60Block = false,
    this.chunkSizeBytes = 20,
    this.emitSearchingOnFirstQuery = true,
    this.emitBusInitOnFirstQuery = false,
    this.simulateNoData = false,
    this.simulateUnableToConnect = false,
    this.simulateBufferFull = false,
    this.simulateTimeout = false,
    this.replyDelay = Duration.zero,
  });

  final String protocolCode;
  final ObdTransportKind transportKind;
  final bool supportsMultiPid;
  final bool supportsRpmPid;
  final bool supportsSpeedPid;

  /// Advertised pedal/throttle PID (`'49'`, `'4A'`, `'11'`, or `null`).
  final String? supportedPedalPid;
  final bool supportsPid60Block;
  final int chunkSizeBytes;
  final bool emitSearchingOnFirstQuery;
  final bool emitBusInitOnFirstQuery;
  bool simulateNoData;
  bool simulateUnableToConnect;
  bool simulateBufferFull;
  bool simulateTimeout;
  Duration replyDelay;

  /// Live simulated vehicle values served by Mode 01 responses.
  double simulatedSpeedKmh = 0.0;
  double simulatedPedalFraction = 0.0;
  double simulatedRpm = 800.0;

  /// Recorded validated commands received by the adapter.
  final List<String> sentCommands = <String>[];

  final StreamController<ObdConnectionStatus> _statusController =
      StreamController<ObdConnectionStatus>.broadcast();
  final StreamController<Uint8List> _rxController =
      StreamController<Uint8List>.broadcast();

  ObdConnectionStatus _status = ObdConnectionStatus.disconnected;
  bool _firstDataQuery = true;
  bool _isDisposed = false;
  String? _lastError;

  static const ObdDeviceDescriptor fakeDevice = ObdDeviceDescriptor(
    id: 'fake-elm327-01',
    name: 'Fake ELM327 OBD-II',
    transportKind: ObdTransportKind.fake,
    rssi: -48,
    isLikelyObdAdapter: true,
  );

  @override
  ObdTransportKind get kind => transportKind;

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

  /// Simulates an unexpected cable unplug or BLE drop.
  void simulateDisconnect([String reason = 'Adapter disconnected']) {
    _setStatus(ObdConnectionStatus.disconnected, error: reason);
  }

  /// Injects raw bytes directly into [incomingBytes] (useful for chunk tests).
  void injectRawBytes(Uint8List bytes) {
    if (!_rxController.isClosed) {
      _rxController.add(bytes);
    }
  }

  @override
  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  }) async {
    _setStatus(ObdConnectionStatus.scanning);
    _setStatus(ObdConnectionStatus.disconnected);
    return <ObdDeviceDescriptor>[
      ObdDeviceDescriptor(
        id: fakeDevice.id,
        name: fakeDevice.name,
        transportKind: transportKind,
        rssi: fakeDevice.rssi,
        isLikelyObdAdapter: true,
      ),
    ];
  }

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {
    if (_isDisposed) return;
    _firstDataQuery = true;
    _setStatus(ObdConnectionStatus.connecting);
    _setStatus(ObdConnectionStatus.connected);
  }

  @override
  Future<void> disconnect() async {
    if (_isDisposed) return;
    _setStatus(ObdConnectionStatus.disconnected);
  }

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    if (_isDisposed || _status != ObdConnectionStatus.connected) {
      throw StateError('FakeElm327Transport is not connected');
    }

    final cmd = ascii.decode(bytes).replaceAll('\r', '').trim().toUpperCase();
    sentCommands.add(cmd);

    if (simulateTimeout) {
      return;
    }

    final reply = _buildReply(cmd);
    final rawBytes = Uint8List.fromList(ascii.encode('$reply\r>'));

    Future<void> emitChunks() async {
      if (replyDelay > Duration.zero) {
        await Future<void>.delayed(replyDelay);
      }
      final step = chunkSizeBytes <= 0 ? rawBytes.length : chunkSizeBytes;
      for (var offset = 0; offset < rawBytes.length; offset += step) {
        final end = (offset + step > rawBytes.length)
            ? rawBytes.length
            : offset + step;
        final slice = Uint8List.sublistView(rawBytes, offset, end);
        scheduleMicrotask(() {
          if (!_rxController.isClosed) {
            _rxController.add(Uint8List.fromList(slice));
          }
        });
      }
    }

    unawaited(emitChunks());
  }

  String _encodeBitmask(int basePid, Set<int> pids) {
    var mask = 0;
    for (final pid in pids) {
      final offset = pid - basePid;
      if (offset >= 1 && offset <= 32) {
        mask |= 1 << (32 - offset);
      }
    }
    return mask.toRadixString(16).toUpperCase().padLeft(8, '0');
  }

  String _buildReply(String cmd) {
    if (cmd == 'ATZ') return 'ELM327 v2.1';
    if (cmd == 'ATDPN') return 'A$protocolCode';
    if (cmd.startsWith('AT')) return 'OK';

    if (simulateUnableToConnect) return 'UNABLE TO CONNECT';
    if (simulateBufferFull) return 'BUFFER FULL';
    if (simulateNoData) return 'NO DATA';

    final prefixBuffer = StringBuffer();
    if (_firstDataQuery) {
      if (emitBusInitOnFirstQuery) {
        prefixBuffer.write('BUS INIT: ...OK\r');
      }
      if (emitSearchingOnFirstQuery) {
        prefixBuffer.write('SEARCHING...\r');
      }
      _firstDataQuery = false;
    }
    final prefix = prefixBuffer.toString();

    final needsBlock40 =
        supportedPedalPid == '49' ||
        supportedPedalPid == '4A' ||
        supportsPid60Block;

    if (cmd == '0100') {
      final pids = <int>{0x04};
      if (supportsRpmPid) pids.add(0x0C);
      if (supportsSpeedPid) pids.add(0x0D);
      if (supportedPedalPid == '11') pids.add(0x11);
      if (needsBlock40) pids.add(0x20);
      return '${prefix}4100${_encodeBitmask(0x00, pids)}';
    }
    if (cmd == '0120') {
      final pids = <int>{};
      if (needsBlock40) pids.add(0x40);
      return '4120${_encodeBitmask(0x20, pids)}';
    }
    if (cmd == '0140') {
      final pids = <int>{};
      if (supportedPedalPid == '49') pids.add(0x49);
      if (supportedPedalPid == '4A') pids.add(0x4A);
      if (supportsPid60Block) pids.add(0x60);
      return '4140${_encodeBitmask(0x40, pids)}';
    }
    if (cmd == '0160') {
      return '416000000000';
    }

    // Strip optional trailing CAN expected-response-count suffix.
    var payload = cmd.substring(2);
    if (payload.length.isOdd) {
      payload = payload.substring(0, payload.length - 1);
    }

    if (payload.length > 2 && !supportsMultiPid) {
      return '?';
    }

    final speedByte = simulatedSpeedKmh
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .toUpperCase()
        .padLeft(2, '0');
    final pedalByte = (simulatedPedalFraction * 255.0)
        .round()
        .clamp(0, 255)
        .toRadixString(16)
        .toUpperCase()
        .padLeft(2, '0');
    final rpmRaw = (simulatedRpm * 4.0).round().clamp(0, 65535);
    final rpmHex = rpmRaw.toRadixString(16).toUpperCase().padLeft(4, '0');

    final out = StringBuffer('41');
    for (var i = 0; i < payload.length; i += 2) {
      final pid = payload.substring(i, i + 2);
      switch (pid) {
        case '0D':
          if (!supportsSpeedPid) return 'NO DATA';
          out.write('0D$speedByte');
        case '49':
        case '4A':
        case '11':
        case '04':
          out.write('$pid$pedalByte');
        case '0C':
          if (!supportsRpmPid) return 'NO DATA';
          out.write('0C$rpmHex');
        default:
          return 'NO DATA';
      }
    }
    return '$prefix$out';
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _statusController.close();
    await _rxController.close();
  }
}
