# VoltRev — Implementation Plan

> **Product:** Ultra-low-latency WIRED engine sound simulator for EVs, PHEVs, and gas cars (iOS + Android).
> **Governing Rules:** [AGENTS.md](../AGENTS.md) (binding invariants for real-time audio, platform config, architecture, and verification).

---

## 1. Exploration Findings & Verified Package APIs

### Environment & Toolchain
- **Flutter SDK:** `3.41.4` (stable)
- **Dart SDK:** `3.11.1` (stable)
- **State Management:** Pure Flutter `ValueNotifier` / `ValueListenable` (plus `ChangeNotifier` only for coarse non-hot-path settings). Zero extra state-management packages.

### Resolved Package Versions
Verified via `flutter pub get` against Flutter `3.41.4` / Dart `3.11.1`:

| Package | Constraint | Resolved Version | Notes |
|---|---|---|---|
| `flutter_soloud` | `^4.1.7` | `4.1.7` | `5.5.1` exists on pub.dev but is incompatible with Flutter `3.41.4` transitive constraints (`code_assets`/`hooks`/`objective_c`). `dart run flutter_soloud:skills` is not present in `4.1.7` (`bin/skills.dart` absent). |
| `audio_session` | `^0.2.4` | `0.2.4` | Exposes `AudioSession`, `AVAudioSession`, and `AndroidAudioManager`. |
| `sensors_plus` | `^7.1.1` | `7.1.1` | Exposes `accelerometerEventStream`, `gyroscopeEventStream`, `userAccelerometerEventStream`, `SensorInterval`. |
| `geolocator` | `^14.1.2` | `14.1.2` | Pulls `geolocator_android 5.2.1`, `geolocator_apple 2.4.4`, `geolocator_platform_interface 4.4.1`. |
| `flutter_lints` (dev) | `^6.0.0` | `6.0.0` | Standard Flutter lints. |

No additional third-party dependencies are required.

### Verified Package APIs & Source-Level Discoveries

#### `flutter_soloud 4.1.7`
Inspected `lib/src/soloud.dart`, `lib/src/enums.dart`, `lib/src/mixing_bus.dart`, `lib/src/filters/*.dart`, and `src/soloud/src/backend/miniaudio/soloud_miniaudio.cpp`:

- **Initialization:**
  ```dart
  await SoLoud.instance.init(
    sampleRate: 48000,
    bufferSize: 512, // ~10.67 ms at 48 kHz; tunable to 256 (~5.33 ms) after hardware testing
    channels: Channels.stereo,
    lowLatency: true, // Android: AAudio ma_performance_profile_low_latency (MMAP path)
    automaticCleanup: false,
  );
  ```
- **iOS Session Init Ordering (verified in `soloud_miniaudio.cpp`):**
  - On CoreAudio (`MA_HAS_COREAUDIO`), `flutter_soloud` sets `contextConfig.coreaudio.sessionCategory = ma_ios_session_category_none` and `noAudioSessionActivate = true`.
  - Therefore, `AudioSession.configure(...)` and `AudioSession.setActive(true)` **must** run **before** `SoLoud.instance.init(...)` on iOS.
- **Interruption & Pause Behavior (verified in `soloud_miniaudio.cpp`):**
  - On iOS, miniaudio's `on_notification` auto-pauses CoreAudio on `interruption_began` and calls `[[AVAudioSession sharedInstance] setActive:YES]` + `soloud->resume()` on `interruption_ended`.
  - On Android, `soloud_miniaudio_pause` keeps the AAudio stream running (mixing silence) to avoid stale-buffer playback bugs on resume.
  - `setPause(handle, false)` throws `SoLoudAudioDeviceFailedToStartCppException` if invoked while an OS interruption holds the audio device; the wrapper must guard with an interruption flag and catch cleanly.
- **Synchronous Real-Time Playback & Voice Controls (4.x API):**
  - `SoundHandle play(AudioSource sound, {int busId = 0, double volume = 1, double pan = 0, bool paused = false, bool looping = false, Duration loopingStartAt = Duration.zero, Duration? loopingEndAt})` — synchronous (no `await`).
  - `void setVolume(SoundHandle handle, double volume)`
  - `void setRelativePlaySpeed(SoundHandle handle, double speed)` (internally clamped `>= 0.05`; we clamp safely to `[0.5, 2.0]` for WAV loops).
  - `void setPause(SoundHandle handle, bool pause)` / `bool getPause(SoundHandle handle)`
  - `void setLooping(SoundHandle handle, bool enable)` / `setLoopPoint` / `setLoopEndPoint`
  - `void setGlobalVolume(double volume)` / `void fadeGlobalVolume(double to, Duration time)`
  - `void fadeVolume(SoundHandle handle, double to, Duration time)` / `void fadeRelativePlaySpeed(SoundHandle handle, double to, Duration time)`
  - `void setMaxActiveVoiceCount(int maxVoiceCount)` — default is `16`; **must raise to `32`** after `init()` to prevent voice stealing across persistent loop voices + one-shots.
  - `void setProtectVoice(SoundHandle handle, bool protect)` — protect persistent loop/synth voices while leaving one-shots unprotected (protecting *all* voices is undefined per SoLoud docs).
  - `Future<void> disposeSource(AudioSource source)` / `Future<void> disposeAllSources()` / `Future<void> deinitAsync()`
