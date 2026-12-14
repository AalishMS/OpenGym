import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/load_mode.dart';
import 'package:gymapp/services/load_progression.dart';
import 'package:gymapp/widgets/plan_exercise_options.dart';
import 'package:gymapp/widgets/workout/workout_day_actions.dart';
import 'package:gymapp/widgets/workout/workout_dialogs.dart';

import '../support/sheet_preview.dart';

/// Renders the exercise options and the workout's day sheets. Run with
/// `--dart-define=SHEETS_PREVIEW=true` to write PNGs to build/previews/sheets.
void main() {
  for (final brightness in Brightness.values) {
    final mode = brightness.name;
    testWidgets('plan options, double progression ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'options_double',
        brightness: brightness,
        open:
            (context) => showPlanExerciseOptions(
              context,
              exerciseName: 'Incline Dumbbell Press',
              initial: const PlanExerciseOptions(
                rule: ProgressionRule(
                  model: ProgressionModel.doubleProgression,
                  repsMin: 8,
                  repsMax: 12,
                ),
                loadMode: LoadMode.weight,
                pairedWithNext: false,
              ),
              canPair: true,
              timed: false,
              unit: 'kg',
            ),
      );
    });
    for (final figure in ['repsMax', 'step']) {
      testWidgets('plan options tunes $figure ($mode)', (tester) async {
        await previewSurface(
          tester,
          name: 'options_tune_$figure',
          brightness: brightness,
          open:
              (context) => showPlanExerciseOptions(
                context,
                exerciseName: 'Incline Dumbbell Press',
                initial: const PlanExerciseOptions(
                  rule: ProgressionRule(
                    model: ProgressionModel.doubleProgression,
                    repsMin: 8,
                    repsMax: 12,
                  ),
                  loadMode: LoadMode.added,
                  pairedWithNext: true,
                ),
                canPair: true,
                timed: false,
                unit: figure == 'step' ? 'lbs' : 'kg',
              ),
          interact: () async {
            await tester.tap(find.byKey(ValueKey('exercise-option-$figure')));
            await tester.pump();
            await tester.tap(
              find.bySemanticsLabel(
                figure == 'step' ? 'Bigger step' : 'More maximum reps',
              ),
            );
          },
        );
      });
    }
    testWidgets('plan options model menu ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'options_menu',
        brightness: brightness,
        open:
            (context) => showPlanExerciseOptions(
              context,
              exerciseName: 'Incline Dumbbell Press',
              initial: const PlanExerciseOptions(
                rule: ProgressionRule(model: ProgressionModel.topSet),
                loadMode: LoadMode.weight,
                pairedWithNext: false,
              ),
              canPair: true,
              timed: false,
              unit: 'kg',
            ),
        interact: () async {
          await tester.tap(find.byKey(const ValueKey('progression-model')));
        },
      );
    });
    testWidgets('plan options, timed ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'options_timed',
        brightness: brightness,
        open:
            (context) => showPlanExerciseOptions(
              context,
              exerciseName: 'Plank',
              initial: const PlanExerciseOptions(
                rule: ProgressionRule(model: ProgressionModel.linear),
                loadMode: LoadMode.weight,
                pairedWithNext: false,
              ),
              canPair: false,
              timed: true,
              unit: 'kg',
            ),
      );
    });
    testWidgets('plan options, large text ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'options_large',
        brightness: brightness,
        textScale: 1.6,
        open:
            (context) => showPlanExerciseOptions(
              context,
              exerciseName: 'Pull-up',
              initial: const PlanExerciseOptions(
                rule: ProgressionRule(
                  model: ProgressionModel.doubleProgression,
                ),
                loadMode: LoadMode.assisted,
                pairedWithNext: true,
              ),
              canPair: true,
              timed: false,
              unit: 'kg',
            ),
      );
    });
    testWidgets('load type ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'load_type',
        brightness: brightness,
        open:
            (context) => showLoadTypeSheet(
              context,
              name: 'Pull-up',
              current: LoadMode.added,
            ),
      );
    });
    testWidgets('swap with alternatives ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'swap_options',
        brightness: brightness,
        open:
            (context) => showSwapTodaySheet(
              context,
              name: 'Barbell Bench Press',
              options: const [
                (name: 'Dumbbell Bench Press', exerciseId: 'a'),
                (name: 'Machine Chest Press', exerciseId: 'b'),
                (name: 'Push-up', exerciseId: 'c'),
              ],
            ),
      );
    });
    testWidgets('swap without alternatives ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'swap_none',
        brightness: brightness,
        open:
            (context) => showSwapTodaySheet(
              context,
              name: 'Barbell Bench Press',
              options: const [],
            ),
      );
    });
    testWidgets('finish dialog ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'finish_mixed',
        brightness: brightness,
        open:
            (context) => showFinishDialog(
              context,
              duration: '48:12',
              performed: 14,
              all: 18,
              mixed: true,
              later: const ['Lateral Raise'],
            ),
      );
    });
    testWidgets('week actions ($mode)', (tester) async {
      await previewSurface(
        tester,
        name: 'week_actions',
        brightness: brightness,
        open:
            (context) => WorkoutDialogs.showWeekActions(
              context,
              week: 3,
              blockName: 'Strength',
              onRepeat: () {},
              onDelete: () {},
            ),
      );
    });
  }

  testWidgets('the options sheet names each model\'s parameters', (
    tester,
  ) async {
    PlanExerciseOptions? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder:
              (context) => TextButton(
                onPressed: () async {
                  result = await showPlanExerciseOptions(
                    context,
                    exerciseName: 'Chin-up',
                    initial: const PlanExerciseOptions(
                      rule: ProgressionRule(model: ProgressionModel.topSet),
                      loadMode: LoadMode.assisted,
                      pairedWithNext: false,
                    ),
                    canPair: false,
                    timed: false,
                    unit: 'kg',
                  );
                },
                child: const Text('open'),
              ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Back-off'), findsOneWidget);
    expect(find.text('10%'), findsOneWidget);
    expect(find.text('Step'), findsOneWidget);
    expect(find.text('Enter the assistance'), findsOneWidget);
    expect(find.text('Superset with next'), findsNothing);
    // The model's dropdown is one control a screen reader can open.
    final semantics = tester.ensureSemantics();
    tester.semantics.tap(find.semantics.byLabel(RegExp('^Progression')));
    await tester.pumpAndSettle();
    expect(find.text('Repeat last time'), findsOneWidget);
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    // A figure opens its tuner in place of the actions, and back closes it.
    await tester.tap(find.bySemanticsLabel('Back-off, 10%'));
    await tester.pumpAndSettle();
    expect(find.text('+1%'), findsOneWidget);
    expect(find.text('Done'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('+1%'), findsNothing);
    expect(find.text('Done'), findsOneWidget);
    semantics.dispose();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(result?.loadMode, LoadMode.assisted);
    expect(result?.rule.model, ProgressionModel.topSet);
  });
}
