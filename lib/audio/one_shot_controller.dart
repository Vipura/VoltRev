import 'package:flutter/foundation.dart';

import '../physics/physics_state.dart';
import 'pcm_wav_generator.dart';
import 'soloud_gateway.dart';
import 'sound_pack_manifest.dart';

/// Preloads one-shot PCM sounds into RAM and triggers them synchronously with
/// per-event cooldowns so rapid physics events never spam or steal voices.
///
/// Supports multi-variant `.wav` pools from [OneShotManifest] (`ignition`,
/// `shift`, `crackle`, `tapTest`) cycled deterministically round-robin, falling
/// back seamlessly to RAM-synthesized 48 kHz PCM defaults.
class OneShotController {
  OneShotController(this._gateway, {void Function(String message)? logWarning})
    : _logWarning = logWarning ?? _defaultLog;

  static const double shiftCooldownSec = 0.18;
  static const double crackleCooldownSec = 0.12;
  static const double ignitionCooldownSec = 0.60;
  static const double latencyClickCooldownSec = 0.08;
  static const double turboVentCooldownSec = 0.35;

  final AudioEngineGateway _gateway;
  final void Function(String message) _logWarning;
  final Set<String> _loggedMissingPaths = <String>{};

  int? _defaultLatencyClickSourceId;
  int? _defaultShiftThumpSourceId;
  int? _defaultCrackleSourceId;
  int? _defaultIgnitionSourceId;
  int? _defaultBlowOffSourceId;
  int? _defaultWastegateFlutterSourceId;

  final List<int> _overrideIgnitionSourceIds = <int>[];
  final List<int> _overrideShiftSourceIds = <int>[];
  final List<int> _overrideCrackleSourceIds = <int>[];
  final List<int> _overrideTapTestSourceIds = <int>[];

  int _ignitionCursor = 0;
  int _shiftCursor = 0;
  int _crackleCursor = 0;
  int _tapTestCursor = 0;

  double _elapsedSec = 10.0;
  double _lastShiftSec = -10.0;
  double _lastCrackleSec = -10.0;
  double _lastIgnitionSec = -10.0;
  double _lastLatencyClickSec = -10.0;
  double _lastTurboVentSec = -10.0;

  static void _defaultLog(String message) => debugPrint(message);

  /// Preloads default synthesized PCM WAV one-shots into RAM (zero assets needed).
  Future<void> preloadDefaults() async {
    _defaultLatencyClickSourceId ??= await _gateway.loadMemoryWav(
      'mem://voltrev/latency_click.wav',
      PcmWavGenerator.generateLatencyClickWav(),
    );
    _defaultShiftThumpSourceId ??= await _gateway.loadMemoryWav(
      'mem://voltrev/shift_thump.wav',
      PcmWavGenerator.generateShiftThumpWav(),
    );
    _defaultCrackleSourceId ??= await _gateway.loadMemoryWav(
      'mem://voltrev/decel_crackle.wav',
      PcmWavGenerator.generateDecelCrackleWav(),
    );
    _defaultIgnitionSourceId ??= await _gateway.loadMemoryWav(
      'mem://voltrev/ignition_bark.wav',
      PcmWavGenerator.generateIgnitionBarkWav(),
    );
    _defaultBlowOffSourceId ??= await _gateway.loadMemoryWav(
      'mem://voltrev/turbo_blowoff.wav',
      PcmWavGenerator.generateTurboBlowOffWav(),
    );
    _defaultWastegateFlutterSourceId ??= await _gateway.loadMemoryWav(
      'mem://voltrev/wastegate_flutter.wav',
      PcmWavGenerator.generateWastegateFlutterWav(),
    );
  }

  /// Optionally preloads `.wav` one-shot variant pools from [manifest].
  /// Any missing/failed file is logged once and skipped; if a pool ends up
  /// empty, playback falls back cleanly to the RAM-synthesized default.
  Future<void> applyManifestOverrides(OneShotManifest? manifest) async {
    await _disposeOverrides();
    if (manifest == null) return;

    await _loadVariantPool(manifest.ignition, _overrideIgnitionSourceIds);
    await _loadVariantPool(manifest.shift, _overrideShiftSourceIds);
    await _loadVariantPool(manifest.crackle, _overrideCrackleSourceIds);
    await _loadVariantPool(manifest.tapTest, _overrideTapTestSourceIds);
  }

  Future<void> _loadVariantPool(List<String> paths, List<int> target) async {
    for (final path in paths) {
      if (path.isEmpty) continue;
      try {
        final sourceId = await _gateway.loadAssetWav(path);
        target.add(sourceId);
      } catch (e) {
        if (_loggedMissingPaths.add(path)) {
          _logWarning(
            'VoltRev: one-shot "$path" unavailable, using default: $e',
          );
        }
      }
    }
  }

  /// Advances internal monotonic cooldown clock by [dtSec] and fires any
  /// rate-limited one-shots present in [events]. Strictly synchronous.
  void processEvents(List<PhysicsEvent> events, double dtSec) {
    if (dtSec > 0.0 && dtSec.isFinite) {
      _elapsedSec += dtSec;
    }
    for (var i = 0; i < events.length; i++) {
      switch (events[i]) {
        case PhysicsEvent.ignition:
          triggerIgnition();
        case PhysicsEvent.shiftUp:
          triggerShiftThump(isUpshift: true, volume: 0.72);
        case PhysicsEvent.shiftDown:
          triggerShiftThump(isUpshift: false, volume: 0.58);
        case PhysicsEvent.decelCrackle:
          triggerCrackle();
        case PhysicsEvent.limiterCut:
          break;
        case PhysicsEvent.turboBlowOff:
          triggerTurboBlowOff();
        case PhysicsEvent.wastegateFlutter:
          triggerWastegateFlutter();
      }
    }
  }

