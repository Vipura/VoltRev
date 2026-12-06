import 'dart:math' as math;
import 'dart:typed_data';

import '../physics/simulation_constants.dart';

/// Pure-Dart generator for uncompressed 48 kHz 16-bit mono PCM `.wav` buffers.
/// Allows crisp one-shots and the Tap Latency Test click to work with ZERO
/// bundled audio files.
abstract final class PcmWavGenerator {
  static const int sampleRateHz = SimulationConstants.audioSampleRateHz;
  static const int numChannels = 1;
  static const int bitsPerSample = 16;
  static const int wavHeaderBytes = 44;

  /// Generates a sharp, ultra-short 4 ms click impulse for the Tap Latency Test.
  /// Features a 0-ms leading edge so perceived audio delay matches true system latency.
  static Uint8List generateLatencyClickWav() {
    const durationSec = 0.0045;
    final sampleCount = (sampleRateHz * durationSec).round();
    final samples = Int16List(sampleCount);

    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRateHz;
      final envelope = math.exp(-t / 0.0009);
      final click = i < 3
          ? 0.95
          : (0.75 * math.sin(2.0 * math.pi * 2800.0 * t) +
                    0.25 * math.sin(2.0 * math.pi * 5600.0 * t)) *
                envelope;
      samples[i] = _floatToInt16(click * 0.92);
    }
    return encodeMono16BitWav(samples);
  }

  /// Generates a punchy 90 ms gear-shift thump (falling 85 Hz -> 38 Hz thud).
  static Uint8List generateShiftThumpWav() {
    const durationSec = 0.09;
    final sampleCount = (sampleRateHz * durationSec).round();
    final samples = Int16List(sampleCount);

    var phase = 0.0;
    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRateHz;
      final attack = (t / 0.003).clamp(0.0, 1.0);
      final decay = math.exp(-t / 0.022);
      final freqHz = 38.0 + 48.0 * math.exp(-t / 0.015);
      phase += 2.0 * math.pi * freqHz / sampleRateHz;
      final body = math.sin(phase) * 0.85 + math.sin(phase * 2.0) * 0.15;
      samples[i] = _floatToInt16(body * attack * decay * 0.85);
    }
    return encodeMono16BitWav(samples);
  }

  /// Generates a short deterministic exhaust decel crackle/pop burst (55 ms).
  static Uint8List generateDecelCrackleWav({int seed = 1337}) {
    const durationSec = 0.055;
    final sampleCount = (sampleRateHz * durationSec).round();
    final samples = Int16List(sampleCount);
    final rng = math.Random(seed);

    var lpState = 0.0;
    const lpAlpha = 0.24;
    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRateHz;
      final env = math.exp(-t / 0.011);
      final white = rng.nextDouble() * 2.0 - 1.0;
      lpState += lpAlpha * (white - lpState);
      final popBody = math.sin(2.0 * math.pi * 160.0 * t) * env * 0.45;
      final crack = lpState * env * 0.85;
      samples[i] = _floatToInt16((popBody + crack) * 0.8);
    }
    return encodeMono16BitWav(samples);
  }

  /// Generates a brief 280 ms engine ignition bark flare.
  static Uint8List generateIgnitionBarkWav({int seed = 2026}) {
    const durationSec = 0.28;
    final sampleCount = (sampleRateHz * durationSec).round();
    final samples = Int16List(sampleCount);
    final rng = math.Random(seed);

    var phase = 0.0;
    var noiseLp = 0.0;
    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRateHz;
      final attack = (t / 0.015).clamp(0.0, 1.0);
      final decay = math.exp(-t / 0.11);
      final freqHz = 55.0 + 75.0 * math.exp(-t / 0.06);
      phase += 2.0 * math.pi * freqHz / sampleRateHz;
      final white = rng.nextDouble() * 2.0 - 1.0;
      noiseLp += 0.12 * (white - noiseLp);
      final raw =
          0.55 * math.sin(phase) +
          0.25 * math.sin(phase * 2.0) +
          0.15 * math.sin(phase * 3.0) +
          0.25 * noiseLp;
      samples[i] = _floatToInt16(raw * attack * decay * 0.82);
    }
    return encodeMono16BitWav(samples);
  }

  /// Generates a sharp pneumatic turbo blow-off valve (BOV) chirp + air release.
  static Uint8List generateTurboBlowOffWav({
    int durationMs = 260,
    int seed = 31337,
  }) {
    final sampleCount = ((sampleRateHz * durationMs) / 1000).round();
    final samples = Int16List(sampleCount);
    final rng = math.Random(seed);
    var lpPrev = 0.0;
    var bpPrev = 0.0;
    var phase = 0.0;

    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRateHz;
      final envAttack = math.min(1.0, t / 0.006);
      final envDecay = math.exp(-t * 11.5);
      // 5 ms tail fade guarantees zero end-of-buffer click.
      final tailFade = i > sampleCount - 240
          ? (sampleCount - 1 - i) / 240.0
          : 1.0;
      final freqHz = 1650.0 + 2550.0 * math.exp(-t * 9.0);
      phase += 2.0 * math.pi * freqHz / sampleRateHz;

      final white = rng.nextDouble() * 2.0 - 1.0;
      lpPrev += 0.42 * (white - lpPrev);
      final hpNoise = white - lpPrev;
      bpPrev += 0.28 * (hpNoise - bpPrev);

      final whistle = math.sin(phase) * 0.42 + math.sin(phase * 1.5) * 0.14;
      final sample =
          (whistle + bpPrev * 1.35) * envAttack * envDecay * tailFade * 0.72;
      samples[i] = _floatToInt16(sample);
    }
    return encodeMono16BitWav(samples);
  }

  /// Generates a pulsed turbocharger compressor-surge / wastegate flutter.
  static Uint8List generateWastegateFlutterWav({
    int durationMs = 380,
    int seed = 42424,
  }) {
    final sampleCount = ((sampleRateHz * durationMs) / 1000).round();
    final samples = Int16List(sampleCount);
    final rng = math.Random(seed);
    var lpPrev = 0.0;
    var phase = 0.0;
    const pulseHz = 17.5;

    for (var i = 0; i < sampleCount; i++) {
      final t = i / sampleRateHz;
      final envAttack = math.min(1.0, t / 0.008);
      final overallDecay = math.exp(-t * 5.2);
      // Tail fade guarantees zero step click at buffer end.
      final tailFade = i > sampleCount - 240
          ? (sampleCount - 1 - i) / 240.0
          : 1.0;
      final pulseMod =
          0.15 +
          0.85 *
              math.pow(0.5 + 0.5 * math.cos(2.0 * math.pi * pulseHz * t), 1.8);
      final freqHz = 1250.0 + 1450.0 * math.exp(-t * 4.5) * pulseMod;
      phase += 2.0 * math.pi * freqHz / sampleRateHz;

      final white = rng.nextDouble() * 2.0 - 1.0;
      lpPrev += 0.36 * (white - lpPrev);
      final airChirp = white - lpPrev;

      final tone = math.sin(phase) * 0.48 + math.sin(phase * 2.0) * 0.16;
      final raw = (tone + airChirp * 0.85) * pulseMod;
      samples[i] = _floatToInt16(
        raw * envAttack * overallDecay * tailFade * 0.76,
      );
    }
    return encodeMono16BitWav(samples);
  }

  /// Wraps mono 16-bit signed PCM [samples] into a standard 44-byte RIFF/WAVE
  /// container at [sampleRateHz].
  static Uint8List encodeMono16BitWav(Int16List samples) {
    final dataBytes = samples.length * 2;
    final totalBytes = wavHeaderBytes + dataBytes;
    final buffer = Uint8List(totalBytes);
    final header = ByteData.view(buffer.buffer);

    // RIFF chunk descriptor
    buffer[0] = 0x52; // R
    buffer[1] = 0x49; // I
    buffer[2] = 0x46; // F
    buffer[3] = 0x46; // F
    header.setUint32(4, 36 + dataBytes, Endian.little);
    buffer[8] = 0x57; // W
    buffer[9] = 0x41; // A
    buffer[10] = 0x56; // V
    buffer[11] = 0x45; // E

    // fmt sub-chunk
    buffer[12] = 0x66; // f
    buffer[13] = 0x6D; // m
    buffer[14] = 0x74; // t
    buffer[15] = 0x20; // space
    header.setUint32(16, 16, Endian.little); // PCM subchunk size
    header.setUint16(20, 1, Endian.little); // AudioFormat = 1 (PCM)
    header.setUint16(22, numChannels, Endian.little);
    header.setUint32(24, sampleRateHz, Endian.little);
    header.setUint32(
      28,
      sampleRateHz * numChannels * (bitsPerSample ~/ 8),
      Endian.little,
    );
    header.setUint16(32, numChannels * (bitsPerSample ~/ 8), Endian.little);
    header.setUint16(34, bitsPerSample, Endian.little);

    // data sub-chunk
    buffer[36] = 0x64; // d
    buffer[37] = 0x61; // a
    buffer[38] = 0x74; // t
    buffer[39] = 0x61; // a
    header.setUint32(40, dataBytes, Endian.little);

    var offset = wavHeaderBytes;
    for (var i = 0; i < samples.length; i++) {
      header.setInt16(offset, samples[i], Endian.little);
      offset += 2;
    }
    return buffer;
  }

  static int _floatToInt16(double sample) {
    final clamped = sample.clamp(-1.0, 1.0);
    return (clamped * 32767.0).round().clamp(-32768, 32767);
  }
}
