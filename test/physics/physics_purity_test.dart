import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'lib/physics/ has zero Flutter, dart:ui, dart:io, DateTime.now, or unseeded Random',
    () {
      final physicsDir = Directory('lib/physics');
      expect(physicsDir.existsSync(), isTrue);

      final dartFiles = physicsDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .toList();

      expect(dartFiles.length, greaterThanOrEqualTo(4));

      final forbiddenPatterns = <RegExp>[
        RegExp(r'package:flutter'),
        RegExp(r'dart:ui'),
        RegExp(r'dart:io'),
        RegExp(r'DateTime\.now'),
        RegExp(r'Random\(\s*\)'),
      ];

      for (final file in dartFiles) {
        final lines = file.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final trimmed = lines[i].trimLeft();
          if (trimmed.startsWith('//')) continue;

          for (final pattern in forbiddenPatterns) {
            expect(
              pattern.hasMatch(trimmed),
              isFalse,
              reason:
                  'Forbidden pattern ${pattern.pattern} found in ${file.path}:${i + 1}: $trimmed',
            );
          }
        }
      }
    },
  );
}
