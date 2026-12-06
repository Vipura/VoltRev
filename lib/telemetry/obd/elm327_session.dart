import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'elm327_parser.dart';
import 'transport/obd_transport.dart';

/// Exception thrown when ELM327 initialization cannot reach a vehicle ECU.
class Elm327SessionException implements Exception {
  const Elm327SessionException(this.message, {this.errorKind});

  final String message;
  final Elm327ErrorKind? errorKind;

  @override
  String toString() => 'Elm327SessionException: $message';
}

/// Result of initializing an ELM327 adapter, discovering supported Mode 01
/// PIDs (`0x00`/`0x20`/`0x40`/`0x60`), locking the vehicle protocol, and
/// computing a read-only vehicle fingerprint.
class Elm327InitResult {
  const Elm327InitResult({
    required this.protocolCode,
    required this.protocolName,
    required this.isCanProtocol,
    required this.supportedPids,
    required this.supportsRpmPid,
    required this.supportsSpeedPid,
    required this.preferredPedalPid,
    required this.activePids,
    required this.vehicleFingerprint,
  });

  /// Single-hex ELM327 protocol code (`1`..`C`), or `0` if unknown.
  final String protocolCode;
  final String protocolName;
  final bool isCanProtocol;
  final Set<String> supportedPids;

  /// True when the vehicle ECU advertises PID `0x0C` (Engine RPM).
  /// Typically `false` on battery-electric vehicles (EVs).
  final bool supportsRpmPid;
  final bool supportsSpeedPid;

  /// Best available pedal/throttle PID (`49`, `4A`, `11`, or `04`), or `null`.
  final String? preferredPedalPid;

  /// Ordered Mode 01 PIDs actively polled (e.g. `['0C', '0D', '49']` for ICE
  /// or `['0D', '49']` for EVs without RPM).
  final List<String> activePids;

  /// Deterministic read-only fingerprint derived strictly from [protocolCode]
  /// and Mode 01 [supportedPids] (never uses Mode 09 / VIN).
  final String vehicleFingerprint;
}

/// Shared pure-Dart ELM327 protocol session used by BOTH USB-serial (Android)
/// and BLE (iOS) transports (and runnable inside the worker isolate).
class Elm327Session {
  Elm327Session(
    this._transport, {
    this.initTimeout = const Duration(milliseconds: 2500),
    this.atzTimeout,
    this.pollTimeout = const Duration(milliseconds: 500),
    this.onStrategySelected,
    this.onStrategyInvalidated,
    this.onActivePidsChanged,
    int Function()? clockMicros,
  }) : _clockMicros = clockMicros;

  /// ISO 15765-4 CAN 11-bit 500 kbps ELM327 protocol code.
  static const String preferredCan11Bit500kCode = '6';

  /// Conservative-to-tight ELM327 `ATST` timeout ladder (hex * 4 ms).
  /// Never includes `00` (which is forbidden).
  static const List<String> atstTimeoutLadder = <String>[
    '32', // 200 ms (conservative default)
    '20', // 128 ms
    '14', // 80 ms
    '0C', // 48 ms
    '08', // 32 ms
  ];

  static const int atstTightenStreakRequired = 10;
  static const int atstRelaxErrorThreshold = 2;
  static const int probePollsPerCandidate = 2;
  static const int rememberedValidationWindowPolls = 6;
  static const double rememberedMinRateFraction = 0.55;
  static const int deadSinglePidNoDataThreshold = 3;

  static const Set<String> _canProtocolCodes = <String>{'6', '7', '8', '9'};
  static const List<ObdPollStrategy> _multiPidProbeOrder = <ObdPollStrategy>[
    ObdPollStrategy.multiPidCount1,
    ObdPollStrategy.multiPidCount2,
    ObdPollStrategy.multiPidNoSuffix,
  ];

  final GuardedObdTransport _transport;
  final Duration initTimeout;
  final Duration? atzTimeout;
  final Duration pollTimeout;
  final void Function(ObdSavedPollStrategy winner)? onStrategySelected;
  final void Function()? onStrategyInvalidated;
  final void Function(List<String> activePids, bool supportsRpmPid)?
  onActivePidsChanged;
  final int Function()? _clockMicros;
  final Stopwatch _stopwatch = Stopwatch();

  final Elm327FrameAccumulator _accumulator = Elm327FrameAccumulator();
  final Queue<String> _queuedFrames = Queue<String>();
  StreamSubscription<Uint8List>? _rxSub;
  Completer<String>? _pendingResponse;