- **Loading APIs:**
  - `Future<AudioSource> loadAsset(String key, {LoadMode mode = LoadMode.memory, AssetBundle? assetBundle, bool autoDispose = false})` — always `LoadMode.memory` for PCM WAV loops and one-shots.
  - `Future<AudioSource> loadMem(String path, Uint8List buffer, {LoadMode mode = LoadMode.memory, bool autoDispose = false})` — loads in-memory generated 48 kHz PCM WAV buffers (Tap Latency Test click, procedural shift thump, decel crackle, ignition bark) with zero bundled asset files.
- **Waveforms, Mixing Buses & Filters:**
  - `Future<AudioSource> loadWaveform(WaveForm waveform, bool superWave, double scale, double detune)` (`WaveForm`: `square`, `saw`, `sin`, `triangle`, `bounce`, `jaws`, `humps`, `fSquare`, `fSaw`).
  - `void setWaveform(AudioSource, WaveForm)`, `setWaveformFreq(AudioSource, double)`, `setWaveformScale(AudioSource, double)`, `setWaveformDetune(AudioSource, double)`, `setWaveformSuperWave(AudioSource, bool)`.
  - `Bus createMixingBus({String name = ''})`, `bus.playOnEngine({double volume = 1.0, bool paused = false})`, `bus.play(...)`, `bus.dispose()`.
  - Filter naming difference verified in `filters.dart`:
    - Per-bus / per-source (`FiltersSingle`): `bus.filters.biquadFilter` (`wet()`, `type()` where `0=LOWPASS, 1=HIGHPASS, 2=BANDPASS`, `frequency()` `10..16000 Hz`, `resonance()` `0.1..20`), `bus.filters.waveShaperFilter` (`wet()`, `amount()` `-1..1`), `bus.filters.bassBoostFilter`.
    - Global (`FiltersGlobal`): `SoLoud.instance.filters.biquadResonantFilter`, `SoLoud.instance.filters.limiterFilter` (`wet`, `threshold`, `outputCeiling`, `kneeWidth`, `attackTime`, `releaseTime`).

#### `audio_session 0.2.4`
Inspected `lib/src/core.dart`, `lib/src/darwin.dart`, and `lib/src/android.dart`:

- **Session Configuration:**
  - `AVAudioSessionCategory.playback`, `AVAudioSessionMode.defaultMode`, `AVAudioSessionCategoryOptions.none`, `AVAudioSessionRouteSharingPolicy.defaultPolicy`.
  - `AndroidAudioAttributes(contentType: AndroidAudioContentType.music, flags: AndroidAudioFlags.none, usage: AndroidAudioUsage.media)`, `AndroidAudioFocusGainType.gain`, `androidWillPauseWhenDucked: false`.
- **Lifecycle Streams:** `interruptionEventStream`, `becomingNoisyEventStream`, `devicesChangedEventStream`, `devicesStream`.
- **Route Inspection Gap Analysis:**
  - **iOS:** `AVAudioSession().currentRoute` exposes exact active `outputs` (`portType`: `usbAudio`, `carAudio`, `lineOut`, `headphones`, `hdmi`, `bluetoothA2dp`, `bluetoothHfp`, `bluetoothLe`, `airPlay`, `builtInSpeaker`, `builtInReceiver`), `AVAudioSession().routeChangeStream` emits all route change reasons, and `AVAudioSession().outputLatency` reports system output latency. **No native iOS platform channel is needed.**
  - **Android:** `AndroidAudioManager().getDevices(AndroidGetAudioDevicesFlags.outputs)` returns *all connected* output sinks (not the single active media-routed sink), omits API 33+ `AudioManager.getAudioDevicesForAttributes(USAGE_MEDIA)`, and its `AndroidAudioDeviceType` enum lacks Android 12+/13+ Bluetooth LE Audio constants (`TYPE_BLE_HEADSET = 26`, `TYPE_BLE_SPEAKER = 27`, `TYPE_BLE_BROADCAST = 30`).
  - **Resolution (per `AGENTS.md`):** Use `audio_session` everywhere as primary, plus **one minimal Android-only Kotlin `MethodChannel`** (`com.voltrev/audio_route`, ~45 lines) calling `AudioManager.getAudioDevicesForAttributes(USAGE_MEDIA)` on API 33+ (falling back to `getDevices(GET_DEVICES_OUTPUTS)` on API <33) and returning raw `AudioDeviceInfo.type` ints + `productName`s.

