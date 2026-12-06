/// High-level latency safety classification of the active audio output route.
/// Pure Dart: no Flutter, `dart:ui`, or `dart:io` imports.
enum AudioRouteStatus {
  /// Confirmed low-latency wired output (USB DAC, wired CarPlay/Android Auto USB,
  /// 3.5 mm AUX, wired headphones/headset, line-out, or HDMI).
  wiredLowLatency,

  /// iOS CarPlay (`AVAudioSessionPort.carAudio`): OS cannot prove wired vs.
  /// wireless CarPlay. Reported as "Likely wired" and verified via Tap Test.
  likelyWiredCarPlay,

  /// High-latency wireless path detected (Bluetooth A2DP/SCO/LE Audio or AirPlay).
  wirelessHighLatency,

  /// Built-in phone speaker/earpiece (low-latency for desk/bench testing).
  builtInSpeaker,

  /// Route could not be determined (empty output list or unrecognized port).
  unknown,
}

/// Platform identifier used by [AudioRouteClassifier] for checklists & port parsing.
enum AudioRoutePlatform { ios, android, other }

/// Normalized description of an active OS audio output endpoint.
class OutputPortDescriptor {
  const OutputPortDescriptor({
    required this.name,
    this.iosPortName,
    this.androidDeviceType,
  });

  /// Human-readable device/port name (e.g., "USB-C DAC", "CarPlay", "AirPods").
  final String name;

  /// iOS `AVAudioSessionPort.name` (e.g. `usbAudio`, `carAudio`, `bluetoothA2dp`).
  final String? iosPortName;

  /// Raw Android `AudioDeviceInfo.TYPE_*` integer constant (including BLE 26/27/30).
  final int? androidDeviceType;
}

/// Immutable UI-ready route guardrail state published by `AudioRouteMonitor`.
class RouteSnapshot {
  const RouteSnapshot({
    required this.status,
    required this.headline,
    required this.detail,
    required this.portName,
    required this.checklistSteps,
    this.outputLatencyMs,
  });

  const RouteSnapshot.unknown()
    : status = AudioRouteStatus.unknown,
      headline = 'Audio Route Checking...',
      detail = 'Use Tap Latency Test to verify wired low-latency playback.',
      portName = 'System Default',
      checklistSteps = const <String>[],
      outputLatencyMs = null;

  final AudioRouteStatus status;
  final String headline;
  final String detail;
  final String portName;
  final List<String> checklistSteps;

  /// Optional OS-reported hardware output latency in milliseconds (iOS).
  final double? outputLatencyMs;
}
