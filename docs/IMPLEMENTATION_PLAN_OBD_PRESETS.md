# VoltRev — Implementation Plan: Expanded Engine Presets (16 Total) & OBD-II / CAN Telemetry

> **Status:** Approved
> **Scope:** Additive feature extension on top of Milestones 1–4 (no restructuring or rewriting of existing core architecture).
> **Governing Rules:** [AGENTS.md](../AGENTS.md)

---

## 1. Approved Dependencies (100% Free & Permissive Open-Source)

| Package | Version | Platform | License | Purpose |
| :--- | :--- | :--- | :--- | :--- |
| `usb_serial` | `^0.6.0` | Android | **BSD-3-Clause** (embeds `mik3y/usb-serial-for-android` under **MIT**) | Wired USB-OTG OBD-II serial transport (FTDI, CP210x, CH34x, PL2303, CDC-ACM; Android 14+ & 16 KB page-size safe; no JitPack required). |
| `flutter_reactive_ble` | `^5.6.0` | iOS | **BSD-3-Clause** | Wireless BLE GATT OBD-II transport on iPhone (`FlutterReactiveBle`, `DiscoveredCharacteristic` capability flags, `writeCharacteristicWithoutResponse`, `subscribeToCharacteristic`, `requestMtu`). |

> **Rejected:** `flutter_blue_plus` was rejected because its license (`FlutterBluePlus License`) requires a paid commercial license for for-profit use.

---

## 2. Exploration Summary & Existing Contract Compatibility

- **Presets & Procedural Synth (`lib/profiles/`, `lib/audio/procedural_synth_backend.dart`):**
  - Existing 3 presets (`v10_supercar`, `v8_muscle`, `turbo_i4`) remain 100% unchanged and backward-compatible via optional defaulted fields.
  - `SoundPackLoader` already logs once and falls back seamlessly to `ProceduralSynthBackend` for any preset without bundled `.wav` packs.
- **Telemetry Contract (`lib/telemetry/telemetry_source.dart`, `lib/physics/telemetry_frame.dart`):**
  - `DrivetrainPhysics` consumes only immutable `TelemetryFrame` snapshots and never branches on `sourceKind`. Adding `TelemetrySourceKind.obd` plugs in cleanly without touching physics determinism.
