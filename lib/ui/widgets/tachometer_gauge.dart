import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../physics/physics_state.dart';
import '../../profiles/engine_profile.dart';
import '../theme/cockpit_theme.dart';

/// 60 FPS radial tachometer gauge rendered via [CustomPainter] with large
/// tabular RPM and gear readouts.
class TachometerGauge extends StatelessWidget {
  const TachometerGauge({
    required this.physics,
    required this.profile,
    super.key,
  });

  final EnginePhysicsState physics;
  final EngineProfile profile;

  @override
  Widget build(BuildContext context) {
    final inRedline = physics.rpm >= profile.redlineRpm;
    final rpmText = physics.rpm.round().toString();

    return AspectRatio(
      aspectRatio: 1.18,
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _TachometerPainter(
            rpm: physics.rpm,
            redlineRpm: profile.redlineRpm,
            limiterRpm: profile.limiterRpm,
            isRevLimiting: physics.isRevLimiting,
          ),
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const SizedBox(height: 8),
                    Container(
                      width: 56,
                      height: 56,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: CockpitTheme.surfaceElevated,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: inRedline
                              ? CockpitTheme.redline
                              : CockpitTheme.border,
                          width: 1.5,
                        ),
                      ),
                      child: Text(
                        physics.gearLabel,
                        style: TextStyle(
                          fontSize: 30,
                          fontWeight: FontWeight.w800,
                          color: inRedline
                              ? CockpitTheme.redline
                              : CockpitTheme.textPrimary,
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      rpmText,
                      style: TextStyle(
                        fontSize: 40,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -1.0,
                        color: inRedline
                            ? CockpitTheme.redline
                            : CockpitTheme.textPrimary,
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                    Text(
                      physics.isRevLimiting ? 'LIMITER' : 'RPM',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 2.2,
                        color: physics.isRevLimiting
                            ? CockpitTheme.redline
                            : CockpitTheme.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TachometerPainter extends CustomPainter {
  const _TachometerPainter({
    required this.rpm,
    required this.redlineRpm,
    required this.limiterRpm,
    required this.isRevLimiting,
  });

  static const double _startAngle = math.pi * 0.78;
  static const double _sweepAngle = math.pi * 1.44;

  final double rpm;
  final double redlineRpm;
  final double limiterRpm;
  final bool isRevLimiting;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width * 0.5, size.height * 0.54);
    final radius = math.min(size.width, size.height) * 0.44;
    final arcRect = Rect.fromCircle(center: center, radius: radius);

    final trackPaint = Paint()
      ..color = CockpitTheme.surfaceElevated
      ..style = PaintingStyle.stroke
      ..strokeWidth = 16
      ..strokeCap = StrokeCap.round;

    canvas.drawArc(arcRect, _startAngle, _sweepAngle, false, trackPaint);

    final maxScaleRpm = (limiterRpm / 1000.0).ceil() * 1000.0;
    final redlineFrac = (redlineRpm / maxScaleRpm).clamp(0.0, 1.0);
    final redStart = _startAngle + _sweepAngle * redlineFrac;
    final redSweep = _sweepAngle * (1.0 - redlineFrac);

    final redZonePaint = Paint()
      ..color = CockpitTheme.redline.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 16
      ..strokeCap = StrokeCap.butt;
    canvas.drawArc(arcRect, redStart, redSweep, false, redZonePaint);

    final rpmFrac = (rpm / maxScaleRpm).clamp(0.0, 1.0);
    final activeSweep = _sweepAngle * rpmFrac;
    final activeColor = rpm >= redlineRpm
        ? CockpitTheme.redline
        : (rpm >= redlineRpm * 0.84
              ? CockpitTheme.accentAmber
              : CockpitTheme.accentCyan);

    final activePaint = Paint()
      ..color = isRevLimiting ? CockpitTheme.redline : activeColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 16
      ..strokeCap = StrokeCap.round;

    if (activeSweep > 0.005) {
      canvas.drawArc(arcRect, _startAngle, activeSweep, false, activePaint);
    }

    // Major 1000 RPM ticks
    final majorCount = (maxScaleRpm / 1000.0).round();
    final tickPaint = Paint()..strokeWidth = 2.0;
    for (var i = 0; i <= majorCount; i++) {
      final frac = i / majorCount;
      final angle = _startAngle + _sweepAngle * frac;
      final isRedTick = (i * 1000.0) >= redlineRpm;
      tickPaint.color = isRedTick
          ? CockpitTheme.redline
          : CockpitTheme.textSecondary.withValues(alpha: 0.7);
      final p1 = Offset(
        center.dx + math.cos(angle) * (radius - 20),
        center.dy + math.sin(angle) * (radius - 20),
      );
      final p2 = Offset(
        center.dx + math.cos(angle) * (radius - 10),
        center.dy + math.sin(angle) * (radius - 10),
      );
      canvas.drawLine(p1, p2, tickPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _TachometerPainter oldDelegate) {
    return oldDelegate.rpm != rpm ||
        oldDelegate.redlineRpm != redlineRpm ||
        oldDelegate.limiterRpm != limiterRpm ||
        oldDelegate.isRevLimiting != isRevLimiting;
  }
}
