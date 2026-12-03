import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/screens/workout_screen.dart';

import 'support/accessibility_harness.dart';
import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';

/// flutter_test's accessibility guidelines on the busiest screens, in both
/// themes.
void main() {
  final harness = HiveTestHarness();
  setUpAll(a11ySetUpAll);
  setUp(harness.open);

  // Each state is a screen as someone would meet it while logging: the log at
  // rest, with the keypad up, and with the clock running (Finish showing).
  final screens = <String, Future<void> Function(WidgetTester, dynamic)>{
    'workout': (tester, plan) async {},
    'workout with the keypad open': (tester, plan) async {
      final cell = find.bySemanticsLabel('Set 1 Kg').first;
      await tester.ensureVisible(cell);
      await tester.pump();
      await tester.tap(cell);
      await pumpWithStorage(tester);
    },
    'workout with the clock running': (tester, plan) async {
      await tester.tap(find.bySemanticsLabel('Start workout'));
      await pumpWithStorage(tester);
    },
    'home': (tester, plan) async {},
    'history': (tester, plan) async {},
    'stats': (tester, plan) async {},
  };
  Widget screenFor(String name, dynamic plan) => switch (name) {
    'home' => const HomeScreen(),
    'history' => const HistoryScreen(),
    'stats' => const StatsScreen(),
    _ => WorkoutScreen(plan: plan, planIndex: 0),
  };

  for (final brightness in Brightness.values) {
    for (final entry in screens.entries) {
      a11yTest(harness, '${entry.key} meets guidelines in $brightness', (
        tester,
      ) async {
        final plan = await seedAccessibilityData(tester, harness);
        await pumpAccessibleScreen(
          tester,
          screenFor(entry.key, plan),
          brightness: brightness,
        );
        final semantics = tester.ensureSemantics();
        await tester.pump();
        await entry.value(tester, plan);
        // Every guideline is checked even when an earlier one fails, so one
        // run lists everything wrong with a screen.
        final failures = <String>[];
        for (final guideline
            in {
              'android tap target': androidTapTargetGuideline,
              'iOS tap target': iOSTapTargetGuideline,
              'labeled tap target': labeledTapTargetGuideline,
              'text contrast': textContrastGuideline,
            }.entries) {
          final result = await guideline.value.evaluate(tester);
          if (!result.passed) {
            failures.add('${guideline.key}: ${result.reason}');
          }
        }
        expect(failures, isEmpty);
        semantics.dispose();
      });
    }
  }
}