- **Audio Route Guardrail (`lib/routing/audio_route_classifier.dart`):**
  - Verified that `AudioRouteClassifier` classifies strictly from actual OS audio output ports (`AVAudioSession.currentRoute.outputs` on iOS; `AudioManager` media outputs on Android), **never** from Bluetooth radio on/off state.
  - USB audio adapters (`usbAudio` / `TYPE_USB_DEVICE` / `TYPE_USB_HEADSET`) classify as `wiredLowLatency`.
  - Android USB-serial OBD adapters are serial/CDC devices (not USB Audio Class) and iOS BLE OBD dongles are GATT data peripherals (not audio sinks), so wired audio remains `wiredLowLatency` / `likelyWiredCarPlay` while OBD runs.
  - The iOS setup checklist will be updated to explain BLE OBD coexistence (keep Bluetooth ON for the BLE OBD dongle, forget/unpair the car's Classic Bluetooth audio, keep Wi-Fi OFF if wireless CarPlay hijacks audio, use wired Data USB / 3.5 mm AUX, and confirm via Tap Latency Test).

---

## 3. Goal 1 — Preset Schema Extension & 13 New Engine Presets (16 Total)

### Backward-Compatible Schema Extensions
All new fields carry const defaults matching existing behavior:

- **`EngineProfile` (`lib/profiles/engine_profile.dart`):**
  - `EngineCategory category = EngineCategory.supercar` (`supercar`, `muscle`, `jdm`, `euroSport`, `trackTuned`, `rally`, `exotic`)
  - `bool isTuned = false`
  - `String? tuningTag` (e.g. `"Stage 2"`, `"Anti-Lag"`, `"Supercharged"`, `"Cammed"`, `"VTEC Track"`)
  - `double crackleIntensity = 0.5` (`0.0..1.0` — scales overrun crackle cadence/window in `DrivetrainPhysics`)
  - `double idleLopeScale = 1.0` (scales `idleLopeAmplitudeRpm` for cammed V8 / rotary brap vs. smooth V12)
  - `double? camSwitchRpm` (optional upper-RPM VTEC/VVT cam-profile knee that opens harmonic brightness & filter cutoff smoothly above the switch point)
- **`SynthLayerConfig` & `ProceduralSynthConfig`:**
  - `bool isSuperchargerWhine = false` + `double superchargerMinFreqHz = 850.0`, `double superchargerMaxFreqHz = 4400.0` (tracks crankshaft RPM linearly + load, unlike `isTurboSpool` which lags with boost pressure)
  - `double resonanceLoadBoost = 0.0` (optional load-modulated biquad filter Q for metallic/raspy exhaust headers)
- **Real-Time Invariants:** Max 4–5 protected waveform voices per preset (well inside `maxActiveVoices = 32`); every parameter smoothed with `AudioMath.expSmooth`; zero allocations in `update()`.

### Full 16-Preset Roster (`lib/profiles/built_in_profiles.dart`)

**Existing (3):**
1. `v10_supercar` — V10 Supercar (5.2L NA, 8,700 RPM)
2. `v8_muscle` — V8 Muscle (6.2L Cross-Plane, 6,500 RPM)
3. `turbo_i4` — Turbo Inline-4 (2.0L Boosted, 7,200 RPM)

**New Iconic / Stock Presets (6):**
4. `flatplane_v8` — **Flat-Plane V8 Exotic** (4.5L NA, 9,000 RPM, high-pitched 4-cyl-bank shriek)
5. `na_v12_exotic` — **Naturally Aspirated V12** (6.5L NA, 9,200 RPM, 6 firing events/rev, silky orchestral howl, `idleLopeScale: 0.35`)
6. `flat6_gt` — **Flat-6 GT3** (4.0L NA Boxer-6, 9,000 RPM, metallic 3rd-order howl + resonant intake)
7. `inline6_gt` — **Inline-6 Touring** (3.2L NA I6, 8,000 RPM, balanced metallic rasp)
8. `boxer4_rally` — **Turbo Boxer-4** (2.5L UEL-header rumble: strong 0.5×/0.75× sub-harmonics + turbo spool)
9. `tri_rotor_wankel` — **3-Rotor Wankel (20B)** (9,500 RPM, 3 firing events/rev, cammy brap idle `idleLopeScale: 1.8` + buzzing harmonic shriek)

**New Tuned / Forced-Induction Presets (7):**
10. `supercharged_v8` — **Supercharged Hell-V8** (`isTuned: true`, 6.2L SC V8, linear-RPM blower whine + heavy cross-plane growl)
11. `cammed_v8_drag` — **Cammed V8 Street/Strip** (`isTuned: true`, 7.0L NA V8, heavy irregular idle lope `idleLopeScale: 2.3`, aggressive WaveShaper)
12. `twin_turbo_i6_stage2` — **Twin-Turbo I6 Stage 2** (`isTuned: true`, 3.0L, 26 PSI boost, loud spool + `crackleIntensity: 0.95`)
13. `twin_turbo_v8_stage2` — **Twin-Turbo V8 Stage 2** (`isTuned: true`, 4.0L, deep muted burble + twin-spool + crisp shift bark)
14. `i5_turbo_rally` — **Inline-5 Turbo Rally** (`isTuned: true`, 2.5L 5-cyl, 2.5 firing events/rev warble + high boost + anti-lag crackles)
15. `i4_vtec_track` — **High-Rev I4 VTEC Track** (`isTuned: true`, 2.0L NA, 9,000 RPM, `camSwitchRpm: 5800.0`)
16. `turbo_i4_antilag` — **Turbo I4 Anti-Lag Rally** (`isTuned: true`, 2.0L, 30 PSI boost, dense overrun pops & bangs `crackleIntensity: 1.0`)

---

## 4. Goal 2 — OBD-II / CAN Architecture

### Module Layout
```text
lib/obd/
  obd_command_guard.dart          # Pure Dart: single shared strict read-only command allow-list
  obd_transport.dart              # Pure Dart: ObdTransport interface, descriptors, connection status
  elm327_protocol.dart            # Pure Dart: prompt framing ('>'), init, protocol lock, PID parser
  obd_telemetry_smoother.dart     # Pure Dart: speed prediction, throttle smoothing, staleness monitor
  ble_characteristic_selector.dart# Pure Dart: generic UART write+notify characteristic matcher
  usb_serial_obd_transport.dart   # Android: wired USB-serial via `usb_serial ^0.6.0`
  ble_obd_transport.dart          # iOS: BLE GATT via `flutter_reactive_ble ^5.6.0`
  fake_elm327_transport.dart      # Pure Dart: realistic ECU/ELM327 simulator for host tests
lib/telemetry/
  obd_telemetry_source.dart       # TelemetrySource impl bridging OBD protocol -> TelemetryFrame
lib/ui/widgets/
  obd_controls.dart               # OBD mode card, adapter picker (USB / BLE scan), status & paddles
```

### Shared Safety Layer: `ObdCommandGuard` + `GuardedObdTransport`
- Wraps **every** transport (`UsbSerialObdTransport`, `BleObdTransport`, `FakeElm327Transport`) so no byte can reach the vehicle without passing allow-list validation.
- **Permitted commands ONLY:**
  - Safe ELM327 AT init/query: `ATZ`, `ATE0`, `ATL0`, `ATS0`, `ATH0`, `ATAT1`, `ATAT2`, `ATCAF1`, `ATDPN`, `ATSP0`, `ATSP[1-9A-C]`, `ATST[0-9A-F]{2}`.
  - Safe OBD-II Mode `01` read-only PIDs: `0100`, `0120`, `0140` (supported bitmasks), `010C` (RPM), `010D` (Vehicle Speed km/h), `0111` (Throttle Position %), `0149` (Accelerator Pedal D %), `014A` (Accelerator Pedal E %), `0104` (Calculated Engine Load %).
  - Combined Mode `01` multi-PID queries (e.g., `010D49`, `010D11`, `010D491` with optional single-hex CAN frame limit `1`–`3`), validated by decomposing every 2-hex PID token against the Mode `01` allow-list.
- **Hard-blocked (`ObdCommandNotAllowedException`):** Mode `02`, `03`, `04` (Clear DTCs), `05`–`0A`, UDS diagnostic/write commands (`10`, `11`, `22`, `2E`, `31`), `ATSH` header overrides, raw CAN payloads, or non-ASCII bytes.

### ELM327 Initialization, Protocol Locking, Multi-PID Polling & Parsing
1. **Init Sequence:** `ATZ` (2.5 s timeout) → `ATE0` → `ATL0` → `ATS0` (strip spaces so replies stay `< 20` bytes for 1-packet BLE) → `ATH0` → `ATAT1` → `ATSP0` → `0100` (probe bus) → `ATDPN` → `ATSP<n>` (lock detected protocol to eliminate multi-second auto-search on reconnects).
2. **Supported PID Selection:** Decode `0100` (and `0120`/`0140` when continuation bit is set) to pick the best pedal PID in order: `0149` (Accelerator Pedal D) → `014A` → `0111` (Throttle Position) → `0104` (Engine Load).
3. **Multi-PID Polling + Single-PID Fallback:**
   - On ISO 15765-4 CAN (`ATDPN` protocols `6`–`9`), poll `010D491` (or `010D111`) in a single round-trip with expected response count `1` so the adapter returns immediately without waiting for `ATST`.
   - If the ECU responds `?`, `NO DATA`, or malformed multi-PID bytes, automatically latch single-PID fallback and alternate `010D1` / `01491` (or `010D` / `0111` on legacy protocols).
4. **Prompt Framing & Response Parser:** Accumulates arbitrary chunks until `>` (`0x3E`), strips `\r`/`\n`/`\0` and status lines (`SEARCHING...`, `BUS INIT: ...`), handles single-frame and ISO-TP multi-frame (`0: ... 1: ...`) `41 <pid> <data>` responses, and converts speed `A / 3.6` (m/s) and pedal `A / 255.0` (`0..1`).

### Android Wired USB-Serial (`UsbSerialObdTransport`)
- Uses `usb_serial ^0.6.0` (`UsbSerial.listDevices()`, `UsbDevice.create()`, `UsbPort.open()`, `setPortParameters(...)`, `inputStream`, `write(...)`, `UsbSerial.usbEventStream`).
- Auto-probes standard ELM327 / STN baud rates (`115200` → `38400` → `500000` bps) during init until `ATZ` / `ATE0` returns `>` cleanly.
- Handles USB hot-unplug detach events cleanly without leaking port handles or stream subscriptions.

### iOS Wireless BLE (`BleObdTransport`)
- **Scan / Connect / Reconnect:** Observes `ble.statusStream`, scans with `withServices: []` (OBD adapters use diverse UUIDs), prioritizes known OBD names (`OBD`, `OBDLINK`, `VEEPEAK`, `VGATE`, `ICAR`, `VLINKER`, `ELM`, `CARISTA`, `IOS-VLINK`) with a `"Show all devices"` toggle, remembers the last connected `deviceId` in-session, and reconnects with bounded exponential backoff (`1 s → 2 s → 4 s → 8 s`).
- **Generic UART Characteristic Discovery (`BleCharacteristicSelector`):**
  1. Checks known OBD UART service UUIDs (`FFF0`, `FFE0`, `18F0`, `E7810A71-...`, Nordic UART `6E400001-...`, Microchip `49535343-...`) for a `(writable, notifiable/indicatable)` characteristic pair (supports separate TX/RX or single dual-property RW+Notify like `FFE1`).
  2. Falls back to the first non-standard-GATT service (skipping `1800`, `1801`, `180A`, `180F`) exposing both writable and notifiable/indicatable characteristics.
- **MTU & 20-Byte Chunk Reassembly:** Calls `requestMtu` defensively; chunks outgoing writes to `min(mtu - 3, 20)` bytes when MTU is unknown/`<= 23`; reassembles arbitrary incoming notification fragments (down to 1-byte chunks) until prompt `>` (`0x3E`) with per-command timeout (`500 ms` polling / `2500 ms` init).
- **Write Mode Selection:** Prefers `writeCharacteristicWithoutResponse` whenever `isWritableWithoutResponse == true` (saves ~1 full BLE connection interval per command), falling back to `writeCharacteristicWithResponse` if only acknowledged writes are supported.
- **Latency Optimization:** iOS negotiates BLE connection interval (~15–30 ms) automatically; combining `writeWithoutResponse` + `ATS0`/`ATH0` (< 20-byte replies) + single combined `010D491` polls maximizes effective update rate (~15–45 Hz depending on dongle).

### Concurrency, Smoothing, Prediction & Staleness Fallback
- **Zero Blocking on Hot Path:** Platform-channel I/O (`usb_serial` / `flutter_reactive_ble`) and async polling run completely off the physics/audio tick; `ObdTelemetrySource.readLatest()` performs a lock-free synchronous prediction/smoothing read using a monotonic `Stopwatch` with zero `await`, zero I/O, and zero allocations.
- **Between-Sample Prediction & Smoothing (`ObdTelemetrySmoother`):**
  - Extrapolates speed smoothly from bounded acceleration (`[-10, +10] m/s²`, capped at `0.15 s` horizon), smooths throttle (`tau = 0.03 s`), infers braking under deceleration with closed pedal (`< -1.2 m/s²`), and reports `isStationary = speedMps < 0.15`.
- **Staleness & Fallback:**
  - `> 500 ms` without valid reply: hold speed (stop extrapolating), mark stream degraded.
  - `> 1500 ms` or disconnect: trigger bounded reconnect + clear HUD notice, and seamlessly fall back to `LiveSensorTelemetrySource` (if calibrated) or decay safely to idle (never stuck at high RPM).

---

## 5. Platform Configuration

- **Android (`android/app/src/main/AndroidManifest.xml`, `android/app/src/main/res/xml/usb_device_filter.xml`):**
  - `<uses-feature android:name="android.hardware.usb.host" android:required="false" />`
  - `res/xml/usb_device_filter.xml` covering FTDI (`0x0403`), Silicon Labs CP210x (`0x10C4`), WCH CH34x (`0x1A86`), Prolific (`0x067B`), and STN/OBDLink USB-UART chips.
- **iOS (`ios/Runner/Info.plist`):**
  - `NSBluetoothAlwaysUsageDescription` explaining BLE is used only for the OBD-II adapter while audio remains wired.
  - Add `bluetooth-central` to `UIBackgroundModes` alongside `audio` and `location` so BLE OBD notifications continue with the screen locked.

---

## 6. UI Updates

- **Preset Picker (`lib/ui/widgets/profile_selector.dart`):** Horizontal scrollable quick-pill bar + `"All (16)"` button opening a dark modal preset browser grouped by **Stock / Iconic** and **Tuned** with cylinder, redline, and forced-induction/tune badges.
- **Mode Toggle (`lib/ui/screens/cockpit_screen.dart`):** 3-segment header pill: `BENCH` | `LIVE` | `OBD`.
- **OBD Control Card (`lib/ui/widgets/obd_controls.dart`):** Connection status badge, platform-aware adapter picker (USB list on Android / BLE scan modal with RSSI + OBD filter on iOS), active protocol + PID + Hz diagnostics, Connect/Disconnect button, and manual shift paddles.
- **Updated iOS Setup Checklist (`lib/routing/audio_route_classifier.dart`):** Explicitly explains BLE OBD coexistence (Bluetooth ON for BLE OBD dongle, forget car's Classic Bluetooth audio, Wi-Fi OFF if wireless CarPlay hijacks audio, verify wired audio with Tap Latency Test).

---

## 7. Verification & Test Plan

### Host Automated Tests
- `test/profiles/engine_profile_test.dart`: Validate all 16 presets (unique IDs, RPM ordering, monotonic gear ratios, backward compatibility).
- `test/audio/procedural_synth_backend_test.dart`: Verify `superchargerWhine`, `camSwitchRpm`, `idleLopeScale`, `crackleIntensity`, and leak-free smooth updates across all 16 presets.
- `test/obd/obd_command_guard_test.dart`: Positive allow-list + negative block tests (`04`, `03`, `22`, `2E`, `ATSH`, raw hex).
- `test/obd/elm327_protocol_test.dart`: Init, protocol lock, multi-PID + automatic single-PID fallback, 20-byte & 1-byte chunk reassembly until `>`, `SEARCHING...`/`NO DATA`/timeout handling, reconnect via `FakeElm327Transport`.
- `test/obd/ble_characteristic_selector_test.dart`: Generic UART discovery across `FFF0`/`FFE0`/`18F0`/Nordic/unknown UUIDs, `writeWithoutResponse` preference, `writeWithResponse` fallback.
- `test/obd/obd_telemetry_smoother_test.dart` & `test/telemetry/obd_telemetry_source_test.dart`: Prediction, clamping, staleness fallback, pure-Dart import purity check for `lib/obd/`, leak-free `Bench ↔ Live ↔ OBD` mode switching.
- `test/routing/audio_route_classifier_test.dart` & `test/ui/cockpit_smoke_test.dart`: Verify iOS BLE OBD + wired audio stays `wiredLowLatency`, updated iOS checklist text, and 16-preset + `OBD` HUD rendering.

### Real-Car / Physical-Device Only Verification
- Android USB-OTG permission prompt, hot-plug attach/detach, and baud negotiation with FTDI (`OBDLink EX`), CP210x, and CH340 USB adapters.
- iPhone CoreBluetooth scan, generic UART discovery, 20-byte MTU chunking, and screen-locked `bluetooth-central` background continuity with real BLE dongles (OBDLink CX, Veepeak BLE, Vgate iCar Pro BLE).
- Simultaneous iOS BLE OBD-II + wired 3.5 mm AUX / wired CarPlay latency check via Tap Latency Test.
- Real ECU behavior across vehicles (11-bit/29-bit CAN, multi-PID vs. single-PID fallback, `0149` Pedal D vs. `0111` Throttle, EV fallback to Sensor Mode).
- In-car speaker balance and timbre check across all 16 engine presets.
