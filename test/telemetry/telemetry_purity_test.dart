import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'pure-Dart telemetry math files have zero Flutter, UI, audio, or wall-clock imports',
    () {
      const pureFiles = <String>[
        'lib/telemetry/vec3.dart',
        'lib/telemetry/mount_calibrator.dart',
        'lib/telemetry/speed_fusion_filter.dart',
      ];

      final forbiddenPatterns = <RegExp>[
        RegExp(r'package:flutter'),
        RegExp(r'dart:ui'),
        RegExp(r'dart:io'),
        RegExp(r'\.\./ui/'),
        RegExp(r'\.\./audio/'),
        RegExp(r'DateTime\.now'),
        RegExp(r'Random\(\s*\)'),
      ];

      for (final path in pureFiles) {
        final file = File(path);
        expect(file.existsSync(), isTrue, reason: 'Missing $path');
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trimLeft();
          if (trimmed.startsWith('//')) continue;

          for (final pattern in forbiddenPatterns) {
            expect(
              pattern.hasMatch(trimmed),
              isFalse,
              reason:
                  'Forbidden pattern ${pattern.pattern} found in $path:${i + 1}: $trimmed',
            );
          }
        }
      }
    },
  );
}