#### `sensors_plus 7.1.1`
Inspected `lib/sensors_plus.dart`, `sensors_plus_platform_interface`, and `android/.../StreamHandlerImpl.kt`:

- `accelerometerEventStream(samplingPeriod: const Duration(milliseconds: 10))` (100 Hz target; fallback `SensorInterval.gameInterval` = 20 ms / 50 Hz).
- `gyroscopeEventStream(samplingPeriod: const Duration(milliseconds: 10))`.
- Android 12+ allows up to 200 Hz without `HIGH_SAMPLING_RATE_SENSORS`, so 50–100 Hz needs no extra Android permission.
- iOS requires `NSMotionUsageDescription` in `Info.plist`. Always attach `onError` listeners to handle devices without a gyroscope.

#### `geolocator 14.1.2`
Inspected `geolocator`, `geolocator_android 5.2.1`, `geolocator_apple 2.4.4`, and `geolocator_platform_interface 4.4.1`:

- `Position` exposes `speed` (m/s), `speedAccuracy` (m/s), `hasSpeed`, `hasSpeedAccuracy`, `accuracy` (m), `hasAccuracy`, `timestamp`.
- Android `AndroidSettings(accuracy: LocationAccuracy.bestForNavigation, distanceFilter: 0, intervalDuration: const Duration(milliseconds: 500), foregroundNotificationConfig: const ForegroundNotificationConfig(..., enableWakeLock: true, setOngoing: true))`.
- iOS `AppleSettings(accuracy: LocationAccuracy.bestForNavigation, activityType: ActivityType.automotiveNavigation, distanceFilter: 0, pauseLocationUpdatesAutomatically: false, allowBackgroundLocationUpdates: true, showBackgroundLocationIndicator: true)`.
- **Verified Manifest Gap:** `geolocator_android 5.2.1`'s bundled `AndroidManifest.xml` declares `<service android:name=".GeolocatorLocationService" android:foregroundServiceType="location" />`, but does **not** declare `<uses-permission>` entries. Our app manifest must explicitly declare all required location, foreground service, wake-lock, and notification permissions.

---

## 2. Folder Tree & Dependency Boundaries

