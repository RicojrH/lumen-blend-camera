import 'package:flutter/material.dart';

class AppTheme {
  static const Color bgObsidian = Color(0xFF080A0F);
  static const Color surfaceDark = Color(0xFF11141C);
  static const Color surfaceElevated = Color(0xFF191E2A);
  static const Color glassDark = Color(0xCC0D1017);
  static const Color glassPanel = Color(0xEB0E1118);
  static const Color borderSubtle = Color(0x1FFFFFFF);
  static const Color borderHairline = Color(0x14FFFFFF);

  static const Color accentAmber = Color(0xFFF5A623);
  static const Color accentCyan = Color(0xFF38BDF8);
  static const Color accentMint = Color(0xFF34D399);
  static const Color accentRose = Color(0xFFFB7185);

  static const Color textPrimary = Color(0xFFF8FAFC);
  static const Color textSecondary = Color(0xFF9AA4B2);
  static const Color textMuted = Color(0xFF647082);

  static ThemeData get darkTheme {
    const cjkFallback = <String>[
      'PingFang SC',
      'Hiragino Sans GB',
      'Microsoft YaHei',
      'Noto Sans SC',
      'sans-serif',
    ];
    final base = ThemeData.dark(useMaterial3: true);
    return base.copyWith(
      textTheme: base.textTheme.apply(fontFamilyFallback: cjkFallback),
      primaryTextTheme:
          base.primaryTextTheme.apply(fontFamilyFallback: cjkFallback),
      scaffoldBackgroundColor: bgObsidian,
      colorScheme: const ColorScheme.dark(
        primary: accentAmber,
        secondary: accentCyan,
        surface: surfaceDark,
        error: accentRose,
        onPrimary: Colors.black,
        onSecondary: Colors.black,
        onSurface: textPrimary,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xF0080A0F),
        foregroundColor: textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: TextStyle(
          color: textPrimary,
          fontSize: 16.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.2,
        ),
      ),
      cardTheme: CardThemeData(
        color: surfaceDark,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: borderHairline, width: 1),
        ),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accentAmber,
        inactiveTrackColor: const Color(0x2EFFFFFF),
        thumbColor: Colors.white,
        overlayColor: accentAmber.withValues(alpha: 0.16),
        trackHeight: 2.5,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surfaceElevated,
        selectedColor: accentAmber.withValues(alpha: 0.20),
        side: const BorderSide(color: borderHairline),
        labelStyle: const TextStyle(color: textPrimary, fontSize: 12),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surfaceElevated,
        contentTextStyle: const TextStyle(color: textPrimary, fontSize: 13),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: borderSubtle),
        ),
      ),
    );
  }
}
