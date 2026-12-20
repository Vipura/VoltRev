import 'dart:async';

import 'package:flutter/material.dart';

import '../../telemetry/obd/transport/obd_transport.dart';
import '../../telemetry/obd_telemetry_source.dart';
import '../theme/cockpit_theme.dart';

/// OBD-II / CAN bottom control card: shows transport (USB/BLE), connection
/// state, protocol, measured update rate (Hz), active PIDs, sensor fallback
/// badge, optional Real-RPM toggle (ICE), platform-aware adapter picker, and
/// manual shift paddles.
class ObdControls extends StatelessWidget {
  const ObdControls({
    required this.diagnostics,
    required this.discoveredDevices,
    required this.autoShiftEnabled,
    required this.onScanAdapters,
    required this.onConnectAdapter,
    required this.onDisconnectAdapter,
    required this.onToggleDirectRpm,
    required this.onShiftDown,
    required this.onShiftUp,
    required this.onToggleAutoShift,
    this.onSelectTransportKind,
    super.key,
  });

  final ObdDiagnostics diagnostics;
  final List<ObdDeviceDescriptor> discoveredDevices;
  final bool autoShiftEnabled;
  final Future<List<ObdDeviceDescriptor>> Function({bool includeAllDevices})
  onScanAdapters;
  final ValueChanged<ObdDeviceDescriptor> onConnectAdapter;
  final VoidCallback onDisconnectAdapter;
  final ValueChanged<bool> onToggleDirectRpm;
  final VoidCallback onShiftDown;
  final VoidCallback onShiftUp;
  final VoidCallback onToggleAutoShift;
  final ValueChanged<ObdTransportKind>? onSelectTransportKind;

  static String _transportLabel(ObdTransportKind kind) => switch (kind) {
    ObdTransportKind.usbSerial => 'USB',
    ObdTransportKind.ble => 'BLE',
    ObdTransportKind.fake => 'SIM',
  };

  static String _connectionLabel(ObdConnectionStatus status) =>
      switch (status) {
        ObdConnectionStatus.disconnected => 'DISCONNECTED',
        ObdConnectionStatus.scanning => 'SCANNING',
        ObdConnectionStatus.connecting => 'CONNECTING',
        ObdConnectionStatus.initializing => 'INITIALIZING',
        ObdConnectionStatus.connected => 'CONNECTED',
        ObdConnectionStatus.reconnecting => 'RECONNECTING',
        ObdConnectionStatus.error => 'ERROR',
      };