```text
VoltRev/
├── pubspec.yaml
├── analysis_options.yaml
├── docs/
│   ├── IMPLEMENTATION_PLAN.md
│   └── ASSET_AUTHORING_GUIDE.md          # Milestone 4: engine-sim + Audacity + CC0/Sonniss workflow
├── assets/
│   └── engines/
│       ├── v10_supercar/
│       │   └── manifest.json             # Optional WAV loops + one-shots; missing WAVs fall back to synth
│       ├── v8_muscle/
│       │   └── manifest.json
│       └── turbo_i4/
│           └── manifest.json
├── android/app/src/main/
│   ├── AndroidManifest.xml
│   └── kotlin/.../
│       ├── MainActivity.kt               # Registers minimal Android active-route MethodChannel
│       └── AudioRouteChannel.kt          # ~45-line API 33+ getAudioDevicesForAttributes wrapper
├── ios/Runner/
│   └── Info.plist                        # UIBackgroundModes (audio, location), usage descriptions
├── lib/
│   ├── main.dart                         # Entrypoint, bindings, logger setup
│   ├── app.dart                          # App root, dependency wiring, AppLifecycleListener
│   ├── profiles/
│   │   ├── engine_profile.dart           # Declarative EngineProfile, ProceduralSynthConfig
│   │   └── built_in_profiles.dart        # V10 Supercar, V8 Muscle, Turbo Inline-4 presets
│   ├── physics/                          # PURE DART ONLY (no flutter, dart:ui, dart:io)
│   │   ├── simulation_constants.dart     # Fixed dt, smoothing constants, thresholds
│   │   ├── telemetry_frame.dart          # Immutable TelemetryFrame input contract
│   │   ├── physics_state.dart            # Immutable EnginePhysicsState + PhysicsEvent
│   │   ├── drivetrain_physics.dart       # Deterministic step(dt, frame, command) engine & gearbox model
│   │   └── fixed_step_accumulator.dart   # Drift-free fixed-step accumulator math (pure Dart)
│   ├── telemetry/
│   │   ├── vec3.dart                     # Pure Dart 3D vector/matrix math
│   │   ├── mount_calibrator.dart         # Pure Dart 0.5 s gravity capture -> orthonormal vehicle frame
│   │   ├── speed_fusion_filter.dart      # Pure Dart 1D Kalman/complementary accel + GPS fusion + throttle estimator
│   │   ├── telemetry_source.dart         # Abstract TelemetrySource interface
│   │   ├── bench_mock_telemetry_source.dart  # Virtual pedal / brake / shift / simulated road load
│   │   └── live_sensor_telemetry_source.dart # sensors_plus + geolocator adapter feeding pure-Dart filter
│   ├── audio/
│   │   ├── audio_math.dart               # Pure Dart equal-power cos/sin crossfade, 2-band selector, speed clamp, exp smoothing
│   │   ├── pcm_wav_generator.dart        # Pure Dart 48 kHz 16-bit PCM WAV byte builder (latency click, shift thump, crackle)
│   │   ├── sound_pack_manifest.dart      # Pure Dart JSON manifest model + strict validator
│   │   ├── sound_pack_loader.dart        # AssetBundle loader with graceful fallback to procedural synth
│   │   ├── soloud_gateway.dart           # Thin mockable wrapper around SoLoud.instance
│   │   ├── engine_sound_backend.dart     # Interface for ProceduralSynthBackend & MultiLoopCrossfadeBackend
│   │   ├── procedural_synth_backend.dart      # Multi-harmonic SoLoud waveform synth + Bus LP/WaveShaper
│   │   ├── multi_loop_crossfade_backend.dart  # Preloaded RAM PCM WAV dual-layer (load/coast) crossfade engine
│   │   ├── one_shot_controller.dart      # Preloaded one-shots (ignition, shift thump, crackle, tap click) with cooldowns
│   │   └── engine_audio_controller.dart  # Owns active backend, AudioSession lifecycle, interruptions, global volume/mute
│   ├── routing/
│   │   ├── audio_route_state.dart        # Pure Dart AudioRouteStatus & RouteSnapshot
│   │   ├── audio_route_classifier.dart   # Pure Dart classifier for iOS & Android output port lists
│   │   ├── android_route_bridge.dart     # Minimal MethodChannel client for Android active media output route
│   │   └── audio_route_monitor.dart      # Live route watcher (AVAudioSession / AndroidAudioManager + bridge)
│   └── ui/
│       ├── app_controller.dart           # Coordinates SimulationLoop, TelemetrySource, Audio, Routing; exposes ValueListenables
│       ├── theme/cockpit_theme.dart      # High-contrast dark automotive HUD theme
│       ├── screens/cockpit_screen.dart   # Main dark cockpit HUD screen
│       └── widgets/
│           ├── route_status_banner.dart  # Pre-flight wired/wireless banner + platform checklist + Tap Latency Test
│           ├── tachometer_gauge.dart     # 60 FPS CustomPainter tach + RPM + gear readout
│           ├── telemetry_strip.dart      # Speed km/h, throttle bar, active audio mode badge (Synth / WAV)
│           ├── profile_selector.dart     # V10 / V8 / Turbo I4 selector pills
│           ├── control_bar.dart          # Live vs Bench toggle, Calibrate button, master volume & mute
│           └── bench_controls.dart       # Virtual gas/brake pedal + downshift/upshift paddles + ignition/redline test
└── test/
    ├── physics/
    │   ├── drivetrain_physics_test.dart
    │   └── fixed_step_accumulator_test.dart
    ├── telemetry/
    │   ├── mount_calibrator_test.dart
    │   └── speed_fusion_filter_test.dart
    ├── audio/
    │   ├── audio_math_test.dart
    │   ├── pcm_wav_generator_test.dart
    │   └── sound_pack_manifest_test.dart
    ├── routing/
    │   └── audio_route_classifier_test.dart
    └── ui/
        └── cockpit_smoke_test.dart
```

**Enforced Dependency Direction:**
- `ui` → `audio`, `physics`, `telemetry`, `routing`, `profiles`
- `audio` → `physics` (read-only `EnginePhysicsState`), `profiles`
- `physics`, `profiles`, `telemetry` (math/filter/calibrator), `routing` (classifier/state), `audio/audio_math.dart`, `audio/pcm_wav_generator.dart`, and `audio/sound_pack_manifest.dart` → **pure Dart only**; never import `ui`, `audio`, `flutter`, `dart:ui`, or `dart:io`.

---

## 3. Class List per Module

