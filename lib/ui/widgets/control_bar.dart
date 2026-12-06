import 'package:flutter/material.dart';

import '../theme/cockpit_theme.dart';

/// Master volume slider and global mute button (applied via SoLoud global
/// volume only).
class ControlBar extends StatelessWidget {
  const ControlBar({
    required this.masterVolume,
    required this.isMuted,
    required this.onVolumeChanged,
    required this.onToggleMute,
    super.key,
  });

  final double masterVolume;
  final bool isMuted;
  final ValueChanged<double> onVolumeChanged;
  final VoidCallback onToggleMute;

  @override
  Widget build(BuildContext context) {
    final pct = isMuted ? 0 : (masterVolume * 100.0).round();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: CockpitTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: CockpitTheme.border),
      ),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: onToggleMute,
            tooltip: isMuted ? 'Unmute' : 'Mute',
            visualDensity: VisualDensity.compact,
            icon: Icon(
              isMuted ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              color: isMuted ? CockpitTheme.redline : CockpitTheme.accentCyan,
            ),
          ),
          Expanded(
            child: Slider(
              value: isMuted ? 0.0 : masterVolume,
              onChanged: onVolumeChanged,
            ),
          ),
          SizedBox(
            width: 40,
            child: Text(
              '$pct%',
              textAlign: TextAlign.right,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: CockpitTheme.textSecondary,
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
