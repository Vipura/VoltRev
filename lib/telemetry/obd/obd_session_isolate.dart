import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'elm327_parser.dart';
import 'elm327_session.dart';
import 'transport/obd_transport.dart';

/// Compact decoded telemetry sample published from the OBD worker isolate to
/// the main isolate. Pure Dart: no Flutter imports.
class ObdWorkerSample {
  const ObdWorkerSample({
    required this.reading,
    required this.sampleTimestampMicros,
    required this.interSampleDtSec,
    required this.measuredRateHz,
    required this.isSinglePidFallback,
  });

  final ObdPidReading reading;
  final int sampleTimestampMicros;

  /// Monotonic elapsed seconds since the previous valid sample as measured
  /// inside the worker isolate (unaffected by main-isolate UI jank).
  final double? interSampleDtSec;
  final double measuredRateHz;
  final bool isSinglePidFallback;
}

/// Cooperative cancellation token allowing [ObdTelemetrySource] to immediately
/// terminate an [ObdSessionIsolate] even while it is still awaiting `Isolate.spawn`
/// or ELM327 `ATZ`/`0100` initialization.
class ObdWorkerCancelToken {
  bool _isCancelled = false;
  void Function()? _onCancel;

  bool get isCancelled => _isCancelled;

  void attach(void Function() onCancel) {
    if (_isCancelled) {
      onCancel();
      return;
    }
    _onCancel = onCancel;
  }

  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    final cb = _onCancel;
    _onCancel = null;
    cb?.call();
  }
}

/// Runs [Elm327Session] (chunk reassembly, allow-list validation, protocol
/// locking, Mode 01 parsing, car-fingerprinted adaptive multi-PID / single-PID
/// polling, adaptive `ATST`, and Hz rate measurement) inside a dedicated
/// background [Isolate].
class ObdSessionIsolate {
  ObdSessionIsolate._({
    required Isolate isolate,
    required ReceivePort mainReceivePort,
    required SendPort workerSendPort,
    required StreamSubscription<dynamic> mainPortSub,
    required StreamSubscription<Uint8List> rxSub,
  }) : _isolate = isolate,
       _mainReceivePort = mainReceivePort,
       _workerSendPort = workerSendPort,
       _mainPortSub = mainPortSub,
       _rxSub = rxSub;

  final Isolate _isolate;
  final ReceivePort _mainReceivePort;
  final SendPort _workerSendPort;
  final StreamSubscription<dynamic> _mainPortSub;
  final StreamSubscription<Uint8List> _rxSub;
  bool _isDisposed = false;

