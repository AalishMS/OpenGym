import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';
import 'package:gymapp/widgets/workout/training_boundary_sheet.dart';

import 'support/accessibility_harness.dart';
import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';

/// The busiest screens at the large text sizes people set on their phones,
/// on a small phone and a common one. Test glyphs are square and wider than
/// Manrope's, so passing here is the harder case.
void main() {
  final harness = HiveTestHarness();
  setUpAll(a11ySetUpAll);
  setUp(harness.open);

  final states = <String, Future<void> Function(WidgetTester)>{
    'workout': (tester) async {},
    'workout with the keypad open': (tester) async {
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
      await pumpWithStorage(tester);
    },
    'workout with the clock running': (tester) async {
      await tester.tap(find.bySemanticsLabel('Start workout'));
      await pumpWithStorage(tester);
    },
    'home': (tester) async {},
    'history': (tester) async {},
    'stats': (tester) async {},
  };
  Widget screenFor(String name, dynamic plan) => switch (name) {
    'home' => const HomeScreen(),
    'history' => const HistoryScreen(),
    'stats' => const StatsScreen(),
    _ => WorkoutScreen(plan: plan, planIndex: 0),
  };

  for (final size in kA11ySizes) {
    for (final scale in kA11yScales) {
      for (final entry in states.entries) {
        a11yTest(
          harness,
          '${entry.key} lays out at ${size.width.toInt()}x${size.height.toInt()}'
          ' and ${scale}x text',
          (tester) async {
            final semantics = tester.ensureSemantics();
            final plan = await seedAccessibilityData(tester, harness);
            await pumpAccessibleScreen(
              tester,
              screenFor(entry.key, plan),
              size: size,
              scale: scale,
            );
            await entry.value(tester);
            expect(tester.takeException(), isNull);

            // Figures in the set table and keypad stay whole: nothing there
            // may be cut to an ellipsis.
            for (final table in find.byType(SetEntryTable).evaluate()) {
              void visit(RenderObject object) {
                if (object is RenderParagraph) {
                  expect(
                    object.didExceedMaxLines,
                    isFalse,
                    reason: '"${object.text.toPlainText()}" is cut off',
                  );
                }
                object.visitChildren(visit);
              }

              visit(table.renderObject!);
            }
            semantics.dispose();
          },
        );
      }
    }
  }

  // The notice that follows a logged workout keeps its message readable when
  // large text leaves no room beside its action.
  for (final size in kA11ySizes) {
    for (final scale in kA11yScales) {
      testWidgets(
        'progress notice wraps at ${size.width.toInt()}px and ${scale}x text',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = size;
          addTearDown(tester.view.reset);
          for (final isError in [false, true]) {
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
                builder:
                    (context, child) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: child!,
                    ),
                home: Scaffold(
                  body: Column(
                    children: [
                      TrainingProgressNotice(
                        icon: Icons.flag,
                        isError: isError,
                        message:
                            isError
                                ? "Progress didn't load."
                                : 'Block complete.',
                        actionLabel: isError ? 'Try again' : 'Choose next week',
                        onAction: () {},
                      ),
                    ],
                  ),
                ),
              ),
            );
            expect(tester.takeException(), isNull);
            // The message keeps a readable width instead of one letter a line.
            final width = tester.getSize(find.textContaining('.')).width;
            expect(width, greaterThan(size.width / 3));
          }
        },
      );
    }
  }

  // The widest rows the table can show: heavy weights, triple-digit reps,
  // effort, a record and a beaten previous set, in the logger's layout and in
  // the details layout the editors use.
  for (final size in kA11ySizes) {
    for (final scale in kA11yScales) {
      for (final continuous in [true, false]) {
        testWidgets(
          'wide set rows stay whole at ${size.width.toInt()}px and ${scale}x'
          ' text (${continuous ? 'log' : 'details'})',
          (tester) async {
            final semantics = tester.ensureSemantics();
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = size;
            addTearDown(tester.view.reset);
            await tester.pumpWidget(
              MaterialApp(
                theme: buildTheme(const Color(0xFF00A8FF), Brightness.light),
                builder:
                    (context, child) => MediaQuery(
                      data: MediaQuery.of(
                        context,
                      ).copyWith(textScaler: TextScaler.linear(scale)),
                      child: child!,
                    ),
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: SetEntryTable(
                      continuousLog: continuous,
                      weightUnit: 'lbs',
                      sets: const [
                        SetEntry(
                          weight: 227.5,
                          reps: 120,
                          rpe: 10,
                          previous: '1000.5 × 100',
                          record: true,
                          beatsPrevious: true,
                        ),
                        SetEntry(weight: 45, reps: 8, previous: '45 × 7'),
                      ],
                      onChanged: (_, _, _) {},
                      onRpeChanged: (_, _) {},
                      onDelete: (_) {},
                      onDetails: continuous ? null : (_) {},
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await tester.tap(find.bySemanticsLabel('Set 1 Lbs'));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
            semantics.dispose();
          },
        );
      }
    }
  }
}