  Elm327InitResult? _initResult;
  List<String> _activePids = <String>[];
  final Map<String, int> _singlePidNoDataCounts = <String, int>{};

  ObdPollStrategy? _lockedStrategy;
  bool _isValidatingRemembered = false;
  double _rememberedBaselineHz = 0.0;
  int _rememberedValidCount = 0;
  int _rememberedRttSumMicros = 0;
  int _rememberedFailureCount = 0;

  int _probeCandidateIndex = 0;
  int _probePollsDoneForCandidate = 0;
  final Map<ObdPollStrategy, List<int>> _candidateRttMicros =
      <ObdPollStrategy, List<int>>{};
  int _benchmarkRunCount = 0;

  int _singlePidTurn = 0;
  int _atstLadderIndex = 0;
  int _consecutiveValidPolls = 0;
  int _consecutiveAtstErrors = 0;

  Elm327InitResult? get initResult => _initResult;
  ObdPollStrategy? get activeStrategy => _lockedStrategy;
  bool get isUsingSinglePidFallback =>
      _lockedStrategy == ObdPollStrategy.singlePid;
  bool get isValidatingRememberedStrategy => _isValidatingRemembered;
  int get benchmarkRunCount => _benchmarkRunCount;
  String get currentAtstHex => atstTimeoutLadder[_atstLadderIndex];

  int _nowMicros() {
    if (_clockMicros != null) return _clockMicros();
    if (!_stopwatch.isRunning) _stopwatch.start();
    return _stopwatch.elapsedMicroseconds;
  }

  /// Applies a previously saved strategy for the matched `(adapter, car)`
  /// fingerprint so startup skips the full benchmark, while enabling live
  /// validation against rate degradation or reply failures.
  void applyRememberedStrategy(ObdSavedPollStrategy saved) {
    final init = _initResult;
    if (init == null || !init.isCanProtocol || _activePids.length <= 1) {
      return;
    }
    _lockedStrategy = saved.strategy;
    _isValidatingRemembered = true;
    _rememberedBaselineHz = saved.baselineRateHz;
    _rememberedValidCount = 0;
    _rememberedRttSumMicros = 0;
    _rememberedFailureCount = 0;
  }

  void _startFreshBenchmark() {
    _lockedStrategy = null;
    _isValidatingRemembered = false;
    _rememberedBaselineHz = 0.0;
    _rememberedValidCount = 0;
    _rememberedRttSumMicros = 0;
    _rememberedFailureCount = 0;
    _probeCandidateIndex = 0;
    _probePollsDoneForCandidate = 0;
    _candidateRttMicros.clear();
    _benchmarkRunCount++;
  }

  /// Attaches the incoming byte listener to [_transport].
  void attach() {
    _rxSub ??= _transport.incomingBytes.listen(
      _onBytes,
      onError: (Object error) {
        final pending = _pendingResponse;
        _pendingResponse = null;
        if (pending != null && !pending.isCompleted) {
          pending.completeError(error);
        }
      },
    );
  }

  void _onBytes(Uint8List chunk) {
    final frames = _accumulator.addBytes(chunk);
    for (final frame in frames) {
      final pending = _pendingResponse;
      if (pending != null && !pending.isCompleted) {
        _pendingResponse = null;
        pending.complete(frame);
      } else if (frame.trim().isNotEmpty) {
        _queuedFrames.addLast(frame);
      }
    }
  }

  /// Sends one allow-listed command and awaits the matching `>` prompt frame.
  ///
  /// Preserves buffered partial bytes in [_accumulator] so interleaved BLE
  /// notifications (`"410D3C\r>410C1A"` followed by `"F8\r>"`) are never lost.
  Future<String> query(String command, {Duration? timeout}) async {
    attach();
    if (_pendingResponse != null && !_pendingResponse!.isCompleted) {
      throw StateError('Concurrent ELM327 query in flight');
    }

    if (_queuedFrames.isNotEmpty) {
      await _transport.sendCommand(command);
      return _queuedFrames.removeFirst();
    }

    final completer = Completer<String>();
    _pendingResponse = completer;

    await _transport.sendCommand(command);
    if (_queuedFrames.isNotEmpty && !completer.isCompleted) {
      _pendingResponse = null;
      return _queuedFrames.removeFirst();
    }

    return completer.future.timeout(
      timeout ?? pollTimeout,
      onTimeout: () {
        if (identical(_pendingResponse, completer)) {
          _pendingResponse = null;
        }
        _accumulator.clear();
        throw TimeoutException(
          'ELM327 timeout waiting for prompt after "$command"',
        );
      },
    );
  }