  /// Spawns the worker isolate, initializes ELM327, resolves any saved
  /// `(adapter, vehicleFingerprint)` strategy, and begins back-to-back polling.
  static Future<({ObdSessionIsolate worker, Elm327InitResult initResult})>
  spawnAndStart({
    required GuardedObdTransport transport,
    required Duration pollInterval,
    required Duration initTimeout,
    Duration? atzTimeout,
    required Duration pollTimeout,
    required void Function(ObdWorkerSample sample) onSample,
    required void Function(String reason) onLinkLost,
    Future<ObdSavedPollStrategy?> Function(String vehicleFingerprint)?
    loadStrategyForVehicle,
    void Function(String vehicleFingerprint, ObdSavedPollStrategy winner)?
    onStrategySelected,
    void Function(String vehicleFingerprint)? onStrategyInvalidated,
    void Function(List<String> activePids, bool supportsRpmPid)?
    onActivePidsChanged,
    ObdWorkerCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw StateError('OBD worker cancelled before spawn');
    }

    final mainReceivePort = ReceivePort();
    final readyCompleter = Completer<SendPort>();
    final initCompleter = Completer<Elm327InitResult>();

    Isolate? spawnedIsolate;
    SendPort? workerPort;
    StreamSubscription<Uint8List>? rxSub;
    StreamSubscription<dynamic>? mainPortSub;
    String? vehicleFingerprint;
    var disposedEarly = false;

    void abortImmediately([Object? error]) {
      if (disposedEarly) return;
      disposedEarly = true;
      try {
        workerPort?.send(const <String, Object?>{'type': 'stop'});
      } catch (_) {}
      unawaited(rxSub?.cancel());
      unawaited(mainPortSub?.cancel());
      mainReceivePort.close();
      spawnedIsolate?.kill(priority: Isolate.immediate);
      final err = error ?? StateError('OBD worker cancelled');
      if (!readyCompleter.isCompleted) readyCompleter.completeError(err);
      if (!initCompleter.isCompleted) initCompleter.completeError(err);
    }

    cancelToken?.attach(
      () => abortImmediately(StateError('OBD worker cancelled')),
    );

    mainPortSub = mainReceivePort.listen((dynamic rawMsg) {
      if (disposedEarly) return;
      if (rawMsg is SendPort) {
        if (!readyCompleter.isCompleted) {
          workerPort = rawMsg;
          readyCompleter.complete(rawMsg);
        }
        return;
      }
      if (rawMsg is! Map<Object?, Object?>) return;
      final type = rawMsg['type'];
      switch (type) {
        case 'writeReq':
          final reqId = rawMsg['id']! as int;
          final cmd = rawMsg['cmd']! as String;
          unawaited(
            transport
                .sendCommand(cmd)
                .then((_) {
                  if (!disposedEarly) {
                    workerPort?.send(<String, Object?>{
                      'type': 'writeOk',
                      'id': reqId,
                    });
                  }
                })
                .catchError((Object err) {
                  if (!disposedEarly) {
                    workerPort?.send(<String, Object?>{
                      'type': 'writeErr',
                      'id': reqId,
                      'error': '$err',
                    });
                  }
                }),
          );
        case 'initDone':
          final fp = rawMsg['vehicleFingerprint']! as String;
          vehicleFingerprint = fp;
          if (!initCompleter.isCompleted) {
            final supportedList = (rawMsg['supportedPids']! as List<Object?>)
                .cast<String>();
            final activeList = (rawMsg['activePids']! as List<Object?>)
                .cast<String>();
            final initResult = Elm327InitResult(
              protocolCode: rawMsg['protocolCode']! as String,
              protocolName: rawMsg['protocolName']! as String,
              isCanProtocol: rawMsg['isCanProtocol']! as bool,
              supportedPids: Set<String>.unmodifiable(supportedList),
              supportsRpmPid: rawMsg['supportsRpmPid']! as bool,
              supportsSpeedPid: rawMsg['supportsSpeedPid']! as bool,
              preferredPedalPid: rawMsg['preferredPedalPid'] as String?,
              activePids: List<String>.unmodifiable(activeList),
              vehicleFingerprint: fp,
            );
            // Lookup saved strategy for this specific (adapter, car) pair before
            // starting the poll loop.
            final lookupFuture = loadStrategyForVehicle != null
                ? loadStrategyForVehicle(fp)
                : Future<ObdSavedPollStrategy?>.value(null);
            unawaited(
              lookupFuture.then(
                (saved) {
                  if (disposedEarly) return;
                  workerPort?.send(<String, Object?>{
                    'type': 'beginPolling',
                    'strategyIndex': saved?.strategy.index,
                    'baselineHz': saved?.baselineRateHz ?? 0.0,
                  });
                  if (!initCompleter.isCompleted) {
                    initCompleter.complete(initResult);
                  }
                },
                onError: (_) {
                  if (disposedEarly) return;
                  workerPort?.send(const <String, Object?>{
                    'type': 'beginPolling',
                    'strategyIndex': null,
                    'baselineHz': 0.0,
                  });
                  if (!initCompleter.isCompleted) {
                    initCompleter.complete(initResult);
                  }
                },
              ),
            );
          }
        case 'initErr':
          if (!initCompleter.isCompleted) {
            initCompleter.completeError(
              Elm327SessionException(rawMsg['error']! as String),
            );
          }
        case 'strategySelected':
          final fp = vehicleFingerprint;
          final idx = rawMsg['strategyIndex']! as int;
          final baselineHz = (rawMsg['baselineHz']! as num).toDouble();
          if (fp != null && idx >= 0 && idx < ObdPollStrategy.values.length) {
            onStrategySelected?.call(
              fp,
              ObdSavedPollStrategy(
                strategy: ObdPollStrategy.values[idx],
                baselineRateHz: baselineHz,
              ),
            );
          }
        case 'strategyInvalidated':
          final fp = vehicleFingerprint;
          if (fp != null) {
            onStrategyInvalidated?.call(fp);
          }
        case 'activePidsChanged':
          final pids = (rawMsg['activePids']! as List<Object?>).cast<String>();
          final hasRpm = rawMsg['supportsRpmPid']! as bool;
          onActivePidsChanged?.call(pids, hasRpm);
        case 'sample':
          onSample(
            ObdWorkerSample(
              reading: ObdPidReading(
                rpm: rawMsg['rpm'] as double?,
                speedMps: rawMsg['speedMps'] as double?,
                speedKmh: rawMsg['speedKmh'] as double?,
                throttle: rawMsg['throttle'] as double?,
                throttlePercent: rawMsg['throttlePercent'] as double?,
                engineLoad: rawMsg['engineLoad'] as double?,
              ),
              sampleTimestampMicros: rawMsg['tsMicros']! as int,
              interSampleDtSec: rawMsg['dtSec'] as double?,
              measuredRateHz: rawMsg['hz']! as double,
              isSinglePidFallback: rawMsg['singleFallback']! as bool,
            ),
          );
        case 'linkLost':
          if (!initCompleter.isCompleted) {
            initCompleter.completeError(
              Elm327SessionException(rawMsg['reason']! as String),
            );
          } else {
            onLinkLost(rawMsg['reason']! as String);
          }
      }
    });

    final isolate = await Isolate.spawn<SendPort>(
      _workerEntryPoint,
      mainReceivePort.sendPort,
      debugName: 'VoltRevObdWorker',
    );
    spawnedIsolate = isolate;
    if (disposedEarly || cancelToken?.isCancelled == true) {
      abortImmediately();
      throw StateError('OBD worker cancelled during spawn');
    }

    try {
      final sendPort = await readyCompleter.future.timeout(
        const Duration(seconds: 5),
      );
      if (disposedEarly || cancelToken?.isCancelled == true) {
        abortImmediately();
        throw StateError('OBD worker cancelled before init');
      }

      rxSub = transport.incomingBytes.listen(
        (Uint8List chunk) {
          if (!disposedEarly && chunk.isNotEmpty) {
            sendPort.send(<String, Object?>{
              'type': 'rx',
              'bytes': TransferableTypedData.fromList(<Uint8List>[chunk]),
            });
          }
        },
        onError: (Object err) {
          if (disposedEarly) return;
          if (!initCompleter.isCompleted) {
            abortImmediately(
              Elm327SessionException('OBD transport stream error: $err'),
            );
          } else {
            onLinkLost('OBD transport stream error: $err');
          }
        },
      );

      sendPort.send(<String, Object?>{
        'type': 'start',
        'kind': transport.kind.index,
        'pollIntervalMs': pollInterval.inMilliseconds,
        'initTimeoutMs': initTimeout.inMilliseconds,
        'atzTimeoutMs': atzTimeout?.inMilliseconds,
        'pollTimeoutMs': pollTimeout.inMilliseconds,
      });

      final initResult = await initCompleter.future;
      if (disposedEarly || cancelToken?.isCancelled == true) {
        abortImmediately();
        throw StateError('OBD worker cancelled after init');
      }

      final worker = ObdSessionIsolate._(
        isolate: isolate,
        mainReceivePort: mainReceivePort,
        workerSendPort: sendPort,
        mainPortSub: mainPortSub,
        rxSub: rxSub,
      );
      return (worker: worker, initResult: initResult);
    } catch (e) {
      abortImmediately(e);
      rethrow;
    }
  }

