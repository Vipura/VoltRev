# AGENTS.md — Wired Low-Latency Engine Sound Simulator (Flutter)

## Product
Mobile app (iOS + Android) that simulates engine sound for EV/PHEV/gas cars with minimal latency over a WIRED connection (Data USB / wired CarPlay / wired Android Auto / 3.5mm AUX). Speed/throttle come from on-device sensor fusion (no OBD dongle). Audio comes from a native C++ engine via `flutter_soloud`.

## Tech stack (locked — do not substitute)
- Flutter (iOS + Android), Dart null-safe, 100% free/open-source dependencies only.
- Audio: `flutter_soloud` (FFI, miniaudio backend, 48 kHz).
- Session/route: `audio_session`; minimal native platform channel ONLY if `audio_session` cannot expose the needed output port.
- Telemetry: `sensors_plus` (accel/gyro 50–100 Hz) + `geolocator` (GPS speed), fused in pure Dart.
- State: `ValueNotifier`/`ChangeNotifier` (or `riverpod`). Pick ONE, keep it minimal.
- Adding ANY dependency not listed here requires listing it in the plan with a reason and waiting for approval.

## Folder boundaries
```
lib/
  main.dart, app.dart
  telemetry/   # TelemetrySource interface, Live + BenchMock impls, calibration, filters (pure Dart except the sensor adapters)
  physics/     # pure Dart. NO flutter/dart:ui/dart:io imports
  audio/       # flutter_soloud wrapper, crossfade engine, procedural synth, one-shots, manifest loader
  routing/     # audio route monitor + classifier
  profiles/    # declarative engine profile presets (Dart/JSON)
  ui/          # screens, widgets (cockpit HUD, setup banner, bench controls)
assets/engines/<profile_id>/manifest.json (+ .wav files)
test/          # mirrors lib/ (physics, telemetry, audio math, routing classifier, manifest parsing)
```
Dependency direction: `ui -> (audio, physics, telemetry, routing, profiles)`. `physics`, `telemetry` math and `routing` classifier NEVER import `ui` or `audio`.

## Real-time audio invariants (never violate)
- Init `SoLoud` at 48000 Hz with the smallest stable buffer size. Verify the exact init parameters against the installed package version before using them.
- Loops are uncompressed PCM `.wav`, fully loaded into RAM. NEVER MP3/AAC/OGG for loops, NEVER disk streaming for loops.
- No `just_audio`, `audioplayers`, `flutter_sound`, or method-channel-based audio playback.
- All loop voices are started once, gaplessly, and kept alive. Update only volume and relative play speed per tick. Never create/destroy voices in the update path.
- Only the 2 nearest RPM loops per state (load / coast) may be audible. Pause or mute the rest.
- Crossfade is equal-power (cos/sin), never linear. Smooth every parameter change; no step changes in volume or speed. Clamp relative speed to a safe range.
- Audio update tick: ≤ 60 Hz (fixed), driven by the physics tick. No `await`, file I/O, JSON parsing, logging, `setState`, or allocation-heavy work inside it.
- Never tie audio updates to widget builds or UI frame callbacks. UI renders from `ValueListenable`s only.
- One-shots (ignition, shift thump, crackle) are pre-loaded and triggered with rate-limiting/cooldown.
- Master volume and mute apply via SoLoud global volume, not by rewriting every voice.

## Platform invariants
- iOS: `AVAudioSession` category `.playback`, mode `.default`. NEVER `.playAndRecord`, `.voicePrompt`, `.voiceChat`, `.measurement`. Declare `UIBackgroundModes`: `audio` (and `location` for GPS).
- Android: low-latency media playback at 48 kHz native rate; keep GPS/audio alive when the screen is off via the geolocator foreground-notification setting. Declare the needed permissions/manifest entries.
- NEVER write code that toggles Wi-Fi or Bluetooth. Not possible on modern iOS/Android. Only DETECT the route and show an instructional checklist.
- Handle audio interruptions (calls, Siri, other apps) and route changes: pause/resume cleanly, re-activate the session.
- CarPlay on iOS cannot be proven wired by the OS. Show "Likely wired" and rely on the Tap Latency Test.

## Architecture invariants
- `lib/physics/` is deterministic: fixed timestep (60–100 Hz) with an accumulator, `dt` injected, no `DateTime.now()`, no `Random` without a seed, no Flutter imports.
- `TelemetrySource` is an interface with `LiveSensorTelemetrySource` and `BenchMockTelemetrySource`. Physics must not know which one is active.
- All tunable numbers (ratios, RPM limits, thresholds, smoothing constants) live in profile presets or named constants. No magic numbers in logic.
- Procedural synth fallback must work with ZERO asset files bundled.
- Missing/invalid assets or manifest must fall back to procedural synth, never crash.
- Dispose every stream, timer, and SoLoud handle correctly (lifecycle-safe).

## Banned patterns
- `Timer.periodic` for physics without drift handling; use a stopwatch-based fixed-step accumulator.
- `print()` in hot paths. Use `debugPrint`/logger outside the tick only.
- `setState` driving audio. Global mutable singletons for physics state.
- Business logic inside widgets.
- Guessing a package API. Read the installed package's source/docs first.

## Verification commands (run after EVERY milestone, fix until clean)
```
flutter pub get
dart format --set-exit-if-changed .
flutter analyze
flutter test
```
Zero analyzer errors/warnings is required before moving on. Never skip or delete a failing test to make it pass.

## Done means
Compiles, analyzer clean, tests green, milestone acceptance checklist ticked, and a short note of what was verified vs. what needs a physical device.