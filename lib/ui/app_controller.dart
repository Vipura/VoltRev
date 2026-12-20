import 'dart:async';

import 'package:flutter/foundation.dart';

import '../audio/engine_audio_controller.dart';
import '../audio/engine_sound_backend.dart';
import '../physics/drivetrain_physics.dart';
import '../physics/fixed_step_accumulator.dart';
import '../physics/physics_state.dart';
import '../physics/simulation_constants.dart';
import '../physics/telemetry_frame.dart';
import '../profiles/built_in_profiles.dart';
import '../profiles/engine_profile.dart';
import '../routing/audio_route_monitor.dart';
import '../routing/audio_route_state.dart';
import '../telemetry/bench_mock_telemetry_source.dart';
import '../telemetry/live_sensor_telemetry_source.dart';
import '../telemetry/obd/transport/obd_transport.dart';
import '../telemetry/obd_telemetry_source.dart';
import '../telemetry/telemetry_source.dart';

/// Immutable UI snapshot rendered by the 60 FPS Cockpit HUD.
class CockpitSnapshot {
  const CockpitSnapshot({
    required this.physics,
    required this.profile,
    required this.backendKind,
    required this.isAudioReady,
    required this.audioError,
  });

  final EnginePhysicsState physics;
  final EngineProfile profile;
  final ActiveAudioBackendKind backendKind;
  final bool isAudioReady;
  final String? audioError;
}

/// Top-level coordinator decoupling the Stopwatch-driven fixed-step simulation
/// loop and real-time SoLoud audio ticks from Flutter widget rebuilds.
class AppController {
  AppController({
    EngineAudioController? audioController,
    BenchMockTelemetrySource? benchSource,
    LiveSensorTelemetrySource? liveSource,
    ObdTelemetrySource? obdSource,
    AudioRouteMonitor? routeMonitor,
    EngineProfile initialProfile = BuiltInProfiles.v10Supercar,
  }) : _audioController = audioController ?? EngineAudioController(),
       _benchSource = benchSource ?? BenchMockTelemetrySource(),
       _liveSource = liveSource ?? LiveSensorTelemetrySource(),
       _routeMonitor = routeMonitor ?? AudioRouteMonitor(),
       _profile = initialProfile,
       _drivetrain = DrivetrainPhysics(
         profile: initialProfile,
         initialGear: 1,
       ) {
    _obdSource =
        obdSource ?? ObdTelemetrySource(fallbackSensorSource: _liveSource);
    _activeTelemetry = _benchSource;
    _physicsState = EnginePhysicsState.idle(
      idleRpm: initialProfile.idleRpm,
      gear: _drivetrain.gear,
    );
    _snapshot = ValueNotifier<CockpitSnapshot>(_buildSnapshot());
    _selectedProfile = ValueNotifier<EngineProfile>(initialProfile);
    _masterVolume = ValueNotifier<double>(_audioController.masterVolume);
    _isMuted = ValueNotifier<bool>(_audioController.isMuted);
    _benchThrottle = ValueNotifier<double>(0.0);
    _autoShiftEnabled = ValueNotifier<bool>(true);
    _mode = ValueNotifier<TelemetrySourceKind>(TelemetrySourceKind.bench);
    _calibrationState = ValueNotifier<CalibrationState>(
      _benchSource.calibrationState.value,
    );
    _benchSource.calibrationState.addListener(_syncCalibrationState);
    _liveSource.calibrationState.addListener(_syncCalibrationState);
    _obdSource.calibrationState.addListener(_syncCalibrationState);
    _audioController.isMutedListenable.addListener(_syncAudioMute);
    _routeMonitor.route.addListener(_handleRouteUpdate);
  }

  final EngineAudioController _audioController;
  final BenchMockTelemetrySource _benchSource;
  final LiveSensorTelemetrySource _liveSource;
  late final ObdTelemetrySource _obdSource;
  final AudioRouteMonitor _routeMonitor;
  late TelemetrySource _activeTelemetry;
  final DrivetrainPhysics _drivetrain;
  final FixedStepAccumulator _accumulator = FixedStepAccumulator();
  final Stopwatch _stopwatch = Stopwatch();

  Timer? _wakeTimer;
  int _lastElapsedMicros = 0;
  bool _isDisposed = false;
  int _modeGeneration = 0;
  AudioRouteStatus? _lastRouteStatus;

