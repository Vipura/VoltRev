import '../physics/physics_state.dart';
import '../profiles/engine_profile.dart';

/// Identifies which synthesis/playback backend is actively rendering audio.
enum ActiveAudioBackendKind { proceduralSynth, wavLoopPack }

/// Common real-time interface implemented by [ProceduralSynthBackend] and
/// (Milestone 4) `MultiLoopCrossfadeBackend`.
abstract class EngineSoundBackend {
  ActiveAudioBackendKind get kind;

  /// Preloads sources, creates persistent voices, and configures DSP filters.
  /// Called outside the real-time tick (e.g. startup or profile switch).
  Future<void> load(EngineProfile profile);

  /// Real-time audio update tick (`<= 60 Hz`), driven by the physics tick.
  /// Must be strictly synchronous with zero `await`, zero I/O, and no voice
  /// creation/destruction.
  void update(EnginePhysicsState state, double dtSec);

  /// Pauses or unpauses all persistent engine voices (e.g. audio interruption).
  void setPaused(bool paused);

  /// Stops voices and releases all SoLoud resources for this backend.
  Future<void> dispose();
}