  /// Runs the low-latency ELM327 init sequence, discovers supported PIDs once
  /// (`0100`/`0120`/`0140`/`0160`), locks the detected protocol (`ATSP<n>`),
  /// and computes the read-only vehicle fingerprint.
  Future<Elm327InitResult> initialize() async {
    attach();
    _accumulator.clear();
    _queuedFrames.clear();
    _singlePidNoDataCounts.clear();
    _lockedStrategy = null;
    _isValidatingRemembered = false;
    _rememberedBaselineHz = 0.0;
    _rememberedValidCount = 0;
    _rememberedRttSumMicros = 0;
    _rememberedFailureCount = 0;
    _probeCandidateIndex = 0;
    _probePollsDoneForCandidate = 0;
    _candidateRttMicros.clear();
    _benchmarkRunCount = 0;
    _singlePidTurn = 0;
    _atstLadderIndex = 0;
    _consecutiveValidPolls = 0;
    _consecutiveAtstErrors = 0;

    await query('ATZ', timeout: atzTimeout ?? initTimeout);
    await query('ATE0', timeout: initTimeout);
    await query('ATL0', timeout: initTimeout);
    await query('ATS0', timeout: initTimeout);
    await query('ATH0', timeout: initTimeout);
    await query('ATCAF1', timeout: initTimeout);
    await query('ATAT1', timeout: initTimeout);
    await query('ATSP0', timeout: initTimeout);

    // Probe supported PIDs [01..20] — triggers bus search on the vehicle ECU.
    final supported = <String>{};
    final resp00 = await query('0100', timeout: const Duration(seconds: 4));
    final err00 = Elm327Parser.classifyError(resp00);
    if (err00 == Elm327ErrorKind.unableToConnect) {
      throw const Elm327SessionException(
        'ECU unreachable (UNABLE TO CONNECT). Verify ignition is ON.',
        errorKind: Elm327ErrorKind.unableToConnect,
      );
    }
    if (err00 == Elm327ErrorKind.busError) {
      throw const Elm327SessionException(
        'OBD-II bus initialization error. Check adapter seating.',
        errorKind: Elm327ErrorKind.busError,
      );
    }
    supported.addAll(
      Elm327Parser.parseSupportedPidBitmask(resp00, basePid: 0x00),
    );

    // Discover extended supported-PID bitmasks once (`0120`, `0140`, `0160`).
    if (supported.contains('20')) {
      final resp20 = await query('0120', timeout: initTimeout);
      supported.addAll(
        Elm327Parser.parseSupportedPidBitmask(resp20, basePid: 0x20),
      );
    }
    if (supported.contains('40')) {
      final resp40 = await query('0140', timeout: initTimeout);
      supported.addAll(
        Elm327Parser.parseSupportedPidBitmask(resp40, basePid: 0x40),
      );
    }
    if (supported.contains('60')) {
      final resp60 = await query('0160', timeout: initTimeout);
      supported.addAll(
        Elm327Parser.parseSupportedPidBitmask(resp60, basePid: 0x60),
      );
    }

    // Detect protocol via `ATDPN` and lock it for speed; prefer ISO 15765-4
    // CAN 11-bit 500k (`6`) when detected.
    final dpnResp = await query('ATDPN', timeout: initTimeout);
    final protocolCode = Elm327Parser.parseProtocolCode(dpnResp);
    if (protocolCode == preferredCan11Bit500kCode) {
      await query('ATSP$preferredCan11Bit500kCode', timeout: initTimeout);
    } else if (protocolCode != '0') {
      await query('ATSP$protocolCode', timeout: initTimeout);
    }

    final isCan = _canProtocolCodes.contains(protocolCode);
    if (isCan) {
      await query(
        'ATST${atstTimeoutLadder[_atstLadderIndex]}',
        timeout: initTimeout,
      );
    }

    final supportsRpm = supported.isEmpty || supported.contains('0C');
    final supportsSpeed = supported.isEmpty || supported.contains('0D');
    final preferredPedal = _pickPreferredPedalPid(supported);

    _activePids = <String>[
      if (supportsRpm) '0C',
      if (supportsSpeed) '0D',
      ?preferredPedal,
    ];
    if (_activePids.isEmpty) {
      _activePids.addAll(const <String>['0D', '11']);
    }

    if (!isCan || _activePids.length <= 1) {
      _lockedStrategy = ObdPollStrategy.singlePid;
    }

    final fingerprint = Elm327Parser.computeVehicleFingerprint(
      protocolCode: protocolCode,
      supportedPids: supported,
    );

    final result = Elm327InitResult(
      protocolCode: protocolCode,
      protocolName: Elm327Parser.describeProtocol(protocolCode),
      isCanProtocol: isCan,
      supportedPids: Set<String>.unmodifiable(supported),
      supportsRpmPid: supportsRpm,
      supportsSpeedPid: supportsSpeed,
      preferredPedalPid: preferredPedal,
      activePids: List<String>.unmodifiable(_activePids),
      vehicleFingerprint: fingerprint,
    );
    _initResult = result;
    return result;
  }

