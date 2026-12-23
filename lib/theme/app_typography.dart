import 'package:flutter/material.dart';

/// Type size scale (logical pixels).
///
/// One source of truth for how big text is. There is one step per text-theme
/// role, named after the role and holding the size [AppTypography.textTheme]
/// gives it, plus [readout] and [readoutLarge] above the text theme for the
/// few headline readouts. Outside `lib/theme/`, a size comes from a
/// text-theme role or from one of these tokens, never a number literal; a
/// source scan in `test/theme_typography_test.dart` enforces it. Where two
/// roles share a size, use the one that matches the neighbouring text: a
/// label beside labels, body beside body.
class AppFontSize {
  AppFontSize._();

  static const double labelSmall = 11;
  static const double labelMedium = 12;
  static const double bodySmall = 12;
  static const double titleSmall = 13;
  static const double labelLarge = 14;
  static const double bodyMedium = 14;
  static const double titleMedium = 15;
  static const double bodyLarge = 16;
  static const double titleLarge = 17;
  static const double headlineSmall = 18;
  static const double headlineMedium = 20;
  static const double headlineLarge = 22;
  static const double displaySmall = 24;
  static const double displayMedium = 28;
  static const double displayLarge = 32;

  /// A headline readout on Stats: the selected week's or lift's value.
  static const double readout = 40;

  /// The largest readout: the workout summary's volume.
  static const double readoutLarge = 52;
}

/// The bundled typefaces, as pubspec.yaml declares them.
abstract final class AppFontFamily {
  static const String manrope = 'Manrope';
  static const String jetBrainsMono = 'JetBrainsMono';
}

/// Central type roles for OpenGym.
///
/// Manrope carries the interface. Numbers that sit in columns, change in place
/// or get compared at a glance (Stats figures, chart axes, record rows, the
/// app version) use [figures]: the same Manrope with tabular figures, so every
/// digit takes the same width without switching typeface. A figure read on
/// its own, above or beside its label, uses [headlineFigures] instead, with
/// proportional digits. JetBrains Mono is
/// kept out of the theme-wide text styles and is only requested through
/// [trainingData] for the remaining compact training data.
class AppTypography {
  AppTypography._();

  static TextTheme textTheme(Color primary, Color secondary) {
    final base = TextTheme(
      displayLarge: TextStyle(
        fontSize: AppFontSize.displayLarge,
        height: 1.15,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      displayMedium: TextStyle(
        fontSize: AppFontSize.displayMedium,
        height: 1.2,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      displaySmall: TextStyle(
        fontSize: AppFontSize.displaySmall,
        height: 1.2,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      headlineLarge: TextStyle(
        fontSize: AppFontSize.headlineLarge,
        height: 1.25,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      headlineMedium: TextStyle(
        fontSize: AppFontSize.headlineMedium,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      headlineSmall: TextStyle(
        fontSize: AppFontSize.headlineSmall,
        height: 1.3,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      titleLarge: TextStyle(
        fontSize: AppFontSize.titleLarge,
        height: 1.35,
        fontWeight: FontWeight.w700,
        color: primary,
      ),
      titleMedium: TextStyle(
        fontSize: AppFontSize.titleMedium,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: primary,
      ),
      titleSmall: TextStyle(
        fontSize: AppFontSize.titleSmall,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: primary,
      ),
      bodyLarge: TextStyle(
        fontSize: AppFontSize.bodyLarge,
        height: 1.5,
        color: primary,
      ),
      bodyMedium: TextStyle(
        fontSize: AppFontSize.bodyMedium,
        height: 1.5,
        color: primary,
      ),
      bodySmall: TextStyle(
        fontSize: AppFontSize.bodySmall,
        height: 1.45,
        color: secondary,
      ),
      labelLarge: TextStyle(
        fontSize: AppFontSize.labelLarge,
        height: 1.25,
        fontWeight: FontWeight.w600,
        color: primary,
      ),
      labelMedium: TextStyle(
        fontSize: AppFontSize.labelMedium,
        height: 1.25,
        fontWeight: FontWeight.w600,
        color: primary,
      ),
      labelSmall: TextStyle(
        fontSize: AppFontSize.labelSmall,
        height: 1.25,
        color: secondary,
      ),
    );
    TextStyle? manrope(TextStyle? style) =>
        style?.copyWith(fontFamily: AppFontFamily.manrope);
    return TextTheme(
      displayLarge: manrope(base.displayLarge),
      displayMedium: manrope(base.displayMedium),
      displaySmall: manrope(base.displaySmall),
      headlineLarge: manrope(base.headlineLarge),
      headlineMedium: manrope(base.headlineMedium),
      headlineSmall: manrope(base.headlineSmall),
      titleLarge: manrope(base.titleLarge),
      titleMedium: manrope(base.titleMedium),
      titleSmall: manrope(base.titleSmall),
      bodyLarge: manrope(base.bodyLarge),
      bodyMedium: manrope(base.bodyMedium),
      bodySmall: manrope(base.bodySmall),
      labelLarge: manrope(base.labelLarge),
      labelMedium: manrope(base.labelMedium),
      labelSmall: manrope(base.labelSmall),
    );
  }

  static TextStyle trainingData({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return TextStyle(
      fontFamily: AppFontFamily.jetBrainsMono,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
    );
  }

  /// Manrope with tabular figures, for numbers that must line up or hold their
  /// width as they change. Same signature as [trainingData], so a call site
  /// can swap one for the other.
  static TextStyle figures({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return TextStyle(
      fontFamily: AppFontFamily.manrope,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
  }

  /// Manrope with proportional figures, for a figure read on its own: a
  /// readout with its own label, from about 20px up (Stats' headline and its
  /// rows of totals, the workout summary). Tabular digits all take the width
  /// of the widest, so at that size a `1` stands apart in its own side
  /// bearings (`153 kg` reads `1 53 kg`) and a comma opens a gap. Same
  /// signature as [figures]; columns, axes, tables, entry fields, counters
  /// that change in place and small figures stay on [figures].
  static TextStyle headlineFigures({
    double? fontSize,
    FontWeight? fontWeight,
    Color? color,
    double? letterSpacing,
    double? height,
  }) {
    return TextStyle(
      fontFamily: AppFontFamily.manrope,
      fontSize: fontSize,
      fontWeight: fontWeight,
      color: color,
      letterSpacing: letterSpacing,
      height: height,
      fontFeatures: const [FontFeature.proportionalFigures()],
    );
  }
}
