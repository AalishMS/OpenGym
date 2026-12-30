import 'package:flutter/material.dart';

import '../data/plan_colors.dart';
import '../providers/settings_provider.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';

/// Dresses [child] in a plan's own colour, when *Plan colors in workouts* is
/// on in Settings (`SettingsProvider.planColorsInWorkouts`; off by default).
///
/// A plan's colour is then the colour of its day. Inside this widget every
/// accent role (`accentColor`, `accentFillColor`, the washes, `onAccentColor`) is
/// solved from the plan's hue the same way the app's accent is solved from
/// its seed (`buildTheme`), so buttons, the active cell, tabs and the keypad
/// all take the plan's colour and keep their contrast. The neutrals do not
/// change.
///
/// Wrap the route, not the screen's body: a screen's own `context` sits above
/// anything its `build` returns, and the dialogs and sheets it opens capture
/// the theme from that context.
///
/// A plan with no colour ([planColor] null) keeps the app's accent, and so
/// does every plan while the setting is off. When the
/// plan's colour changes, the theme eases to the new one, unless [eases] is
/// false: easing rebuilds everything under it that reads the theme on every
/// frame, which a whole screen can't afford while something else moves.
///
/// Nested inside another plan's theme (the workout pager dresses its header
/// in the current plan's colour and each plan's log in its own), it still
/// solves from the app's theme, never from the plan theme around it, and
/// doesn't rebuild while that one eases.
class PlanTheme extends StatelessWidget {
  /// `WorkoutPlan.planColor`: the stored colour value, or null.
  final int? planColor;
  final bool eases;
  final Widget child;

  const PlanTheme({
    required this.planColor,
    required this.child,
    this.eases = true,
    super.key,
  });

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
    final stored = SettingsProvider.planColorsOf(context) ? planColor : null;
    return _UnderAppTheme(
      builder:
          (context, base) => AnimatedTheme(
            data: stored == null ? base : themeFor(stored, base.brightness),
            duration:
                eases
                    ? AppMotion.of(context, AppMotion.standard)
                    : Duration.zero,
            curve: AppMotion.curve,
            child: child,
          ),
    );
  }
}

/// A plan's colour for something that moves between plans with the finger:
/// the accented parts of the workout pager's header, which are the current
/// plan's colour at rest and blend toward a neighbour's as the pages are
/// carried to it.
///
/// [offset] is how far the pages have been carried, in pages, positive
/// toward the next plan. A side with no plan to go to ([previous] or [next]
/// null) keeps the current colour. Everything under it that reads the theme
/// rebuilds on every frame of the move, so wrap the few things that carry
/// the accent (a button, a mark), never a screen.
class CarriedPlanTheme extends StatelessWidget {
  /// The current plan's stored colour, or null for the app's accent.
  final int? planColor;

  /// The plans a page away each side, where there is one.
  final PlanColor? previous;
  final PlanColor? next;
  final Animation<double> offset;
  final Widget child;

  const CarriedPlanTheme({
    required this.planColor,
    required this.previous,
    required this.next,
    required this.offset,
    required this.child,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final wearsPlans = SettingsProvider.planColorsOf(context);
    return _UnderAppTheme(
      builder: (context, base) {
        ThemeData themeOf(int? stored) =>
            stored == null || !wearsPlans
                ? base
                : PlanTheme.themeFor(stored, base.brightness);
        final current = themeOf(planColor);
        final before = previous == null ? null : themeOf(previous!.stored);
        final after = next == null ? null : themeOf(next!.stored);
        return AnimatedBuilder(
          animation: offset,
          child: child,
          builder: (context, child) {
            final carried = offset.value;
            final toward = carried > 0 ? after : (carried < 0 ? before : null);
            return Theme(
              data:
                  toward == null || identical(toward, current)
                      ? current
                      : _blend(current, toward, carried.abs().clamp(0.0, 1.0)),
              child: child!,
            );
          },
        );
      },
    );
  }
}

/// The last blend made: several parts of one header ask for the same one on
/// the same frame.
(ThemeData, ThemeData, double, ThemeData)? _lastBlend;

ThemeData _blend(ThemeData from, ThemeData to, double t) {
  final last = _lastBlend;
  if (last != null &&
      identical(last.$1, from) &&
      identical(last.$2, to) &&
      last.$3 == t) {
    return last.$4;
  }
  final blend = ThemeData.lerp(from, to, t);
  _lastBlend = (from, to, t, blend);
  return blend;
}

/// A neighbouring plan's stored colour, null inside for the app's accent,
/// so that "no plan there" and "a plan with no colour" stay apart.
class PlanColor {
  final int? stored;

  const PlanColor(this.stored);
}

/// Builds a plan's theme from the app's theme, and records that theme for
/// any plan theme nested inside to solve from.
class _UnderAppTheme extends StatelessWidget {
  final Widget Function(BuildContext context, ThemeData base) builder;

  const _UnderAppTheme({required this.builder});

  /// The app's theme as it was built, before [Theme.of] fills its text styles
  /// in for the language. The plans' themes are unfilled too (`buildTheme`),
  /// and a filled theme can't be blended with an unfilled one:
  /// [TextStyle.lerp] asserts. Whatever reads the theme fills it in.
  static ThemeData _appThemeOf(BuildContext context) {
    // Rebuilds this when the app's theme changes, which the lookup doesn't.
    final filled = Theme.of(context);
    return context.findAncestorWidgetOfExactType<Theme>()?.data ?? filled;
  }

  @override
  Widget build(BuildContext context) {
    final outer =
        context.dependOnInheritedWidgetOfExactType<_AppThemeUnderPlans>();
    final base = outer?.theme ?? _appThemeOf(context);
    final themed = builder(context, base);
    return outer != null
        ? themed
        : _AppThemeUnderPlans(theme: base, child: themed);
  }
}

/// The app's theme as the outermost [PlanTheme] found it, for any plan theme
/// nested inside it to solve from.
class _AppThemeUnderPlans extends InheritedWidget {
  final ThemeData theme;

  const _AppThemeUnderPlans({required this.theme, required super.child});

  @override
  bool updateShouldNotify(_AppThemeUnderPlans oldWidget) =>
      theme != oldWidget.theme;
}