### `lib/profiles/`
- `EngineProfile`: Declarative immutable config (`id`, `displayName`, `cylinders`, `firingOrderFactor`, `idleRpm`, `redlineRpm`, `limiterRpm`, `shiftUpRpm`, `shiftDownRpm`, `gearRatios`, `finalDriveRatio`, `wheelRadiusMeters`, `drivetrainInertia`, `engineBrakingCoeff`, `throttleResponseRate`, `synthConfig`, `manifestAssetPath`).
- `ProceduralSynthConfig`: Harmonic ratios (sub, fundamental, 2nd/3rd/upper harmonics), `WaveForm` types, `superWave` detune/scale, biquad LP cutoff min/max Hz, WaveShaper max drive, and optional turbo spool layer.
- `BuiltInProfiles`:
  1. **V10 Supercar (`v10_supercar`)**: 8,700 RPM redline, 5 firing events/rev, crisp low-inertia rev climb, tight close-ratio 6-speed.
  2. **V8 Muscle (`v8_muscle`)**: 6,500 RPM redline, cross-plane low-end rumble (strong 0.5x/1.0x + detuned `superWave`), heavier flywheel inertia, deeper LP sweep.
  3. **Turbo Inline-4 (`turbo_i4`)**: 7,200 RPM redline, 2 firing events/rev + high-frequency turbo spool layer and lift-off decel crackle cues.

### `lib/physics/` (Pure Dart)
- `SimulationConstants`: Named constants (`physicsHz = 100`, `physicsDt = 0.01`, `maxFrameDelta = 0.05`, `audioTickHz = 60`, `uiSnapshotHz = 60`).
- `TelemetryFrame`: `speedMps`, `forwardAccelMps2`, `throttle` (`0..1`), `brake` (`0..1`), `isStationary`, `isCalibrated`, `sourceKind`, `gpsConfidence` (`0..1`).
- `ShiftCommand`: `none`, `up`, `down`, `neutral`.
- `EnginePhysicsState`: `rpm`, `rpmNormalized`, `gear` (`0` = N, `1..6`), `speedKmh`, `throttle`, `load` (`-1..1`), `boostPsi`, `isRevLimiting`, `events` (`List<PhysicsEvent>`: `ignition`, `shiftUp`, `shiftDown`, `decelCrackle`, `limiterCut`).
- `DrivetrainPhysics`: Deterministic fixed-step model with `step(double dt, TelemetryFrame frame, {ShiftCommand shiftCommand, bool autoShift})` using only explicit seeded `Random` (no `DateTime.now()`, no Flutter imports).
- `FixedStepAccumulator`: Stopwatch-driven fixed-step accumulator with frame delta clamping (`<= 50 ms`) and decimated `60 Hz` audio tick scheduling.

### `lib/telemetry/`
- `Vec3`: Pure-Dart 3D vector/matrix math.
- `MountCalibration` & `MountCalibrator`: Captures ~0.5 s of stationary accelerometer samples, validates low variance (rejects unstable calibration), computes gravity unit vector $\hat{g}$, and constructs the orthonormal phone-to-vehicle rotation frame (phone facing driver, arbitrary mount tilt).
- `SpeedFusionFilter`: Pure-Dart 1D Kalman / complementary filter fusing 50–100 Hz gravity-compensated forward acceleration with 1–2 Hz GPS `Position.speed` (gated by `hasSpeed`, `accuracy`, and `speedAccuracy`), with Zero-Velocity Update (ZUPT) when stationary and drag-compensated virtual throttle/load estimation.
- `TelemetrySource` (interface): `start()`, `stop()`, `readLatest()`, `calibrate()`, `calibrationState`, `dispose()`.
- `BenchMockTelemetrySource`: Virtual gas/brake pedals + simulated vehicle longitudinal load for desk/bench testing.
- `LiveSensorTelemetrySource`: `sensors_plus` + `geolocator` adapter feeding `MountCalibrator` and `SpeedFusionFilter` with permission & missing-sensor error handling.

