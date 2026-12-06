import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../profiles/engine_profile.dart';
import 'sound_pack_manifest.dart';

/// Loads and validates `assets/engines/<profile_id>/manifest.json`.
/// Never throws on missing or invalid manifests — logs once per path and
/// returns `null` so [EngineAudioController] activates [ProceduralSynthBackend].
class SoundPackLoader {
  SoundPackLoader({
    AssetBundle? assetBundle,
    void Function(String message)? logWarning,
  }) : _assetBundle = assetBundle ?? rootBundle,
       _logWarning = logWarning ?? _defaultLog;

  final AssetBundle _assetBundle;
  final void Function(String message) _logWarning;
  final Set<String> _loggedPaths = <String>{};

  static void _defaultLog(String message) => debugPrint(message);

  Future<SoundPackManifest?> loadManifest(EngineProfile profile) async {
    final path = profile.manifestAssetPath;
    if (path.isEmpty) return null;

    try {
      final rawJson = await _assetBundle.loadString(path);
      final dir = _dirname(path);
      final manifest = SoundPackManifest.parseJson(
        rawJson,
        assetDirectory: dir,
      );
      if (!manifest.hasLoopPack) {
        return null;
      }
      return manifest;
    } on SoundPackManifestException catch (e) {
      _logOnce(
        path,
        'VoltRev: invalid sound pack manifest ($path), falling back to synth: $e',
      );
      return null;
    } catch (e) {
      _logOnce(
        path,
        'VoltRev: sound pack manifest missing or unreadable ($path), falling back to synth: $e',
      );
      return null;
    }
  }

  void _logOnce(String key, String message) {
    if (_loggedPaths.add(key)) {
      _logWarning(message);
    }
  }

  static String _dirname(String path) {
    final idx = path.lastIndexOf('/');
    if (idx <= 0) return '';
    return path.substring(0, idx);
  }
}