  /// Executes one polling cycle using the active, remembered, or adaptively
  /// benchmarked [ObdPollStrategy].
  Future<ObdPidReading> pollTelemetry() async {
    final init = _initResult;
    if (init == null) {
      throw StateError('Elm327Session.initialize() must run before polling');
    }

    final canUseMultiPid = init.isCanProtocol && _activePids.length > 1;
    if (canUseMultiPid && _lockedStrategy == null && _benchmarkRunCount == 0) {
      _benchmarkRunCount = 1;
    }

    if (canUseMultiPid && _lockedStrategy != ObdPollStrategy.singlePid) {
      final candidate = _currentMultiPidStrategy();
      final cmd = _buildMultiPidCommand(_activePids, candidate);
      final startMicros = _nowMicros();

      final String raw;
      try {
        raw = await query(cmd);
      } on TimeoutException {
        await _onPollReliabilityIssue(isCan: init.isCanProtocol);
        if (_isValidatingRemembered) {
          _recordRememberedFailure();
        } else if (_lockedStrategy == null) {
          _advanceOrFinalizeMultiPidProbe(candidateSucceeded: false);
        }
        rethrow;
      }

      final rttMicros = (_nowMicros() - startMicros).clamp(1, 5000000);
      final parsed = Elm327Parser.parseMode01Response(
        raw,
        expectedPids: _activePids,
      );

      if (parsed.errorKind == Elm327ErrorKind.bufferFull) {
        _accumulator.clear();
        return parsed;
      }
      if (parsed.errorKind == Elm327ErrorKind.unableToConnect) {
        throw const Elm327SessionException(
          'ECU disconnected (UNABLE TO CONNECT)',
          errorKind: Elm327ErrorKind.unableToConnect,
        );
      }

      if (parsed.errorKind == Elm327ErrorKind.syntaxError) {
        if (_isValidatingRemembered) {
          onStrategyInvalidated?.call();
          _isValidatingRemembered = false;
        }
        _lockStrategy(ObdPollStrategy.singlePid, baselineRateHz: 0.0);
        return _pollSinglePid(init);
      }

      if (_matchesAllRequestedPids(parsed, _activePids)) {
        await _onValidPoll(isCan: init.isCanProtocol);
        if (_isValidatingRemembered) {
          _recordRememberedSuccess(rttMicros);
        } else if (_lockedStrategy == null) {
          _recordCandidateRtt(candidate, rttMicros);
          _advanceOrFinalizeMultiPidProbe(candidateSucceeded: true);
        }
        return parsed;
      }

      if (parsed.errorKind == Elm327ErrorKind.noData) {
        await _onPollReliabilityIssue(isCan: init.isCanProtocol);
        if (_isValidatingRemembered) {
          _recordRememberedFailure();
        } else if (_lockedStrategy == null) {
          _advanceOrFinalizeMultiPidProbe(candidateSucceeded: false);
        }
        return parsed;
      }

      // Partial reply / truncation:
      if (_isValidatingRemembered) {
        _invalidateRememberedAndRebenchmark();
        return parsed;
      }
      if (_lockedStrategy == null) {
        _advanceOrFinalizeMultiPidProbe(candidateSucceeded: false);
        if (_lockedStrategy == ObdPollStrategy.singlePid) {
          return _pollSinglePid(init);
        }
        return parsed;
      } else {
        // Previously validated strategy started truncating -> re-benchmark.
        _invalidateRememberedAndRebenchmark();
        return parsed;
      }
    }

    return _pollSinglePid(init);
  }

