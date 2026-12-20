import 'dart:async';

import 'package:flutter/foundation.dart';

import '../physics/telemetry_frame.dart';
import 'obd/elm327_session.dart';
import 'obd/obd_session_isolate.dart';
import 'obd/obd_telemetry_smoother.dart';
import 'obd/transport/obd_device_store.dart';
import 'obd/transport/obd_transport.dart';
import 'obd/transport/obd_transport_factory.dart';
import 'telemetry_source.dart';

/// Immutable UI diagnostics snapshot published by [ObdTelemetrySource].
class ObdDiagnostics {
  const ObdDiagnostics({
    required this.status,
    required this.transportKind,
    this.connectedDevice,
    this.rememberedDevice,
    this.protocolName,
    this.activePids = const <String>[],
    this.activePedalPid,
    this.supportsRpmPid = false,
    this.useDirectRpm = false,
    this.pollRateHz = 0.0,
    this.pollRateHzByTransport = const <ObdTransportKind, double>{},
    this.isSinglePidFallback = false,
    this.isObdStale = false,
    this.isFallbackToSensorsActive = false,
    this.statusMessage = 'Select an OBD-II adapter to connect',
  });

  final ObdConnectionStatus status;
  final ObdTransportKind transportKind;
  final ObdDeviceDescriptor? connectedDevice;
  final ObdDeviceDescriptor? rememberedDevice;
  final String? protocolName;

  /// Mode 01 PIDs currently being polled (e.g. `['0C', '0D', '49']` or `['0D', '49']`).
  final List<String> activePids;
  final String? activePedalPid;

  /// True when the connected ECU advertises RPM PID `0x0C` (false on most EVs).
  final bool supportsRpmPid;

  /// True when the user opted to drive engine RPM directly from PID `0x0C`.
  final bool useDirectRpm;

  /// Measured update rate (Hz) on the active transport.
  final double pollRateHz;

  /// Measured update rates recorded separately per [ObdTransportKind].
  final Map<ObdTransportKind, double> pollRateHzByTransport;

  final bool isSinglePidFallback;

  /// True whenever OBD has had no valid data for > 750 ms.
  final bool isObdStale;

  /// True strictly when OBD is stale (> 750 ms) AND a calibrated sensor fusion
  /// fallback source is actively supplying telemetry (HUD badge).
  final bool isFallbackToSensorsActive;

  final String statusMessage;
}

/// OBD-II / CAN [TelemetrySource] bridging Android wired USB-serial or iOS BLE
/// adapters through:
/// 1. [ObdTransportFactory] + single shared [GuardedObdTransport] allow-list.
/// 2. Background worker [ObdSessionIsolate] (ELM327 init, protocol lock,
///    car-fingerprinted adaptive multi-PID / single-PID polling, adaptive
///    `ATST`, chunk reassembly, Mode 01 parser, Hz).
/// 3. Rate-adaptive [ObdTelemetrySmoother] with 750 ms staleness fallback &
///    automatic stable-data recovery.
///
/// Never blocks the 100 Hz physics / 60 Hz audio tick: [readLatest] performs a
/// lock-free synchronous read with zero awaits and zero I/O.
class ObdTelemetrySource implements TelemetrySource {
  ObdTelemetrySource({
    ObdTransport? transport,
    TargetPlatform? platformOverride,
    ObdTransportKind? initialTransportKind,
    TelemetrySource? fallbackSensorSource,
    ObdDeviceStore? deviceStore,
    Duration pollInterval = Duration.zero,
    Duration initTimeout = const Duration(milliseconds: 2500),
    Duration usbBaudProbeTimeout = const Duration(milliseconds: 600),
    Duration pollTimeout = const Duration(milliseconds: 500),
    List<Duration>? reconnectBackoffDelays,
    int Function()? clockMicros,
  }) : _platformOverride = platformOverride,
       _hasCustomTransportOverride = transport != null,
       _guarded = ObdTransportFactory.createGuarded(
         transportOverride: transport,
         platformOverride: platformOverride,
         preferredKind: initialTransportKind,
       ),
       _fallbackSensorSource = fallbackSensorSource,
       _deviceStore = deviceStore ?? LocalFileObdDeviceStore(),
       _pollInterval = pollInterval,
       _initTimeout = initTimeout,
       _usbBaudProbeTimeout = usbBaudProbeTimeout,
       _pollTimeout = pollTimeout,
       _reconnectBackoffDelays =
           reconnectBackoffDelays ?? defaultReconnectBackoffDelays,
       _clockMicros = clockMicros,
       _calibrationState = ValueNotifier<CalibrationState>(
         const CalibrationState.uncalibrated('Connect OBD-II adapter'),
       ) {
    _diagnostics = ValueNotifier<ObdDiagnostics>(
      ObdDiagnostics(
        status: ObdConnectionStatus.disconnected,
        transportKind: _guarded.kind,
      ),
    );
  }

