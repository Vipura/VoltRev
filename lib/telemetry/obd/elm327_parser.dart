import 'dart:convert';
import 'dart:typed_data';

/// Error / status tokens reported by an ELM327 adapter in place of valid data.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
enum Elm327ErrorKind {
  none,
  noData,
  unableToConnect,
  bufferFull,
  busError,
  syntaxError,
  stopped,
}

/// Polling strategy selected adaptively for an adapter/vehicle pair.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
enum ObdPollStrategy {
  /// Combined multi-PID request with trailing expected-response suffix `1`.
  multiPidCount1,

  /// Combined multi-PID request with trailing expected-response suffix `2`
  /// (for 2-frame ISO-TP replies on clone adapters where `1` truncates frame 1).
  multiPidCount2,

  /// Combined multi-PID request with no trailing count suffix.
  multiPidNoSuffix,

  /// Alternating single-PID requests (fallback for ECUs rejecting multi-PID).
  singlePid,
}

/// Remembered polling strategy plus the baseline rate (Hz) measured when it
/// was selected, used to validate that the strategy has not degraded on a
/// subsequent session. Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class ObdSavedPollStrategy {
  const ObdSavedPollStrategy({
    required this.strategy,
    required this.baselineRateHz,
  });

  final ObdPollStrategy strategy;
  final double baselineRateHz;

  Map<String, Object?> toJson() => <String, Object?>{
    'strategy': strategy.name,
    'baselineRateHz': baselineRateHz,
  };

  static ObdSavedPollStrategy? fromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) return null;
    final name = raw['strategy'];
    final hz = raw['baselineRateHz'];
    if (name is! String || hz is! num || !hz.isFinite || hz < 0.0) {
      return null;
    }
    for (final s in ObdPollStrategy.values) {
      if (s.name == name) {
        return ObdSavedPollStrategy(strategy: s, baselineRateHz: hz.toDouble());
      }
    }
    return null;
  }
}

/// Accumulates arbitrarily fragmented incoming bytes (e.g. 20-byte BLE ATT
/// packets or 1-byte serial reads) and emits complete ELM327 responses whenever
/// the prompt delimiter `>` (`0x3E`) is received.
///
/// Correctly handles:
/// - Single responses split across many tiny notifications.
/// - Multiple interleaved prompts within a single chunk (`"OK\r>410D3C\r>"`).
/// - Trailing partial frame bytes retained safely until the next chunk arrives.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class Elm327FrameAccumulator {
  static const int promptByte = 0x3E; // '>'
  static const int maxBufferBytes = 4096;

  final List<int> _buffer = <int>[];

  /// Number of buffered partial-frame bytes waiting for the next `>` prompt.
  int get bufferedByteCount => _buffer.length;

  /// Feeds [chunk] and returns zero or more complete raw response strings
  /// (each terminated by `>`). Any partial bytes after the last `>` remain
  /// buffered for the next notification chunk.
  List<String> addBytes(Uint8List chunk) {
    final completed = <String>[];
    for (var i = 0; i < chunk.length; i++) {
      final b = chunk[i];
      if (b == promptByte) {
        final raw = ascii.decode(_buffer, allowInvalid: true);
        _buffer.clear();
        completed.add(raw);
      } else if (b != 0x00) {
        if (_buffer.length >= maxBufferBytes) {
          _buffer.clear();
        }
        _buffer.add(b);
      }
    }
    return completed;
  }

  void clear() {
    _buffer.clear();
  }
}

/// Decoded Mode 01 OBD-II sensor snapshot from a single poll cycle.
class ObdPidReading {
  const ObdPidReading({
    this.speedMps,
    this.speedKmh,
    this.throttle,
    this.throttlePercent,
    this.rpm,
    this.engineLoad,
    this.errorKind = Elm327ErrorKind.none,
  });

  /// Vehicle speed in m/s (from PID `0D`: `km/h / 3.6`).
  final double? speedMps;

  /// Vehicle speed in km/h (from PID `0D`: raw byte `A`).
  final double? speedKmh;

  /// Normalized pedal / throttle demand `0.0..1.0` (`A / 255.0`).
  final double? throttle;

  /// Pedal / throttle percentage `0.0..100.0` (`A * 100.0 / 255.0`).
  final double? throttlePercent;

  /// Measured engine RPM (from PID `0C`: `(256 * A + B) / 4.0`).
  final double? rpm;

  /// Calculated engine load `0.0..1.0` (from PID `04`).
  final double? engineLoad;