  void _recordRememberedSuccess(int rttMicros) {
    _rememberedValidCount++;
    _rememberedRttSumMicros += rttMicros;
    _rememberedFailureCount = 0;

    if (_rememberedValidCount >= rememberedValidationWindowPolls) {
      final avgMicros = _rememberedRttSumMicros / _rememberedValidCount;
      final measuredHz = avgMicros > 0.0 ? 1000000.0 / avgMicros : 0.0;
      if (_rememberedBaselineHz > 0.0 &&
          measuredHz < _rememberedBaselineHz * rememberedMinRateFraction) {
        // Measured update rate fell clearly below the saved baseline ->
        // discard remembered strategy and re-run benchmark.
        _invalidateRememberedAndRebenchmark();
      } else {
        // Validation passed cleanly -> keep remembered strategy!
        _isValidatingRemembered = false;
      }
    }
  }

  void _recordRememberedFailure() {
    _rememberedFailureCount++;
    if (_rememberedFailureCount >= 2) {
      _invalidateRememberedAndRebenchmark();
    }
  }

  void _invalidateRememberedAndRebenchmark() {
    onStrategyInvalidated?.call();
    _startFreshBenchmark();
  }

  Future<ObdPidReading> _pollSinglePid(Elm327InitResult init) async {
    final suffix = init.isCanProtocol ? '1' : '';
    final pid = _activePids[_singlePidTurn++ % _activePids.length];
    final startMicros = _nowMicros();

    final String raw;
    try {
      raw = await query('01$pid$suffix');
    } on TimeoutException {
      await _onPollReliabilityIssue(isCan: init.isCanProtocol);
      if (_isValidatingRemembered) {
        _recordRememberedFailure();
      }
      rethrow;
    }

    final rttMicros = (_nowMicros() - startMicros).clamp(1, 5000000);
    final parsed = Elm327Parser.parseMode01Response(
      raw,
      expectedPids: <String>[pid],
    );
    if (parsed.errorKind == Elm327ErrorKind.unableToConnect) {
      throw const Elm327SessionException(
        'ECU disconnected (UNABLE TO CONNECT)',
        errorKind: Elm327ErrorKind.unableToConnect,
      );
    }
    if (parsed.errorKind == Elm327ErrorKind.noData) {
      await _onPollReliabilityIssue(isCan: init.isCanProtocol);
      final count = (_singlePidNoDataCounts[pid] ?? 0) + 1;
      _singlePidNoDataCounts[pid] = count;
      // Drop repeatedly dead PIDs (e.g. `0C` on EVs that don't answer `0100`).
      if (count >= deadSinglePidNoDataThreshold && _activePids.length > 1) {
        _activePids.remove(pid);
        _singlePidNoDataCounts.remove(pid);
        final current = _initResult;
        if (current != null) {
          final hasRpm = _activePids.contains('0C');
          _initResult = Elm327InitResult(
            protocolCode: current.protocolCode,
            protocolName: current.protocolName,
            isCanProtocol: current.isCanProtocol,
            supportedPids: current.supportedPids,
            supportsRpmPid: hasRpm,
            supportsSpeedPid: _activePids.contains('0D'),
            preferredPedalPid: current.preferredPedalPid,
            activePids: List<String>.unmodifiable(_activePids),
            vehicleFingerprint: current.vehicleFingerprint,
          );
          onActivePidsChanged?.call(_initResult!.activePids, hasRpm);
        }
      }
    } else if (parsed.hasAnyValue) {
      _singlePidNoDataCounts[pid] = 0;
      await _onValidPoll(isCan: init.isCanProtocol);
      if (_isValidatingRemembered) {
        _recordRememberedSuccess(rttMicros);
      }
    }
    return parsed;
  }

  ObdPollStrategy _currentMultiPidStrategy() {
    if (_lockedStrategy != null) return _lockedStrategy!;
    return _multiPidProbeOrder[_probeCandidateIndex.clamp(
      0,
      _multiPidProbeOrder.length - 1,
    )];
  }

  String _buildMultiPidCommand(
    List<String> activePids,
    ObdPollStrategy strategy,
  ) {
    final pidHex = activePids.join('');
    return switch (strategy) {
      ObdPollStrategy.multiPidCount1 => '01${pidHex}1',
      ObdPollStrategy.multiPidCount2 => '01${pidHex}2',
      ObdPollStrategy.multiPidNoSuffix => '01$pidHex',
      ObdPollStrategy.singlePid => '01${activePids.first}1',
    };
  }

