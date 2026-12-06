/// Named timing and physics constants for deterministic simulation.
/// Pure Dart: no Flutter or platform imports.
abstract final class SimulationConstants {
  /// Fixed physics integration frequency (Hz).
  static const int physicsHz = 100;

  /// Fixed physics timestep in seconds (`1 / 100`).
  static const double physicsDt = 1.0 / physicsHz;

  /// Maximum elapsed wall-clock delta accepted per host wake-up (50 ms) to
  /// prevent spiral-of-death catch-up spikes after OS stalls.
  static const double maxFrameDeltaSec = 0.05;

  /// Target real-time audio parameter update ceiling (Hz).
  static const int audioUpdateHz = 60;

  /// Minimum interval between audio parameter updates in seconds.
  static const double audioUpdateIntervalSec = 1.0 / audioUpdateHz;

  /// Target UI HUD snapshot publish frequency (Hz).
  static const int uiSnapshotHz = 60;

  /// Minimum interval between UI ValueNotifier snapshots in seconds.
  static const double uiSnapshotIntervalSec = 1.0 / uiSnapshotHz;

  /// Host wake-up poll interval (ms) for the stopwatch accumulator driver.
  /// Actual simulation `dt` is always measured from `Stopwatch`, never assumed
  /// from timer cadence.
  static const int runnerWakeIntervalMs = 8;

  /// Conversion factor from m/s to km/h.
  static const double mpsToKmh = 3.6;

  /// Standard SoLoud sample rate (Hz) required by AGENTS.md.
  static const int audioSampleRateHz = 48000;

  /// Smallest stable default SoLoud buffer size in frames (~10.67 ms at 48 kHz).
  static const int audioBufferSizeFrames = 512;

  /// Raised SoLoud voice cap so persistent loop voices + one-shots never steal.
  static const int maxActiveVoices = 32;
}
