import 'dart:convert';

import '../physics/simulation_constants.dart';

/// A single steady-RPM uncompressed 48 kHz PCM `.wav` loop entry.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class RpmLoopEntry {
  const RpmLoopEntry({
    required this.rpm,
    required this.assetPath,
    this.loopStartSamples,
    this.loopEndSamples,
    this.gainTrim = 1.0,
  });

  /// Recorded steady crankshaft speed of this loop (RPM).
  final double rpm;

  /// Resolved Flutter asset path relative to the manifest directory (`.wav` only).
  final String assetPath;

  /// Optional sample offset where the loop region begins (default: 0).
  final int? loopStartSamples;

  /// Optional sample offset where the loop region ends (default: whole file).
  final int? loopEndSamples;

  /// Optional linear loudness normalization trim (`0.1..2.5`).
  final double gainTrim;

  /// Converts [loopStartSamples] into a SoLoud `loopingStartAt` [Duration].
  Duration loopingStartAt(int sampleRate) {
    final samples = loopStartSamples;
    if (samples == null || samples <= 0) return Duration.zero;
    return Duration(microseconds: (samples * 1000000 / sampleRate).round());
  }

  /// Converts [loopEndSamples] into a SoLoud `loopingEndAt` [Duration] (`null` = EOF).
  Duration? loopingEndAt(int sampleRate) {
    final samples = loopEndSamples;
    if (samples == null) return null;
    return Duration(microseconds: (samples * 1000000 / sampleRate).round());
  }
}

/// Crossfade and playback-speed tuning knobs declared in `manifest.json`.
class SoundPackTuning {
  const SoundPackTuning({
    this.minSpeedRatio = defaultMinSpeedRatio,
    this.maxSpeedRatio = defaultMaxSpeedRatio,
    this.crossfadeCurve = equalPowerCurveName,
    this.onOffBlendSmoothingMs = defaultOnOffBlendSmoothingMs,
  });

  static const double defaultMinSpeedRatio = 0.6;
  static const double defaultMaxSpeedRatio = 1.6;
  static const String equalPowerCurveName = 'equalPower';
  static const double defaultOnOffBlendSmoothingMs = 80.0;

  /// Lower clamp for `targetRPM / recordedLoopRPM`.
  final double minSpeedRatio;

  /// Upper clamp for `targetRPM / recordedLoopRPM`.
  final double maxSpeedRatio;

  /// Crossfade law (must be `"equalPower"` per real-time audio invariants).
  final String crossfadeCurve;

  /// Exponential smoothing time constant (ms) for on/off-load blending.
  final double onOffBlendSmoothingMs;

  double get onOffBlendSmoothingSec => onOffBlendSmoothingMs / 1000.0;
}

/// Optional preloaded `.wav` one-shot asset variant arrays for an engine pack.
class OneShotManifest {
  const OneShotManifest({
    this.ignition = const <String>[],
    this.shift = const <String>[],
    this.crackle = const <String>[],
    this.tapTest = const <String>[],
  });

  final List<String> ignition;
  final List<String> shift;
  final List<String> crackle;
  final List<String> tapTest;
}

/// Exception thrown when a `manifest.json` violates schema v1 or real-time
/// audio invariants (e.g. compressed format instead of `.wav`, wrong sample
/// rate, fewer than 2 loops, unsorted RPMs).
class SoundPackManifestException implements Exception {
  const SoundPackManifestException(this.message);
  final String message;

  @override
  String toString() => 'SoundPackManifestException: $message';
}

/// Validated `schemaVersion: 1` manifest describing an engine's 48 kHz PCM
/// `.wav` loop pack (`loops.on` required >= 2, `loops.off` optional), optional
/// one-shots, and crossfade tuning.
///
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
class SoundPackManifest {
  const SoundPackManifest({
    required this.schemaVersion,
    required this.profileId,
    required this.displayName,
    required this.sampleRate,
    required this.channels,
    required this.onLoops,
    required this.offLoops,
    required this.oneShots,
    required this.tuning,
  });

  static const int supportedSchemaVersion = 1;
  static const int minLoopsPerState = 2;

  final int schemaVersion;
  final String profileId;
  final String displayName;
  final int sampleRate;
  final int channels;

  /// Strictly ascending on-throttle loop bands (always >= 2 entries).
  final List<RpmLoopEntry> onLoops;

  /// Strictly ascending off-throttle/coast loop bands (`>= 2` entries, or empty
  /// when omitted — in which case the backend reuses [onLoops] with lower gain
  /// and a dynamic low-pass filter).
  final List<RpmLoopEntry> offLoops;

  final OneShotManifest oneShots;
  final SoundPackTuning tuning;

  /// True when a dedicated `loops.off` layer is supplied.
  bool get hasOffLayer => offLoops.isNotEmpty;

  /// True when at least [minLoopsPerState] valid on-load `.wav` loops exist.
  bool get hasLoopPack => onLoops.length >= minLoopsPerState;

