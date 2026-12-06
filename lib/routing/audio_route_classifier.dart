import 'audio_route_state.dart';

/// Pure-Dart audio route classifier mapping iOS `AVAudioSessionPort` and
/// Android `AudioDeviceInfo` outputs into actionable low-latency guardrail states.
///
/// Never toggles Wi-Fi or Bluetooth; only detects the active route and provides
/// an instructional setup checklist per platform.
abstract final class AudioRouteClassifier {
  // Android AudioDeviceInfo.TYPE_* constants (API 23..34).
  static const int androidTypeBuiltInEarpiece = 1;
  static const int androidTypeBuiltInSpeaker = 2;
  static const int androidTypeWiredHeadset = 3;
  static const int androidTypeWiredHeadphones = 4;
  static const int androidTypeLineAnalog = 5;
  static const int androidTypeLineDigital = 6;
  static const int androidTypeBluetoothSco = 7;
  static const int androidTypeBluetoothA2dp = 8;
  static const int androidTypeHdmi = 9;
  static const int androidTypeHdmiArc = 10;
  static const int androidTypeUsbDevice = 11;
  static const int androidTypeUsbAccessory = 12;
  static const int androidTypeDock = 13;
  static const int androidTypeAuxLine = 19;
  static const int androidTypeUsbHeadset = 22;
  static const int androidTypeHearingAid = 23;
  static const int androidTypeBuiltInSpeakerSafe = 24;
  static const int androidTypeBleHeadset = 26;
  static const int androidTypeBleSpeaker = 27;
  static const int androidTypeHdmiEarc = 29;
  static const int androidTypeBleBroadcast = 30;
  static const int androidTypeDockAnalog = 31;

  /// Wireless media sinks that add high buffering latency to music/media playback.
  static const Set<int> _androidWirelessMediaTypes = <int>{
    androidTypeBluetoothA2dp,
    androidTypeHearingAid,
    androidTypeBleHeadset,
    androidTypeBleSpeaker,
    androidTypeBleBroadcast,
  };

  static const Set<int> _androidWiredTypes = <int>{
    androidTypeWiredHeadset,
    androidTypeWiredHeadphones,
    androidTypeLineAnalog,
    androidTypeLineDigital,
    androidTypeHdmi,
    androidTypeHdmiArc,
    androidTypeHdmiEarc,
    androidTypeUsbDevice,
    androidTypeUsbAccessory,
    androidTypeDock,
    androidTypeDockAnalog,
    androidTypeAuxLine,
    androidTypeUsbHeadset,
  };

  static const Set<int> _androidBuiltInTypes = <int>{
    androidTypeBuiltInEarpiece,
    androidTypeBuiltInSpeaker,
    androidTypeBuiltInSpeakerSafe,
  };

  static const Set<String> _iosWirelessPorts = <String>{
    'bluetoothA2dp',
    'bluetoothHfp',
    'bluetoothLe',
    'airPlay',
  };

  static const Set<String> _iosWiredPorts = <String>{
    'usbAudio',
    'headphones',
    'lineOut',
    'hdmi',
    'displayPort',
    'thunderbolt',
    'avb',
    'fireWire',
    'pci',
  };

  static const Set<String> _iosBuiltInPorts = <String>{
    'builtInSpeaker',
    'builtInReceiver',
  };

  static const List<String> iosChecklist = <String>[
    'Turn OFF Wi-Fi and Bluetooth in Control Center / Settings (prevents wireless CarPlay and Bluetooth audio fallback).',
    'Plug into your car using a certified Data USB cable (wired CarPlay) or a 3.5 mm AUX dongle.',
    'Confirm your car head unit audio source is set to Wired CarPlay, USB Audio, or AUX, then run the Tap Latency Test below.',
  ];

  /// iOS setup checklist when BLE OBD-II mode is active.
  /// Never tells the user to turn Bluetooth off because BLE OBD requires it.
  static const List<String> iosObdChecklist = <String>[
    'Keep Bluetooth ON for the OBD adapter, and make sure the car is not connected as a Bluetooth audio device.',
    'In iOS Settings -> Bluetooth, forget or disconnect your car head unit so Classic Bluetooth audio stays inactive; disable Wi-Fi only if Wireless CarPlay hijacks audio.',
    'Plug into your car using a certified Data USB cable (wired CarPlay) or a 3.5 mm AUX dongle.',
    'Confirm your car head unit audio source is set to Wired CarPlay, USB Audio, or AUX, then run the Tap Latency Test below.',
  ];

