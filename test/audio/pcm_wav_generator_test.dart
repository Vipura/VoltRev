import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:voltrev/audio/pcm_wav_generator.dart';

void _expectValidMono48kPcmWav(Uint8List bytes) {
  expect(bytes.length, greaterThan(PcmWavGenerator.wavHeaderBytes));
  final view = ByteData.view(bytes.buffer);

  expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
  expect(String.fromCharCodes(bytes.sublist(8, 12)), 'WAVE');
  expect(String.fromCharCodes(bytes.sublist(12, 16)), 'fmt ');
  expect(String.fromCharCodes(bytes.sublist(36, 40)), 'data');

  final audioFormat = view.getUint16(20, Endian.little);
  final channels = view.getUint16(22, Endian.little);
  final sampleRate = view.getUint32(24, Endian.little);
  final bitsPerSample = view.getUint16(34, Endian.little);
  final dataBytes = view.getUint32(40, Endian.little);

  expect(audioFormat, 1); // Uncompressed PCM
  expect(channels, 1);
  expect(sampleRate, 48000);
  expect(bitsPerSample, 16);
  expect(bytes.length, PcmWavGenerator.wavHeaderBytes + dataBytes);

  // Confirm waveform contains non-zero PCM signal.
  var peak = 0;
  for (var i = PcmWavGenerator.wavHeaderBytes; i < bytes.length; i += 2) {
    final s = view.getInt16(i, Endian.little).abs();
    if (s > peak) peak = s;
  }
  expect(peak, greaterThan(1000));
}

void main() {
  group('PcmWavGenerator', () {
    test('produces valid 48 kHz mono 16-bit PCM WAV for every one-shot', () {
      _expectValidMono48kPcmWav(PcmWavGenerator.generateLatencyClickWav());
      _expectValidMono48kPcmWav(PcmWavGenerator.generateShiftThumpWav());
      _expectValidMono48kPcmWav(PcmWavGenerator.generateDecelCrackleWav());
      _expectValidMono48kPcmWav(PcmWavGenerator.generateIgnitionBarkWav());
      _expectValidMono48kPcmWav(PcmWavGenerator.generateTurboBlowOffWav());
      _expectValidMono48kPcmWav(PcmWavGenerator.generateWastegateFlutterWav());
    });

    test(
      'crackle, blow-off, and flutter generators are deterministic per seed',
      () {
        expect(
          PcmWavGenerator.generateDecelCrackleWav(seed: 99),
          orderedEquals(PcmWavGenerator.generateDecelCrackleWav(seed: 99)),
        );
        expect(
          PcmWavGenerator.generateTurboBlowOffWav(seed: 77),
          orderedEquals(PcmWavGenerator.generateTurboBlowOffWav(seed: 77)),
        );
        expect(
          PcmWavGenerator.generateWastegateFlutterWav(seed: 88),
          orderedEquals(PcmWavGenerator.generateWastegateFlutterWav(seed: 88)),
        );
      },
    );

    test(
      'I12a regression: generateTurboBlowOffWav fades tail smoothly to zero (no end-of-buffer click)',
      () {
        final wav = PcmWavGenerator.generateTurboBlowOffWav();
        final data = ByteData.sublistView(wav);
        final lastSample = data.getInt16(wav.length - 2, Endian.little);
        expect(lastSample.abs(), lessThanOrEqualTo(5));
      },
    );
  });
}