  /// Non-`none` when the adapter returned an error token (`NO DATA`,
  /// `UNABLE TO CONNECT`, `BUFFER FULL`, etc.).
  final Elm327ErrorKind errorKind;

  bool get hasAnyValue =>
      speedMps != null || throttle != null || rpm != null || engineLoad != null;
}

/// Pure-Dart ELM327 & OBD-II Mode 01 response parser.
/// No Flutter, `dart:ui`, or `dart:io` imports.
abstract final class Elm327Parser {
  static const double kmhPerMps = 3.6;

  /// Mode 01 PID `0x0C` formula: `RPM = (256 * A + B) / 4`.
  static double rpmFromBytes(int a, int b) =>
      (((a & 0xFF) * 256) + (b & 0xFF)) / 4.0;

  /// Mode 01 PID `0x0D` formula: `speed (km/h) = A`.
  static double speedKmhFromByte(int a) => (a & 0xFF).toDouble();

  /// Mode 01 PID `0x0D` in m/s: `A / 3.6`.
  static double speedMpsFromByte(int a) => speedKmhFromByte(a) / kmhPerMps;

  /// Mode 01 PID `0x11` / `0x49` / `0x4A` / `0x04` percentage: `A * 100 / 255`.
  static double percentFromByte(int a) => ((a & 0xFF) * 100.0) / 255.0;

  /// Normalized `0.0..1.0` throttle/pedal fraction: `A / 255`.
  static double normalizedPercentFromByte(int a) =>
      ((a & 0xFF) / 255.0).clamp(0.0, 1.0);

  /// Classifies ELM327 error tokens present in [rawResponse].
  static Elm327ErrorKind classifyError(String rawResponse) {
    final upper = rawResponse.toUpperCase();
    if (upper.contains('BUFFER FULL')) return Elm327ErrorKind.bufferFull;
    if (upper.contains('UNABLE TO CONNECT')) {
      return Elm327ErrorKind.unableToConnect;
    }
    if (upper.contains('NO DATA')) return Elm327ErrorKind.noData;
    if (upper.contains('CAN ERROR') ||
        upper.contains('BUS ERROR') ||
        upper.contains('FB ERROR') ||
        (upper.contains('BUS INIT') && upper.contains('ERROR'))) {
      return Elm327ErrorKind.busError;
    }
    if (upper.contains('STOPPED')) return Elm327ErrorKind.stopped;
    if (upper.contains('?')) return Elm327ErrorKind.syntaxError;
    return Elm327ErrorKind.none;
  }

  /// Extracts the ELM327 protocol code nibble (`0`..`C`) from an `ATDPN` reply
  /// (e.g. `"A6"` -> `"6"`, `"6"` -> `"6"`).
  static String parseProtocolCode(String rawResponse) {
    final cleaned = cleanLines(rawResponse).join('').toUpperCase();
    final match = RegExp(r'A?([1-9A-C])$').firstMatch(cleaned);
    return match?.group(1) ?? '0';
  }

  static String describeProtocol(String code) => switch (code) {
    '6' => 'ISO 15765-4 CAN (11-bit 500k)',
    '7' => 'ISO 15765-4 CAN (29-bit 500k)',
    '8' => 'ISO 15765-4 CAN (11-bit 250k)',
    '9' => 'ISO 15765-4 CAN (29-bit 250k)',
    '3' => 'ISO 9141-2',
    '4' => 'ISO 14230-4 KWP (5 baud)',
    '5' => 'ISO 14230-4 KWP (fast)',
    _ => 'OBD-II Auto ($code)',
  };