### `lib/audio/`
- `AudioMath`: Pure-Dart equal-power gains $(\cos(t\pi/2), \sin(t\pi/2))$, 2-nearest-band RPM selector, clamped relative play speed `[0.5, 2.0]`, and exponential parameter smoothing.
- `PcmWavGenerator`: Pure-Dart 48 kHz 16-bit mono PCM WAV builder for in-memory latency-test click, shift thump, decel crackle, and ignition bark.
- `SoundPackManifest` & `SoundPackLoader`: Parses and validates `assets/engines/<profile_id>/manifest.json` (48 kHz `.wav`, sorted RPM bands for `load` and `coast`, optional `oneShots`); falls back cleanly to `ProceduralSynthBackend` on any missing/invalid manifest or asset.
- `SoLoudGateway`: Thin mockable façade over `SoLoud.instance` enforcing 48 kHz / `bufferSize: 512` / `lowLatency: true`, `setMaxActiveVoiceCount(32)`, global limiter, and safe interruption handling.
- `EngineSoundBackend` (interface): `load(EngineProfile)`, synchronous zero-allocation `update(EnginePhysicsState, double dt)`, `setPaused(bool)`, `dispose()`.
- `ProceduralSynthBackend`: Dedicated SoLoud `Bus` with `biquadFilter` (LP) + `waveShaperFilter` (load grit) fed by 4 protected `loadWaveform` oscillators tracking firing-order harmonics, throttle, and load. Works with zero WAV assets.
- `MultiLoopCrossfadeBackend`: Preloads uncompressed 48 kHz PCM `.wav` loops into RAM (`LoadMode.memory`), starts all loop voices once gaplessly (`looping: true`, `setProtectVoice(true)`), keeps only the 2 nearest RPM loops per state (load / coast) unpaused and audible using equal-power `cos`/`sin` crossfade and smoothed volume/speed, and pauses all other loops.
- `OneShotController`: Preloads ignition, shift thump, crackle, and Tap Latency Test click (`loadAsset` with `LoadMode.memory` or `loadMem` fallback) and triggers synchronously with per-event cooldowns.
- `EngineAudioController`: Owns `AudioSession` setup (`.playback` + `.defaultMode`), interruption/`becomingNoisy` pause/resume/re-activation, backend lifecycle + fallback, one-shots, and global volume/mute via `setGlobalVolume`.

### `lib/routing/`
- `AudioRouteStatus` (`wiredReady`, `likelyWiredCarPlay`, `wirelessLatency`, `builtInSpeaker`, `unknown`) & `RouteSnapshot`.
- `AudioRouteClassifier` (Pure Dart): Classifies iOS `AVAudioSessionPort` and Android `AudioDeviceInfo` types (including BLE Audio `26/27/30`), labeling iOS CarPlay as `likelyWiredCarPlay` and Bluetooth/AirPlay as `wirelessLatency` with platform-specific checklists.
- `AndroidRouteBridge`: Minimal `MethodChannel('com.voltrev/audio_route')` client.
- `AudioRouteMonitor`: Subscribes to `AVAudioSession().routeChangeStream` (iOS) / `AudioSession.devicesChangedEventStream` (Android) + app-resume refresh, exposing `ValueListenable<RouteSnapshot>`. Never toggles Wi-Fi or Bluetooth.

### `lib/ui/`
- `AppController`: Runs the stopwatch-driven fixed-step simulation loop (decoupled from UI `Ticker` so audio continues with the screen locked), coordinates `TelemetrySource`, `DrivetrainPhysics`, `EngineAudioController`, and `AudioRouteMonitor`, and publishes immutable `CockpitSnapshot`s via `ValueNotifier`.
- `CockpitScreen` & widgets (`RouteStatusBanner`, `TachometerGauge`, `TelemetryStrip`, `ProfileSelector`, `ControlBar`, `BenchControls`): Dark, minimal 60 FPS HUD rendering strictly from `ValueListenable`s with zero business logic inside widgets.

---

## 4. Real-Time Data Flow

```text
Sensor Streams (50–100 Hz IMU + 1–2 Hz GPS)  OR  Bench Virtual Pedal/Paddles
                            │
                            ▼
             TelemetrySource.readLatest()  (synchronous snapshot)
                            │
                            ▼
  Stopwatch-Driven FixedStepAccumulator (100 Hz / dt = 10 ms, clamped <= 50 ms)
                            │
                            ▼
     DrivetrainPhysics.step(dt, frame, shiftCmd) -> EnginePhysicsState
                 │                                       │
     decimated <= 60 Hz (no await/IO/alloc)      throttled <= 60 Hz
                 ▼                                       ▼
   EngineAudioController.onPhysicsTick()       ValueNotifier<CockpitSnapshot>
    ├─ ProceduralSynthBackend OR                         │
    │  MultiLoopCrossfadeBackend (2 load + 2 coast,      ▼
    │  equal-power cos/sin, clamped speed)         CockpitScreen HUD
    └─ OneShotController (cooldown-gated)          (60 FPS CustomPainter tach)
                 │
                 ▼
       SoLoud C++ FFI Mixer (48 kHz, 512 frames, lowLatency: true)
```

---

## 5. Platform Configuration Changes

### iOS (`ios/Runner/Info.plist`, `ios/Podfile`)
- **Deployment Target:** iOS `13.0+` (required by `flutter_soloud 4.1.7`).
- **`Info.plist` keys:**
  - `UIBackgroundModes`: `audio`, `location`
  - `NSLocationWhenInUseUsageDescription`
  - `NSLocationAlwaysAndWhenInUseUsageDescription`
  - `NSMotionUsageDescription` (required by `sensors_plus 7.1.1`)
