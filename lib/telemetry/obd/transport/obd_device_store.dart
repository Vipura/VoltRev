import 'dart:convert';
import 'dart:io';

import '../elm327_parser.dart';
import 'obd_transport.dart';

/// Persistence contract for remembering the user's chosen OBD-II adapter per
/// transport and the fastest measured polling strategy per `(adapter, car)`
/// pair (keyed by adapter ID + read-only Mode 01 vehicle fingerprint).
abstract class ObdDeviceStore {
  static String strategyKey(String deviceId, String vehicleFingerprint) =>
      '$deviceId::$vehicleFingerprint';

  Future<ObdDeviceDescriptor?> loadLastDevice(ObdTransportKind kind);
  Future<void> saveLastDevice(ObdDeviceDescriptor device);
  Future<void> clearLastDevice(ObdTransportKind kind);

  Future<ObdSavedPollStrategy?> loadPollStrategy(
    String deviceId,
    String vehicleFingerprint,
  );
  Future<void> savePollStrategy(
    String deviceId,
    String vehicleFingerprint,
    ObdSavedPollStrategy saved,
  );
  Future<void> clearPollStrategy(String deviceId, String vehicleFingerprint);
}

/// Pure in-memory store used in unit tests and as an automatic fallback.
class InMemoryObdDeviceStore implements ObdDeviceStore {
  final Map<ObdTransportKind, ObdDeviceDescriptor> _devices =
      <ObdTransportKind, ObdDeviceDescriptor>{};
  final Map<String, ObdSavedPollStrategy> _strategies =
      <String, ObdSavedPollStrategy>{};

  @override
  Future<ObdDeviceDescriptor?> loadLastDevice(ObdTransportKind kind) async =>
      _devices[kind];

  @override
  Future<void> saveLastDevice(ObdDeviceDescriptor device) async {
    _devices[device.transportKind] = device;
  }

  @override
  Future<void> clearLastDevice(ObdTransportKind kind) async {
    _devices.remove(kind);
  }

  @override
  Future<ObdSavedPollStrategy?> loadPollStrategy(
    String deviceId,
    String vehicleFingerprint,
  ) async =>
      _strategies[ObdDeviceStore.strategyKey(deviceId, vehicleFingerprint)];

  @override
  Future<void> savePollStrategy(
    String deviceId,
    String vehicleFingerprint,
    ObdSavedPollStrategy saved,
  ) async {
    _strategies[ObdDeviceStore.strategyKey(deviceId, vehicleFingerprint)] =
        saved;
  }

  @override
  Future<void> clearPollStrategy(
    String deviceId,
    String vehicleFingerprint,
  ) async {
    _strategies.remove(
      ObdDeviceStore.strategyKey(deviceId, vehicleFingerprint),
    );
  }
}

/// Zero-dependency local file-backed [ObdDeviceStore] with automatic in-memory
/// fallback when local storage is unavailable.
class LocalFileObdDeviceStore implements ObdDeviceStore {
  LocalFileObdDeviceStore({String? filePath})
    : _filePath =
          filePath ?? '${Directory.systemTemp.path}/voltrev_obd_devices.json';

  final String _filePath;
  final InMemoryObdDeviceStore _fallback = InMemoryObdDeviceStore();

  static const String _strategiesKey = '_pollStrategiesV2';

  Future<Map<String, Object?>> _readRoot() async {
    try {
      final file = File(_filePath);
      if (!await file.exists()) return <String, Object?>{};
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, Object?>) {
        return Map<String, Object?>.of(decoded);
      }
    } catch (_) {}
    return <String, Object?>{};
  }

  Future<void> _writeRoot(Map<String, Object?> root) async {
    try {
      await File(_filePath).writeAsString(jsonEncode(root), flush: true);
    } catch (_) {
      // Keep in-memory copy cleanly if filesystem write is restricted.
    }
  }

  @override
  Future<ObdDeviceDescriptor?> loadLastDevice(ObdTransportKind kind) async {
    final cached = await _fallback.loadLastDevice(kind);
    if (cached != null) return cached;
    final root = await _readRoot();
    final entry = root[kind.name];
    if (entry is! Map<String, Object?>) return null;
    final descriptor = ObdDeviceDescriptor.fromJson(entry);
    if (descriptor != null) {
      await _fallback.saveLastDevice(descriptor);
    }
    return descriptor;
  }

  @override
  Future<void> saveLastDevice(ObdDeviceDescriptor device) async {
    await _fallback.saveLastDevice(device);
    final root = await _readRoot();
    root[device.transportKind.name] = device.toJson();
    await _writeRoot(root);
  }

  @override
  Future<void> clearLastDevice(ObdTransportKind kind) async {
    await _fallback.clearLastDevice(kind);
    final root = await _readRoot();
    root.remove(kind.name);
    await _writeRoot(root);
  }

  @override
  Future<ObdSavedPollStrategy?> loadPollStrategy(
    String deviceId,
    String vehicleFingerprint,
  ) async {
    final cached = await _fallback.loadPollStrategy(
      deviceId,
      vehicleFingerprint,
    );
    if (cached != null) return cached;
    final root = await _readRoot();
    final strategies = root[_strategiesKey];
    if (strategies is! Map<String, Object?>) return null;
    final key = ObdDeviceStore.strategyKey(deviceId, vehicleFingerprint);
    final parsed = ObdSavedPollStrategy.fromJson(strategies[key]);
    if (parsed != null) {
      await _fallback.savePollStrategy(deviceId, vehicleFingerprint, parsed);
    }
    return parsed;
  }

  @override
  Future<void> savePollStrategy(
    String deviceId,
    String vehicleFingerprint,
    ObdSavedPollStrategy saved,
  ) async {
    await _fallback.savePollStrategy(deviceId, vehicleFingerprint, saved);
    final root = await _readRoot();
    final existing = root[_strategiesKey];
    final strategies = existing is Map<String, Object?>
        ? Map<String, Object?>.of(existing)
        : <String, Object?>{};
    final key = ObdDeviceStore.strategyKey(deviceId, vehicleFingerprint);
    strategies[key] = saved.toJson();
    root[_strategiesKey] = strategies;
    await _writeRoot(root);
  }

  @override
  Future<void> clearPollStrategy(
    String deviceId,
    String vehicleFingerprint,
  ) async {
    await _fallback.clearPollStrategy(deviceId, vehicleFingerprint);
    final root = await _readRoot();
    final existing = root[_strategiesKey];
    if (existing is! Map<String, Object?>) return;
    final strategies = Map<String, Object?>.of(existing)
      ..remove(ObdDeviceStore.strategyKey(deviceId, vehicleFingerprint));
    root[_strategiesKey] = strategies;
    await _writeRoot(root);
  }
}