  /// Computes a deterministic read-only vehicle fingerprint strictly from the
  /// locked protocol code and the Mode 01 supported-PID bitmasks
  /// (`0100`/`0120`/`0140`/`0160`). Never uses Mode 09 / VIN commands.
  static String computeVehicleFingerprint({
    required String protocolCode,
    required Set<String> supportedPids,
  }) {
    final sorted = supportedPids.toList()..sort();
    final canonical = 'P=$protocolCode;PIDS=${sorted.join(',')}';
    // Deterministic 32-bit FNV-1a hash (pure Dart, zero external deps).
    var hash = 0x811C9DC5;
    for (var i = 0; i < canonical.length; i++) {
      hash ^= canonical.codeUnitAt(i);
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    final hex = hash.toRadixString(16).padLeft(8, '0');
    return '${protocolCode}_$hex';
  }

  /// Parses an OBD-II supported-PID bitmask response (`0100`, `0120`, `0140`, `0160`).
  static Set<String> parseSupportedPidBitmask(
    String rawResponse, {
    required int basePid,
  }) {
    if (classifyError(rawResponse) != Elm327ErrorKind.none) {
      return const <String>{};
    }
    final messages = extractMode01Messages(rawResponse);
    if (messages.isEmpty) return const <String>{};

    final baseHex = basePid.toRadixString(16).toUpperCase().padLeft(2, '0');
    final prefix = '41$baseHex';
    final result = <String>{};

    for (final msg in messages) {
      final idx = _findByteAlignedPrefix(msg, prefix);
      if (idx < 0 || idx + prefix.length + 8 > msg.length) {
        continue;
      }
      final maskHex = msg.substring(
        idx + prefix.length,
        idx + prefix.length + 8,
      );
      final mask = int.tryParse(maskHex, radix: 16);
      if (mask == null) continue;

      for (var bit = 0; bit < 32; bit++) {
        if ((mask & (1 << (31 - bit))) != 0) {
          final pid = basePid + bit + 1;
          result.add(pid.toRadixString(16).toUpperCase().padLeft(2, '0'));
        }
      }
    }
    return result;
  }

  /// Parses a Mode 01 response (single-PID, ISO 15765-4 multi-PID, multi-ECU,
  /// or ISO-TP multi-frame `008\r0: ...\r1: ...`) into an [ObdPidReading].
  ///
  /// Enforces even-byte alignment for `41`, truncates ISO-TP payloads to their
  /// declared length header (stripping `00`/`55`/`AA` CAN padding), and avoids
  /// treating trailing `00` CAN padding as PID `00`.
  static ObdPidReading parseMode01Response(
    String rawResponse, {
    required List<String> expectedPids,
  }) {
    final errorKind = classifyError(rawResponse);
    if (errorKind != Elm327ErrorKind.none) {
      return ObdPidReading(errorKind: errorKind);
    }

    final messages = extractMode01Messages(rawResponse);
    if (messages.isEmpty) return const ObdPidReading();

    double? speedMps;
    double? speedKmh;
    double? throttle;
    double? throttlePercent;
    double? rpm;
    double? engineLoad;

    for (final hex in messages) {
      final start = _findMode01HeaderIndex(hex);
      if (start < 0) continue;

      var cursor = start + 2;
      while (cursor + 2 <= hex.length) {
        final pid = hex.substring(cursor, cursor + 2);

        // Treat trailing CAN padding bytes (`00`, `55`, `AA`) as end-of-frame
        // unless `00` was explicitly requested (supported-PIDs query).
        if (pid == '55' || pid == 'AA') {
          break;
        }
        if (pid == '00' && !expectedPids.contains('00')) {
          break;
        }

        final dataLenBytes = _mode01PidDataBytes(pid);
        if (dataLenBytes == null) {
          if (pid == '41') {
            cursor += 2;
            continue;
          }
          break;
        }

        final dataHexLen = dataLenBytes * 2;
        if (cursor + 2 + dataHexLen > hex.length) break;

        final dataHex = hex.substring(cursor + 2, cursor + 2 + dataHexLen);
        cursor += 2 + dataHexLen;

        if (expectedPids.isNotEmpty && !expectedPids.contains(pid)) {
          continue;
        }

        switch (pid) {
          case '0D':
            final rawByte = int.tryParse(dataHex, radix: 16);
            if (rawByte != null) {
              speedKmh ??= speedKmhFromByte(rawByte);
              speedMps ??= speedMpsFromByte(rawByte);
            }
          case '49':
          case '4A':
          case '11':
            final rawByte = int.tryParse(dataHex, radix: 16);
            if (rawByte != null) {
              throttlePercent ??= percentFromByte(rawByte);
              throttle ??= normalizedPercentFromByte(rawByte);
            }
          case '04':
            final rawByte = int.tryParse(dataHex, radix: 16);
            if (rawByte != null) {
              final load = normalizedPercentFromByte(rawByte);
              engineLoad ??= load;
              throttle ??= load;
              throttlePercent ??= percentFromByte(rawByte);
            }
          case '0C':
            final a = int.tryParse(dataHex.substring(0, 2), radix: 16);
            final b = int.tryParse(dataHex.substring(2, 4), radix: 16);
            if (a != null && b != null) {
              rpm ??= rpmFromBytes(a, b);
            }
        }
      }
    }

    return ObdPidReading(
      speedMps: speedMps,
      speedKmh: speedKmh,
      throttle: throttle,
      throttlePercent: throttlePercent,
      rpm: rpm,
      engineLoad: engineLoad,
    );
  }

  /// Finds the first byte-aligned (`index.isEven`) `41` service response byte
  /// followed by a recognized Mode 01 PID byte.
  static int _findMode01HeaderIndex(String hex) {
    for (var i = 0; i + 4 <= hex.length; i += 2) {
      if (hex.codeUnitAt(i) == 0x34 && hex.codeUnitAt(i + 1) == 0x31) {
        final nextPid = hex.substring(i + 2, i + 4);
        if (_mode01PidDataBytes(nextPid) != null) {
          return i;
        }
      }
    }
    return -1;
  }

  static int _findByteAlignedPrefix(String hex, String prefix) {
    for (var i = 0; i + prefix.length <= hex.length; i += 2) {
      if (hex.startsWith(prefix, i)) {
        return i;
      }
    }
    return -1;
  }

  static int? _mode01PidDataBytes(String pid) => switch (pid) {
    '00' || '20' || '40' || '60' => 4,
    '0C' => 2,
    '04' || '0D' || '11' || '49' || '4A' => 1,
    _ => null,
  };

  /// Reassembles ELM327 response lines into discrete hex messages:
  /// - Strips status lines (`SEARCHING...`, `BUS INIT`, `ELM327`, `OK`).
  /// - Parses ISO-TP length headers (`008`, `00B`) and truncates subsequent
  ///   `0:`/`1:`/`2:` multi-frame payloads to exact `declaredBytes * 2` hex
  ///   characters, removing trailing `00`/`55`/`AA` CAN padding.
  /// - Preserves separate single-frame lines as distinct ECU messages so
  ///   multi-ECU replies are parsed independently without padding collisions.
  static List<String> extractMode01Messages(String rawResponse) {
    final lines = cleanLines(rawResponse);
    if (lines.isEmpty) return const <String>[];

    final messages = <String>[];
    final isoBuffer = StringBuffer();
    int? isoDeclaredBytes;

    void flushIsoBuffer() {
      if (isoBuffer.isEmpty) {
        isoDeclaredBytes = null;
        return;
      }
      var payload = isoBuffer.toString();
      if (isoDeclaredBytes != null) {
        final maxHexChars = isoDeclaredBytes! * 2;
        if (maxHexChars > 0 && payload.length > maxHexChars) {
          payload = payload.substring(0, maxHexChars);
        }
      }
      if (payload.isNotEmpty) {
        messages.add(payload);
      }
      isoBuffer.clear();
      isoDeclaredBytes = null;
    }

    for (final line in lines) {
      final upper = line.toUpperCase();
      if (upper.startsWith('SEARCHING') ||
          upper.startsWith('BUS INIT') ||
          upper.startsWith('ELM327') ||
          upper == 'OK') {
        continue;
      }

      final colonIdx = upper.indexOf(':');
      if (colonIdx >= 0) {
        final frameIdxHex = upper
            .substring(0, colonIdx)
            .replaceAll(RegExp(r'[^0-9A-F]'), '');
        final payloadHex = upper
            .substring(colonIdx + 1)
            .replaceAll(RegExp(r'[^0-9A-F]'), '');
        if (payloadHex.isEmpty) continue;

        // Frame `0:` starts a new ISO-TP message if one was already buffered.
        if (frameIdxHex == '0' && isoBuffer.isNotEmpty) {
          flushIsoBuffer();
        }
        isoBuffer.write(payloadHex);
        continue;
      }

      // Non-indexed line: flush any active ISO-TP group first.
      if (isoBuffer.isNotEmpty) {
        flushIsoBuffer();
      }

      final compact = upper.replaceAll(RegExp(r'[^0-9A-F]'), '');
      if (compact.isEmpty) continue;

      // Standalone 3-hex ISO-TP payload byte-count header (e.g. `008` -> 8 bytes).
      if (compact.length == 3 && !compact.startsWith('41')) {
        isoDeclaredBytes = int.tryParse(compact, radix: 16);
        continue;
      }

      // Odd-length noise lines (e.g. stray 7-hex CAN header `7E80410`) cannot
      // be a byte-aligned Mode 01 response with ATH0; ignore cleanly.
      if (compact.length.isOdd) {
        continue;
      }

      messages.add(compact);
    }

    if (isoBuffer.isNotEmpty) {
      flushIsoBuffer();
    }

    return messages;
  }

  /// Convenience helper joining [extractMode01Messages] into a single hex string.
  static String? extractMode01PayloadHex(String rawResponse) {
    final msgs = extractMode01Messages(rawResponse);
    if (msgs.isEmpty) return null;
    return msgs.join();
  }

  static List<String> cleanLines(String raw) {
    return raw
        .split(RegExp(r'[\r\n]+'))
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList(growable: false);
  }
}