  /// Stops polling, closes ports, and terminates the background isolate cleanly.
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    try {
      _workerSendPort.send(const <String, Object?>{'type': 'stop'});
    } catch (_) {}
    await _rxSub.cancel();
    await _mainPortSub.cancel();
    _mainReceivePort.close();
    _isolate.kill(priority: Isolate.immediate);
  }
}

/// Top-level worker isolate entry point.
Future<void> _workerEntryPoint(SendPort mainSendPort) async {
  final workerReceivePort = ReceivePort();
  mainSendPort.send(workerReceivePort.sendPort);

  final bridge = _IsolateBridgeTransport(mainSendPort);
  final guarded = GuardedObdTransport(bridge);
  Elm327Session? session;
  Duration pollInterval = Duration.zero;
  var stopped = false;

  late final StreamSubscription<dynamic> sub;
  sub = workerReceivePort.listen((dynamic rawMsg) {
    if (rawMsg is! Map<Object?, Object?>) return;
    switch (rawMsg['type']) {
      case 'rx':
        final transferable = rawMsg['bytes']! as TransferableTypedData;
        bridge.pushIncoming(transferable.materialize().asUint8List());
      case 'writeOk':
        bridge.completeWrite(rawMsg['id']! as int);
      case 'writeErr':
        bridge.failWrite(rawMsg['id']! as int, rawMsg['error']! as String);
      case 'stop':
        stopped = true;
        unawaited(session?.detach());
        unawaited(guarded.dispose());
        unawaited(sub.cancel());
        workerReceivePort.close();
      case 'start':
        final kindIndex = rawMsg['kind']! as int;
        bridge.kindOverride = ObdTransportKind.values[kindIndex];
        pollInterval = Duration(milliseconds: rawMsg['pollIntervalMs']! as int);
        final initTimeout = Duration(
          milliseconds: rawMsg['initTimeoutMs']! as int,
        );
        final atzMs = rawMsg['atzTimeoutMs'] as int?;
        final pollTimeout = Duration(
          milliseconds: rawMsg['pollTimeoutMs']! as int,
        );
        session = Elm327Session(
          guarded,
          initTimeout: initTimeout,
          atzTimeout: atzMs != null ? Duration(milliseconds: atzMs) : null,
          pollTimeout: pollTimeout,
          onStrategySelected: (saved) {
            if (!stopped) {
              mainSendPort.send(<String, Object?>{
                'type': 'strategySelected',
                'strategyIndex': saved.strategy.index,
                'baselineHz': saved.baselineRateHz,
              });
            }
          },
          onStrategyInvalidated: () {
            if (!stopped) {
              mainSendPort.send(const <String, Object?>{
                'type': 'strategyInvalidated',
              });
            }
          },
          onActivePidsChanged: (activePids, supportsRpm) {
            if (!stopped) {
              mainSendPort.send(<String, Object?>{
                'type': 'activePidsChanged',
                'activePids': activePids,
                'supportsRpmPid': supportsRpm,
              });
            }
          },
        );
        unawaited(
          _initializeWorkerSession(
            session: session!,
            mainSendPort: mainSendPort,
            isStopped: () => stopped,
          ),
        );
      case 'beginPolling':
        final activeSession = session;
        if (activeSession == null || stopped) return;
        final strategyIdx = rawMsg['strategyIndex'] as int?;
        final baselineHz = (rawMsg['baselineHz'] as num?)?.toDouble() ?? 0.0;
        if (strategyIdx != null &&
            strategyIdx >= 0 &&
            strategyIdx < ObdPollStrategy.values.length) {
          activeSession.applyRememberedStrategy(
            ObdSavedPollStrategy(
              strategy: ObdPollStrategy.values[strategyIdx],
              baselineRateHz: baselineHz,
            ),
          );
        }
        unawaited(
          _runWorkerPollLoop(
            session: activeSession,
            mainSendPort: mainSendPort,
            pollInterval: pollInterval,
            isStopped: () => stopped,
          ),
        );
    }
  });
}