  /// Parses and validates a `schemaVersion: 1` JSON manifest string.
  /// [assetDirectory] is the folder containing `manifest.json` (e.g.
  /// `assets/engines/v8_muscle`).
  static SoundPackManifest parseJson(
    String jsonSource, {
    required String assetDirectory,
  }) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonSource);
    } catch (e) {
      throw SoundPackManifestException('Invalid JSON: $e');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const SoundPackManifestException('Root manifest must be an object');
    }

    final schemaVersion = decoded['schemaVersion'];
    if (schemaVersion is! int || schemaVersion != supportedSchemaVersion) {
      throw SoundPackManifestException(
        'schemaVersion must be $supportedSchemaVersion, got $schemaVersion',
      );
    }

    final profileId = decoded['profileId'];
    if (profileId is! String || profileId.trim().isEmpty) {
      throw const SoundPackManifestException('Missing or empty "profileId"');
    }

    final displayName = decoded['displayName'];
    if (displayName is! String || displayName.trim().isEmpty) {
      throw const SoundPackManifestException('Missing or empty "displayName"');
    }

    final sampleRate = decoded['sampleRate'];
    if (sampleRate is! int ||
        sampleRate != SimulationConstants.audioSampleRateHz) {
      throw SoundPackManifestException(
        'sampleRate must be ${SimulationConstants.audioSampleRateHz}, got $sampleRate',
      );
    }

    final channels = decoded['channels'];
    if (channels is! int || (channels != 1 && channels != 2)) {
      throw SoundPackManifestException(
        'channels must be 1 (mono) or 2 (stereo), got $channels',
      );
    }

    final normalizedDir = assetDirectory.endsWith('/')
        ? assetDirectory.substring(0, assetDirectory.length - 1)
        : assetDirectory;

    final rawLoops = decoded['loops'];
    if (rawLoops is! Map<String, dynamic>) {
      throw const SoundPackManifestException('Missing or invalid "loops" map');
    }

    final onLoops = _parseLoopList(
      rawLoops['on'],
      layerName: 'loops.on',
      assetDir: normalizedDir,
      requiredLayer: true,
    );
    final offLoops = _parseLoopList(
      rawLoops['off'],
      layerName: 'loops.off',
      assetDir: normalizedDir,
      requiredLayer: false,
    );

    final oneShots = _parseOneShots(decoded['oneShots'], normalizedDir);
    final tuning = _parseTuning(decoded['tuning']);

    return SoundPackManifest(
      schemaVersion: schemaVersion,
      profileId: profileId.trim(),
      displayName: displayName.trim(),
      sampleRate: sampleRate,
      channels: channels,
      onLoops: List<RpmLoopEntry>.unmodifiable(onLoops),
      offLoops: List<RpmLoopEntry>.unmodifiable(offLoops),
      oneShots: oneShots,
      tuning: tuning,
    );
  }

  static List<RpmLoopEntry> _parseLoopList(
    Object? raw, {
    required String layerName,
    required String assetDir,
    required bool requiredLayer,
  }) {
    if (raw == null) {
      if (requiredLayer) {
        throw SoundPackManifestException('Missing required "$layerName" array');
      }
      return const <RpmLoopEntry>[];
    }
    if (raw is! List<dynamic>) {
      throw SoundPackManifestException('"$layerName" must be a JSON array');
    }
    if (raw.length < minLoopsPerState) {
      throw SoundPackManifestException(
        '"$layerName" must contain at least $minLoopsPerState loops, got ${raw.length}',
      );
    }

    final entries = <RpmLoopEntry>[];
    double? previousRpm;
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! Map<String, dynamic>) {
        throw SoundPackManifestException('"$layerName[$i]" must be an object');
      }

      final rpmNum = item['rpm'];
      if (rpmNum is! num || !rpmNum.isFinite || rpmNum <= 0) {
        throw SoundPackManifestException(
          '"$layerName[$i].rpm" must be a positive number',
        );
      }
      final rpm = rpmNum.toDouble();
      if (previousRpm != null && rpm <= previousRpm) {
        throw SoundPackManifestException(
          '"$layerName" RPM bands must be strictly ascending ($rpm <= $previousRpm)',
        );
      }
      previousRpm = rpm;

      final file = item['file'];
      if (file is! String || file.trim().isEmpty) {
        throw SoundPackManifestException(
          '"$layerName[$i].file" must be a non-empty .wav filename',
        );
      }
      final resolved = _validateAndJoinWavPath(file.trim(), assetDir);

      final rawStart = item['loopStartSamples'];
      int? loopStartSamples;
      if (rawStart != null) {
        if (rawStart is! int || rawStart < 0) {
          throw SoundPackManifestException(
            '"$layerName[$i].loopStartSamples" must be a non-negative integer',
          );
        }
        loopStartSamples = rawStart;
      }

      final rawEnd = item['loopEndSamples'];
      int? loopEndSamples;
      if (rawEnd != null) {
        if (rawEnd is! int || rawEnd <= (loopStartSamples ?? 0)) {
          throw SoundPackManifestException(
            '"$layerName[$i].loopEndSamples" must be an integer > loopStartSamples',
          );
        }
        loopEndSamples = rawEnd;
      }

      final gainTrim = _readPositiveDouble(
        item['gainTrim'],
        fieldName: '$layerName[$i].gainTrim',
        fallback: 1.0,
      );
      if (gainTrim > 2.5) {
        throw SoundPackManifestException(
          '"$layerName[$i].gainTrim" out of range (0, 2.5]: $gainTrim',
        );
      }

      entries.add(
        RpmLoopEntry(
          rpm: rpm,
          assetPath: resolved,
          loopStartSamples: loopStartSamples,
          loopEndSamples: loopEndSamples,
          gainTrim: gainTrim,
        ),
      );
    }

    return entries;
  }

  static OneShotManifest _parseOneShots(Object? raw, String assetDir) {
    if (raw == null) return const OneShotManifest();
    if (raw is! Map<String, dynamic>) {
      throw const SoundPackManifestException('"oneShots" must be an object');
    }
    return OneShotManifest(
      ignition: _parseWavList(raw['ignition'], 'oneShots.ignition', assetDir),
      shift: _parseWavList(raw['shift'], 'oneShots.shift', assetDir),
      crackle: _parseWavList(raw['crackle'], 'oneShots.crackle', assetDir),
      tapTest: _parseWavList(raw['tapTest'], 'oneShots.tapTest', assetDir),
    );
  }

  static List<String> _parseWavList(
    Object? raw,
    String fieldName,
    String assetDir,
  ) {
    if (raw == null) return const <String>[];
    if (raw is! List<dynamic>) {
      throw SoundPackManifestException('"$fieldName" must be a JSON array');
    }
    final resolved = <String>[];
    for (var i = 0; i < raw.length; i++) {
      final item = raw[i];
      if (item is! String || item.trim().isEmpty) {
        throw SoundPackManifestException(
          '"$fieldName[$i]" must be a non-empty .wav filename',
        );
      }
      resolved.add(_validateAndJoinWavPath(item.trim(), assetDir));
    }
    return List<String>.unmodifiable(resolved);
  }

  static SoundPackTuning _parseTuning(Object? raw) {
    if (raw == null) return const SoundPackTuning();
    if (raw is! Map<String, dynamic>) {
      throw const SoundPackManifestException('"tuning" must be an object');
    }

    final minRatio = _readPositiveDouble(
      raw['minSpeedRatio'],
      fieldName: 'tuning.minSpeedRatio',
      fallback: SoundPackTuning.defaultMinSpeedRatio,
    );
    final maxRatio = _readPositiveDouble(
      raw['maxSpeedRatio'],
      fieldName: 'tuning.maxSpeedRatio',
      fallback: SoundPackTuning.defaultMaxSpeedRatio,
    );
    if (minRatio < 0.25 || maxRatio > 3.0 || minRatio >= maxRatio) {
      throw SoundPackManifestException(
        'Invalid tuning speed ratio bounds [$minRatio, $maxRatio]',
      );
    }

    final curveRaw = raw['crossfadeCurve'];
    final curve = curveRaw == null
        ? SoundPackTuning.equalPowerCurveName
        : (curveRaw is String ? curveRaw : '');
    if (curve != SoundPackTuning.equalPowerCurveName) {
      throw SoundPackManifestException(
        'tuning.crossfadeCurve must be "${SoundPackTuning.equalPowerCurveName}", got "$curveRaw"',
      );
    }

    final smoothingMs = _readPositiveDouble(
      raw['onOffBlendSmoothingMs'],
      fieldName: 'tuning.onOffBlendSmoothingMs',
      fallback: SoundPackTuning.defaultOnOffBlendSmoothingMs,
    );
    if (smoothingMs > 2000.0) {
      throw SoundPackManifestException(
        'tuning.onOffBlendSmoothingMs out of range (0, 2000]: $smoothingMs',
      );
    }

    return SoundPackTuning(
      minSpeedRatio: minRatio,
      maxSpeedRatio: maxRatio,
      crossfadeCurve: curve,
      onOffBlendSmoothingMs: smoothingMs,
    );
  }

  static String _validateAndJoinWavPath(String file, String assetDir) {
    if (!file.toLowerCase().endsWith('.wav')) {
      throw SoundPackManifestException(
        'Only uncompressed PCM .wav files are permitted (rejected "$file")',
      );
    }
    if (file.contains('..') || file.startsWith('/') || file.contains('\\')) {
      throw SoundPackManifestException('Invalid relative asset path "$file"');
    }
    if (assetDir.isEmpty) return file;
    return '$assetDir/$file';
  }

  static double _readPositiveDouble(
    Object? value, {
    required String fieldName,
    required double fallback,
  }) {
    if (value == null) return fallback;
    if (value is! num || !value.isFinite || value <= 0.0) {
      throw SoundPackManifestException(
        '"$fieldName" must be a positive number, got $value',
      );
    }
    return value.toDouble();
  }
}