  @override
  Widget build(BuildContext context) {
    final isConnected = diagnostics.status == ObdConnectionStatus.connected;
    final isBusy =
        diagnostics.status == ObdConnectionStatus.scanning ||
        diagnostics.status == ObdConnectionStatus.connecting ||
        diagnostics.status == ObdConnectionStatus.initializing ||
        diagnostics.status == ObdConnectionStatus.reconnecting;
    final isError = diagnostics.status == ObdConnectionStatus.error;

    final statusColor = diagnostics.isFallbackToSensorsActive
        ? CockpitTheme.accentAmber
        : (isConnected
              ? CockpitTheme.accentGreen
              : (isError ? CockpitTheme.redline : CockpitTheme.accentAmber));
    final isBle = diagnostics.transportKind == ObdTransportKind.ble;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: CockpitTheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: CockpitTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              if (onSelectTransportKind != null)
                _TransportToggle(
                  activeKind: diagnostics.transportKind,
                  onSelect: onSelectTransportKind!,
                )
              else
                _MetaBadge(
                  label: _transportLabel(diagnostics.transportKind),
                  color: CockpitTheme.accentCyan,
                ),
              const SizedBox(width: 6),
              _MetaBadge(
                label: _connectionLabel(diagnostics.status),
                color: statusColor,
              ),
              if (diagnostics.isFallbackToSensorsActive) ...<Widget>[
                const SizedBox(width: 6),
                const _MetaBadge(
                  label: 'SENSOR FALLBACK',
                  color: CockpitTheme.accentAmber,
                ),
              ] else if (diagnostics.isObdStale) ...<Widget>[
                const SizedBox(width: 6),
                const _MetaBadge(
                  label: 'OBD STALE',
                  color: CockpitTheme.accentAmber,
                ),
              ],
              const Spacer(),
              if (isConnected)
                Text(
                  '${diagnostics.pollRateHz.toStringAsFixed(1)} Hz',
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: CockpitTheme.accentCyan,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  isConnected && diagnostics.protocolName != null
                      ? diagnostics.protocolName!
                      : diagnostics.statusMessage,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: isConnected
                        ? CockpitTheme.textSecondary
                        : statusColor,
                  ),
                ),
              ),
              if (diagnostics.activePids.isNotEmpty) ...<Widget>[
                const SizedBox(width: 6),
                _MetaBadge(
                  label:
                      'PIDs ${diagnostics.activePids.join(',')}'
                      '${diagnostics.isSinglePidFallback ? ' • 1x' : ''}',
                  color: CockpitTheme.accentCyan,
                ),
              ],
              if (isConnected && !diagnostics.supportsRpmPid) ...<Widget>[
                const SizedBox(width: 4),
                const _MetaBadge(label: 'EV', color: CockpitTheme.accentGreen),
              ],
            ],
          ),
          if (isConnected && diagnostics.supportsRpmPid) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                const Expanded(
                  child: Text(
                    'Use real ECU RPM (PID 0C)',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: CockpitTheme.textSecondary,
                    ),
                  ),
                ),
                InkWell(
                  onTap: () => onToggleDirectRpm(!diagnostics.useDirectRpm),
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: diagnostics.useDirectRpm
                          ? CockpitTheme.accentCyan.withValues(alpha: 0.18)
                          : CockpitTheme.surfaceElevated,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: diagnostics.useDirectRpm
                            ? CockpitTheme.accentCyan
                            : CockpitTheme.border,
                      ),
                    ),
                    child: Text(
                      diagnostics.useDirectRpm ? 'REAL RPM' : 'SIM RPM',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: diagnostics.useDirectRpm
                            ? CockpitTheme.accentCyan
                            : CockpitTheme.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: SizedBox(
                  height: 40,
                  child: ElevatedButton.icon(
                    onPressed: isBusy
                        ? null
                        : () => _openAdapterPicker(context, isBle: isBle),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: isConnected
                          ? CockpitTheme.surfaceElevated
                          : CockpitTheme.accentCyan,
                      foregroundColor: isConnected
                          ? CockpitTheme.textPrimary
                          : const Color(0xFF061018),
                      disabledBackgroundColor: CockpitTheme.surfaceElevated,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: isConnected
                              ? CockpitTheme.accentGreen
                              : CockpitTheme.accentCyan,
                        ),
                      ),
                    ),
                    icon: isBusy
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            isBle
                                ? Icons.bluetooth_searching_rounded
                                : Icons.usb_rounded,
                            size: 17,
                          ),
                    label: Text(
                      isConnected
                          ? (diagnostics.connectedDevice?.name ??
                                'OBD CONNECTED')
                          : (isBle ? 'SCAN BLE OBD-II' : 'SELECT USB OBD-II'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0.9,
                      ),
                    ),
                  ),
                ),
              ),
              if (isConnected ||
                  diagnostics.status ==
                      ObdConnectionStatus.reconnecting) ...<Widget>[
                const SizedBox(width: 8),
                SizedBox(
                  height: 40,
                  child: OutlinedButton(
                    onPressed: onDisconnectAdapter,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: CockpitTheme.redline,
                      side: BorderSide(
                        color: CockpitTheme.redline.withValues(alpha: 0.7),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    child: const Text(
                      'DISCONNECT',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: _ObdPaddle(
                  label: '- DOWN',
                  onPressed: onShiftDown,
                  color: CockpitTheme.textPrimary,
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: autoShiftEnabled
                    ? CockpitTheme.accentCyan.withValues(alpha: 0.18)
                    : CockpitTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(10),
                child: InkWell(
                  onTap: onToggleAutoShift,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: autoShiftEnabled
                            ? CockpitTheme.accentCyan
                            : CockpitTheme.border,
                      ),
                    ),
                    child: Text(
                      autoShiftEnabled ? 'AUTO' : 'MAN',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: autoShiftEnabled
                            ? CockpitTheme.accentCyan
                            : CockpitTheme.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _ObdPaddle(
                  label: 'UP +',
                  onPressed: onShiftUp,
                  color: CockpitTheme.accentCyan,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _openAdapterPicker(BuildContext context, {required bool isBle}) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: CockpitTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetContext) {
        var includeAll = false;
        var items = List<ObdDeviceDescriptor>.of(discoveredDevices);
        var scanning = true;
        var startedInitialScan = false;

        return StatefulBuilder(
          builder: (context, setModalState) {
            Future<void> triggerScan(bool showAll) async {
              setModalState(() {
                includeAll = showAll;
                scanning = true;
              });
              final results = await onScanAdapters(includeAllDevices: showAll);
              if (context.mounted) {
                setModalState(() {
                  items = results;
                  scanning = false;
                });
              }
            }

            if (!startedInitialScan) {
              startedInitialScan = true;
              unawaited(
                onScanAdapters(includeAllDevices: includeAll).then((results) {
                  if (context.mounted) {
                    setModalState(() {
                      items = results;
                      scanning = false;
                    });
                  }
                }),
              );
            }

            return SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Icon(
                          isBle
                              ? Icons.bluetooth_searching_rounded
                              : Icons.usb_rounded,
                          color: CockpitTheme.accentCyan,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            isBle
                                ? 'BLE OBD-II ADAPTERS'
                                : 'USB-SERIAL OBD-II ADAPTERS (ANDROID)',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.0,
                              color: CockpitTheme.textPrimary,
                            ),
                          ),
                        ),
                        IconButton(
                          onPressed: () => unawaited(triggerScan(includeAll)),
                          icon: const Icon(
                            Icons.refresh_rounded,
                            color: CockpitTheme.accentCyan,
                          ),
                        ),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: CockpitTheme.surfaceElevated,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: CockpitTheme.border),
                      ),
                      child: Text(
                        isBle
                            ? 'Keep Bluetooth ON for the OBD adapter, and make sure the car is not connected as a Bluetooth audio device.'
                            : 'Android audio note: use a USB-C hub with the OBD adapter plus a USB-C-to-3.5mm audio adapter to the car\'s AUX, because the single port can\'t also do Android Auto.',
                        style: const TextStyle(
                          fontSize: 11,
                          color: CockpitTheme.textSecondary,
                        ),
                      ),
                    ),
                    if (isBle)
                      Row(
                        children: <Widget>[
                          Checkbox(
                            value: includeAll,
                            onChanged: (v) =>
                                unawaited(triggerScan(v ?? false)),
                          ),
                          const Text(
                            'Show all nearby BLE devices',
                            style: TextStyle(
                              fontSize: 12,
                              color: CockpitTheme.textSecondary,
                            ),
                          ),
                        ],
                      ),
                    const SizedBox(height: 8),
                    if (scanning)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    else if (items.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Text(
                          isBle
                              ? 'No BLE OBD-II adapters found. Confirm ignition is ON, keep Bluetooth ON, and tap refresh.'
                              : 'No USB-serial OBD-II adapters found. Plug in your USB-OTG adapter and tap refresh.',
                          style: const TextStyle(
                            fontSize: 12,
                            color: CockpitTheme.textSecondary,
                          ),
                        ),
                      )
                    else
                      for (final device in items)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: InkWell(
                            onTap: () {
                              onConnectAdapter(device);
                              Navigator.of(sheetContext).pop();
                            },
                            borderRadius: BorderRadius.circular(12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: CockpitTheme.surfaceElevated,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: device.isLikelyObdAdapter
                                      ? CockpitTheme.accentCyan
                                      : CockpitTheme.border,
                                ),
                              ),
                              child: Row(
                                children: <Widget>[
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: <Widget>[
                                        Row(
                                          children: <Widget>[
                                            Flexible(
                                              child: Text(
                                                device.name,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 13,
                                                  fontWeight: FontWeight.w800,
                                                  color:
                                                      CockpitTheme.textPrimary,
                                                ),
                                              ),
                                            ),
                                            if (diagnostics
                                                    .rememberedDevice
                                                    ?.id ==
                                                device.id) ...<Widget>[
                                              const SizedBox(width: 6),
                                              const _MetaBadge(
                                                label: 'SAVED',
                                                color: CockpitTheme.accentGreen,
                                              ),
                                            ],
                                          ],
                                        ),
                                        Text(
                                          device.rssi != null
                                              ? '${device.id} • ${device.rssi} dBm'
                                              : device.id,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 10,
                                            color: CockpitTheme.textSecondary,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const Text(
                                    'CONNECT',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w800,
                                      color: CockpitTheme.accentCyan,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}

class _TransportToggle extends StatelessWidget {
  const _TransportToggle({required this.activeKind, required this.onSelect});

  final ObdTransportKind activeKind;
  final ValueChanged<ObdTransportKind> onSelect;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: CockpitTheme.surfaceElevated,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: CockpitTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _chip('USB', ObdTransportKind.usbSerial),
          _chip('BLE', ObdTransportKind.ble),
        ],
      ),
    );
  }

  Widget _chip(String label, ObdTransportKind kind) {
    final active = activeKind == kind;
    return InkWell(
      onTap: active ? null : () => onSelect(kind),
      borderRadius: BorderRadius.circular(5),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: active
              ? CockpitTheme.accentCyan.withValues(alpha: 0.22)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 9,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
            color: active
                ? CockpitTheme.accentCyan
                : CockpitTheme.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _MetaBadge extends StatelessWidget {
  const _MetaBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.5,
          color: color,
        ),
      ),
    );
  }
}

class _ObdPaddle extends StatelessWidget {
  const _ObdPaddle({
    required this.label,
    required this.onPressed,
    required this.color,
  });

  final String label;
  final VoidCallback onPressed;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: CockpitTheme.surfaceElevated,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: CockpitTheme.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              letterSpacing: 1.0,
              color: color,
            ),
          ),
        ),
      ),
    );
  }
}
