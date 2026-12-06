import 'package:flutter/material.dart';

import '../theme/cockpit_theme.dart';

/// Bench / Desk mode controls: virtual shift paddles (- / N / + / AUTO),
/// continuous throttle slider, brake pedal, ignition bark, and hold-to-rev pedal.
class BenchControls extends StatelessWidget {
  const BenchControls({
    required this.throttle,
    required this.autoShiftEnabled,
    required this.onThrottleChanged,
    required this.onPedalChanged,
    required this.onBrakeChanged,
    required this.onShiftDown,
    required this.onShiftUp,
    required this.onShiftNeutral,
    required this.onToggleAutoShift,
    required this.onIgnitionPressed,
    super.key,
  });

  final double throttle;
  final bool autoShiftEnabled;
  final ValueChanged<double> onThrottleChanged;
  final ValueChanged<bool> onPedalChanged;
  final ValueChanged<bool> onBrakeChanged;
  final VoidCallback onShiftDown;
  final VoidCallback onShiftUp;
  final VoidCallback onShiftNeutral;
  final VoidCallback onToggleAutoShift;
  final VoidCallback onIgnitionPressed;

  @override
  Widget build(BuildContext context) {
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
              Expanded(
                child: _PaddleButton(
                  label: '- DOWN',
                  onPressed: onShiftDown,
                  accent: CockpitTheme.textPrimary,
                ),
              ),
              const SizedBox(width: 6),
              _CompactChipButton(
                label: 'N',
                onPressed: onShiftNeutral,
                active: false,
              ),
              const SizedBox(width: 6),
              _CompactChipButton(
                label: autoShiftEnabled ? 'AUTO' : 'MAN',
                onPressed: onToggleAutoShift,
                active: autoShiftEnabled,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _PaddleButton(
                  label: 'UP +',
                  onPressed: onShiftUp,
                  accent: CockpitTheme.accentCyan,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              const Text(
                'BENCH THROTTLE',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: CockpitTheme.textSecondary,
                ),
              ),
              Text(
                '${(throttle * 100.0).round()}%',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: CockpitTheme.accentCyan,
                  fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(value: throttle, onChanged: onThrottleChanged),
          ),
          const SizedBox(height: 4),
          Row(
            children: <Widget>[
              OutlinedButton(
                onPressed: onIgnitionPressed,
                style: OutlinedButton.styleFrom(
                  foregroundColor: CockpitTheme.accentAmber,
                  side: const BorderSide(color: CockpitTheme.border),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const Icon(Icons.power_settings_new_rounded, size: 18),
              ),
              const SizedBox(width: 8),
              Listener(
                onPointerDown: (_) => onBrakeChanged(true),
                onPointerUp: (_) => onBrakeChanged(false),
                onPointerCancel: (_) => onBrakeChanged(false),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: CockpitTheme.redline.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: CockpitTheme.redline.withValues(alpha: 0.7),
                    ),
                  ),
                  child: const Text(
                    'BRAKE',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 1.2,
                      color: CockpitTheme.redline,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Listener(
                  onPointerDown: (_) => onPedalChanged(true),
                  onPointerUp: (_) => onPedalChanged(false),
                  onPointerCancel: (_) => onPedalChanged(false),
                  child: Container(
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: <Color>[Color(0xFF0099CC), Color(0xFF00D4FF)],
                      ),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      'HOLD TO REV',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.5,
                        color: Color(0xFF061018),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PaddleButton extends StatelessWidget {
  const _PaddleButton({
    required this.label,
    required this.onPressed,
    required this.accent,
  });

  final String label;
  final VoidCallback onPressed;
  final Color accent;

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
              color: accent,
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactChipButton extends StatelessWidget {
  const _CompactChipButton({
    required this.label,
    required this.onPressed,
    required this.active,
  });

  final String label;
  final VoidCallback onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: active
          ? CockpitTheme.accentCyan.withValues(alpha: 0.18)
          : CockpitTheme.surfaceElevated,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active ? CockpitTheme.accentCyan : CockpitTheme.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: active
                  ? CockpitTheme.accentCyan
                  : CockpitTheme.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