  EngineProfile _profile;
  EnginePhysicsState _physicsState = const EnginePhysicsState.idle(
    idleRpm: 900.0,
    gear: 1,
  );
  ShiftCommand _queuedShiftCommand = ShiftCommand.none;
  final List<PhysicsEvent> _accumulatedAudioEvents = <PhysicsEvent>[];
  String? _audioError;

  late final ValueNotifier<CockpitSnapshot> _snapshot;
  late final ValueNotifier<EngineProfile> _selectedProfile;
  late final ValueNotifier<double> _masterVolume;
  late final ValueNotifier<bool> _isMuted;
  late final ValueNotifier<double> _benchThrottle;
  late final ValueNotifier<bool> _autoShiftEnabled;
  late final ValueNotifier<TelemetrySourceKind> _mode;
  late final ValueNotifier<CalibrationState> _calibrationState;

  ValueListenable<CockpitSnapshot> get snapshot => _snapshot;
  ValueListenable<EngineProfile> get selectedProfile => _selectedProfile;
  ValueListenable<double> get masterVolume => _masterVolume;
  ValueListenable<bool> get isMuted => _isMuted;
  ValueListenable<double> get benchThrottle => _benchThrottle;
  ValueListenable<bool> get autoShiftEnabled => _autoShiftEnabled;
  ValueListenable<TelemetrySourceKind> get mode => _mode;
  ValueListenable<CalibrationState> get calibrationState => _calibrationState;
  ValueListenable<String?> get sensorNotice => _liveSource.sensorNotice;
  ValueListenable<ObdDiagnostics> get obdDiagnostics => _obdSource.diagnostics;
  ValueListenable<List<ObdDeviceDescriptor>> get obdDevices =>
      _obdSource.discoveredDevices;
  ValueListenable<bool> get useDirectObdRpm => _obdSource.useDirectRpm;
  ValueListenable<RouteSnapshot> get routeState => _routeMonitor.route;

  void _syncCalibrationState() {
    if (_isDisposed) return;
    _calibrationState.value = _activeTelemetry.calibrationState.value;
  }

  void _syncAudioMute() {
    if (_isDisposed) return;
    _isMuted.value = _audioController.isMutedListenable.value;
  }

  void _handleRouteUpdate() {
    if (_isDisposed) return;
    final nextStatus = _routeMonitor.route.value.status;
    final prevStatus = _lastRouteStatus;
    _lastRouteStatus = nextStatus;
    if (prevStatus == null || prevStatus == nextStatus) return;

    if (_audioController.isReady &&
        (nextStatus == AudioRouteStatus.wiredLowLatency ||
            nextStatus == AudioRouteStatus.likelyWiredCarPlay)) {
      unawaited(_audioController.onRouteChanged());
    }
  }

  /// Initializes route guardrail monitoring, telemetry, and the audio engine,
  /// then starts the fixed-step stopwatch simulation loop.
  Future<void> start() async {
    if (_isDisposed) return;

    await _routeMonitor.start();
    if (_isDisposed) return;

    await _activeTelemetry.start();
    if (_isDisposed) return;

    try {
      await _audioController.initialize(_profile);
      _audioError = null;
    } catch (e) {
      _audioError = 'Audio init failed: $e';
      debugPrint('VoltRev: $_audioError');
    }

    if (_isDisposed) return;
    _publishSnapshot();
    _startLoop();
  }

  void _startLoop() {
    if (_wakeTimer != null || _isDisposed) return;
    _accumulator.reset();
    _stopwatch
      ..reset()
      ..start();
    _lastElapsedMicros = 0;

    // Wake-up timer ONLY polls the Stopwatch; `dt` is never assumed from the
    // timer period. Keeps audio running smoothly even when the screen locks.
    _wakeTimer = Timer.periodic(
      const Duration(milliseconds: SimulationConstants.runnerWakeIntervalMs),
      (_) => _onWake(),
    );
  }