Future<void> _initializeWorkerSession({
  required Elm327Session session,
  required SendPort mainSendPort,
  required bool Function() isStopped,
}) async {
  try {
    final init = await session.initialize();
    if (isStopped()) return;
    mainSendPort.send(<String, Object?>{
      'type': 'initDone',
      'protocolCode': init.protocolCode,
      'protocolName': init.protocolName,
      'isCanProtocol': init.isCanProtocol,
      'supportedPids': init.supportedPids.toList(growable: false),
      'supportsRpmPid': init.supportsRpmPid,
      'supportsSpeedPid': init.supportsSpeedPid,
      'preferredPedalPid': init.preferredPedalPid,
      'activePids': init.activePids,
      'vehicleFingerprint': init.vehicleFingerprint,
    });
  } catch (e) {
    if (!isStopped()) {
      mainSendPort.send(<String, Object?>{'type': 'initErr', 'error': '$e'});
    }
  }
}

Future<void> _runWorkerPollLoop({
  required Elm327Session session,
  required SendPort mainSendPort,
  required Duration pollInterval,
  required bool Function() isStopped,
}) async {
  final stopwatch = Stopwatch()..start();
  var windowStartMicros = stopwatch.elapsedMicroseconds;
  int? prevSampleMicros;
  var samplesInWindow = 0;
  var measuredHz = 0.0;
  var consecutiveErrors = 0;

  while (!isStopped()) {
    try {
      final reading = await session.pollTelemetry();
      if (isStopped()) return;

      if (reading.errorKind == Elm327ErrorKind.bufferFull) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        continue;
      }

      if (reading.errorKind == Elm327ErrorKind.noData) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        continue;
      }

      if (reading.hasAnyValue) {
        consecutiveErrors = 0;
        final nowMicros = stopwatch.elapsedMicroseconds;
        final double? interSampleDtSec = prevSampleMicros != null
            ? (nowMicros - prevSampleMicros) / 1000000.0
            : null;
        prevSampleMicros = nowMicros;

        samplesInWindow++;
        final elapsedSec = (nowMicros - windowStartMicros) / 1000000.0;
        if (elapsedSec >= 0.5) {
          measuredHz = samplesInWindow / elapsedSec;
          samplesInWindow = 0;
          windowStartMicros = nowMicros;
        } else if (measuredHz == 0.0 && elapsedSec > 0.01) {
          measuredHz = samplesInWindow / elapsedSec;
        }
        mainSendPort.send(<String, Object?>{
          'type': 'sample',
          'rpm': reading.rpm,
          'speedMps': reading.speedMps,
          'speedKmh': reading.speedKmh,
          'throttle': reading.throttle,
          'throttlePercent': reading.throttlePercent,
          'engineLoad': reading.engineLoad,
          'tsMicros': nowMicros,
          'dtSec': interSampleDtSec,
          'hz': measuredHz,
          'singleFallback': session.isUsingSinglePidFallback,
        });
      }
    } catch (e) {
      if (isStopped()) return;
      consecutiveErrors++;
      if (e is Elm327SessionException &&
          e.errorKind == Elm327ErrorKind.unableToConnect) {
        mainSendPort.send(<String, Object?>{
          'type': 'linkLost',
          'reason': e.message,
        });
        return;
      }
      if (consecutiveErrors >= 5) {
        mainSendPort.send(<String, Object?>{
          'type': 'linkLost',
          'reason': 'OBD link lost: $e',
        });
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
      continue;
    }

    // Always yield to the worker event loop so incoming `stop`/`rx` messages
    // never starve, while adding zero fixed sleep when `pollInterval` is zero.
    if (!isStopped()) {
      await Future<void>.delayed(pollInterval);
    }
  }
}