  static const List<String> androidChecklist = <String>[
    'Unpair your car from Classic Bluetooth audio in Android Settings if your head unit forces wireless Android Auto.',
    'Plug into your car using a certified Data USB cable (wired Android Auto / USB DAC) or a 3.5 mm AUX adapter.',
    'Note: some head units automatically re-enable Bluetooth for HFP phone calls while media audio still routes over USB — always verify with the Tap Latency Test below.',
    'Tap "TAP TEST" — the click should align immediately with your tap with no perceptible echo or delay.',
  ];

  /// Android setup checklist when wired USB OBD-II mode is active.
  static const List<String> androidObdChecklist = <String>[
    'Use a USB-C hub with the OBD adapter plus a USB-C-to-3.5mm audio adapter to the car\'s AUX, because the single port can\'t also do Android Auto.',
    'Unpair your car from Classic Bluetooth audio in Android Settings so media audio never routes wirelessly.',
    'Note: some head units re-enable Bluetooth for HFP phone calls while media audio routes over USB/AUX — always verify with the Tap Latency Test below.',
    'Tap "TAP TEST" — the click should align immediately with your tap with no perceptible echo or delay.',
  ];

  /// Pure-function classifier mapping [outputs] for [platform] to a single
  /// [RouteSnapshot].
  ///
  /// Multiple-device priority:
  /// 1. Any wireless media sink (Bluetooth A2DP/BLE/AirPlay, or iOS HFP) →
  ///    [AudioRouteStatus.wirelessHighLatency].
  /// 2. iOS CarPlay (`carAudio`) → [AudioRouteStatus.likelyWiredCarPlay].
  /// 3. Confirmed wired output (USB/AUX/wired headphones/HDMI) →
  ///    [AudioRouteStatus.wiredLowLatency] (even if built-in speaker or an
  ///    Android HFP/SCO call link is also listed alongside it; HFP coexistence
  ///    flags a Tap Latency Test reminder).
  /// 4. Standalone Android Bluetooth SCO/HFP (no wired sink) →
  ///    [AudioRouteStatus.wirelessHighLatency].
  /// 5. Built-in phone speaker/receiver → [AudioRouteStatus.builtInSpeaker].
  /// 6. Empty list or unrecognized port → [AudioRouteStatus.unknown].
  static RouteSnapshot classify({
    required AudioRoutePlatform platform,
    required List<OutputPortDescriptor> outputs,
    double? outputLatencyMs,
    bool isObdMode = false,
  }) {
    final checklist = checklistFor(platform, isObdMode: isObdMode);
    if (outputs.isEmpty) {
      return RouteSnapshot(
        status: AudioRouteStatus.unknown,
        headline: 'Audio Route Unknown',
        detail: 'Use Tap Latency Test to verify wired low-latency playback.',
        portName: 'Default Output',
        checklistSteps: checklist,
        outputLatencyMs: outputLatencyMs,
      );
    }

    OutputPortDescriptor? wirelessMediaPort;
    OutputPortDescriptor? androidHfpPort;
    OutputPortDescriptor? carPlayPort;
    OutputPortDescriptor? wiredPort;
    OutputPortDescriptor? builtInPort;

    for (final port in outputs) {
      if (platform == AudioRoutePlatform.ios) {
        final key = port.iosPortName ?? '';
        if (_iosWirelessPorts.contains(key)) {
          wirelessMediaPort ??= port;
        } else if (key == 'carAudio') {
          carPlayPort ??= port;
        } else if (_iosWiredPorts.contains(key)) {
          wiredPort ??= port;
        } else if (_iosBuiltInPorts.contains(key)) {
          builtInPort ??= port;
        }
      } else if (platform == AudioRoutePlatform.android) {
        final type = port.androidDeviceType ?? -1;
        if (_androidWirelessMediaTypes.contains(type)) {
          wirelessMediaPort ??= port;
        } else if (type == androidTypeBluetoothSco) {
          androidHfpPort ??= port;
        } else if (_androidWiredTypes.contains(type)) {
          wiredPort ??= port;
        } else if (_androidBuiltInTypes.contains(type)) {
          builtInPort ??= port;
        }
      }
    }

    if (wirelessMediaPort != null) {
      return RouteSnapshot(
        status: AudioRouteStatus.wirelessHighLatency,
        headline: 'Wireless / Bluetooth Latency Detected',
        detail:
            'Active output "${wirelessMediaPort.name}" adds ~200–1500 ms lag. Switch to Data USB or 3.5 mm AUX.',
        portName: wirelessMediaPort.name,
        checklistSteps: checklist,
        outputLatencyMs: outputLatencyMs,
      );
    }

    if (carPlayPort != null) {
      return RouteSnapshot(
        status: AudioRouteStatus.likelyWiredCarPlay,
        headline: 'CarPlay — Likely Wired',
        detail:
            'iOS cannot prove wired vs. wireless CarPlay. Verify instant click with Tap Latency Test.',
        portName: carPlayPort.name.isEmpty ? 'CarPlay' : carPlayPort.name,
        checklistSteps: checklistFor(
          AudioRoutePlatform.ios,
          isObdMode: isObdMode,
        ),
        outputLatencyMs: outputLatencyMs,
      );
    }

    if (wiredPort != null) {
      final hasHfpCoexistence = androidHfpPort != null;
      return RouteSnapshot(
        status: AudioRouteStatus.wiredLowLatency,
        headline: 'Wired Low-Latency Ready',
        detail: hasHfpCoexistence
            ? 'Wired audio via ${wiredPort.name}. Bluetooth HFP call link detected — verify media latency with Tap Test.'
            : 'Direct wired audio via ${wiredPort.name}.',
        portName: wiredPort.name,
        checklistSteps: hasHfpCoexistence
            ? checklistFor(AudioRoutePlatform.android, isObdMode: isObdMode)
            : const <String>[],
        outputLatencyMs: outputLatencyMs,
      );
    }

    if (androidHfpPort != null) {
      return RouteSnapshot(
        status: AudioRouteStatus.wirelessHighLatency,
        headline: 'Wireless / Bluetooth Latency Detected',
        detail:
            'Bluetooth HFP/SCO output "${androidHfpPort.name}" detected. Connect Data USB or 3.5 mm AUX for low latency.',
        portName: androidHfpPort.name,
        checklistSteps: checklistFor(
          AudioRoutePlatform.android,
          isObdMode: isObdMode,
        ),
        outputLatencyMs: outputLatencyMs,
      );
    }

    if (builtInPort != null) {
      return RouteSnapshot(
        status: AudioRouteStatus.builtInSpeaker,
        headline: 'Phone Speaker (Desk / Bench)',
        detail:
            'Low latency for bench testing. Plug in Data USB or 3.5 mm AUX for car speakers.',
        portName: builtInPort.name.isEmpty ? 'Phone Speaker' : builtInPort.name,
        checklistSteps: checklist,
        outputLatencyMs: outputLatencyMs,
      );
    }

    final fallback = outputs.first;
    return RouteSnapshot(
      status: AudioRouteStatus.unknown,
      headline: 'Output: ${fallback.name}',
      detail: 'Use Tap Latency Test to confirm low-latency response.',
      portName: fallback.name,
      checklistSteps: checklist,
      outputLatencyMs: outputLatencyMs,
    );
  }

  /// Returns the platform setup checklist, adapting for BLE/USB OBD mode
  /// without ever altering audio route classification.
  static List<String> checklistFor(
    AudioRoutePlatform platform, {
    bool isObdMode = false,
  }) => switch (platform) {
    AudioRoutePlatform.ios => isObdMode ? iosObdChecklist : iosChecklist,
    AudioRoutePlatform.android =>
      isObdMode ? androidObdChecklist : androidChecklist,
    AudioRoutePlatform.other =>
      isObdMode ? androidObdChecklist : androidChecklist,
  };
}