  void _onWake() {
    if (_isDisposed) return;

    final nowMicros = _stopwatch.elapsedMicroseconds;
    final elapsedSec = (nowMicros - _lastElapsedMicros) / 1000000.0;
    _lastElapsedMicros = nowMicros;

    final tick = _accumulator.advance(elapsedSec);
    if (tick.physicsSteps == 0) return;

    for (var i = 0; i < tick.physicsSteps; i++) {
      if (identical(_activeTelemetry, _benchSource)) {
        _benchSource.setNeutralDisconnect(_drivetrain.gear == 0);
        _benchSource.step(SimulationConstants.physicsDt);
      }

      final frame = _activeTelemetry.readLatest();
      final shiftCmd = _queuedShiftCommand;
      _queuedShiftCommand = ShiftCommand.none;

      final nextState = _drivetrain.step(
        SimulationConstants.physicsDt,
        frame,
        shiftCommand: shiftCmd,
        autoShift: _autoShiftEnabled.value,
      );
      if (nextState.events.isNotEmpty) {
        _accumulatedAudioEvents.addAll(nextState.events);
      }
      _physicsState = nextState;
    }

    if (tick.shouldUpdateAudio) {
      final audioState = _accumulatedAudioEvents.isEmpty
          ? _physicsState
          : EnginePhysicsState(
              rpm: _physicsState.rpm,
              rpmNormalized: _physicsState.rpmNormalized,
              gear: _physicsState.gear,
              speedKmh: _physicsState.speedKmh,
              throttle: _physicsState.throttle,
              load: _physicsState.load,
              boostPsi: _physicsState.boostPsi,
              isRevLimiting: _physicsState.isRevLimiting,
              events: List<PhysicsEvent>.unmodifiable(_accumulatedAudioEvents),
            );
      _audioController.onPhysicsTick(audioState, tick.audioDtSec);
      _accumulatedAudioEvents.clear();
    }

    if (tick.shouldUpdateUi) {
      _publishSnapshot();
    }
  }

  /// Switches between Bench, Live Sensor, and OBD-II telemetry modes.
  /// `DrivetrainPhysics` remains completely agnostic to which source is active.
  Future<void> setMode(TelemetrySourceKind nextMode) async {
    if (_isDisposed || nextMode == _mode.value) return;
    final generation = ++_modeGeneration;

    if (_activeTelemetry == _benchSource) {
      _benchSource
        ..setPedalHeld(false)
        ..setBrakeHeld(false)
        ..resetSpeed();
    }
    await _activeTelemetry.stop();
    if (_isDisposed || generation != _modeGeneration) return;

    _activeTelemetry = switch (nextMode) {
      TelemetrySourceKind.bench => _benchSource,
      TelemetrySourceKind.live => _liveSource,
      TelemetrySourceKind.obd => _obdSource,
    };
    _mode.value = nextMode;
    _routeMonitor.setObdMode(nextMode == TelemetrySourceKind.obd);
    _syncCalibrationState();

    await _activeTelemetry.start();
    if (_isDisposed || generation != _modeGeneration) return;
    _accumulator.reset();
    _lastElapsedMicros = _stopwatch.elapsedMicroseconds;
    _publishSnapshot();
  }

  /// Scans for Android USB-serial or iOS BLE OBD-II adapters.
  Future<List<ObdDeviceDescriptor>> scanObdAdapters({
    bool includeAllDevices = false,
  }) async {
    if (_isDisposed) return const <ObdDeviceDescriptor>[];
    return _obdSource.scanAdapters(includeAllDevices: includeAllDevices);
  }

  /// Connects the active [ObdTelemetrySource] to [device].
  Future<void> connectObdAdapter(ObdDeviceDescriptor device) async {
    if (_isDisposed) return;
    if (_mode.value != TelemetrySourceKind.obd) {
      await setMode(TelemetrySourceKind.obd);
    }
    await _obdSource.connectDevice(device);
  }

  /// Disconnects the active OBD-II adapter cleanly.
  Future<void> disconnectObdAdapter() async {
    if (_isDisposed) return;
    await _obdSource.disconnectDevice();
  }

  /// Toggles direct real-RPM tracking from OBD PID `0x0C` (when supported).
  void setUseDirectObdRpm(bool enabled) {
    if (_isDisposed) return;
    _obdSource.setUseDirectRpm(enabled);
  }

  /// True on Android where both wired USB-serial and wireless BLE OBD-II
  /// adapters are supported.
  bool get canSwitchObdTransport => _obdSource.canSwitchTransport;

  /// Switches Android OBD-II transport between USB-serial and BLE.
  Future<void> setObdTransportKind(ObdTransportKind kind) async {
    if (_isDisposed) return;
    await _obdSource.setTransportKind(kind);
  }

  /// Triggers 1-tap stationary mount orientation calibration on the active source.
  Future<void> calibrateMount() async {
    if (_isDisposed) return;
    await _activeTelemetry.calibrate();
  }