  void _recordCandidateRtt(ObdPollStrategy candidate, int rttMicros) {
    final samples = _candidateRttMicros.putIfAbsent(candidate, () => <int>[]);
    samples.add(rttMicros);
  }

  void _advanceOrFinalizeMultiPidProbe({required bool candidateSucceeded}) {
    if (candidateSucceeded) {
      _probePollsDoneForCandidate++;
      if (_probePollsDoneForCandidate < probePollsPerCandidate) {
        return;
      }
    }
    _probePollsDoneForCandidate = 0;
    _probeCandidateIndex++;

    if (_probeCandidateIndex >= _multiPidProbeOrder.length) {
      if (_candidateRttMicros.isEmpty) {
        _lockStrategy(ObdPollStrategy.singlePid, baselineRateHz: 0.0);
        return;
      }

      ObdPollStrategy? winner;
      var bestAvgMicros = double.infinity;
      for (final candidate in _multiPidProbeOrder) {
        final samples = _candidateRttMicros[candidate];
        if (samples == null || samples.isEmpty) continue;
        var sum = 0;
        for (final s in samples) {
          sum += s;
        }
        final avg = sum / samples.length;
        if (avg < bestAvgMicros) {
          bestAvgMicros = avg;
          winner = candidate;
        }
      }
      final winnerHz = bestAvgMicros.isFinite && bestAvgMicros > 0.0
          ? 1000000.0 / bestAvgMicros
          : 0.0;
      _lockStrategy(
        winner ?? ObdPollStrategy.singlePid,
        baselineRateHz: winnerHz,
      );
    }
  }

  void _lockStrategy(
    ObdPollStrategy strategy, {
    required double baselineRateHz,
  }) {
    if (_lockedStrategy == strategy && !_isValidatingRemembered) return;
    _lockedStrategy = strategy;
    _isValidatingRemembered = false;
    onStrategySelected?.call(
      ObdSavedPollStrategy(strategy: strategy, baselineRateHz: baselineRateHz),
    );
  }

  Future<void> _onValidPoll({required bool isCan}) async {
    _consecutiveAtstErrors = 0;
    if (!isCan) return;
    _consecutiveValidPolls++;
    if (_consecutiveValidPolls >= atstTightenStreakRequired &&
        _atstLadderIndex < atstTimeoutLadder.length - 1) {
      _consecutiveValidPolls = 0;
      _atstLadderIndex++;
      try {
        await query(
          'ATST${atstTimeoutLadder[_atstLadderIndex]}',
          timeout: pollTimeout,
        );
      } catch (_) {
        _atstLadderIndex--;
      }
    }
  }

  Future<void> _onPollReliabilityIssue({required bool isCan}) async {
    _consecutiveValidPolls = 0;
    if (!isCan) return;
    _consecutiveAtstErrors++;
    if (_consecutiveAtstErrors >= atstRelaxErrorThreshold &&
        _atstLadderIndex > 0) {
      _consecutiveAtstErrors = 0;
      _atstLadderIndex--;
      try {
        await query(
          'ATST${atstTimeoutLadder[_atstLadderIndex]}',
          timeout: pollTimeout,
        );
      } catch (_) {}
    }
  }

  static bool _matchesAllRequestedPids(
    ObdPidReading reading,
    List<String> requestedPids,
  ) {
    for (final pid in requestedPids) {
      switch (pid) {
        case '0C':
          if (reading.rpm == null) return false;
        case '0D':
          if (reading.speedMps == null) return false;
        case '49':
        case '4A':
        case '11':
          if (reading.throttle == null) return false;
        case '04':
          if (reading.engineLoad == null && reading.throttle == null) {
            return false;
          }
      }
    }
    return true;
  }

  static String? _pickPreferredPedalPid(Set<String> supported) {
    if (supported.isEmpty) return '11';
    for (final candidate in const <String>['49', '4A', '11', '04']) {
      if (supported.contains(candidate)) return candidate;
    }
    return null;
  }

  Future<void> detach() async {
    await _rxSub?.cancel();
    _rxSub = null;
    _queuedFrames.clear();
    _accumulator.clear();
    final pending = _pendingResponse;
    _pendingResponse = null;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('ELM327 session detached'));
    }
  }
}
