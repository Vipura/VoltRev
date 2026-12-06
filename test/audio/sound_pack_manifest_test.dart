import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/sound_pack_manifest.dart';

void main() {
  const validFullManifestJson = '''
  {
    "schemaVersion": 1,
    "profileId": "v8_muscle",
    "displayName": "V8 Muscle",
    "sampleRate": 48000,
    "channels": 2,
    "loops": {
      "on": [
        { "rpm": 1000, "file": "on_1000.wav", "loopStartSamples": 0, "loopEndSamples": 96000 },
        { "rpm": 2000, "file": "on_2000.wav", "loopStartSamples": 4800, "loopEndSamples": 100800 },
        { "rpm": 3000, "file": "on_3000.wav" }
      ],
      "off": [
        { "rpm": 1000, "file": "off_1000.wav" },
        { "rpm": 2000, "file": "off_2000.wav" },
        { "rpm": 3000, "file": "off_3000.wav" }
      ]
    },
    "oneShots": {
      "ignition": ["ignition_01.wav"],
      "shift": ["shift_01.wav", "shift_02.wav"],
      "crackle": ["crackle_01.wav", "crackle_02.wav", "crackle_03.wav"],
      "tapTest": ["click.wav"]
    },
    "tuning": {
      "minSpeedRatio": 0.6,
      "maxSpeedRatio": 1.6,
      "crossfadeCurve": "equalPower",
      "onOffBlendSmoothingMs": 80
    }
  }
  ''';

  group('SoundPackManifest.parseJson (schemaVersion 1)', () {
    test(
      'parses valid schema v1 manifest with loop bounds, one-shots, and tuning',
      () {
        final manifest = SoundPackManifest.parseJson(
          validFullManifestJson,
          assetDirectory: 'assets/engines/v8_muscle',
        );

        expect(manifest.schemaVersion, 1);
        expect(manifest.profileId, 'v8_muscle');
        expect(manifest.displayName, 'V8 Muscle');
        expect(manifest.sampleRate, 48000);
        expect(manifest.channels, 2);
        expect(manifest.hasLoopPack, isTrue);
        expect(manifest.hasOffLayer, isTrue);
        expect(manifest.onLoops.length, 3);
        expect(manifest.offLoops.length, 3);

        expect(
          manifest.onLoops[0].assetPath,
          'assets/engines/v8_muscle/on_1000.wav',
        );
        expect(manifest.onLoops[0].loopingStartAt(48000), Duration.zero);
        expect(
          manifest.onLoops[0].loopingEndAt(48000),
          const Duration(seconds: 2),
        );
        expect(
          manifest.onLoops[1].loopingStartAt(48000),
          const Duration(milliseconds: 100),
        );
        expect(
          manifest.onLoops[1].loopingEndAt(48000),
          const Duration(milliseconds: 2100),
        );
        expect(manifest.onLoops[2].loopingStartAt(48000), Duration.zero);
        expect(manifest.onLoops[2].loopingEndAt(48000), isNull);

        expect(manifest.oneShots.ignition, <String>[
          'assets/engines/v8_muscle/ignition_01.wav',
        ]);
        expect(manifest.oneShots.shift, <String>[
          'assets/engines/v8_muscle/shift_01.wav',
          'assets/engines/v8_muscle/shift_02.wav',
        ]);
        expect(manifest.oneShots.crackle.length, 3);
        expect(manifest.oneShots.tapTest, <String>[
          'assets/engines/v8_muscle/click.wav',
        ]);

        expect(manifest.tuning.minSpeedRatio, 0.6);
        expect(manifest.tuning.maxSpeedRatio, 1.6);
        expect(manifest.tuning.crossfadeCurve, 'equalPower');
        expect(manifest.tuning.onOffBlendSmoothingMs, 80.0);
      },
    );

    test('allows omitting loops.off (single-layer reuse with low-pass)', () {
      const noOffJson = '''
      {
        "schemaVersion": 1,
        "profileId": "turbo_i4",
        "displayName": "Turbo Inline-4",
        "sampleRate": 48000,
        "channels": 1,
        "loops": {
          "on": [
            { "rpm": 1000, "file": "on_1000.wav" },
            { "rpm": 3000, "file": "on_3000.wav" }
          ]
        }
      }
      ''';

      final manifest = SoundPackManifest.parseJson(
        noOffJson,
        assetDirectory: 'assets/engines/turbo_i4',
      );
      expect(manifest.hasLoopPack, isTrue);
      expect(manifest.hasOffLayer, isFalse);
      expect(manifest.onLoops.length, 2);
      expect(manifest.offLoops, isEmpty);
      expect(
        manifest.tuning.minSpeedRatio,
        SoundPackTuning.defaultMinSpeedRatio,
      );
      expect(
        manifest.tuning.maxSpeedRatio,
        SoundPackTuning.defaultMaxSpeedRatio,
      );
      expect(
        manifest.tuning.onOffBlendSmoothingMs,
        SoundPackTuning.defaultOnOffBlendSmoothingMs,
      );
    });

    test(
      'rejects compressed audio formats (MP3/OGG/AAC) in loops or oneShots',
      () {
        const badLoop = '''
      {
        "schemaVersion": 1,
        "profileId": "v8_muscle",
        "displayName": "V8 Muscle",
        "sampleRate": 48000,
        "channels": 2,
        "loops": {
          "on": [
            { "rpm": 1000, "file": "on_1000.mp3" },
            { "rpm": 2000, "file": "on_2000.wav" }
          ]
        }
      }
      ''';
        expect(
          () => SoundPackManifest.parseJson(
            badLoop,
            assetDirectory: 'assets/engines/v8_muscle',
          ),
          throwsA(isA<SoundPackManifestException>()),
        );

        const badOneShot = '''
      {
        "schemaVersion": 1,
        "profileId": "v8_muscle",
        "displayName": "V8 Muscle",
        "sampleRate": 48000,
        "channels": 2,
        "loops": {
          "on": [
            { "rpm": 1000, "file": "on_1000.wav" },
            { "rpm": 2000, "file": "on_2000.wav" }
          ]
        },
        "oneShots": {
          "crackle": ["crackle_01.ogg"]
        }
      }
      ''';
        expect(
          () => SoundPackManifest.parseJson(
            badOneShot,
            assetDirectory: 'assets/engines/v8_muscle',
          ),
          throwsA(isA<SoundPackManifestException>()),
        );
      },
    );

    test(
      'rejects missing fields, wrong schemaVersion/sampleRate, <2 loops, unsorted RPMs, bad loop bounds, and linear crossfade',
      () {
        final invalidCases = <String>[
          // Wrong schemaVersion
          '''
        {
          "schemaVersion": 2,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": { "on": [{"rpm": 1000, "file": "a.wav"}, {"rpm": 2000, "file": "b.wav"}] }
        }
        ''',
          // Non-48 kHz sample rate
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 44100,
          "channels": 2,
          "loops": { "on": [{"rpm": 1000, "file": "a.wav"}, {"rpm": 2000, "file": "b.wav"}] }
        }
        ''',
          // Fewer than 2 loops in on
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": { "on": [{"rpm": 1000, "file": "a.wav"}] }
        }
        ''',
          // Fewer than 2 loops in off when off is provided
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": {
            "on": [{"rpm": 1000, "file": "a.wav"}, {"rpm": 2000, "file": "b.wav"}],
            "off": [{"rpm": 1000, "file": "c.wav"}]
          }
        }
        ''',
          // Unsorted RPMs
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": { "on": [{"rpm": 3000, "file": "a.wav"}, {"rpm": 1500, "file": "b.wav"}] }
        }
        ''',
          // Invalid loopEndSamples <= loopStartSamples
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": {
            "on": [
              {"rpm": 1000, "file": "a.wav", "loopStartSamples": 5000, "loopEndSamples": 5000},
              {"rpm": 2000, "file": "b.wav"}
            ]
          }
        }
        ''',
          // Linear crossfade curve forbidden
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": { "on": [{"rpm": 1000, "file": "a.wav"}, {"rpm": 2000, "file": "b.wav"}] },
          "tuning": { "crossfadeCurve": "linear" }
        }
        ''',
          // Path traversal rejected
          '''
        {
          "schemaVersion": 1,
          "profileId": "v8_muscle",
          "displayName": "V8 Muscle",
          "sampleRate": 48000,
          "channels": 2,
          "loops": { "on": [{"rpm": 1000, "file": "../secret.wav"}, {"rpm": 2000, "file": "b.wav"}] }
        }
        ''',
        ];

        for (final raw in invalidCases) {
          expect(
            () => SoundPackManifest.parseJson(
              raw,
              assetDirectory: 'assets/engines/v8_muscle',
            ),
            throwsA(isA<SoundPackManifestException>()),
          );
        }
      },
    );

    test(
      'all shipped assets/engines/*/manifest.json files conform to schemaVersion 1',
      () {
        for (final id in <String>['v10_supercar', 'v8_muscle', 'turbo_i4']) {
          final file = File('assets/engines/$id/manifest.json');
          expect(file.existsSync(), isTrue);
          final manifest = SoundPackManifest.parseJson(
            file.readAsStringSync(),
            assetDirectory: 'assets/engines/$id',
          );
          expect(manifest.schemaVersion, 1);
          expect(manifest.profileId, id);
          expect(manifest.sampleRate, 48000);
          expect(manifest.hasLoopPack, isTrue);
          expect(manifest.onLoops.length, greaterThanOrEqualTo(2));
        }
      },
    );
  });
}
