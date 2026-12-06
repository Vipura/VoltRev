import 'package:flutter/material.dart';

import '../../routing/audio_route_state.dart';
import '../theme/cockpit_theme.dart';

/// Pre-flight wired audio guardrail banner displayed live on the Cockpit HUD.
/// Shows green "Wired Low-Latency Ready", "CarPlay — Likely Wired", or amber
/// "Wireless / Bluetooth Latency Detected" with a per-platform checklist sheet
/// and an instant `onTapDown` Tap Latency Test click button.
class RouteStatusBanner extends StatelessWidget {
  const RouteStatusBanner({
    required this.route,
    required this.onTapLatencyTest,
    super.key,
  });

  final RouteSnapshot route;
  final VoidCallback onTapLatencyTest;

  @override
  Widget build(BuildContext context) {
    final color = _colorFor(route.status);
    final icon = _iconFor(route.status);
    final hasChecklist = route.checklistSteps.isNotEmpty;

    final subtitle = route.outputLatencyMs != null
        ? '${route.portName} • ${route.outputLatencyMs!.toStringAsFixed(1)} ms OS'
        : route.portName;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.65)),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: InkWell(
              onTap: hasChecklist ? () => _showChecklist(context) : null,
              borderRadius: BorderRadius.circular(8),
              child: Row(
                children: <Widget>[
                  Icon(icon, size: 18, color: color),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Text(
                          route.headline,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: color,
                          ),
                        ),
                        Text(
                          hasChecklist ? '$subtitle • Tap for setup' : subtitle,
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
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) => onTapLatencyTest(),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: CockpitTheme.surfaceElevated,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: color.withValues(alpha: 0.7)),
              ),
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.bolt_rounded,
                    size: 14,
                    color: CockpitTheme.accentAmber,
                  ),
                  SizedBox(width: 4),
                  Text(
                    'TAP TEST',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.8,
                      color: CockpitTheme.textPrimary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showChecklist(BuildContext context) {
    final color = _colorFor(route.status);
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: CockpitTheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(_iconFor(route.status), color: color, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        route.headline,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  route.detail,
                  style: const TextStyle(
                    fontSize: 13,
                    color: CockpitTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  'WIRED LOW-LATENCY CHECKLIST',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 1.2,
                    color: CockpitTheme.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                for (var i = 0; i < route.checklistSteps.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          '${i + 1}. ',
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: CockpitTheme.accentCyan,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            route.checklistSteps[i],
                            style: const TextStyle(
                              fontSize: 13,
                              color: CockpitTheme.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: Listener(
                    behavior: HitTestBehavior.opaque,
                    onPointerDown: (_) => onTapLatencyTest(),
                    child: Container(
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      decoration: BoxDecoration(
                        color: CockpitTheme.accentCyan,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Text(
                        'TAP LATENCY TEST CLICK',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                          color: Color(0xFF061018),
                        ),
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
  }

  static Color _colorFor(AudioRouteStatus status) => switch (status) {
    AudioRouteStatus.wiredLowLatency => CockpitTheme.accentGreen,
    AudioRouteStatus.likelyWiredCarPlay => CockpitTheme.accentCyan,
    AudioRouteStatus.wirelessHighLatency => CockpitTheme.accentAmber,
    AudioRouteStatus.builtInSpeaker => CockpitTheme.textSecondary,
    AudioRouteStatus.unknown => CockpitTheme.textSecondary,
  };

  static IconData _iconFor(AudioRouteStatus status) => switch (status) {
    AudioRouteStatus.wiredLowLatency => Icons.usb_rounded,
    AudioRouteStatus.likelyWiredCarPlay => Icons.directions_car_rounded,
    AudioRouteStatus.wirelessHighLatency => Icons.bluetooth_audio_rounded,
    AudioRouteStatus.builtInSpeaker => Icons.volume_up_rounded,
    AudioRouteStatus.unknown => Icons.headphones_rounded,
  };
}
