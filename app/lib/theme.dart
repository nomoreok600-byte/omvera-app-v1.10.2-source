import 'package:flutter/material.dart';

/// XCOMIX v1.3.0 futuristic design system — deep-space dark, glassmorphism,
/// neon cyan -> violet -> magenta gradients, glowing edges, ambient aurora.
class XcomixTheme {
  static const background = Color(0xFF070812);
  static const background2 = Color(0xFF0C0E1D);
  static const panel = Color(0xFF14172A);
  // Reader surface: near-black, no glow — page images sit on this.
  static const readerBackground = Color(0xFF05060D);
  // Titles / names: solid near-white, never gradient. #F2F3FA on #070812
  // is ~15:1 contrast; w700+ weights below keep it legible at phone size.
  static const text = Color(0xFFF2F3FA);
  static const titleText = Color(0xFFF2F3FA);
  static const dimText = Color(0xFF9BA1B8);
  static const cyan = Color(0xFF4CC9E8);
  static const violet = Color(0xFF7C6CF0);
  static const magenta = Color(0xFFD94F7A);
  static const brand = Color(0xFF6D5DF0);
  static const brandDeep =
      Color(0xFFE93A5E); // legacy crimson — sparingly (e.g. 18+ badge)
  static const glassBorder = Color(0x1FFFFFFF); // white 12%
  // Calm unified palette (v1.10.1): one set of semantic tokens for
  // every mode/screen. Crimson is the primary action color, violet
  // the secondary, cyan only a small accent. Success/warning/error
  // and rating are muted so nothing clashes or distracts.
  static const surface = Color(0xFF14172A);
  static const surfaceMuted = Color(0xFF1A1E33);
  static const faintText = Color(0xFF6E748C);
  static const onAccent = Color(0xFF0B0D1A);
  static const success = Color(0xFF3FBF7F);
  static const warning = Color(0xFFE3B341);
  static const rating = Color(0xFFE3B341);
  static const error = Color(0xFFE93A5E);

  // ---- Adult mode palette (strict two-mode design, user 2026-11-08) ----
  // Deep crimson / ember neon on the same deep-space dark base.
  //
  // NOTE (v1.4.1): the gradient accent constants were removed with the
  // rest of the gradient chrome — buttons, pills, nav, badges, borders
  // and progress fills are all solid colors now (crimson primary,
  // modePrimary/modeSecondary for mode accents). No code reads a
  // gradient from the theme anymore.
  static const ember = Color(0xFFD96C33);
  static const crimson = Color(0xFFE93A5E);
  static const emberDeep = Color(0xFF9A4A24);
  static const crimsonDeep = Color(0xFFB02A44);
  static const adultBackground = Color(0xFF0B0710);
  static const adultPanel = Color(0xFF1A121C);

  /// Primary accent for the given mode: violet in safe, ember in
  /// adult (subtle distinction; crimson stays the action color and
  /// cyan is only a small accent — v1.10.1 calm palette).
  static Color modePrimary(bool adult) => adult ? ember : violet;

  /// Secondary accent: crimson in both modes (primary action color).
  static Color modeSecondary(bool adult) => crimson;

  /// Glow color for the given mode.
  static Color modeGlow(bool adult) => adult ? crimson : violet;

  // Title styles: solid titleText, never gradient (v1.4.1 removed the
  // gradient text/button chrome app-wide). Weights are w800/w700 so
  // titles stay readable on dark.
  static const displayLarge = TextStyle(
    fontSize: 28,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.5,
    color: titleText,
  );
  static const displayMedium = TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w800,
    letterSpacing: -0.5,
    color: titleText,
  );
  static const titleMedium = TextStyle(
    fontSize: 17,
    fontWeight: FontWeight.w700,
    color: titleText,
  );
  static const microLabel = TextStyle(
    fontSize: 11,
    fontWeight: FontWeight.w700,
    letterSpacing: 2.5,
    color: dimText,
  );

  static ThemeData theme() => themeFor(false);

  /// Theme for the given mode. Safe mode is the existing futuristic
  /// cyan/violet theme; adult mode is the crimson/ember variant on the
  /// same deep-space dark base. MaterialApp animates between the two
  /// (it wraps its theme in AnimatedTheme), so a mode switch cross-fades
  /// the Material surfaces instead of snapping.
  static ThemeData themeFor(bool adult) {
    final bg = adult ? adultBackground : background;
    final pnl = adult ? adultPanel : panel;
    final primary = crimson;
    final secondary = adult ? ember : violet;
    final tertiary = adult ? ember : cyan;
    final brandColor = crimson;
    return ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      scaffoldBackgroundColor: bg,
      colorScheme: ColorScheme.fromSeed(
        seedColor: brandColor,
        brightness: Brightness.dark,
      ).copyWith(
        primary: primary,
        secondary: secondary,
        tertiary: tertiary,
        surface: pnl,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        foregroundColor: text,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardTheme(color: pnl),
      dialogTheme: DialogTheme(
        backgroundColor: pnl,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(backgroundColor: pnl),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: pnl,
        contentTextStyle: const TextStyle(color: text),
      ),
      dividerColor: glassBorder,
      // Opaque slide transitions app-wide: the default Android zoom
      // cross-fade let the previous screen ghost through translucent
      // glass (notifications double-title / skeleton bleed).
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: CupertinoPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        },
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(color: primary),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: brandColor,
          foregroundColor: Colors.white,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: secondary),
      ),
      chipTheme: ChipThemeData(selectedColor: brandColor),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected) ? primary : null),
        trackColor: WidgetStateProperty.resolveWith((states) =>
            states.contains(WidgetState.selected)
                ? secondary.withOpacity(0.4)
                : null),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white.withOpacity(0.06),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: glassBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: secondary, width: 1.5),
        ),
        labelStyle: const TextStyle(color: dimText),
        hintStyle: const TextStyle(color: dimText),
      ),
    );
  }
}
