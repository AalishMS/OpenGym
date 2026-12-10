import 'package:flutter/material.dart';

import '../data/plan_colors.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';

/// Dresses [child] in a plan's own colour.
///
/// A plan's colour is the colour of its day. Inside this widget every accent
/// role (`accentColor`, `accentFillColor`, the washes, `onAccentColor`) is
/// solved from the plan's hue the same way the app's accent is solved from
/// its seed (`buildTheme`), so buttons, the active cell, tabs and the keypad
/// all take the plan's colour and keep their contrast. The neutrals do not
/// change.
///
/// Wrap the route, not the screen's body: a screen's own `context` sits above
/// anything its `build` returns, and the dialogs and sheets it opens capture
/// the theme from that context.
///
/// A plan with no colour ([planColor] null) keeps the app's accent. When the
/// plan's colour changes, the theme eases to the new one.
class PlanTheme extends StatelessWidget {
  /// `WorkoutPlan.planColor`: the stored colour value, or null.
  final int? planColor;
  final Widget child;

  const PlanTheme({required this.planColor, required this.child, super.key});

  static final Map<(int, Brightness), ThemeData> _themes = {};

  /// The theme a plan whose stored colour is [planColor] wears in
  /// [brightness]. Solved once per slot and brightness, then reused.
  static ThemeData themeFor(int planColor, Brightness brightness) {
    final slot = planSlotOf(planColor);
    return _themes[(slot, brightness)] ??= buildTheme(
      planSeed(slot),
      brightness,
    );
  }

  @override
  Widget build(BuildContext context) {
    final stored = planColor;
    final base = Theme.of(context);
    return AnimatedTheme(
      data: stored == null ? base : themeFor(stored, base.brightness),
      duration: AppMotion.of(context, AppMotion.standard),
      curve: AppMotion.curve,
      child: child,
    );
  }
}