- **Audio Session:** `AVAudioSessionCategory.playback` + `AVAudioSessionMode.defaultMode` + `AVAudioSessionCategoryOptions.none` configured and activated **before** `SoLoud.instance.init()`. Never `.playAndRecord`, `.voicePrompt`, `.voiceChat`, or `.measurement`.

### Android (`android/app/src/main/AndroidManifest.xml`, `build.gradle.kts`, `AudioRouteChannel.kt`)
- **SDK versions:** `compileSdk = 35`, `minSdk = 23`, `targetSdk = 35`.
- **Manifest permissions:**
  - `ACCESS_COARSE_LOCATION`
  - `ACCESS_FINE_LOCATION`
  - `FOREGROUND_SERVICE`
  - `FOREGROUND_SERVICE_LOCATION`
  - `WAKE_LOCK`
  - `POST_NOTIFICATIONS`
- **Background GPS + Screen-Off Continuity:** `geolocator` `AndroidSettings` with `ForegroundNotificationConfig(enableWakeLock: true, setOngoing: true, ...)`.
- **Low-Latency 48 kHz Audio:** `SoLoud.instance.init(sampleRate: 48000, bufferSize: 512, lowLatency: true)` using AAudio MMAP low-latency path.
- **Minimal Native Channel:** `AudioRouteChannel.kt` registered in `MainActivity.kt` (`com.voltrev/audio_route`) using `AudioManager.getAudioDevicesForAttributes(USAGE_MEDIA)` on API 33+ (fallback `getDevices(GET_DEVICES_OUTPUTS)` on API <33) to report active media output device types including BLE Audio (`26`, `27`, `30`).

---

## 6. Risks & Mitigations

| Risk | Severity | Mitigation |
|---|---|---|
| **iOS CarPlay cannot be proven wired by OS** | High | Classify `carAudio` as `likelyWiredCarPlay` ("Likely wired — verify with Tap Test") and rely on the Tap Latency Test + checklist. |
| **Android AAudio MMAP buffer underruns** | High | Default `bufferSize: 512` (10.67 ms at 48 kHz), avoid CPU-heavy FFT filters (no pitch-shift filter), log device `getOutputFramesPerBuffer()` / `getOutputSampleRate()`. |
| **SoLoud 16-voice default cap** | High | Call `setMaxActiveVoiceCount(32)` on init; protect persistent loop voices via `setProtectVoice(handle, true)` while keeping one-shots unprotected. |
| **`setPause(handle, false)` throws during OS interruption** | Medium | Gate audio tick on `_isInterrupted` synced with `audio_session.interruptionEventStream`; catch `SoLoudAudioDeviceFailedToStartCppException` and resume cleanly after `session.setActive(true)`. |
| **iOS `AVAudioSession` init ordering** | High | Configure and activate `AudioSession` strictly before `SoLoud.instance.init()`. |
| **Screen-off throttling on Android/iOS** | High | Stopwatch simulation loop decoupled from Flutter `Ticker`; Android geolocator foreground notification + wake lock; iOS `UIBackgroundModes: [audio, location]`. |
| **GPS 1 Hz lag & tunnel dropouts** | Medium | 50–100 Hz IMU prediction fused with gated GPS updates + ZUPT stationary clamping + gentle speed decay on GPS stall. |
| **Mount tilt / shake during calibration** | Medium | 0.5 s stationary variance check rejects shaky capture; 1-tap recalibration always available. |
| **WAV loop seam clicks or missing packs** | Medium | Strict manifest validation + equal-power `cos`/`sin` crossfade + exponential smoothing + automatic fallback to `ProceduralSynthBackend`. |

---

## 7. Milestones, Deliverables & Verification

After **every** milestone, run and fix until completely clean:
```powershell
flutter pub get
dart format --set-exit-if-changed .
flutter analyze
flutter test
```

