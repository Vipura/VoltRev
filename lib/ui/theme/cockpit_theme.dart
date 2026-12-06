import 'package:flutter/material.dart';

/// High-contrast dark automotive cockpit theme designed for glare-free cabin
/// legibility.
abstract final class CockpitTheme {
  static const Color background = Color(0xFF0A0C10);
  static const Color surface = Color(0xFF131722);
  static const Color surfaceElevated = Color(0xFF1A202E);
  static const Color border = Color(0xFF263042);

  static const Color accentCyan = Color(0xFF00D4FF);
  static const Color accentGreen = Color(0xFF22C55E);
  static const Color accentAmber = Color(0xFFF59E0B);
  static const Color redline = Color(0xFFFF3B30);

  static const Color textPrimary = Color(0xFFF4F7FB);
  static const Color textSecondary = Color(0xFF8B97AD);

  static ThemeData buildThemeData() {
    const scheme = ColorScheme.dark(
      primary: accentCyan,
      secondary: accentAmber,
      error: redline,
      surface: surface,
      onSurface: textPrimary,
    );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: background,
      cardColor: surface,
      dividerColor: border,
      sliderTheme: SliderThemeData(
        activeTrackColor: accentCyan,
        inactiveTrackColor: border,
        thumbColor: textPrimary,
        overlayColor: accentCyan.withValues(alpha: 0.18),
        trackHeight: 6,
      ),
    );
  }
}