  /// Immediately plays the pre-loaded 48 kHz sharp click for the Tap Latency Test
  /// with zero async work between the tap and the play call.
  void triggerLatencyClick() {
    final sourceId = _pickVariant(
      _overrideTapTestSourceIds,
      _defaultLatencyClickSourceId,
      _tapTestCursor,
    );
    if (sourceId == null) return;
    if (_elapsedSec - _lastLatencyClickSec < latencyClickCooldownSec) return;
    _lastLatencyClickSec = _elapsedSec;
    if (_overrideTapTestSourceIds.isNotEmpty) {
      _tapTestCursor = (_tapTestCursor + 1) % _overrideTapTestSourceIds.length;
    }
    _gateway.play(sourceId, volume: 0.95);
  }

  /// Plays the ignition bark one-shot with cooldown protection.
  void triggerIgnition() {
    final sourceId = _pickVariant(
      _overrideIgnitionSourceIds,
      _defaultIgnitionSourceId,
      _ignitionCursor,
    );
    if (sourceId == null) return;
    if (_elapsedSec - _lastIgnitionSec < ignitionCooldownSec) return;
    _lastIgnitionSec = _elapsedSec;
    if (_overrideIgnitionSourceIds.isNotEmpty) {
      _ignitionCursor =
          (_ignitionCursor + 1) % _overrideIgnitionSourceIds.length;
    }
    _gateway.play(sourceId, volume: 0.75);
  }

  /// Plays the gear-shift thump one-shot with cooldown protection.
  void triggerShiftThump({bool isUpshift = true, double volume = 0.70}) {
    final sourceId = _pickVariant(
      _overrideShiftSourceIds,
      _defaultShiftThumpSourceId,
      _shiftCursor,
    );
    if (sourceId == null) return;
    if (_elapsedSec - _lastShiftSec < shiftCooldownSec) return;
    _lastShiftSec = _elapsedSec;
    if (_overrideShiftSourceIds.isNotEmpty) {
      _shiftCursor = (_shiftCursor + 1) % _overrideShiftSourceIds.length;
    }
    _gateway.play(sourceId, volume: volume);
  }

  /// Plays the exhaust decel crackle one-shot with cooldown protection.
  void triggerCrackle({double volume = 0.52}) {
    final sourceId = _pickVariant(
      _overrideCrackleSourceIds,
      _defaultCrackleSourceId,
      _crackleCursor,
    );
    if (sourceId == null) return;
    if (_elapsedSec - _lastCrackleSec < crackleCooldownSec) return;
    _lastCrackleSec = _elapsedSec;
    if (_overrideCrackleSourceIds.isNotEmpty) {
      _crackleCursor = (_crackleCursor + 1) % _overrideCrackleSourceIds.length;
    }
    _gateway.play(sourceId, volume: volume);
  }

  /// Plays the turbocharger blow-off valve chirp with cooldown protection.
  void triggerTurboBlowOff({double volume = 0.65}) {
    final sourceId = _defaultBlowOffSourceId;
    if (sourceId == null) return;
    if (_elapsedSec - _lastTurboVentSec < turboVentCooldownSec) return;
    _lastTurboVentSec = _elapsedSec;
    _gateway.play(sourceId, volume: volume);
  }

  /// Plays the wastegate compressor-surge flutter with cooldown protection.
  void triggerWastegateFlutter({double volume = 0.68}) {
    final sourceId = _defaultWastegateFlutterSourceId;
    if (sourceId == null) return;
    if (_elapsedSec - _lastTurboVentSec < turboVentCooldownSec) return;
    _lastTurboVentSec = _elapsedSec;
    _gateway.play(sourceId, volume: volume);
  }

  static int? _pickVariant(List<int> overrides, int? fallback, int cursor) {
    if (overrides.isNotEmpty) {
      return overrides[cursor % overrides.length];
    }
    return fallback;
  }

  Future<void> _disposeOverrides() async {
    final ids = <int>[
      ..._overrideIgnitionSourceIds,
      ..._overrideShiftSourceIds,
      ..._overrideCrackleSourceIds,
      ..._overrideTapTestSourceIds,
    ];
    _overrideIgnitionSourceIds.clear();
    _overrideShiftSourceIds.clear();
    _overrideCrackleSourceIds.clear();
    _overrideTapTestSourceIds.clear();
    _ignitionCursor = 0;
    _shiftCursor = 0;
    _crackleCursor = 0;
    _tapTestCursor = 0;

    for (final id in ids) {
      await _gateway.disposeSource(id);
    }
  }

  Future<void> dispose() async {
    await _disposeOverrides();
    final ids = <int?>[
      _defaultLatencyClickSourceId,
      _defaultShiftThumpSourceId,
      _defaultCrackleSourceId,
      _defaultIgnitionSourceId,
      _defaultBlowOffSourceId,
      _defaultWastegateFlutterSourceId,
    ];
    _defaultLatencyClickSourceId = null;
    _defaultShiftThumpSourceId = null;
    _defaultCrackleSourceId = null;
    _defaultIgnitionSourceId = null;
    _defaultBlowOffSourceId = null;
    _defaultWastegateFlutterSourceId = null;

    for (final id in ids) {
      if (id != null) {
        await _gateway.disposeSource(id);
      }
    }
  }
}
