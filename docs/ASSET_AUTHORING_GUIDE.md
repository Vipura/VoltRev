# VoltRev — Offline Engine Sound Pack Authoring Guide

VoltRev runs out of the box with zero bundled `.wav` files using `ProceduralSynthBackend`. To upgrade any engine preset (`v10_supercar`, `v8_muscle`, `turbo_i4`) to studio-grade multi-band sample playback (`MultiLoopCrossfadeBackend`), follow this 100% free/open-source workflow.

---

## 1. Strict Real-Time Audio Format Rules

Every loop and one-shot file **must** obey these constraints (validated automatically by `SoundPackManifest`):

| Parameter | Required Value | Why |
|---|---|---|
| Container / Codec | Uncompressed PCM `.wav` (16-bit signed LE) | Zero decode CPU overhead, sample-accurate gapless looping in RAM (`LoadMode.memory`). **MP3, AAC, and OGG are rejected.** |
| Sample Rate | **48,000 Hz** | Matches SoLoud's 48 kHz native output rate with zero static resampling overhead. |
| Channels | Mono (recommended) or Stereo | Mono halves RAM footprint (~192 KB/s) with identical car-cabin punch. |
| Loop Duration | **1.5 – 3.0 seconds** per steady-RPM band | Long enough to avoid audible repetition; small enough to keep all bands resident in RAM (~6–12 MB per engine). |
| Loudness Normalization | `-14 LUFS` integrated / `-1.0 dBFS` true peak | Prevents sudden volume jumps while crossfading between adjacent RPM bands. |

---

## 2. Capturing Steady-RPM Loops with `ange-yaghi/engine-sim`

1. Download or build [`ange-yaghi/engine-sim`](https://github.com/ange-yaghi/engine-sim) (MIT license).
2. Load an engine matching your VoltRev profile:
   - `v10_supercar`: Audi/Lamborghini 5.2L V10 or F1-style NA V10 script.
   - `v8_muscle`: Cross-plane 6.2L OHV V8 script.
   - `turbo_i4`: High-revving 2.0L Inline-4 script.
3. Enable the **Dynamometer (`Hold Speed`)** mode in `engine-sim` so the engine holds each exact RPM steady without drifting.
4. Record **two layers** at 5–7 evenly spaced RPM steps (typically every 1,000–1,500 RPM):
   - **`load` layer (on-throttle):** Dyno holding target RPM with throttle at **85–100%**.
   - **`coast` layer (off-throttle / overrun):** Dyno spinning the engine at target RPM with throttle at **0–5%**.
5. Capture ~4–5 seconds per RPM step at **48 kHz** using `engine-sim`'s built-in WAV recorder or OBS/Audacity WASAPI loopback.

Recommended RPM grids:
- **V10 Supercar:** `1000, 2200, 3500, 5000, 6500, 8000`
- **V8 Muscle:** `800, 1600, 2600, 3800, 5000, 6200`
- **Turbo Inline-4:** `900, 1800, 3000, 4400, 5800, 7000`

---

## 3. Seamless Zero-Crossing Loop Trimming in Audacity

1. Open the raw capture in [Audacity](https://www.audacityteam.org/) and set **Project Rate** (bottom-left) to `48000 Hz`.
2. Trim away the initial throttle transient and trailing tail, leaving ~2.0–2.5 seconds of completely steady pitch.
3. Create a seamless loop using a short equal-power crossfade splice:
   - Split the clip at the midpoint; swap the first half and second half so the original outer edges meet in the center.
   - Overlap the seam by **30–60 ms** and apply **Effect → Fading → Crossfade Clips**.
   - Zoom in on the start (`0.0 s`) and end of the track and snap both edges to rising **zero crossings** (`Select → At Zero Crossings`, shortcut `Z`).
   - Enable **Loop Play** (`L`) and verify zero clicks, pops, or rhythmic pulsing.
4. Normalize loudness:
   - Apply **Effect → Volume and Compression → Loudness Normalization** to `-14 LUFS` (or Peak `-1.0 dB` with consistent RMS across bands).
5. Export as **WAV (Microsoft) — Signed 16-bit PCM**, `48000 Hz`.

---

## 4. Preparing One-Shots (CC0 / Sonniss GDC)

Optional one-shot `.wav` files replace the built-in synthesized PCM one-shots:
- Sources: [Freesound CC0](https://freesound.org/) or [Sonniss GDC Game Audio Bundles](https://sonniss.com/gameaudiogdc) (royalty-free).
- Recommended clips (all **48 kHz, 16-bit PCM `.wav`**, trimmed tight with **< 5 ms leading silence**):
  - `ignition.wav` (0.4 – 1.2 s starter crank + bark)
  - `shift_up.wav` (80 – 180 ms DCT/dogbox upshift punch)
  - `shift_down.wav` (100 – 200 ms downshift blip/clunk)
  - `crackle.wav` (60 – 140 ms sharp exhaust overrun pop)

---

## 5. `manifest.json` Schema & Drop-In Setup

Place your `.wav` files inside `assets/engines/<profile_id>/` and update `assets/engines/<profile_id>/manifest.json`:

```json
{
  "profileId": "v10_supercar",
  "sampleRateHz": 48000,
  "minRelativeSpeed": 0.5,
  "maxRelativeSpeed": 2.0,
  "load": [
    { "rpm": 1000, "file": "load_1000.wav", "gainTrim": 1.0 },
    { "rpm": 2200, "file": "load_2200.wav", "gainTrim": 1.0 },
    { "rpm": 3500, "file": "load_3500.wav", "gainTrim": 1.0 },
    { "rpm": 5000, "file": "load_5000.wav", "gainTrim": 0.95 },
    { "rpm": 6500, "file": "load_6500.wav", "gainTrim": 0.92 },
    { "rpm": 8000, "file": "load_8000.wav", "gainTrim": 0.90 }
  ],
  "coast": [
    { "rpm": 1000, "file": "coast_1000.wav", "gainTrim": 0.95 },
    { "rpm": 2200, "file": "coast_2200.wav", "gainTrim": 0.95 },
    { "rpm": 3500, "file": "coast_3500.wav", "gainTrim": 0.92 },
    { "rpm": 5000, "file": "coast_5000.wav", "gainTrim": 0.90 },
    { "rpm": 6500, "file": "coast_6500.wav", "gainTrim": 0.88 },
    { "rpm": 8000, "file": "coast_8000.wav", "gainTrim": 0.85 }
  ],
  "oneShots": {
    "ignition": "ignition.wav",
    "shiftUp": "shift_up.wav",
    "shiftDown": "shift_down.wav",
    "crackle": "crackle.wav"
  }
}
```

### Verification After Dropping In WAVs
1. Run `flutter pub get && flutter analyze && flutter test`.
2. Launch VoltRev on a physical device; the Telemetry Strip badge will switch automatically from `SYNTH 48kHz` to `WAV 48kHz`.
3. If any file is missing, non-48 kHz, or not `.wav`, VoltRev logs a diagnostic message and falls back automatically to `ProceduralSynthBackend` without crashing.
