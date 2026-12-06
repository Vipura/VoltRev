import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/foundation.dart';

import 'android_route_bridge.dart';
import 'audio_route_classifier.dart';
import 'audio_route_state.dart';

/// Raw snapshot emitted by a [RoutePlatformProbe].
class RawRouteProbeResult {
  const RawRouteProbeResult({
    required this.platform,
    required this.outputs,
    this.outputLatencyMs,
  });

  final AudioRoutePlatform platform;
  final List<OutputPortDescriptor> outputs;
  final double? outputLatencyMs;
}

/// Mockable platform audio-route probe used by [AudioRouteMonitor].
abstract class RoutePlatformProbe {
  Stream<void> get routeChangeTriggers;
  Future<RawRouteProbeResult> inspectActiveRoute();
  Future<void> dispose();
}

/// Production route probe combining `audio_session 0.2.4` (`AVAudioSession` on
/// iOS, `AudioSession.devicesChangedEventStream` + `AndroidAudioManager` on
/// Android) and the minimal [AndroidRouteBridge] for Android API 33+ active
/// media output inspection.
class DeviceRoutePlatformProbe implements RoutePlatformProbe {
  DeviceRoutePlatformProbe({AndroidRouteBridge? androidBridge})
    : _androidBridge = androidBridge ?? AndroidRouteBridge();

  final AndroidRouteBridge _androidBridge;
  final StreamController<void> _changeController =
      StreamController<void>.broadcast();

  StreamSubscription<dynamic>? _iosSub;
  StreamSubscription<dynamic>? _androidSub;
  bool _started = false;
  bool _isDisposed = false;

  Future<void> _ensureListening() async {
    if (_started || _isDisposed) return;
    _started = true;

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final av = AVAudioSession();
        if (_isDisposed) return;
        _iosSub = av.routeChangeStream.listen((_) {
          if (!_changeController.isClosed) _changeController.add(null);
        });
      } catch (e) {
        debugPrint('VoltRev: iOS routeChangeStream unavailable: $e');
      }
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      try {
        final session = await AudioSession.instance;
        if (_isDisposed) return;
        _androidSub = session.devicesChangedEventStream.listen((_) {
          if (!_changeController.isClosed) _changeController.add(null);
        });
      } catch (e) {
        debugPrint('VoltRev: Android devicesChangedEventStream error: $e');
      }
    }
  }

  @override
  Stream<void> get routeChangeTriggers {
    unawaited(_ensureListening());
    return _changeController.stream;
  }

  @override
  Future<RawRouteProbeResult> inspectActiveRoute() async {
    await _ensureListening();

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
      try {
        final av = AVAudioSession();
        final route = await av.currentRoute;
        double? latencyMs;
        try {
          final latency = await av.outputLatency;
          latencyMs = latency.inMicroseconds / 1000.0;
        } catch (_) {}

        final ports = route.outputs
            .map(
              (p) => OutputPortDescriptor(
                name: p.portName,
                iosPortName: p.portType.name,
              ),
            )
            .toList(growable: false);
        return RawRouteProbeResult(
          platform: AudioRoutePlatform.ios,
          outputs: ports,
          outputLatencyMs: latencyMs,
        );
      } catch (e) {
        debugPrint('VoltRev: iOS currentRoute inspection failed: $e');
      }
    } else if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      final nativeOutputs = await _androidBridge.getActiveOutputRoutes();
      if (nativeOutputs != null && nativeOutputs.isNotEmpty) {
        return RawRouteProbeResult(
          platform: AudioRoutePlatform.android,
          outputs: nativeOutputs,
        );
      }

      try {
        final manager = AndroidAudioManager();
        final devices = await manager.getDevices(
          AndroidGetAudioDevicesFlags.outputs,
        );
        final ports = devices
            .map(
              (d) => OutputPortDescriptor(
                name: d.productName,
                androidDeviceType: _mapAudioSessionAndroidType(d.type),
              ),
            )
            .toList(growable: false);
        return RawRouteProbeResult(
          platform: AudioRoutePlatform.android,
          outputs: ports,
        );
      } catch (e) {
        debugPrint('VoltRev: AndroidAudioManager.getDevices failed: $e');
      }
    }

    return const RawRouteProbeResult(
      platform: AudioRoutePlatform.other,
      outputs: <OutputPortDescriptor>[],
    );
  }

  static int _mapAudioSessionAndroidType(
    AndroidAudioDeviceType type,
  ) => switch (type) {
    AndroidAudioDeviceType.builtInEarpiece =>
      AudioRouteClassifier.androidTypeBuiltInEarpiece,
    AndroidAudioDeviceType.builtInSpeaker =>
      AudioRouteClassifier.androidTypeBuiltInSpeaker,
    AndroidAudioDeviceType.wiredHeadset =>
      AudioRouteClassifier.androidTypeWiredHeadset,
    AndroidAudioDeviceType.wiredHeadphones =>
      AudioRouteClassifier.androidTypeWiredHeadphones,
    AndroidAudioDeviceType.lineAnalog =>
      AudioRouteClassifier.androidTypeLineAnalog,
    AndroidAudioDeviceType.lineDigital =>
      AudioRouteClassifier.androidTypeLineDigital,
    AndroidAudioDeviceType.bluetoothSco =>
      AudioRouteClassifier.androidTypeBluetoothSco,
    AndroidAudioDeviceType.bluetoothA2dp =>
      AudioRouteClassifier.androidTypeBluetoothA2dp,
    AndroidAudioDeviceType.hdmi => AudioRouteClassifier.androidTypeHdmi,
    AndroidAudioDeviceType.hdmiArc => AudioRouteClassifier.androidTypeHdmiArc,
    AndroidAudioDeviceType.usbDevice =>
      AudioRouteClassifier.androidTypeUsbDevice,
    AndroidAudioDeviceType.usbAccessory =>
      AudioRouteClassifier.androidTypeUsbAccessory,
    AndroidAudioDeviceType.dock => AudioRouteClassifier.androidTypeDock,
    AndroidAudioDeviceType.auxLine => AudioRouteClassifier.androidTypeAuxLine,
    AndroidAudioDeviceType.usbHeadset =>
      AudioRouteClassifier.androidTypeUsbHeadset,
    AndroidAudioDeviceType.hearingAid =>
      AudioRouteClassifier.androidTypeHearingAid,
    AndroidAudioDeviceType.builtInSpeakerSafe =>
      AudioRouteClassifier.androidTypeBuiltInSpeakerSafe,
    _ => 0,
  };

  @override
  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _iosSub?.cancel();
    await _androidSub?.cancel();
    _iosSub = null;
    _androidSub = null;
    await _changeController.close();
  }
}

