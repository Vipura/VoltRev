import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/telemetry/obd/elm327_parser.dart';
import 'package:voltrev/telemetry/obd/elm327_session.dart';
import 'package:voltrev/telemetry/obd/transport/fake_elm327_transport.dart';
import 'package:voltrev/telemetry/obd/transport/obd_transport.dart';

void main() {
  group('Elm327Parser formulas & error classification', () {
    test('computes exact Mode 01 RPM, speed, and throttle/pedal formulas', () {
      // RPM = (256 * A + B) / 4 -> 0x1A = 26, 0xF8 = 248 -> 6904 / 4 = 1726.0
      expect(Elm327Parser.rpmFromBytes(0x1A, 0xF8), closeTo(1726.0, 1e-9));
      expect(Elm327Parser.rpmFromBytes(0x0F, 0xA0), closeTo(1000.0, 1e-9));

      // Speed = A km/h -> 0x50 = 80 km/h
      expect(Elm327Parser.speedKmhFromByte(0x50), 80.0);
      expect(Elm327Parser.speedMpsFromByte(0x50), closeTo(80.0 / 3.6, 1e-9));

      // Throttle/Pedal % = A * 100 / 255 -> 0x80 = 128 -> 50.196%
      expect(
        Elm327Parser.percentFromByte(0x80),
        closeTo(12800.0 / 255.0, 1e-6),
      );
      expect(Elm327Parser.normalizedPercentFromByte(0xFF), 1.0);
      expect(Elm327Parser.normalizedPercentFromByte(0x00), 0.0);

      // Known spaced single-PID frames
      final rpmFrame = Elm327Parser.parseMode01Response(
        '41 0C 1A F8',
        expectedPids: const <String>['0C'],
      );
      expect(rpmFrame.rpm, closeTo(1726.0, 1e-6));

      final speedFrame = Elm327Parser.parseMode01Response(
        '41 0D 64',
        expectedPids: const <String>['0D'],
      );
      expect(speedFrame.speedKmh, 100.0);
      expect(speedFrame.speedMps, closeTo(100.0 / 3.6, 1e-6));

      final pedalFrame = Elm327Parser.parseMode01Response(
        '41 49 CC',
        expectedPids: const <String>['49'],
      );
      expect(pedalFrame.throttlePercent, closeTo(0xCC * 100.0 / 255.0, 1e-6));
      expect(pedalFrame.throttle, closeTo(0xCC / 255.0, 1e-6));
    });

    test(
      'parses ISO-TP multi-frame 3-PID replies and classifies ELM327 errors',
      () {
        const isoTp = '008\r0:410C1AF80D50\r1:49CC00000000\r';
        final parsed = Elm327Parser.parseMode01Response(
          isoTp,
          expectedPids: const <String>['0C', '0D', '49'],
        );
        expect(parsed.rpm, closeTo(1726.0, 1e-6));
        expect(parsed.speedKmh, 80.0);
        expect(parsed.throttle, closeTo(0xCC / 255.0, 1e-6));
        expect(parsed.errorKind, Elm327ErrorKind.none);

        expect(
          Elm327Parser.classifyError('SEARCHING...\rNO DATA\r'),
          Elm327ErrorKind.noData,
        );
        expect(
          Elm327Parser.classifyError('UNABLE TO CONNECT\r'),
          Elm327ErrorKind.unableToConnect,
        );
        expect(
          Elm327Parser.classifyError('BUFFER FULL\r'),
          Elm327ErrorKind.bufferFull,
        );
        expect(
          Elm327Parser.classifyError('BUS INIT: ...ERROR\r'),
          Elm327ErrorKind.busError,
        );
        expect(Elm327Parser.classifyError('?\r'), Elm327ErrorKind.syntaxError);
      },
    );
  });

  group('Elm327FrameAccumulator (BLE chunk reassembly)', () {
    test(
      'reassembles responses split across small notifications until ">"',
      () {
        final acc = Elm327FrameAccumulator();
        final payload = ascii.encode(
          'BUS INIT: ...OK\rSEARCHING...\r410C1AF80D3C4980\r>',
        );

        // Feed 1 byte at a time (worst-case BLE fragmentation).
        final frames = <String>[];
        for (var i = 0; i < payload.length; i++) {
          frames.addAll(acc.addBytes(Uint8List.fromList(<int>[payload[i]])));
        }
        expect(frames.length, 1);
        expect(frames.single, contains('410C1AF80D3C4980'));
        expect(acc.bufferedByteCount, 0);
      },
    );

    test(
      'handles interleaved prompts in one chunk and preserves trailing partial frame',
      () {
        final acc = Elm327FrameAccumulator();

        // Chunk 1 contains two complete frames PLUS the start of frame 3.
        final chunk1 = Uint8List.fromList(ascii.encode('OK\r>410D3C\r>410C1A'));
        final frames1 = acc.addBytes(chunk1);
        expect(frames1.length, 2);
        expect(frames1[0].trim(), 'OK');
        expect(frames1[1].trim(), '410D3C');
        expect(acc.bufferedByteCount, greaterThan(0));

        // Chunk 2 completes the partial third frame.
        final chunk2 = Uint8List.fromList(ascii.encode('F8\r>'));
        final frames2 = acc.addBytes(chunk2);
        expect(frames2.length, 1);
        expect(frames2.single.trim(), '410C1AF8');
        expect(acc.bufferedByteCount, 0);
      },
    );
  });

  group('Elm327Session', () {
    test(
      'runs full init sequence (0100/0120/0140/0160), locks ATSP6, and polls 0C+0D+49 in ONE multi-PID request',
      () async {
        final raw = FakeElm327Transport(
          protocolCode: '6',
          supportsMultiPid: true,
          supportsRpmPid: true,
          supportedPedalPid: '49',
          supportsPid60Block: true,
          chunkSizeBytes: 7,
          emitBusInitOnFirstQuery: true,
          emitSearchingOnFirstQuery: true,
        );
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(guarded);

        await guarded.connect(FakeElm327Transport.fakeDevice);
        final init = await session.initialize();

        expect(init.protocolCode, '6');
        expect(init.protocolName, contains('ISO 15765-4 CAN (11-bit 500k)'));
        expect(init.isCanProtocol, isTrue);
        expect(init.supportsRpmPid, isTrue);
        expect(init.preferredPedalPid, '49');
        expect(init.activePids, const <String>['0C', '0D', '49']);
        expect(
          raw.sentCommands,
          containsAllInOrder(<String>[
            'ATZ',
            'ATE0',
            'ATL0',
            'ATS0',
            'ATH0',
            'ATAT1',
            'ATSP0',
            '0100',
            '0120',
            '0140',
            '0160',
            'ATDPN',
            'ATSP6',
          ]),
        );

        raw.simulatedRpm = 3450.0;
        raw.simulatedSpeedKmh = 72.0;
        raw.simulatedPedalFraction = 0.60;
        final reading = await session.pollTelemetry();

        expect(session.isUsingSinglePidFallback, isFalse);
        expect(raw.sentCommands.last, '010C0D491');
        expect(reading.rpm, closeTo(3450.0, 1.0));
        expect(reading.speedKmh, 72.0);
        expect(reading.throttle, closeTo(0.60, 0.01));

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'falls back cleanly to alternating single-PID polling (0C -> 0D -> 11) when ECU rejects multi-PID',
      () async {
        final raw = FakeElm327Transport(
          protocolCode: '6',
          supportsMultiPid: false,
          supportsRpmPid: true,
          supportedPedalPid: '11',
        );
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(guarded);

        await guarded.connect(FakeElm327Transport.fakeDevice);
        final init = await session.initialize();
        expect(init.preferredPedalPid, '11');
        expect(init.activePids, const <String>['0C', '0D', '11']);

        raw.simulatedRpm = 4200.0;
        raw.simulatedSpeedKmh = 90.0;
        raw.simulatedPedalFraction = 0.75;

        // First poll tries `010C0D111`, gets `?`, falls back immediately to `010C1`.
        final r1 = await session.pollTelemetry();
        expect(session.isUsingSinglePidFallback, isTrue);
        expect(r1.rpm, closeTo(4200.0, 1.0));

        final r2 = await session.pollTelemetry();
        expect(raw.sentCommands.last, '010D1');
        expect(r2.speedKmh, 90.0);

        final r3 = await session.pollTelemetry();
        expect(raw.sentCommands.last, '01111');
        expect(r3.throttle, closeTo(0.75, 0.01));

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'EV without RPM PID (0x0C) polls only speed + pedal (010D4A1)',
      () async {
        final raw = FakeElm327Transport(
          protocolCode: '6',
          supportsMultiPid: true,
          supportsRpmPid: false,
          supportedPedalPid: '4A',
        );
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(guarded);

        await guarded.connect(FakeElm327Transport.fakeDevice);
        final init = await session.initialize();
        expect(init.supportsRpmPid, isFalse);
        expect(init.preferredPedalPid, '4A');
        expect(init.activePids, const <String>['0D', '4A']);

        raw.simulatedSpeedKmh = 60.0;
        raw.simulatedPedalFraction = 0.45;
        final reading = await session.pollTelemetry();
        expect(raw.sentCommands.last, '010D4A1');
        expect(reading.rpm, isNull);
        expect(reading.speedKmh, 60.0);
        expect(reading.throttle, closeTo(0.45, 0.01));

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'handles NO DATA, BUFFER FULL, UNABLE TO CONNECT, and TimeoutException safely',
      () async {
        final raw = FakeElm327Transport();
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(
          guarded,
          pollTimeout: const Duration(milliseconds: 80),
        );
        await guarded.connect(FakeElm327Transport.fakeDevice);
        await session.initialize();

        // NO DATA
        raw.simulateNoData = true;
        final noData = await session.pollTelemetry();
        expect(noData.hasAnyValue, isFalse);
        expect(noData.errorKind, Elm327ErrorKind.noData);
        raw.simulateNoData = false;

        // BUFFER FULL
        raw.simulateBufferFull = true;
        final bufFull = await session.pollTelemetry();
        expect(bufFull.errorKind, Elm327ErrorKind.bufferFull);
        raw.simulateBufferFull = false;

        // UNABLE TO CONNECT throws Elm327SessionException
        raw.simulateUnableToConnect = true;
        await expectLater(
          session.pollTelemetry,
          throwsA(isA<Elm327SessionException>()),
        );
        raw.simulateUnableToConnect = false;

        // Silent adapter throws TimeoutException
        raw.simulateTimeout = true;
        await expectLater(
          session.pollTelemetry,
          throwsA(isA<TimeoutException>()),
        );

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'C6 regression: ISO-TP truncates to declared length (stripping 00/55/AA padding), handles multi-ECU replies and odd-nibble 41',
      () {
        // 1) Multi-ECU reply where ECU 1 pads with 00 and ECU 2 follows with 41 0D 64:
        //    `00` padding must NOT be parsed as 4-byte PID 00 eating ECU 2's 410D64!
        const multiEcuPadded = '410C1AF8000000\r410D6455AA\r';
        final multi = Elm327Parser.parseMode01Response(
          multiEcuPadded,
          expectedPids: const <String>['0C', '0D'],
        );
        expect(multi.rpm, closeTo(1726.0, 1e-6));
        expect(multi.speedKmh, 100.0);

        // 2) ISO-TP header `008` declares 8 payload bytes (= 16 hex chars):
        //    trailing 00/55/AA padding beyond byte 8 must be stripped cleanly.
        const isoTpWithPadding = '008\r0:410C1AF80D50\r1:49CC0055AA00\r';
        final iso = Elm327Parser.parseMode01Response(
          isoTpWithPadding,
          expectedPids: const <String>['00', '0C', '0D', '49'],
        );
        expect(iso.rpm, closeTo(1726.0, 1e-6));
        expect(iso.speedKmh, 80.0);
        expect(iso.throttle, closeTo(0xCC / 255.0, 1e-6));

        // 3) Odd-nibble `41` (e.g. `7E80410` prefix before real `410D50`) must NOT
        //    misalign byte parsing!
        const oddNibble = '7E80410\r410D50\r';
        final oddParsed = Elm327Parser.parseMode01Response(
          oddNibble,
          expectedPids: const <String>['0D'],
        );
        expect(oddParsed.speedKmh, 80.0);
      },
    );

    test(
      'C4 regression: Elm327Session.query preserves interleaved prompt + trailing partial BLE chunk',
      () async {
        final raw = FakeElm327Transport(simulateTimeout: true);
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(
          guarded,
          pollTimeout: const Duration(milliseconds: 300),
        );
        await guarded.connect(FakeElm327Transport.fakeDevice);
        session.attach();

        // Start query 1 (`010D1`) and deliver ONE BLE chunk containing
        // complete frame 1 + prompt `>` + partial start of frame 2 (`410C1A`).
        final q1Future = session.query('010D1');
        scheduleMicrotask(() {
          raw.injectRawBytes(
            Uint8List.fromList(ascii.encode('410D3C\r>410C1A')),
          );
        });
        final r1 = await q1Future;
        expect(r1, contains('410D3C'));

        // Now start query 2 (`010C1`) and deliver only the trailing bytes `F8\r>`.
        // `query()` MUST NOT have wiped the buffered `410C1A` prefix!
        final q2Future = session.query('010C1');
        scheduleMicrotask(() {
          raw.injectRawBytes(Uint8List.fromList(ascii.encode('F8\r>')));
        });
        final r2 = await q2Future;
        final parsed = Elm327Parser.parseMode01Response(
          r2,
          expectedPids: const <String>['0C'],
        );
        expect(parsed.rpm, closeTo(1726.0, 1e-6));

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'C5 regression: 3-PID CAN sends ATCAF1 and tries suffix 2 when suffix 1 truncates 2-frame ISO-TP',
      () async {
        final raw = _TruncatingSuffix1Transport();
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(guarded);
        await guarded.connect(FakeElm327Transport.fakeDevice);

        await session.initialize();
        expect(raw.sentCommands, contains('ATCAF1'));

        raw.simulatedRpm = 3000.0;
        raw.simulatedSpeedKmh = 72.0;
        raw.simulatedPedalFraction = 0.50;

        late ObdPidReading last;
        for (var i = 0; i < 6; i++) {
          last = await session.pollTelemetry();
        }
        expect(raw.sentCommands, contains('010C0D492'));
        expect(session.isUsingSinglePidFallback, isFalse);
        expect(last.rpm, closeTo(3000.0, 1.0));
        expect(last.speedKmh, 72.0);
        expect(last.throttle, closeTo(0.50, 0.01));

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'C5 adaptive benchmark selects fastest measured suffix, remembers winner, and tightens/relaxes ATST without ever sending ATST00',
      () async {
        // Fake clock where suffix `2` takes 4 ms, suffix `1` takes 35 ms, no suffix takes 80 ms.
        var clockMicros = 0;
        final raw = _TimedSuffixTransport(
          onCommand: (cmd) {
            if (cmd == '010C0D491') {
              clockMicros += 35000;
            } else if (cmd == '010C0D492') {
              clockMicros += 4000;
            } else if (cmd == '010C0D49') {
              clockMicros += 80000;
            } else {
              clockMicros += 5000;
            }
          },
        );
        final guarded = GuardedObdTransport(raw);
        ObdSavedPollStrategy? selectedWinner;
        final session = Elm327Session(
          guarded,
          clockMicros: () => clockMicros,
          onStrategySelected: (w) => selectedWinner = w,
        );
        await guarded.connect(FakeElm327Transport.fakeDevice);
        await session.initialize();

        expect(session.currentAtstHex, '32'); // Starts conservative (200 ms)
        raw.simulatedRpm = 2800.0;
        raw.simulatedSpeedKmh = 60.0;
        raw.simulatedPedalFraction = 0.5;

        // Run enough valid polls to complete probe (3 candidates * 2 polls) + tighten ATST.
        for (var i = 0; i < 14; i++) {
          await session.pollTelemetry();
        }
        expect(selectedWinner?.strategy, ObdPollStrategy.multiPidCount2);
        expect(selectedWinner?.baselineRateHz, greaterThan(100.0));
        expect(session.activeStrategy, ObdPollStrategy.multiPidCount2);
        expect(raw.sentCommands.last, '010C0D492');
        expect(
          session.currentAtstHex,
          isNot('32'),
        ); // Tightened after valid streak
        expect(raw.sentCommands, isNot(contains('ATST00')));

        // Simulate slow ECU returning NO DATA -> ATST relaxes back up.
        final tightenedAtst = session.currentAtstHex;
        raw.simulateNoData = true;
        await session.pollTelemetry();
        await session.pollTelemetry();
        expect(session.currentAtstHex, isNot(tightenedAtst));
        expect(raw.sentCommands, isNot(contains('ATST00')));

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'I11b regression: EV failing 0100 bitmask drops repeatedly NO DATA PID 0C in single-PID polling',
      () async {
        // EV responds NO DATA to 0100 and 010C, but answers 010D and 0111 cleanly.
        final raw = _NoBitmaskEvTransport();
        final guarded = GuardedObdTransport(raw);
        final session = Elm327Session(guarded);
        await guarded.connect(FakeElm327Transport.fakeDevice);
        await session.initialize();

        raw.simulatedSpeedKmh = 64.0;
        raw.simulatedPedalFraction = 0.55;

        for (var i = 0; i < 18; i++) {
          await session.pollTelemetry();
        }
        // After dropping dead 0C, the last 6 commands should never query 010C again!
        final recent = raw.sentCommands.sublist(raw.sentCommands.length - 6);
        expect(recent.where((c) => c.startsWith('010C')), isEmpty);
        expect(recent.any((c) => c.startsWith('010D')), isTrue);
        expect(recent.any((c) => c.startsWith('0111')), isTrue);

        await session.detach();
        await guarded.dispose();
      },
    );

    test(
      'remembered strategy for matching car fingerprint is reused without benchmark, and degrading rate triggers re-benchmark',
      () async {
        // Verify vehicle fingerprints differ across cars using only Mode 01 data.
        final fpIce = Elm327Parser.computeVehicleFingerprint(
          protocolCode: '6',
          supportedPids: const <String>{'0C', '0D', '49'},
        );
        final fpEv = Elm327Parser.computeVehicleFingerprint(
          protocolCode: '6',
          supportedPids: const <String>{'0D', '4A'},
        );
        final fpCan29 = Elm327Parser.computeVehicleFingerprint(
          protocolCode: '7',
          supportedPids: const <String>{'0C', '0D', '49'},
        );
        expect(fpIce, isNot(fpEv));
        expect(fpIce, isNot(fpCan29));

        // 1) Valid remembered strategy (`multiPidCount2` @ 100 Hz) stays fast ->
        //    reused directly with ZERO benchmark probes!
        var clockMicros = 0;
        final rawFast = _TimedSuffixTransport(
          onCommand: (_) =>
              clockMicros += 10000, // 100 Hz matches saved baseline
        );
        final guardedFast = GuardedObdTransport(rawFast);
        var invalidated = false;
        final fastSession = Elm327Session(
          guardedFast,
          clockMicros: () => clockMicros,
          onStrategyInvalidated: () => invalidated = true,
        );
        await guardedFast.connect(FakeElm327Transport.fakeDevice);
        await fastSession.initialize();
        fastSession.applyRememberedStrategy(
          const ObdSavedPollStrategy(
            strategy: ObdPollStrategy.multiPidCount2,
            baselineRateHz: 100.0,
          ),
        );

        rawFast.simulatedRpm = 2500.0;
        rawFast.simulatedSpeedKmh = 60.0;
        rawFast.simulatedPedalFraction = 0.4;
        for (var i = 0; i < 8; i++) {
          await fastSession.pollTelemetry();
        }
        expect(invalidated, isFalse);
        expect(fastSession.benchmarkRunCount, 0);
        expect(fastSession.isValidatingRememberedStrategy, isFalse);
        expect(fastSession.activeStrategy, ObdPollStrategy.multiPidCount2);
        // Never probed suffix 1 or no-suffix.
        expect(rawFast.sentCommands, isNot(contains('010C0D491')));
        expect(rawFast.sentCommands, isNot(contains('010C0D49')));
        await fastSession.detach();
        await guardedFast.dispose();

        // 2) Degrading remembered strategy (saved at 100 Hz, now running at 20 Hz,
        //    while suffix 1 runs at 200 Hz) -> invalidates and re-benchmarks!
        var slowClock = 0;
        final rawDegraded = _TimedSuffixTransport(
          onCommand: (cmd) {
            if (cmd == '010C0D492') {
              slowClock += 50000; // 20 Hz (far below 100 Hz * 0.55!)
            } else if (cmd == '010C0D491') {
              slowClock += 5000; // 200 Hz new winner
            } else {
              slowClock += 40000;
            }
          },
        );
        final guardedDeg = GuardedObdTransport(rawDegraded);
        var degInvalidated = false;
        ObdSavedPollStrategy? newWinner;
        final degSession = Elm327Session(
          guardedDeg,
          clockMicros: () => slowClock,
          onStrategyInvalidated: () => degInvalidated = true,
          onStrategySelected: (w) => newWinner = w,
        );
        await guardedDeg.connect(FakeElm327Transport.fakeDevice);
        await degSession.initialize();
        degSession.applyRememberedStrategy(
          const ObdSavedPollStrategy(
            strategy: ObdPollStrategy.multiPidCount2,
            baselineRateHz: 100.0,
          ),
        );

        rawDegraded.simulatedRpm = 2500.0;
        rawDegraded.simulatedSpeedKmh = 60.0;
        rawDegraded.simulatedPedalFraction = 0.4;
        for (var i = 0; i < 14; i++) {
          await degSession.pollTelemetry();
        }
        expect(degInvalidated, isTrue);
        expect(degSession.benchmarkRunCount, greaterThanOrEqualTo(1));
        expect(newWinner?.strategy, ObdPollStrategy.multiPidCount1);
        expect(degSession.activeStrategy, ObdPollStrategy.multiPidCount1);

        await degSession.detach();
        await guardedDeg.dispose();
      },
    );
  });
}

class _NoBitmaskEvTransport extends FakeElm327Transport {
  _NoBitmaskEvTransport()
    : super(
        protocolCode: '6',
        supportsMultiPid: false,
        supportsRpmPid: false,
        supportedPedalPid: '11',
      );

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final cmd = ascii.decode(bytes).replaceAll('\r', '').trim().toUpperCase();
    if (cmd == '0100') {
      sentCommands.add(cmd);
      scheduleMicrotask(() {
        injectRawBytes(Uint8List.fromList(ascii.encode('NO DATA\r>')));
      });
      return;
    }
    return super.writeBytes(bytes);
  }
}

class _TimedSuffixTransport extends FakeElm327Transport {
  _TimedSuffixTransport({required this.onCommand})
    : super(
        protocolCode: '6',
        supportsMultiPid: true,
        supportsRpmPid: true,
        supportedPedalPid: '49',
      );

  final void Function(String cmd) onCommand;

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final cmd = ascii.decode(bytes).replaceAll('\r', '').trim().toUpperCase();
    onCommand(cmd);
    return super.writeBytes(bytes);
  }
}

class _TruncatingSuffix1Transport extends FakeElm327Transport {
  _TruncatingSuffix1Transport()
    : super(
        protocolCode: '6',
        supportsMultiPid: true,
        supportsRpmPid: true,
        supportedPedalPid: '49',
      );

  @override
  Future<void> writeBytes(Uint8List bytes) async {
    final cmd = ascii.decode(bytes).replaceAll('\r', '').trim().toUpperCase();
    if (cmd == '010C0D491') {
      sentCommands.add(cmd);
      scheduleMicrotask(() {
        injectRawBytes(Uint8List.fromList(ascii.encode('410C2EE00D48\r>')));
      });
      return;
    }
    return super.writeBytes(bytes);
  }
}
