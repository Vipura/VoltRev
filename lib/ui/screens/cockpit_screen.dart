import 'dart:async';

import 'package:flutter/material.dart';

import '../../physics/telemetry_frame.dart';
import '../../profiles/engine_profile.dart';
import '../../routing/audio_route_state.dart';
import '../../telemetry/obd/transport/obd_transport.dart';
import '../../telemetry/obd_telemetry_source.dart';
import '../../telemetry/telemetry_source.dart';
import '../app_controller.dart';
import '../theme/cockpit_theme.dart';
import '../widgets/bench_controls.dart';
import '../widgets/control_bar.dart';
import '../widgets/live_drive_controls.dart';
import '../widgets/obd_controls.dart';
import '../widgets/profile_selector.dart';
import '../widgets/route_status_banner.dart';
import '../widgets/tachometer_gauge.dart';
import '../widgets/telemetry_strip.dart';

/// Primary dark cockpit HUD screen. Renders strictly from [ValueListenable]s
/// exposed by [AppController].
class CockpitScreen extends StatelessWidget {
  const CockpitScreen({required this.controller, super.key});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _HeaderRow(controller: controller),
              const SizedBox(height: 8),
              ValueListenableBuilder<RouteSnapshot>(
                valueListenable: controller.routeState,
                builder: (context, route, _) {
                  return RouteStatusBanner(
                    route: route,
                    onTapLatencyTest: controller.triggerLatencyClick,
                  );
                },
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<EngineProfile>(
                valueListenable: controller.selectedProfile,
                builder: (context, profile, _) {
                  return ProfileSelector(
                    selectedProfile: profile,
                    onSelect: controller.selectProfile,
                  );
                },
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ValueListenableBuilder<CockpitSnapshot>(
                  valueListenable: controller.snapshot,
                  builder: (context, snap, _) {
                    return Column(
                      children: <Widget>[
                        if (snap.audioError != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text(
                              snap.audioError!,
                              style: const TextStyle(
                                color: CockpitTheme.accentAmber,
                                fontSize: 11,
                              ),
                            ),
                          ),
                        Expanded(
                          child: Center(
                            child: TachometerGauge(
                              physics: snap.physics,
                              profile: snap.profile,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        TelemetryStrip(
                          physics: snap.physics,
                          profile: snap.profile,
                          backendKind: snap.backendKind,
                        ),
                      ],
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<double>(
                valueListenable: controller.masterVolume,
                builder: (context, volume, _) {
                  return ValueListenableBuilder<bool>(
                    valueListenable: controller.isMuted,
                    builder: (context, muted, _) {
                      return ControlBar(
                        masterVolume: volume,
                        isMuted: muted,
                        onVolumeChanged: controller.setMasterVolume,
                        onToggleMute: controller.toggleMute,
                      );
                    },
                  );
                },
              ),
              const SizedBox(height: 8),
              ValueListenableBuilder<TelemetrySourceKind>(
                valueListenable: controller.mode,
                builder: (context, mode, _) {
                  if (mode == TelemetrySourceKind.obd) {
                    return ValueListenableBuilder<ObdDiagnostics>(
                      valueListenable: controller.obdDiagnostics,
                      builder: (context, diag, _) {
                        return ValueListenableBuilder<
                          List<ObdDeviceDescriptor>
                        >(
                          valueListenable: controller.obdDevices,
                          builder: (context, devices, _) {
                            return ValueListenableBuilder<bool>(
                              valueListenable: controller.autoShiftEnabled,
                              builder: (context, autoShift, _) {
                                return ObdControls(
                                  diagnostics: diag,
                                  discoveredDevices: devices,
                                  autoShiftEnabled: autoShift,
                                  onScanAdapters: controller.scanObdAdapters,
                                  onConnectAdapter: (d) => unawaited(
                                    controller.connectObdAdapter(d),
                                  ),
                                  onDisconnectAdapter: () => unawaited(
                                    controller.disconnectObdAdapter(),
                                  ),
                                  onToggleDirectRpm:
                                      controller.setUseDirectObdRpm,
                                  onShiftDown: controller.shiftDown,
                                  onShiftUp: controller.shiftUp,
                                  onToggleAutoShift: controller.toggleAutoShift,
                                  onSelectTransportKind:
                                      controller.canSwitchObdTransport
                                      ? (kind) => unawaited(
                                          controller.setObdTransportKind(kind),
                                        )
                                      : null,
                                );
                              },
                            );
                          },
                        );
                      },
                    );
                  }

                  if (mode == TelemetrySourceKind.live) {
                    return ValueListenableBuilder<CalibrationState>(
                      valueListenable: controller.calibrationState,
                      builder: (context, calState, _) {
                        return ValueListenableBuilder<String?>(
                          valueListenable: controller.sensorNotice,
                          builder: (context, notice, _) {
                            return ValueListenableBuilder<bool>(
                              valueListenable: controller.autoShiftEnabled,
                              builder: (context, autoShift, _) {
                                return LiveDriveControls(
                                  calibrationState: calState,
                                  sensorNotice: notice,
                                  autoShiftEnabled: autoShift,
                                  onCalibratePressed: () =>
                                      unawaited(controller.calibrateMount()),
                                  onShiftDown: controller.shiftDown,
                                  onShiftUp: controller.shiftUp,
                                  onToggleAutoShift: controller.toggleAutoShift,
                                );
                              },
                            );
                          },
                        );
                      },
                    );
                  }

                  return ValueListenableBuilder<double>(
                    valueListenable: controller.benchThrottle,
                    builder: (context, throttle, _) {
                      return ValueListenableBuilder<bool>(
                        valueListenable: controller.autoShiftEnabled,
                        builder: (context, autoShift, _) {
                          return BenchControls(
                            throttle: throttle,
                            autoShiftEnabled: autoShift,
                            onThrottleChanged: controller.setBenchThrottle,
                            onPedalChanged: controller.setPedalHeld,
                            onBrakeChanged: controller.setBrakeHeld,
                            onShiftDown: controller.shiftDown,
                            onShiftUp: controller.shiftUp,
                            onShiftNeutral: controller.shiftNeutral,
                            onToggleAutoShift: controller.toggleAutoShift,
                            onIgnitionPressed: controller.triggerIgnition,
                          );
                        },
                      );
                    },
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        const Text(
          'VOLTREV',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w900,
            letterSpacing: 3.0,
            color: CockpitTheme.textPrimary,
          ),
        ),
        const Spacer(),
        ValueListenableBuilder<TelemetrySourceKind>(
          valueListenable: controller.mode,
          builder: (context, activeMode, _) {
            return Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: CockpitTheme.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: CockpitTheme.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  _ModePill(
                    label: 'BENCH',
                    selected: activeMode == TelemetrySourceKind.bench,
                    onTap: () => unawaited(
                      controller.setMode(TelemetrySourceKind.bench),
                    ),
                  ),
                  _ModePill(
                    label: 'LIVE',
                    selected: activeMode == TelemetrySourceKind.live,
                    onTap: () =>
                        unawaited(controller.setMode(TelemetrySourceKind.live)),
                  ),
                  _ModePill(
                    label: 'OBD',
                    selected: activeMode == TelemetrySourceKind.obd,
                    onTap: () =>
                        unawaited(controller.setMode(TelemetrySourceKind.obd)),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ModePill extends StatelessWidget {
  const _ModePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? CockpitTheme.accentCyan : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 1.0,
            color: selected
                ? const Color(0xFF061018)
                : CockpitTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}