  static const int maxReconnectAttempts = 4;
  static const List<Duration> defaultReconnectBackoffDelays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
  ];
  static const Duration _stalenessWatchdogInterval = Duration(
    milliseconds: 100,
  );

  final TargetPlatform? _platformOverride;
  final bool _hasCustomTransportOverride;
  GuardedObdTransport _guarded;
  final TelemetrySource? _fallbackSensorSource;
  final ObdDeviceStore _deviceStore;
  final Duration _pollInterval;
  final Duration _initTimeout;
  final Duration _usbBaudProbeTimeout;
  final Duration _pollTimeout;
  final List<Duration> _reconnectBackoffDelays;
  final int Function()? _clockMicros;

  final ObdTelemetrySmoother _smoother = ObdTelemetrySmoother();
  final Stopwatch _clock = Stopwatch();
  final Map<ObdTransportKind, double> _pollRatesByTransport =
      <ObdTransportKind, double>{};

  final ValueNotifier<CalibrationState> _calibrationState;
  late final ValueNotifier<ObdDiagnostics> _diagnostics;
  final ValueNotifier<List<ObdDeviceDescriptor>> _discoveredDevices =
      ValueNotifier<List<ObdDeviceDescriptor>>(const <ObdDeviceDescriptor>[]);
  final ValueNotifier<bool> _useDirectRpm = ValueNotifier<bool>(false);

  StreamSubscription<ObdConnectionStatus>? _statusSub;
  Timer? _reconnectTimer;
  Timer? _stalenessWatchdog;
  ObdSessionIsolate? _worker;
  ObdWorkerCancelToken? _activeCancelToken;
  Elm327InitResult? _initResult;
  ObdDeviceDescriptor? _selectedDevice;
  ObdDeviceDescriptor? _rememberedDevice;

  bool _isRunning = false;
  bool _isDisposed = false;
  bool _fallbackStartedByObd = false;
  bool _disconnectedByRadioError = false;
  bool _explicitlyDisconnected = false;
  int _sessionGeneration = 0;
  int _reconnectAttempts = 0;
  double _lastDiagnosticsPublishSec = -10.0;

  @override
  TelemetrySourceKind get kind => TelemetrySourceKind.obd;

  @override
  ValueListenable<CalibrationState> get calibrationState => _calibrationState;

  ValueListenable<ObdDiagnostics> get diagnostics => _diagnostics;
  ValueListenable<List<ObdDeviceDescriptor>> get discoveredDevices =>
      _discoveredDevices;
  ValueListenable<bool> get useDirectRpm => _useDirectRpm;

  ObdDeviceDescriptor? get selectedDevice => _selectedDevice;
  ObdDeviceDescriptor? get rememberedDevice => _rememberedDevice;
  ObdTransportKind get transportKind => _guarded.kind;

  /// True on Android when no custom test transport override is injected,
  /// allowing the user to switch between wired USB-serial and wireless BLE.
  bool get canSwitchTransport =>
      !_hasCustomTransportOverride &&
      (_platformOverride ?? defaultTargetPlatform) == TargetPlatform.android;

  /// Switches the active Android OBD-II transport between [ObdTransportKind.usbSerial]
  /// and [ObdTransportKind.ble], cleanly tearing down any active worker/link
  /// and enforcing the shared read-only allow-list on the new transport.
  Future<void> setTransportKind(ObdTransportKind nextKind) async {
    if (_isDisposed || !canSwitchTransport) return;
    if (nextKind != ObdTransportKind.usbSerial &&
        nextKind != ObdTransportKind.ble) {
      return;
    }
    if (nextKind == _guarded.kind) return;

    final gen = ++_sessionGeneration;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _disconnectedByRadioError = false;
    _explicitlyDisconnected = false;
    _reconnectAttempts = 0;

    await _disposeWorker();
    await _statusSub?.cancel();
    _statusSub = null;
    await _guarded.disconnect();
    await _guarded.dispose();
    if (_isDisposed || gen != _sessionGeneration) return;

    _guarded = ObdTransportFactory.createGuarded(
      platformOverride: _platformOverride,
      preferredKind: nextKind,
    );
    _selectedDevice = null;
    _rememberedDevice = null;
    _initResult = null;
    _discoveredDevices.value = const <ObdDeviceDescriptor>[];
    _smoother.reset();

    if (_isRunning) {
      _statusSub = _guarded.statusStream.listen(_onTransportStatus);
    }

    _diagnostics.value = ObdDiagnostics(
      status: ObdConnectionStatus.disconnected,
      transportKind: _guarded.kind,
      useDirectRpm: _useDirectRpm.value,
      pollRateHzByTransport: Map<ObdTransportKind, double>.unmodifiable(
        _pollRatesByTransport,
      ),
      statusMessage: nextKind == ObdTransportKind.ble
          ? 'Scan to pick a BLE OBD-II adapter'
          : 'Select a USB-serial OBD-II adapter',
    );
    _calibrationState.value = const CalibrationState.uncalibrated(
      'Connect OBD-II adapter',
    );

    if (!_isRunning) return;

    final remembered = await _deviceStore.loadLastDevice(_guarded.kind);
    if (_isDisposed || !_isRunning || gen != _sessionGeneration) return;
    if (remembered != null) {
      _rememberedDevice = remembered;
      _selectedDevice = remembered;
      _publishDiagnostics(
        status: _diagnostics.value.status,
        rememberedDevice: remembered,
        message: 'Remembered ${remembered.name} — connecting...',
      );
      unawaited(connectDevice(remembered));
    }
  }

  /// Enables or disables direct real-RPM tracking (when ECU supports PID 0x0C).
  void setUseDirectRpm(bool enabled) {
    if (_isDisposed || _useDirectRpm.value == enabled) return;
    _useDirectRpm.value = enabled;
    _publishDiagnostics(
      status: _diagnostics.value.status,
      useDirectRpm: enabled,
      message: _diagnostics.value.statusMessage,
    );
  }

  double _nowSec() =>
      (_clockMicros?.call() ?? _clock.elapsedMicroseconds) / 1000000.0;

  @override
  Future<void> start() async {
    if (_isRunning || _isDisposed) return;
    _isRunning = true;
    final gen = ++_sessionGeneration;
    _clock
      ..reset()
      ..start();
    _smoother.reset();
    _statusSub ??= _guarded.statusStream.listen(_onTransportStatus);
    _startStalenessWatchdog();

    final remembered = await _deviceStore.loadLastDevice(_guarded.kind);
    if (_isDisposed || !_isRunning || gen != _sessionGeneration) return;
    if (remembered != null) {
      _rememberedDevice = remembered;
      _selectedDevice ??= remembered;
      _publishDiagnostics(
        status: _diagnostics.value.status,
        rememberedDevice: remembered,
        message: 'Remembered ${remembered.name} — connecting...',
      );
    }

    final target = _selectedDevice;
    if (target != null &&
        !_explicitlyDisconnected &&
        _guarded.currentStatus == ObdConnectionStatus.disconnected) {
      unawaited(connectDevice(target));
    }
  }

  @override
  Future<void> stop() async {
    if (!_isRunning) return;
    _isRunning = false;
    _sessionGeneration++;
    _disconnectedByRadioError = false;
    _stopStalenessWatchdog();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _disposeWorker();
    await _guarded.disconnect();
    await _stopManagedFallback();
    _clock.stop();
  }

  /// Called on app foreground resume: if OBD is active and dropped while the
  /// OS suspended Bluetooth/USB, restarts a clean reconnect automatically.
  Future<void> onAppResumed() async {
    if (_isDisposed || !_isRunning || _explicitlyDisconnected) return;
    final device = _selectedDevice ?? _rememberedDevice;
    if (device == null || _worker != null) return;
    final status = _diagnostics.value.status;
    if (status == ObdConnectionStatus.error ||
        status == ObdConnectionStatus.disconnected) {
      _reconnectAttempts = 0;
      _disconnectedByRadioError = false;
      unawaited(connectDevice(device, isReconnectAttempt: true));
    }
  }

  /// Scans for USB-serial (Android) or BLE (iOS) OBD-II adapters.
  /// Cancels any in-flight connect/auto-connect first so BLE scan & connect
  /// never collide.
  Future<List<ObdDeviceDescriptor>> scanAdapters({
    bool includeAllDevices = false,
  }) async {
    if (_isDisposed) return const <ObdDeviceDescriptor>[];
    final scanGen = ++_sessionGeneration;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _disposeWorker();
    await _guarded.disconnect();
    if (_isDisposed || scanGen != _sessionGeneration) {
      return const <ObdDeviceDescriptor>[];
    }

    _publishDiagnostics(
      status: ObdConnectionStatus.scanning,
      isObdStale: false,
      isFallbackToSensorsActive: false,
      message: _guarded.kind == ObdTransportKind.ble
          ? 'Scanning for BLE OBD-II adapters...'
          : 'Scanning for USB OBD-II adapters...',
    );

    final devices = await _guarded.scanDevices(
      includeAllDevices: includeAllDevices,
    );
    if (_isDisposed || scanGen != _sessionGeneration) {
      return const <ObdDeviceDescriptor>[];
    }

    _discoveredDevices.value = List<ObdDeviceDescriptor>.unmodifiable(devices);
    _publishDiagnostics(
      status: _guarded.currentStatus,
      message: devices.isEmpty
          ? (_guarded.lastError ?? 'No OBD-II adapters found')
          : 'Found ${devices.length} adapter(s)',
    );
    return devices;
  }

  /// Connects to [device], persists user selection, spawns the background
  /// [ObdSessionIsolate], initializes ELM327, resolves car-fingerprinted poll
  /// strategy, and begins back-to-back polling.
  Future<void> connectDevice(
    ObdDeviceDescriptor device, {
    bool isReconnectAttempt = false,
  }) async {
    if (_isDisposed) return;
    _selectedDevice = device;
    _rememberedDevice = device;
    _explicitlyDisconnected = false;
    _disconnectedByRadioError = false;
    if (!isReconnectAttempt) {
      _reconnectAttempts = 0;
      unawaited(_deviceStore.saveLastDevice(device));
    }

    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final gen = ++_sessionGeneration;

    await _disposeWorker();
    await _guarded.disconnect();
    if (_isDisposed || gen != _sessionGeneration) return;

    if (!_clock.isRunning) {
      _clock.start();
    }
    _smoother.reset();
    _initResult = null;
    _lastDiagnosticsPublishSec = -10.0;

    _publishDiagnostics(
      status: isReconnectAttempt
          ? ObdConnectionStatus.reconnecting
          : ObdConnectionStatus.connecting,
      rememberedDevice: _rememberedDevice,
      message: isReconnectAttempt
          ? 'Reconnecting to ${device.name} (attempt $_reconnectAttempts)...'
          : 'Connecting to ${device.name}...',
    );

    try {
      await _guarded.connect(device);
      if (_isDisposed || gen != _sessionGeneration) return;

      _publishDiagnostics(
        status: ObdConnectionStatus.initializing,
        message: 'Initializing ELM327 & locking ECU protocol...',
      );

      final spawned = await _spawnWorkerWithBaudFallback(
        gen,
        deviceId: device.id,
      );
      if (_isDisposed || gen != _sessionGeneration) {
        await spawned.worker.dispose();
        return;
      }

      _worker = spawned.worker;
      _initResult = spawned.initResult;
      _reconnectAttempts = 0;

      if (!spawned.initResult.supportsRpmPid && _useDirectRpm.value) {
        _useDirectRpm.value = false;
      }

      _calibrationState.value = CalibrationState.ready(
        'OBD connected • ${spawned.initResult.protocolName}',
      );
      _publishDiagnostics(
        status: ObdConnectionStatus.connected,
        protocolName: spawned.initResult.protocolName,
        activePids: spawned.initResult.activePids,
        activePedalPid: spawned.initResult.preferredPedalPid,
        supportsRpmPid: spawned.initResult.supportsRpmPid,
        useDirectRpm: _useDirectRpm.value,
        isSinglePidFallback: false,
        isObdStale: false,
        isFallbackToSensorsActive: false,
        message: 'Connected • ${spawned.initResult.protocolName}',
      );
    } catch (e) {
      if (_isDisposed || gen != _sessionGeneration) return;
      await _disposeWorker();
      await _guarded.disconnect();
      if (_isDisposed || gen != _sessionGeneration) return;

      if (isReconnectAttempt && _isRunning) {
        _scheduleReconnect('Reconnect failed: $e');
        return;
      }

      _calibrationState.value = CalibrationState(
        status: CalibrationStatus.failed,
        message: 'OBD error: $e',
      );
      _publishDiagnostics(
        status: ObdConnectionStatus.error,
        isObdStale: true,
        isFallbackToSensorsActive: _canUseSensorFallback(),
        message: _guarded.lastError ?? 'OBD init failed: $e',
      );
    }
  }

  /// Disconnects cleanly without auto-reconnecting.
  Future<void> disconnectDevice() async {
    _explicitlyDisconnected = true;
    _disconnectedByRadioError = false;
    _sessionGeneration++;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _disposeWorker();
    await _guarded.disconnect();
    await _stopManagedFallback();
    _smoother.reset();
    _initResult = null;
    if (!_isDisposed) {
      _calibrationState.value = const CalibrationState.uncalibrated(
        'OBD disconnected',
      );
      _publishDiagnostics(
        status: ObdConnectionStatus.disconnected,
        activePids: const <String>[],
        supportsRpmPid: false,
        pollRateHz: 0.0,
        isObdStale: false,
        isFallbackToSensorsActive: false,
        message: 'Disconnected',
      );
    }
  }

  Future<({ObdSessionIsolate worker, Elm327InitResult initResult})>
  _spawnWorkerWithBaudFallback(
    int generation, {
    required String deviceId,
  }) async {
    if (!_guarded.supportsBaudReconfiguration) {
      return _spawnWorker(generation, deviceId: deviceId);
    }

    Object? lastError;
    final rates = _guarded.candidateBaudRates;
    for (var i = 0; i < rates.length; i++) {
      if (_isDisposed || generation != _sessionGeneration) {
        throw StateError('OBD session cancelled during baud probe');
      }
      try {
        await _guarded.reconfigureBaudRate(rates[i]);
        return await _spawnWorker(
          generation,
          deviceId: deviceId,
          // Fast 600 ms ATZ probe for wrong baud rates before trying the next.
          atzTimeout: i < rates.length - 1
              ? _usbBaudProbeTimeout
              : _initTimeout,
        );
      } catch (e) {
        lastError = e;
      }
    }
    throw lastError ?? StateError('Failed to initialize USB ELM327');
  }

  Future<({ObdSessionIsolate worker, Elm327InitResult initResult})>
  _spawnWorker(
    int generation, {
    required String deviceId,
    Duration? atzTimeout,
  }) {
    _activeCancelToken?.cancel();
    final cancelToken = ObdWorkerCancelToken();
    _activeCancelToken = cancelToken;

    return ObdSessionIsolate.spawnAndStart(
      transport: _guarded,
      pollInterval: _pollInterval,
      initTimeout: _initTimeout,
      atzTimeout: atzTimeout,
      pollTimeout: _pollTimeout,
      cancelToken: cancelToken,
      loadStrategyForVehicle: (vehicleFingerprint) =>
          _deviceStore.loadPollStrategy(deviceId, vehicleFingerprint),
      onStrategySelected: (vehicleFingerprint, saved) {
        if (!_isDisposed && generation == _sessionGeneration) {
          unawaited(
            _deviceStore.savePollStrategy(deviceId, vehicleFingerprint, saved),
          );
        }
      },
      onStrategyInvalidated: (vehicleFingerprint) {
        if (!_isDisposed && generation == _sessionGeneration) {
          unawaited(
            _deviceStore.clearPollStrategy(deviceId, vehicleFingerprint),
          );
        }
      },
      onActivePidsChanged: (activePids, supportsRpm) {
        if (_isDisposed || generation != _sessionGeneration) return;
        if (!supportsRpm && _useDirectRpm.value) {
          _useDirectRpm.value = false;
        }
        _publishDiagnostics(
          status: _diagnostics.value.status,
          activePids: activePids,
          supportsRpmPid: supportsRpm,
          useDirectRpm: _useDirectRpm.value,
          message: _diagnostics.value.statusMessage,
        );
      },
      onSample: (sample) => _onWorkerSample(sample, generation),
      onLinkLost: (reason) => _onWorkerLinkLost(reason, generation),
    );
  }

  void _onWorkerSample(ObdWorkerSample sample, int generation) {
    if (_isDisposed || generation != _sessionGeneration) return;
    final now = _nowSec();
    _smoother.ingestSample(
      sample.reading,
      now,
      measuredRateHz: sample.measuredRateHz > 0.0
          ? sample.measuredRateHz
          : null,
      sampleDtSec: sample.interSampleDtSec,
    );

    if (sample.measuredRateHz > 0.0) {
      _pollRatesByTransport[_guarded.kind] = sample.measuredRateHz;
    }

    final isStaleNow = _smoother.isStaleFallbackActiveAt(now);
    final sensorFallbackNow = isStaleNow && _canUseSensorFallback();
    if (!isStaleNow && _fallbackStartedByObd) {
      unawaited(_stopManagedFallback());
    }

    final rateChangedEnough = (now - _lastDiagnosticsPublishSec) >= 0.5;
    final staleChanged = isStaleNow != _diagnostics.value.isObdStale;
    final fallbackChanged =
        sensorFallbackNow != _diagnostics.value.isFallbackToSensorsActive;
    final singleFallbackChanged =
        sample.isSinglePidFallback != _diagnostics.value.isSinglePidFallback;

    if (rateChangedEnough ||
        staleChanged ||
        fallbackChanged ||
        singleFallbackChanged) {
      _lastDiagnosticsPublishSec = now;
      final init = _initResult;
      final hz = _pollRatesByTransport[_guarded.kind] ?? sample.measuredRateHz;
      _publishDiagnostics(
        status: ObdConnectionStatus.connected,
        protocolName: init?.protocolName,
        activePids: _diagnostics.value.activePids.isNotEmpty
            ? _diagnostics.value.activePids
            : init?.activePids,
        activePedalPid: init?.preferredPedalPid,
        supportsRpmPid: _diagnostics.value.supportsRpmPid,
        useDirectRpm: _useDirectRpm.value,
        pollRateHz: hz,
        isSinglePidFallback: sample.isSinglePidFallback,
        isObdStale: isStaleNow,
        isFallbackToSensorsActive: sensorFallbackNow,
        message: isStaleNow
            ? (sensorFallbackNow
                  ? 'OBD recovering — sensor fallback active'
                  : 'OBD recovering — waiting for stable ECU data')
            : 'OBD ${hz.toStringAsFixed(0)} Hz • ${init?.protocolName ?? 'CAN'}',
      );
    }
  }

  void _onWorkerLinkLost(String reason, int generation) {
    if (_isDisposed || generation != _sessionGeneration) return;
    unawaited(_disposeWorker());
    _scheduleReconnect(reason);
  }

  void _onTransportStatus(ObdConnectionStatus status) {
    if (_isDisposed || !_isRunning) return;
    if (status == ObdConnectionStatus.error) {
      if (_worker != null || _selectedDevice != null) {
        _disconnectedByRadioError = true;
      }
      _sessionGeneration++;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      unawaited(_disposeWorker());
      _publishDiagnostics(
        status: ObdConnectionStatus.error,
        isObdStale: true,
        isFallbackToSensorsActive: _canUseSensorFallback(),
        message: _guarded.lastError ?? 'OBD adapter error',
      );
      return;
    }
    if (status == ObdConnectionStatus.disconnected) {
      if (_worker != null) {
        unawaited(_disposeWorker());
        _scheduleReconnect(_guarded.lastError ?? 'OBD adapter disconnected');
      } else if (_disconnectedByRadioError &&
          !_explicitlyDisconnected &&
          _selectedDevice != null) {
        // Bluetooth radio recovered (poweredOff -> ready) -> auto-reconnect!
        _disconnectedByRadioError = false;
        _reconnectAttempts = 0;
        _scheduleReconnect('Bluetooth ready');
      }
    }
  }

  void _startStalenessWatchdog() {
    _stalenessWatchdog?.cancel();
    _stalenessWatchdog = Timer.periodic(
      _stalenessWatchdogInterval,
      (_) => _checkStaleness(),
    );
  }

  void _stopStalenessWatchdog() {
    _stalenessWatchdog?.cancel();
    _stalenessWatchdog = null;
  }

  void _checkStaleness() {
    if (_isDisposed || !_isRunning) return;
    final now = _nowSec();
    final isStale = _smoother.isStaleFallbackActiveAt(now);
    final sensorFallbackActive = isStale && _canUseSensorFallback();
    final currentlyStale = _diagnostics.value.isObdStale;
    final currentlyFallback = _diagnostics.value.isFallbackToSensorsActive;

    if (isStale && _worker != null) {
      if (_fallbackSensorSource != null && !_fallbackStartedByObd) {
        _fallbackStartedByObd = true;
        unawaited(_fallbackSensorSource.start());
      }
      if (!currentlyStale || sensorFallbackActive != currentlyFallback) {
        _publishDiagnostics(
          status: _diagnostics.value.status,
          isObdStale: true,
          isFallbackToSensorsActive: sensorFallbackActive,
          message: sensorFallbackActive
              ? 'OBD stale (>750 ms) — sensor fusion fallback'
              : 'OBD stale (>750 ms) — waiting for ECU data',
        );
      }
    } else if (!isStale && (currentlyStale || currentlyFallback)) {
      unawaited(_stopManagedFallback());
      final init = _initResult;
      final hz = _pollRatesByTransport[_guarded.kind] ?? 0.0;
      _publishDiagnostics(
        status: ObdConnectionStatus.connected,
        isObdStale: false,
        isFallbackToSensorsActive: false,
        message:
            'OBD ${hz.toStringAsFixed(0)} Hz • ${init?.protocolName ?? 'CAN'}',
      );
    }
  }

  Future<void> _stopManagedFallback() async {
    if (!_fallbackStartedByObd) return;
    _fallbackStartedByObd = false;
    try {
      await _fallbackSensorSource?.stop();
    } catch (_) {}
  }

  void _scheduleReconnect(String reason) {
    if (_isDisposed || !_isRunning) return;
    if (_fallbackSensorSource != null && !_fallbackStartedByObd) {
      _fallbackStartedByObd = true;
      unawaited(_fallbackSensorSource.start());
    }

    final sensorFallback = _canUseSensorFallback();
    final device = _selectedDevice;
    final maxAttempts = _reconnectBackoffDelays.length;
    if (device == null || _reconnectAttempts >= maxAttempts) {
      _publishDiagnostics(
        status: ObdConnectionStatus.error,
        isObdStale: true,
        isFallbackToSensorsActive: sensorFallback,
        message: '$reason (tap Connect to retry)',
      );
      return;
    }

    final delay = _reconnectBackoffDelays[_reconnectAttempts];
    _reconnectAttempts++;
    final gen = _sessionGeneration;
    final delayLabel = delay.inSeconds >= 1
        ? '${delay.inSeconds}s'
        : '${delay.inMilliseconds}ms';
    _publishDiagnostics(
      status: ObdConnectionStatus.reconnecting,
      isObdStale: true,
      isFallbackToSensorsActive: sensorFallback,
      message: '$reason — reconnecting in $delayLabel...',
    );

    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(delay, () {
      if (_isDisposed || !_isRunning || gen != _sessionGeneration) return;
      unawaited(connectDevice(device, isReconnectAttempt: true));
    });
  }

  bool _canUseSensorFallback() {
    final fallback = _fallbackSensorSource;
    return fallback != null && fallback.calibrationState.value.isCalibrated;
  }

  Future<void> _disposeWorker() async {
    _activeCancelToken?.cancel();
    _activeCancelToken = null;
    final w = _worker;
    _worker = null;
    if (w != null) {
      await w.dispose();
    }
  }

  void _publishDiagnostics({
    required ObdConnectionStatus status,
    required String message,
    ObdDeviceDescriptor? rememberedDevice,
    String? protocolName,
    List<String>? activePids,
    String? activePedalPid,
    bool? supportsRpmPid,
    bool? useDirectRpm,
    double? pollRateHz,
    bool? isSinglePidFallback,
    bool? isObdStale,
    bool? isFallbackToSensorsActive,
  }) {
    if (_isDisposed) return;
    final prev = _diagnostics.value;
    _diagnostics.value = ObdDiagnostics(
      status: status,
      transportKind: _guarded.kind,
      connectedDevice: _selectedDevice,
      rememberedDevice: rememberedDevice ?? _rememberedDevice,
      protocolName: protocolName ?? prev.protocolName,
      activePids: activePids ?? prev.activePids,
      activePedalPid: activePedalPid ?? prev.activePedalPid,
      supportsRpmPid: supportsRpmPid ?? prev.supportsRpmPid,
      useDirectRpm: useDirectRpm ?? _useDirectRpm.value,
      pollRateHz: pollRateHz ?? prev.pollRateHz,
      pollRateHzByTransport: Map<ObdTransportKind, double>.unmodifiable(
        _pollRatesByTransport,
      ),
      isSinglePidFallback: isSinglePidFallback ?? prev.isSinglePidFallback,
      isObdStale: isObdStale ?? prev.isObdStale,
      isFallbackToSensorsActive:
          isFallbackToSensorsActive ?? prev.isFallbackToSensorsActive,
      statusMessage: message,
    );
  }

  /// Lock-free synchronous read for the 100 Hz physics tick.
  /// Never awaits, never does I/O, and falls back smoothly when OBD is stale
  /// for > 750 ms (never freezes engine audio).
  @override
  TelemetryFrame readLatest() {
    final now = _nowSec();
    final isStale = _smoother.isStaleFallbackActiveAt(now);
    if (isStale && _canUseSensorFallback()) {
      return _fallbackSensorSource!.readLatest();
    }
    return _smoother.sampleAt(now, useDirectRpm: _useDirectRpm.value);
  }

  @override
  Future<void> calibrate() async {
    final device = _selectedDevice ?? _rememberedDevice;
    if (device != null) {
      await connectDevice(device);
    }
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await stop();
    await _statusSub?.cancel();
    _statusSub = null;
    await _guarded.dispose();
    _calibrationState.dispose();
    _diagnostics.dispose();
    _discoveredDevices.dispose();
    _useDirectRpm.dispose();
  }
}
