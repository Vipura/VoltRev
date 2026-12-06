import 'package:flutter/material.dart';

import '../../audio/engine_sound_backend.dart';
import '../../physics/physics_state.dart';
import '../../profiles/engine_profile.dart';
import '../theme/cockpit_theme.dart';

/// Compact cockpit telemetry readout: Speed km/h, Throttle bar, Boost/Load, and
/// active audio backend badge.
class TelemetryStrip extends StatelessWidget {
  const TelemetryStrip({
    required this.physics,
    required this.profile,
    required this.backendKind,
    super.key,
  });

  final EnginePhysicsState physics;
  final EngineProfile profile;
  final ActiveAudioBackendKind backendKind;

  @override
  Widget build(BuildContext context) {
    final throttlePct = (physics.throttle * 100.0).round();
    final speedText = physics.speedKmh.round().toString();
    final backendLabel = backendKind == ActiveAudioBackendKind.wavLoopPack
        ? 'WAV 48kHz'
        : 'SYNTH 48kHz';

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: CockpitTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: CockpitTheme.border),
      ),
      child: Row(
        children: <Widget>[
          _MetricTile(label: 'SPEED', value: speedText, unit: 'km/h'),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: <Widget>[
                    const Text(
                      'THROTTLE',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 1.4,
                        color: CockpitTheme.textSecondary,
                      ),
                    ),
                    Text(
                      '$throttlePct%',
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: CockpitTheme.textPrimary,
                        fontFeatures: <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: physics.throttle.clamp(0.0, 1.0),
                    minHeight: 8,
                    backgroundColor: CockpitTheme.surfaceElevated,
                    valueColor: AlwaysStoppedAnimation<Color>(
                      physics.throttle > 0.85
                          ? CockpitTheme.accentAmber
                          : CockpitTheme.accentCyan,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          if (profile.hasTurbo)
            _MetricTile(
              label: 'BOOST',
              value: physics.boostPsi.toStringAsFixed(1),
              unit: 'psi',
            )
          else
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: CockpitTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: CockpitTheme.border),
              ),
              child: Text(
                backendLabel,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                  color: CockpitTheme.accentCyan,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({
    required this.label,
    required this.value,
    required this.unit,
  });

  final String label;
  final String value;
  final String unit;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.4,
            color: CockpitTheme.textSecondary,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: <Widget>[
            Text(
              value,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: CockpitTheme.textPrimary,
                fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(width: 4),
            Text(
              unit,
              style: const TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: CockpitTheme.textSecondary,
              ),
            ),
          ],
        ),
      ],
    );
  }
}
