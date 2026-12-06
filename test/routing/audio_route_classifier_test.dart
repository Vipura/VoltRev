import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/routing/audio_route_classifier.dart';
import 'package:voltrev/routing/audio_route_monitor.dart';
import 'package:voltrev/routing/audio_route_state.dart';

class FakeRoutePlatformProbe implements RoutePlatformProbe {
  FakeRoutePlatformProbe(this.currentResult);

  RawRouteProbeResult currentResult;
  final StreamController<void> triggerController =
      StreamController<void>.broadcast();

  void emitRoute(RawRouteProbeResult next) {
    currentResult = next;
    triggerController.add(null);
  }

  @override
  Stream<void> get routeChangeTriggers => triggerController.stream;

  @override
  Future<RawRouteProbeResult> inspectActiveRoute() async => currentResult;

  @override
  Future<void> dispose() async {
    await triggerController.close();
  }
}

void main() {
  group('AudioRouteClassifier (iOS)', () {
    test('classifies wired ports as wiredLowLatency', () {
      for (final port in <String>[
        'usbAudio',
        'headphones',
        'lineOut',
        'hdmi',
      ]) {
        final snap = AudioRouteClassifier.classify(
          platform: AudioRoutePlatform.ios,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'Wired DAC', iosPortName: port),
          ],
          outputLatencyMs: 6.4,
        );
        expect(snap.status, AudioRouteStatus.wiredLowLatency);
        expect(snap.headline, contains('Wired Low-Latency Ready'));
        expect(snap.outputLatencyMs, 6.4);
      }
    });

    test('classifies iOS CarPlay as likelyWiredCarPlay with checklist', () {
      final snap = AudioRouteClassifier.classify(
        platform: AudioRoutePlatform.ios,
        outputs: const <OutputPortDescriptor>[
          OutputPortDescriptor(name: 'Speaker', iosPortName: 'builtInSpeaker'),
          OutputPortDescriptor(name: 'CarPlay', iosPortName: 'carAudio'),
        ],
      );
      expect(snap.status, AudioRouteStatus.likelyWiredCarPlay);
      expect(snap.headline, contains('Likely Wired'));
      expect(snap.checklistSteps, equals(AudioRouteClassifier.iosChecklist));
    });

    test(
      'classifies Bluetooth and AirPlay as wirelessHighLatency with iOS checklist',
      () {
        for (final port in <String>[
          'bluetoothA2dp',
          'bluetoothHfp',
          'bluetoothLe',
          'airPlay',
        ]) {
          final snap = AudioRouteClassifier.classify(
            platform: AudioRoutePlatform.ios,
            outputs: <OutputPortDescriptor>[
              OutputPortDescriptor(name: 'BT Headunit', iosPortName: port),
            ],
          );
          expect(snap.status, AudioRouteStatus.wirelessHighLatency);
          expect(snap.headline, contains('Wireless / Bluetooth'));
          expect(
            snap.checklistSteps,
            equals(AudioRouteClassifier.iosChecklist),
          );
        }
      },
    );

    test('wireless takes priority when mixed with wired port on iOS', () {
      final snap = AudioRouteClassifier.classify(
        platform: AudioRoutePlatform.ios,
        outputs: const <OutputPortDescriptor>[
          OutputPortDescriptor(name: 'USB DAC', iosPortName: 'usbAudio'),
          OutputPortDescriptor(name: 'Car BT', iosPortName: 'bluetoothA2dp'),
        ],
      );
      expect(snap.status, AudioRouteStatus.wirelessHighLatency);
    });

    test('classifies built-in speaker cleanly', () {
      final snap = AudioRouteClassifier.classify(
        platform: AudioRoutePlatform.ios,
        outputs: const <OutputPortDescriptor>[
          OutputPortDescriptor(name: 'Speaker', iosPortName: 'builtInSpeaker'),
        ],
      );
      expect(snap.status, AudioRouteStatus.builtInSpeaker);
    });
  });

  group('AudioRouteClassifier (Android & edge cases)', () {
    test(
      'classifies USB, AUX, and wired headset alongside speaker as wiredLowLatency',
      () {
        for (final type in <int>[
          AudioRouteClassifier.androidTypeUsbDevice,
          AudioRouteClassifier.androidTypeUsbAccessory,
          AudioRouteClassifier.androidTypeUsbHeadset,
          AudioRouteClassifier.androidTypeWiredHeadphones,
          AudioRouteClassifier.androidTypeWiredHeadset,
          AudioRouteClassifier.androidTypeAuxLine,
          AudioRouteClassifier.androidTypeLineAnalog,
        ]) {
          final snap = AudioRouteClassifier.classify(
            platform: AudioRoutePlatform.android,
            outputs: <OutputPortDescriptor>[
              const OutputPortDescriptor(
                name: 'Phone Speaker',
                androidDeviceType:
                    AudioRouteClassifier.androidTypeBuiltInSpeaker,
              ),
              OutputPortDescriptor(name: 'USB/AUX', androidDeviceType: type),
            ],
          );
          expect(snap.status, AudioRouteStatus.wiredLowLatency);
          expect(snap.headline, contains('Wired Low-Latency Ready'));
        }
      },
    );

    test(
      'classifies standalone BT A2DP, SCO, and BLE Audio (26/27/30) as wirelessHighLatency',
      () {
        for (final type in <int>[
          AudioRouteClassifier.androidTypeBluetoothA2dp,
          AudioRouteClassifier.androidTypeBluetoothSco,
          AudioRouteClassifier.androidTypeBleHeadset,
          AudioRouteClassifier.androidTypeBleSpeaker,
          AudioRouteClassifier.androidTypeBleBroadcast,
        ]) {
          final snap = AudioRouteClassifier.classify(
            platform: AudioRoutePlatform.android,
            outputs: <OutputPortDescriptor>[
              OutputPortDescriptor(name: 'Car BT', androidDeviceType: type),
            ],
          );
          expect(snap.status, AudioRouteStatus.wirelessHighLatency);
          expect(
            snap.checklistSteps,
            equals(AudioRouteClassifier.androidChecklist),
          );
        }
      },
    );

    test(
      'handles multiple Android devices: USB + A2DP warns wireless; USB + HFP SCO keeps wired with HFP Tap Test note',
      () {
        final usbPlusA2dp = AudioRouteClassifier.classify(
          platform: AudioRoutePlatform.android,
          outputs: const <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'USB-C Audio',
              androidDeviceType: AudioRouteClassifier.androidTypeUsbDevice,
            ),
            OutputPortDescriptor(
              name: 'Car BT Media',
              androidDeviceType: AudioRouteClassifier.androidTypeBluetoothA2dp,
            ),
          ],
        );
        expect(usbPlusA2dp.status, AudioRouteStatus.wirelessHighLatency);

        final usbPlusHfp = AudioRouteClassifier.classify(
          platform: AudioRoutePlatform.android,
          outputs: const <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'USB-C Audio',
              androidDeviceType: AudioRouteClassifier.androidTypeUsbDevice,
            ),
            OutputPortDescriptor(
              name: 'Car Hands-Free',
              androidDeviceType: AudioRouteClassifier.androidTypeBluetoothSco,
            ),
          ],
        );
        expect(usbPlusHfp.status, AudioRouteStatus.wiredLowLatency);
        expect(usbPlusHfp.detail, contains('HFP'));
        expect(
          usbPlusHfp.checklistSteps,
          equals(AudioRouteClassifier.androidChecklist),
        );
      },
    );

    test('classifies empty list and unknown port types as unknown', () {
      final emptySnap = AudioRouteClassifier.classify(
        platform: AudioRoutePlatform.android,
        outputs: const <OutputPortDescriptor>[],
      );
      expect(emptySnap.status, AudioRouteStatus.unknown);

      final unknownSnap = AudioRouteClassifier.classify(
        platform: AudioRoutePlatform.android,
        outputs: const <OutputPortDescriptor>[
          OutputPortDescriptor(name: 'Mystery Sink', androidDeviceType: 999),
        ],
      );
      expect(unknownSnap.status, AudioRouteStatus.unknown);
    });

    test(
      'checklists adapt for iOS BLE OBD & Android USB OBD while route classification stays unchanged by Bluetooth state',
      () {
        // 1) Standard sensor-mode checklists
        final iosSensorText = AudioRouteClassifier.iosChecklist.join(' ');
        expect(iosSensorText, contains('Wi-Fi'));
        expect(iosSensorText, contains('Data USB'));
        expect(iosSensorText, contains('AUX'));

        // 2) iOS BLE OBD checklist: MUST tell user to keep Bluetooth ON for the
        //    OBD adapter & ensure car is not Bluetooth audio, and MUST NEVER
        //    tell the user to turn Bluetooth off!
        final iosObdSnap = AudioRouteClassifier.classify(
          platform: AudioRoutePlatform.ios,
          outputs: const <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'CarPlay', iosPortName: 'carAudio'),
          ],
          isObdMode: true,
        );
        final iosObdText = iosObdSnap.checklistSteps.join(' ').toLowerCase();
        expect(
          iosObdText,
          contains(
            'keep bluetooth on for the obd adapter, and make sure the car is not connected as a bluetooth audio device',
          ),
        );
        expect(iosObdText, isNot(contains('turn off wi-fi and bluetooth')));
        expect(iosObdText, isNot(contains('turn bluetooth off')));
        expect(iosObdText, isNot(contains('bluetooth off')));

        // 3) Android USB OBD checklist: includes USB-C hub + 3.5mm AUX note.
        final androidObdSnap = AudioRouteClassifier.classify(
          platform: AudioRoutePlatform.android,
          outputs: const <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'Phone Speaker',
              androidDeviceType: AudioRouteClassifier.androidTypeBuiltInSpeaker,
            ),
          ],
          isObdMode: true,
        );
        final androidObdText = androidObdSnap.checklistSteps
            .join(' ')
            .toLowerCase();
        expect(androidObdText, contains('usb-c hub'));
        expect(androidObdText, contains('usb-c-to-3.5mm'));
        expect(androidObdText, contains('aux'));
        expect(androidObdText, contains('android auto'));

        // 4) Audio route classification is 100% unchanged by OBD / Bluetooth state.
        for (final outputs in const <List<OutputPortDescriptor>>[
          <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'USB DAC', iosPortName: 'usbAudio'),
          ],
          <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'Headphones', iosPortName: 'headphones'),
          ],
          <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'CarPlay', iosPortName: 'carAudio'),
          ],
          <OutputPortDescriptor>[
            OutputPortDescriptor(name: 'Car BT', iosPortName: 'bluetoothA2dp'),
          ],
          <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'Speaker',
              iosPortName: 'builtInSpeaker',
            ),
          ],
        ]) {
          final sensorClass = AudioRouteClassifier.classify(
            platform: AudioRoutePlatform.ios,
            outputs: outputs,
            isObdMode: false,
          );
          final obdClass = AudioRouteClassifier.classify(
            platform: AudioRoutePlatform.ios,
            outputs: outputs,
            isObdMode: true,
          );
          expect(obdClass.status, sensorClass.status);
          expect(obdClass.headline, sensorClass.headline);
        }

        final androidText = AudioRouteClassifier.androidChecklist.join(' ');
        expect(androidText, contains('Classic Bluetooth'));
        expect(androidText, contains('Data USB'));
        expect(androidText, contains('HFP'));
        expect(androidText, contains('Tap Latency Test'));
      },
    );

    test(
      'pure-Dart routing classifier and manifest parser have no Flutter/UI/IO imports',
      () {
        final forbiddenImport = RegExp(
          r'''^\s*import\s+['"](package:flutter/|dart:ui|dart:io)''',
          multiLine: true,
        );
        for (final path in <String>[
          'lib/routing/audio_route_state.dart',
          'lib/routing/audio_route_classifier.dart',
          'lib/audio/sound_pack_manifest.dart',
        ]) {
          final content = File(path).readAsStringSync();
          expect(forbiddenImport.hasMatch(content), isFalse, reason: path);
        }
      },
    );
  });

  group('AudioRouteMonitor', () {
    test('updates route ValueListenable live when output changes', () async {
      final probe = FakeRoutePlatformProbe(
        const RawRouteProbeResult(
          platform: AudioRoutePlatform.android,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'USB-C DAC',
              androidDeviceType: AudioRouteClassifier.androidTypeUsbDevice,
            ),
          ],
        ),
      );
      final monitor = AudioRouteMonitor(probe: probe);
      await monitor.start();
      expect(monitor.route.value.status, AudioRouteStatus.wiredLowLatency);

      probe.emitRoute(
        const RawRouteProbeResult(
          platform: AudioRoutePlatform.android,
          outputs: <OutputPortDescriptor>[
            OutputPortDescriptor(
              name: 'Car Bluetooth',
              androidDeviceType: AudioRouteClassifier.androidTypeBluetoothA2dp,
            ),
          ],
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(monitor.route.value.status, AudioRouteStatus.wirelessHighLatency);

      await monitor.dispose();
    });
  });
}