  /// Switches the active engine profile cleanly outside the real-time tick.
  Future<void> selectProfile(EngineProfile profile) async {
    if (_isDisposed || profile.id == _profile.id) return;
    _profile = profile;
    _selectedProfile.value = profile;
    _drivetrain.setProfile(profile);

    if (_audioController.isReady) {
      await _audioController.loadProfile(profile);
    }
    _publishSnapshot();
  }

  /// Sets the continuous bench throttle slider (`0.0..1.0`).
  void setBenchThrottle(double value) {
    final clamped = value.clamp(0.0, 1.0);
    _benchThrottle.value = clamped;
    _benchSource.setSliderThrottle(clamped);
  }

  /// Sets the press-and-hold virtual accelerator pedal state.
  void setPedalHeld(bool held) {
    _benchSource.setPedalHeld(held);
  }

  /// Sets the press-and-hold virtual brake pedal state.
  void setBrakeHeld(bool held) {
    _benchSource.setBrakeHeld(held);
  }

  /// Queues a manual upshift paddle command.
  void shiftUp() {
    _queuedShiftCommand = ShiftCommand.up;
  }

  /// Queues a manual downshift paddle command (guarded against over-rev).
  void shiftDown() {
    _queuedShiftCommand = ShiftCommand.down;
  }

  /// Shifts into Neutral (`N`) for free-revving or coasting.
  void shiftNeutral() {
    _queuedShiftCommand = ShiftCommand.neutral;
  }

  /// Toggles automatic vs. manual paddle shifting.
  void toggleAutoShift() {
    _autoShiftEnabled.value = !_autoShiftEnabled.value;
  }

  /// Fires a crisp ignition bark one-shot and brief RPM flare.
  void triggerIgnition() {
    _drivetrain.triggerIgnition();
    _audioController.triggerIgnition();
  }

  /// Fires the instant 48 kHz Tap Latency Test click.
  void triggerLatencyClick() {
    _audioController.triggerLatencyClick();
  }

  /// Updates master volume via SoLoud global volume (`0.0..1.0`).
  void setMasterVolume(double volume) {
    final clamped = volume.clamp(0.0, 1.0);
    _masterVolume.value = clamped;
    _audioController.setMasterVolume(clamped);
  }

  /// Toggles global mute via SoLoud global volume.
  void toggleMute() {
    final nextMuted = !_isMuted.value;
    _isMuted.value = nextMuted;
    _audioController.setMuted(nextMuted);
  }

  Future<void> onAppResumed() async {
    if (_isDisposed) return;
    _benchSource
      ..setPedalHeld(false)
      ..setBrakeHeld(false);
    _accumulator.reset();
    _lastElapsedMicros = _stopwatch.elapsedMicroseconds;
    await _routeMonitor.refresh();
    await _audioController.onAppResumed();
    if (_mode.value == TelemetrySourceKind.obd) {
      await _obdSource.onAppResumed();
    }
  }

  void _publishSnapshot() {
    if (_isDisposed) return;
    _snapshot.value = _buildSnapshot();
  }

  CockpitSnapshot _buildSnapshot() => CockpitSnapshot(
    physics: _physicsState,
    profile: _profile,
    backendKind: _audioController.activeBackendKind.value,
    isAudioReady: _audioController.isReady,
    audioError: _audioError,
  );

  Future<void> dispose() async {
    if (_isDisposed) return;
    _isDisposed = true;
    _wakeTimer?.cancel();
    _wakeTimer = null;
    _stopwatch.stop();

    _benchSource.calibrationState.removeListener(_syncCalibrationState);
    _liveSource.calibrationState.removeListener(_syncCalibrationState);
    _obdSource.calibrationState.removeListener(_syncCalibrationState);
    _audioController.isMutedListenable.removeListener(_syncAudioMute);
    _routeMonitor.route.removeListener(_handleRouteUpdate);

    await _routeMonitor.dispose();
    await _benchSource.dispose();
    await _liveSource.dispose();
    await _obdSource.dispose();
    await _audioController.dispose();

    _snapshot.dispose();
    _selectedProfile.dispose();
    _masterVolume.dispose();
    _isMuted.dispose();
    _benchThrottle.dispose();
    _autoShiftEnabled.dispose();
    _mode.dispose();
    _calibrationState.dispose();
  }
}