/// Internal [ObdTransport] proxy inside the worker isolate forwarding validated
/// ASCII commands back to the main isolate's [GuardedObdTransport].
class _IsolateBridgeTransport implements ObdTransport {
  _IsolateBridgeTransport(this._mainSendPort);

  final SendPort _mainSendPort;
  final StreamController<ObdConnectionStatus> _statusController =
      StreamController<ObdConnectionStatus>.broadcast();
  final StreamController<Uint8List> _rxController =
      StreamController<Uint8List>.broadcast();
  final Map<int, Completer<void>> _pendingWrites = <int, Completer<void>>{};

  ObdTransportKind kindOverride = ObdTransportKind.fake;
  int _nextWriteId = 1;
  bool _disposed = false;

  void pushIncoming(Uint8List bytes) {
    if (!_disposed && !_rxController.isClosed) {
      _rxController.add(bytes);
    }
  }

  void completeWrite(int id) {
    final c = _pendingWrites.remove(id);
    if (c != null && !c.isCompleted) c.complete();
  }

  void failWrite(int id, String error) {
    final c = _pendingWrites.remove(id);
    if (c != null && !c.isCompleted) c.completeError(StateError(error));
  }

  @override
  ObdTransportKind get kind => kindOverride;

  @override
  Stream<ObdConnectionStatus> get statusStream => _statusController.stream;

  @override
  ObdConnectionStatus get currentStatus => ObdConnectionStatus.connected;

  @override
  String? get lastError => null;

  @override
  Stream<Uint8List> get incomingBytes => _rxController.stream;

  @override
  Future<List<ObdDeviceDescriptor>> scanDevices({
    Duration timeout = const Duration(seconds: 4),
    bool includeAllDevices = false,
  }) async => const <ObdDeviceDescriptor>[];

  @override
  Future<void> connect(ObdDeviceDescriptor device) async {}

  @override
  Future<void> disconnect() async {}

  @override
  Future<void> writeBytes(Uint8List bytes) {
    if (_disposed) {
      return Future<void>.error(StateError('Worker transport disposed'));
    }
    final id = _nextWriteId++;
    final completer = Completer<void>();
    _pendingWrites[id] = completer;
    final cmd = String.fromCharCodes(bytes).replaceAll('\r', '').trim();
    _mainSendPort.send(<String, Object?>{
      'type': 'writeReq',
      'id': id,
      'cmd': cmd,
    });
    return completer.future;
  }

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _disposed = true;
    for (final c in _pendingWrites.values) {
      if (!c.isCompleted) c.completeError(StateError('Worker disposed'));
    }
    _pendingWrites.clear();
    await _statusController.close();
    await _rxController.close();
  }

  bool get _isDisposed => _disposed;
}
