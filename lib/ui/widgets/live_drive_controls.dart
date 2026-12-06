import 'package:flutter/material.dart';

import '../../telemetry/telemetry_source.dart';
import '../theme/cockpit_theme.dart';

/// Live Drive bottom control card: 1-tap mount calibration button with status
/// feedback, GPS/IMU notice chip, and optional manual shift paddles.
class LiveDriveControls extends StatelessWidget {
  const LiveDriveControls({
    required this.calibrationState,
    required this.sensorNotice,
    required this.autoShiftEnabled,
    required this.onCalibratePressed,
    required this.onShiftDown,
    required this.onShiftUp,
    required this.onToggleAutoShift,
    super.key,
  });

  final CalibrationState calibrationState;
  final String? sensorNotice;
  final bool autoShiftEnabled;
  final VoidCallback onCalibratePressed;
  final VoidCallback onShiftDown;
  final VoidCallback onShiftUp;
  final VoidCallback onToggleAutoShift;

  @override
  Widget build(BuildContext context) {
    final isCalibrating =
        calibrationState.status == CalibrationStatus.calibrating;
    final isCalibrated = calibrationState.isCalibrated;
    final isFailed = calibrationState.status == CalibrationStatus.failed;

    final statusColor = isCalibrated
        ? CockpitTheme.accentGreen
        : (isFailed ? CockpitTheme.redline : CockpitTheme.accentAmber);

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
              Icon(
                isCalibrated
                    ? Icons.check_circle_rounded
                    : (isFailed
                          ? Icons.error_outline_rounded
                          : Icons.screen_rotation_alt_rounded),
                size: 16,
                color: statusColor,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  calibrationState.message,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: statusColor,
                  ),
                ),
              ),
            ],
          ),
          if (sensorNotice != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              sensorNotice!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: CockpitTheme.accentAmber,
              ),
            ),
          ],
          const SizedBox(height: 8),
          SizedBox(
            height: 44,
            child: ElevatedButton.icon(
              onPressed: isCalibrating ? null : onCalibratePressed,
              style: ElevatedButton.styleFrom(
                backgroundColor: isCalibrated
                    ? CockpitTheme.surfaceElevated
                    : CockpitTheme.accentCyan,
                foregroundColor: isCalibrated
                    ? CockpitTheme.textPrimary
                    : const Color(0xFF061018),
                disabledBackgroundColor: CockpitTheme.surfaceElevated,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(
                    color: isCalibrated
                        ? CockpitTheme.accentGreen
                        : CockpitTheme.accentCyan,
                  ),
                ),
              ),
              icon: isCalibrating
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.my_location_rounded, size: 18),
              label: Text(
                isCalibrating
                    ? 'CALIBRATING...'
                    : (isCalibrated
                          ? 'RECALIBRATE MOUNT'
                          : 'CALIBRATE MOUNT (STOPPED)'),
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: _LivePaddle(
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
                child: _LivePaddle(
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
}

class _LivePaddle extends StatelessWidget {
  const _LivePaddle({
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
