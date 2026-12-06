/// Thrown by [ObdCommandGuard] whenever a command outside the strict read-only
/// OBD-II / ELM327 allow-list is attempted.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class ObdCommandNotAllowedException implements Exception {
  const ObdCommandNotAllowedException(this.command, this.reason);

  final String command;
  final String reason;

  @override
  String toString() => 'ObdCommandNotAllowedException("$command"): $reason';
}

/// Single shared strict read-only command allow-list enforced above ALL OBD
/// transports (Android USB-serial, iOS BLE, and test fakes).
///
/// Permits ONLY:
/// - Safe ELM327 `AT` configuration and protocol query commands.
/// - Safe OBD-II Mode `01` (current powertrain data) read-only PID queries
///   (single-PID and ISO 15765-4 multi-PID with optional response-count suffix).
///
/// Hard-blocks Mode 02/03/04 (clear DTCs), Mode 05–0A, UDS write/diagnostic
/// requests, `ATSH` header overrides, raw CAN frames, and non-ASCII bytes.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
abstract final class ObdCommandGuard {
  /// Safe read-only ELM327 AT configuration and protocol query commands.
  static const Set<String> allowedExactAtCommands = <String>{
    'ATZ', // Reset adapter
    'ATE0', // Echo off
    'ATL0', // Linefeeds off
    'ATS0', // Spaces off (compact replies for 20-byte BLE MTU)
    'ATH0', // Headers off
    'ATAT1', // Adaptive timing auto 1
    'ATAT2', // Adaptive timing aggressive
    'ATCAF1', // CAN auto formatting on
    'ATDPN', // Describe current protocol by number
    'ATSP0', // Auto-detect protocol
  };

  /// Safe OBD-II Mode `01` (show current powertrain data) read-only PIDs.
  static const Set<String> allowedMode01Pids = <String>{
    '00', // Supported PIDs [01..20]
    '20', // Supported PIDs [21..40]
    '40', // Supported PIDs [41..60]
    '60', // Supported PIDs [61..80]
    '04', // Calculated engine load (%)
    '0C', // Engine RPM
    '0D', // Vehicle speed (km/h)
    '11', // Throttle position (%)
    '49', // Accelerator pedal position D (%)
    '4A', // Accelerator pedal position E (%)
  };

  /// Maximum PIDs permitted in a single ISO 15765-4 multi-PID Mode 01 request.
  static const int maxPidsPerMultiRequest = 4;

  static final RegExp _atSetProtocol = RegExp(r'^ATSP[0-9A-C]$');
  static final RegExp _atSetTimeout = RegExp(r'^ATST[0-9A-F]{2}$');
  static final RegExp _hexOnly = RegExp(r'^[0-9A-F]+$');

  /// Validates [rawCommand] against the strict read-only allow-list and returns
  /// its normalized uppercase ASCII token (without trailing `\r`).
  ///
  /// Throws [ObdCommandNotAllowedException] if blocked.
  static String validateAndNormalize(String rawCommand) {
    final normalized = rawCommand
        .replaceAll('\r', '')
        .replaceAll('\n', '')
        .replaceAll(' ', '')
        .trim()
        .toUpperCase();

    if (normalized.isEmpty) {
      throw const ObdCommandNotAllowedException('', 'Empty command');
    }

    // Reject any non-printable / non-ASCII characters.
    for (var i = 0; i < normalized.length; i++) {
      final code = normalized.codeUnitAt(i);
      if (code < 0x20 || code > 0x7E) {
        throw ObdCommandNotAllowedException(
          normalized,
          'Non-ASCII byte rejected',
        );
      }
    }

    if (normalized.startsWith('AT')) {
      if (normalized == 'ATST00') {
        throw const ObdCommandNotAllowedException(
          'ATST00',
          'ATST00 is disallowed (minimum timeout is ATST01)',
        );
      }
      if (allowedExactAtCommands.contains(normalized) ||
          _atSetProtocol.hasMatch(normalized) ||
          _atSetTimeout.hasMatch(normalized)) {
        return normalized;
      }
      throw ObdCommandNotAllowedException(
        normalized,
        'AT command not on read-only allow-list',
      );
    }

    // Must be Mode 01 (`01` + 1..maxPidsPerMultiRequest allow-listed 2-hex PIDs,
    // plus optional single-hex CAN expected-response-frame hint `1`..`3`).
    if (!normalized.startsWith('01') || !_hexOnly.hasMatch(normalized)) {
      throw ObdCommandNotAllowedException(
        normalized,
        'Only read-only Mode 01 OBD-II queries are permitted',
      );
    }

    final payload = normalized.substring(2);
    if (payload.length < 2) {
      throw ObdCommandNotAllowedException(
        normalized,
        'Mode 01 query missing PID',
      );
    }

    // Handle optional single-hex response-count suffix (`1`, `2`, `3`) at end.
    final String pidHex;
    if (payload.length.isOdd) {
      final hint = payload.substring(payload.length - 1);
      if (hint != '1' && hint != '2' && hint != '3') {
        throw ObdCommandNotAllowedException(
          normalized,
          'Invalid trailing frame-count hint "$hint"',
        );
      }
      pidHex = payload.substring(0, payload.length - 1);
    } else {
      pidHex = payload;
    }

    final pidCount = pidHex.length ~/ 2;
    if (pidCount < 1 || pidCount > maxPidsPerMultiRequest) {
      throw ObdCommandNotAllowedException(
        normalized,
        'PID count $pidCount outside [1, $maxPidsPerMultiRequest]',
      );
    }

    for (var i = 0; i < pidHex.length; i += 2) {
      final pid = pidHex.substring(i, i + 2);
      if (!allowedMode01Pids.contains(pid)) {
        throw ObdCommandNotAllowedException(
          normalized,
          'Mode 01 PID "$pid" is not on the read-only allow-list',
        );
      }
    }

    return normalized;
  }

  /// Returns `true` if [rawCommand] is permitted by the strict allow-list.
  static bool isAllowed(String rawCommand) {
    try {
      validateAndNormalize(rawCommand);
      return true;
    } on ObdCommandNotAllowedException {
      return false;
    }
  }
}
