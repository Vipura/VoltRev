# VoltRev Sound Pack Authoring Guide

This guide explains how to record steady-RPM engine loops using [`ange-yaghi/engine-sim`](https://github.com/ange-yaghi/engine-sim), trim seamless zero-crossing loops in **Audacity**, export 48 kHz uncompressed PCM `.wav` files, name assets cleanly, and author a validated `schemaVersion: 1` `manifest.json` for VoltRev.

> **Fallback behavior:** VoltRev ships with zero `.wav` files required. If a profile's `manifest.json` or any referenced `.wav` file is missing or invalid, VoltRev logs the reason **once** and falls back seamlessly to the procedural synth without crashing.

---

## 1. Audio Format Requirements (Non-Negotiable)

| Parameter | Required Value | Why |
| :--- | :--- | :--- |
| Format | **Uncompressed PCM `.wav`** (16-bit or 24-bit signed PCM) | Zero codec frame-padding gap; instant gapless RAM looping in SoLoud (`LoadMode.memory`). **Never use MP3, AAC, or OGG.** |
| Sample Rate | **48,000 Hz** (`48000`) | Matches SoLoud's native 48 kHz engine rate; avoids runtime resampling overhead. |
| Channels | **1 (Mono)** or **2 (Stereo)** | Stereo (`2`) preserves exhaust/intake imaging; mono (`1`) halves RAM footprint. |
| Loop Length | **1.5–3.0 seconds** (~72,000–144,000 samples) | Long enough to avoid audible repetition ("beating"), short enough to keep total pack RAM well under ~10 MB. |
| Loudness | **Normalized to −6 dBFS peak** (consistent RMS across RPM steps) | Prevents loudness jumps during equal-power crossfades between adjacent RPM bands. |

---

## 2. Recording RPM Steps with `ange-yaghi/engine-sim`

1. Build or download [`ange-yaghi/engine-sim`](https://github.com/ange-yaghi/engine-sim) and load your target engine script (e.g., V10, Cross-Plane V8, Turbo I4).
2. Set your desktop capture tool (OBS / Audacity WASAPI loopback / BlackHole) to **48,000 Hz, 2-channel PCM**.
3. **Plan your RPM steps** so the ratio between adjacent bands stays within `[minSpeedRatio, maxSpeedRatio]` (`0.6..1.6` by default):
   - Example (V8 Muscle, 800–6800 RPM): `1000`, `2000`, `3000`, `4500`, `6000` RPM.
   - Example (V10 Supercar, 900–9000 RPM): `1000`, `2500`, `4500`, `6500`, `8500` RPM.
   - At least **2 loops** are required in `loops.on`. `loops.off` is **optional** — if omitted, VoltRev reuses `loops.on` with coast attenuation and a dynamic low-pass filter.
4. **Capture `on` (on-throttle load) loops:**
   - Enable the dynamometer hold (`D` in `engine-sim`) and set the dyno target to each RPM step.
   - Apply **75%–100% throttle** against the dyno so the engine pulls steady load at that exact RPM.
   - Record **5 seconds** of steady tone at each step.
5. **Capture `off` (off-throttle coast/overrun) loops (optional but recommended):**
   - Keep the dyno holding the same RPM steps (`1000`, `2000`, `3000`, ...).
   - Release throttle to **0%** so the dyno spins the engine under overrun/deceleration.
   - Record **5 seconds** at each RPM step.
6. **Capture one-shots (optional):**
   - `ignition`: cranking + initial cold-start bark (0.5–1.5 s).
   - `shift`: quick ignition-cut / DSG upshift thump variants (0.15–0.35 s).
   - `crackle`: sharp overrun exhaust pops (0.10–0.25 s, 2–3 variants to prevent "machine-gun" repetition).
   - `tapTest`: crisp 5–20 ms percussive click (optional; VoltRev also synthesizes a built-in 48 kHz click in RAM).

---

## 3. Trimming Seamless Zero-Crossing Loops in Audacity

A loop that does not begin and end at matching zero crossings and matching waveform slope will produce an audible click every loop cycle.

1. Open the recorded stem in **Audacity** and confirm the **Project Rate (Hz)** in the bottom-left corner is **48000**.
2. Zoom in (`Ctrl+1` / `Cmd+1`) to the steady-state middle of the recording (skip the first and last second where RPM was settling).
3. Select a **~2.0 second** region (`~96,000` samples at 48 kHz) whose start and end land on the **same firing-cycle phase** (rising zero crossing on a major firing peak).
4. Snap both selection edges to zero crossings:
   - Press **`Z`** (or **Select → At Zero Crossings**).
   - Inspect both boundaries zoomed in: both channels should cross `0.0` in the **same direction** (e.g., negative → positive).
5. **Audition the loop seamlessly:**
   - Enable **Loop Play** (`L`) and press **Play** (`Space`).
   - Listen closely across the wrap boundary. If you hear any tick or rhythmic throb, shift the end point by ±1 firing cycle and press `Z` again.
   - *Optional:* If a stubborn micro-click remains on stereo stems, apply a tiny 2–4 ms crossfade overlap at the seam (Audacity **Effects → Special → Crossfade Clips**).
6. Trim the track to the selection (**Edit → Remove Special → Trim Audio**, `Ctrl+T` / `Cmd+T`).
7. Normalize loudness across all bands (**Effect → Volume and Compression → Normalize** → Peak `-6.0 dB`, Remove DC offset checked).
8. **Optional sample-accurate loop bounds:**
   - If you keep a short lead-in or tail, switch Audacity's timeline selection toolbar to **samples** and note the exact `loopStartSamples` and `loopEndSamples` integers for `manifest.json`.
   - If you trimmed the file directly to the loop edges (recommended), you can omit `loopStartSamples` and `loopEndSamples` (defaults to the whole file) or set `0` and the file's sample length (e.g. `96000` for an exact 2.0 s loop at 48 kHz).

---

## 4. Exporting 48 kHz PCM `.wav` Files

1. Choose **File → Export Audio…**
2. Configure:
   - **Format:** `WAV (Microsoft)`
   - **Channels:** `Stereo` (or `Mono`)
   - **Sample Rate:** `48000 Hz`
   - **Encoding:** `Signed 16-bit PCM` (or `Signed 24-bit PCM`)
3. Save into `assets/engines/<profile_id>/` using the naming convention below.

---

## 5. Folder Layout & File Naming Conventions

Place each engine pack under `assets/engines/<profile_id>/`:

```text
assets/engines/v8_muscle/
  manifest.json
  on_1000.wav
  on_2000.wav
  on_3000.wav
  on_4500.wav
  on_6000.wav
  off_1000.wav
  off_2000.wav
  off_3000.wav
  off_4500.wav
  off_6000.wav
  ignition_01.wav
  shift_01.wav
  shift_02.wav
  crackle_01.wav
  crackle_02.wav
  crackle_03.wav
  click.wav
```

- All file paths in `manifest.json` are **relative** to the manifest folder (never absolute paths, never `..`).
- `pubspec.yaml` already includes `assets/engines/v10_supercar/`, `assets/engines/v8_muscle/`, and `assets/engines/turbo_i4/`. If you add a new `<profile_id>` folder, register `assets/engines/<profile_id>/` under `flutter.assets` in `pubspec.yaml`.

---

## 6. Manifest Format (`schemaVersion: 1`)

### Validation Rules

- `schemaVersion`: required integer, must be `1`.
- `profileId`: required non-empty string matching `EngineProfile.id`.
- `displayName`: required non-empty display label.
- `sampleRate`: required integer, must be `48000`.
- `channels`: required integer, `1` (mono) or `2` (stereo).
- `loops.on`: required array of **at least 2** entries, sorted by **strictly ascending `rpm`**. Each entry has `rpm`, `.wav` `file`, optional `loopStartSamples` (`>= 0`), and optional `loopEndSamples` (`> loopStartSamples`).
- `loops.off`: **optional**. If omitted, VoltRev reuses `loops.on` with coast gain attenuation and a bus low-pass filter. If present, must contain **at least 2** ascending `.wav` entries.
- `oneShots`: optional object with string arrays of `.wav` files for `ignition`, `shift`, `crackle`, and `tapTest`. Multiple entries per category cycle round-robin deterministically.
- `tuning`: optional object:
  - `minSpeedRatio` (default `0.6`): lower pitch-shift clamp for `targetRPM / recordedLoopRPM`.
  - `maxSpeedRatio` (default `1.6`): upper pitch-shift clamp.
  - `crossfadeCurve`: must be `"equalPower"` (`cos` / `sin` constant-power crossfade).
  - `onOffBlendSmoothingMs` (default `80`): exponential smoothing time constant (ms) for on/off-load transitions.

### Complete Sample `manifest.json`

See also [`assets/engines/v8_muscle/manifest.json`](../assets/engines/v8_muscle/manifest.json):

```json
{
  "schemaVersion": 1,
  "profileId": "v8_muscle",
  "displayName": "V8 Muscle",
  "sampleRate": 48000,
  "channels": 2,
  "loops": {
    "on": [
      { "rpm": 1000, "file": "on_1000.wav", "loopStartSamples": 0, "loopEndSamples": 96000 },
      { "rpm": 2000, "file": "on_2000.wav", "loopStartSamples": 0, "loopEndSamples": 96000 },
      { "rpm": 3000, "file": "on_3000.wav" },
      { "rpm": 4500, "file": "on_4500.wav" },
      { "rpm": 6000, "file": "on_6000.wav" }
    ],
    "off": [
      { "rpm": 1000, "file": "off_1000.wav" },
      { "rpm": 2000, "file": "off_2000.wav" },
      { "rpm": 3000, "file": "off_3000.wav" },
      { "rpm": 4500, "file": "off_4500.wav" },
      { "rpm": 6000, "file": "off_6000.wav" }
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
```