/// Live audio route guardrail monitor publishing [RouteSnapshot] via
/// [ValueListenable]. Never toggles Wi-Fi or Bluetooth.
class AudioRouteMonitor {
  AudioRouteMonitor({RoutePlatformProbe? probe})
    : _probe = probe ?? DeviceRoutePlatformProbe();

  final RoutePlatformProbe _probe;
  final ValueNotifier<RouteSnapshot> _route = ValueNotifier<RouteSnapshot>(
    const RouteSnapshot.unknown(),
  );

  StreamSubscription<void>? _changeSub;
  bool _isDisposed = false;
  bool _isObdMode = false;

  ValueListenable<RouteSnapshot> get route => _route;

  /// Updates whether OBD-II mode is active so setup checklist text adapts
  /// (audio route classification itself never depends on Bluetooth state).
  void setObdMode(bool isObdMode) {
    if (_isDisposed || _isObdMode == isObdMode) return;
    _isObdMode = isObdMode;
    unawaited(refresh());
  }

  Future<void> start() async {
    if (_isDisposed) return;
    _changeSub ??= _probe.routeChangeTriggers.listen((_) {
      unawaited(refresh());
    });
    await refresh();
  }

  Future<void> refresh() async {
    if (_isDisposed) return;
    try {
      final raw = await _probe.inspectActiveRoute();
      if (_isDisposed) return;
      _route.value = AudioRouteClassifier.classify(
        platform: raw.platform,
        outputs: raw.outputs,
        outputLatencyMs: raw.outputLatencyMs,
        isObdMode: _isObdMode,
      );
    } catch (e) {
      debugPrint('VoltRev: route refresh failed: $e');
    }
  }

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    await _changeSub?.cancel();
    _changeSub = null;
    await _probe.dispose();
    _route.dispose();
  }
}