### Milestone 1 — Scaffold + SoLoud Engine + Procedural Synth + Bench UI
- **Files:** Flutter scaffold (`pubspec.yaml`, `analysis_options.yaml`, iOS/Android audio configs), `lib/main.dart`, `lib/app.dart`, `lib/profiles/*`, `lib/audio/{audio_math,pcm_wav_generator,soloud_gateway,engine_sound_backend,procedural_synth_backend,one_shot_controller,engine_audio_controller}.dart`, `lib/physics/{simulation_constants,telemetry_frame,physics_state,fixed_step_accumulator}.dart`, `lib/ui/{app_controller,theme/cockpit_theme,screens/cockpit_screen,widgets/{tachometer_gauge,telemetry_strip,profile_selector,control_bar,bench_controls}}.dart`, `test/audio/{audio_math_test,pcm_wav_generator_test}.dart`, `test/ui/cockpit_smoke_test.dart`.
- **Acceptance Criteria:** Compiles and plays procedural V10 / V8 / Turbo I4 with zero WAV assets; `AudioSession` configured `.playback` + `.defaultMode` before `SoLoud.init(48000, 512, lowLatency: true)`; smooth click-free RPM sweep from bench slider; global volume/mute via `setGlobalVolume`; clean disposal.
- **Host vs. Physical Device:**
  - *Host:* Analyze, format, `AudioMath` & `PcmWavGenerator` unit tests, widget smoke test with fake `SoLoudGateway`.
  - *Physical Device:* Audible timbre/underrun verification, screen-lock audio continuity, call/Siri interruption recovery.

### Milestone 2 — Pure-Dart Drivetrain Physics + Unit Tests
- **Files:** `lib/physics/drivetrain_physics.dart`, `lib/telemetry/{telemetry_source,bench_mock_telemetry_source}.dart`, `lib/ui/app_controller.dart` wiring, `test/physics/{drivetrain_physics_test,fixed_step_accumulator_test}.dart`.
- **Acceptance Criteria:** Zero Flutter/`dart:ui`/`dart:io` imports in `lib/physics/`; deterministic 100 Hz fixed-step model with idle PID, neutral free-rev, launch clutch slip, 6 gears, auto-shift hysteresis, manual paddles with over-rev guard, soft rev-limiter, engine braking, turbo boost, and rate-limited shift/crackle/ignition one-shots.
- **Host vs. Physical Device:**
  - *Host:* Determinism, gear progression, hysteresis, over-rev protection, accumulator drift/clamp tests.
  - *Physical Device:* Subjective rev feel and shift/crackle audio timing.

### Milestone 3 — Sensor Fusion + 1-Tap Calibration + Live Mode
- **Files:** `lib/telemetry/{vec3,mount_calibrator,speed_fusion_filter,live_sensor_telemetry_source}.dart`, Android manifest permissions & `ForegroundNotificationConfig`, iOS `Info.plist` location/motion entries, Live/Bench toggle & 1-tap Calibrate UI wiring, `test/telemetry/{mount_calibrator_test,speed_fusion_filter_test}.dart`.
- **Acceptance Criteria:** 0.5 s stationary calibration isolates forward acceleration across arbitrary mount tilts and rejects excessive shake; fusion filter tracks accel pulses with < 0.2 s latency and zero stationary drift (ZUPT); graceful handling of denied permissions/missing gyro; physics agnostic to source.
- **Host vs. Physical Device:**
  - *Host:* 3D tilt-angle calibration math tests, shake rejection, synthetic IMU + noisy GPS fusion and dropout/ZUPT unit tests.
  - *Physical Device:* In-car mounted drive test (acceleration, coasting, hills, GPS fix lock, screen-off foreground service continuity).

### Milestone 4 — Route Guardrail + Tap Latency Test + WAV Pack Loader + Asset Guide
- **Files:** `lib/routing/{audio_route_state,audio_route_classifier,android_route_bridge,audio_route_monitor}.dart`, `android/.../AudioRouteChannel.kt` + `MainActivity.kt`, `lib/audio/{sound_pack_manifest,sound_pack_loader,multi_loop_crossfade_backend}.dart`, `assets/engines/{v10_supercar,v8_muscle,turbo_i4}/manifest.json`, `lib/ui/widgets/route_status_banner.dart`, `docs/ASSET_AUTHORING_GUIDE.md`, `test/routing/audio_route_classifier_test.dart`, `test/audio/sound_pack_manifest_test.dart`.
- **Acceptance Criteria:** Live wired/likely-wired/wireless route banner with platform checklist (never toggles Wi-Fi/BT); instant `onTapDown` Tap Latency Test click; RAM-preloaded 48 kHz PCM WAV multi-band dual-layer (`load`/`coast`) equal-power crossfade engine (≤ 2 active bands per state, rest paused) with zero-crash fallback to procedural synth; complete offline WAV authoring guide (`ange-yaghi/engine-sim`, Audacity, CC0/Sonniss).
- **Host vs. Physical Device:**
  - *Host:* Full iOS & Android (including BLE Audio) route classifier unit tests, manifest parser & fallback tests, crossfade energy tests.
  - *Physical Device:* Live plug/unplug testing across USB DAC, 3.5 mm AUX, Bluetooth A2DP/LE Audio, wired CarPlay / wired Android Auto; Tap Latency Test perceptual verification; real WAV pack gapless playback on hardware.
