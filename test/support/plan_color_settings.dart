import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:provider/provider.dart';

/// Settings with *Plan colors in workouts* on, whatever is stored. It is off
/// by default, and off where no `SettingsProvider` is in scope.
class PlanColorSettings extends SettingsProvider {
  @override
  bool get planColorsInWorkouts => true;
}

/// [child] as someone who turned *Plan colors in workouts* on sees it: each
/// `PlanTheme` under it wears its plan's colour. The settings load from
/// SharedPreferences like any other, so mock those first
/// (`SharedPreferences.setMockInitialValues`).
Widget wearingPlanColors(Widget child) =>
    ChangeNotifierProvider<SettingsProvider>(
      create: (_) => PlanColorSettings(),
      child: child,
    );

/// Pumps [widget] under [wearingPlanColors].
Future<void> pumpWearingPlanColors(WidgetTester tester, Widget widget) =>
    tester.pumpWidget(wearingPlanColors(widget));
