import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'audio_route_state.dart';

/// Minimal Android-only MethodChannel client that queries the exact active
/// media output device(s) via `AudioManager.getAudioDevicesForAttributes` on
/// API 33+ (with automatic fallback to `getDevices(GET_DEVICES_OUTPUTS)` on
/// API 23–32), including Bluetooth LE Audio constants (`26`, `27`, `30`).
class AndroidRouteBridge {
  static const MethodChannel _channel = MethodChannel(
    'com.voltrev/audio_route',
  );

  /// Queries active Android media output descriptors. Returns `null` if the
  /// platform channel is unavailable (e.g. non-Android or unit tests).
  Future<List<OutputPortDescriptor>?> getActiveOutputRoutes() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      final rawList = await _channel.invokeListMethod<dynamic>(
        'getActiveOutputRoutes',
      );
      if (rawList == null) return null;

      final result = <OutputPortDescriptor>[];
      for (final item in rawList) {
        if (item is Map<dynamic, dynamic>) {
          final type = item['type'] as int?;
          final name = (item['productName'] as String?) ?? 'Android Output';
          result.add(
            OutputPortDescriptor(
              name: name.trim().isEmpty ? 'Android Output' : name.trim(),
              androidDeviceType: type,
            ),
          );
        }
      }
      return result;
    } on MissingPluginException {
      return null;
    } catch (e) {
      debugPrint('VoltRev: AndroidRouteBridge error: $e');
      return null;
    }
  }
}
