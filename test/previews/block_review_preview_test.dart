import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/widgets/workout/block_program_sheets.dart';
import 'package:gymapp/widgets/workout/block_review_sheet.dart';

import '../support/sheet_preview.dart';

/// Renders the block program and review sheets with realistic data. Run with
/// `--dart-define=SHEETS_PREVIEW=true` to write PNGs to build/previews/sheets.
void main() {
  TrainingBlock block(String id, String name, int position) => TrainingBlock(
    id: id,
    splitId: 's',
    name: name,
    position: position,
    createdAt: DateTime(2026, 10),
  );
  final strength = block('b', 'Strength', 1);
  final hypertrophy = block('a', 'Hypertrophy', 0);

  WorkoutSession log(double bench) => WorkoutSession(
    planId: 'p',
    planName: 'Upper A',
    date: DateTime(2026, 11),
    exercises: [
      Exercise(
        name: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        sets: [gym.Set(weight: bench, reps: 5)],
      ),
      Exercise(
        name: 'Barbell Row',
        exerciseId: 'builtin:barbell-row',
        sets: [gym.Set(weight: 70, reps: 6)],
      ),
      Exercise(name: 'Dips', sets: [gym.Set(weight: 0, reps: 0)]),
    ],
  );
  final bench = ExerciseCatalog.identity('Bench Press', 'builtin:bench-press');
  final row = ExerciseCatalog.identity('Barbell Row', 'builtin:barbell-row');
  ReviewWeek before(int n, int sets, double volume) => ReviewWeek(
    number: n,
    session: log(70),
    sets: sets,
    volume: volume,
    bests: {bench: 80, row: 80},
  );
  final program = BlockProgram.buildAndDeload(5);
  final weeks = [
    ReviewWeek(
      number: 1,
      program: program.week(1),
      session: log(75),
      sets: 17,
      volume: 6300,
      bests: {bench: 86, row: 80},
      equivalent: before(1, 17, 7700),
    ),
    ReviewWeek(
      number: 2,
      program: program.week(2),
      session: log(77.5),
      sets: 17,
      volume: 6300,
      bests: {bench: 88, row: 82},
      equivalent: before(2, 17, 7900),
    ),
    ReviewWeek(
      number: 3,
      program: program.week(3),
      equivalent: before(3, 17, 8300),
    ),
    ReviewWeek(
      number: 4,
      program: program.week(4),
      equivalent: before(4, 12, 4700),
    ),
    ReviewWeek(number: 5, program: program.week(5)),
  ];

  for (final brightness in Brightness.values) {
    testWidgets('block review renders (${brightness.name})', (tester) async {
      await previewSurface(
        tester,
        name: 'block_review',
        brightness: brightness,
        size: const Size(390, 1000),
        open:
            (context) => showBlockReview(
              context,
              block: strength,
              compared: hypertrophy,
              weeks: weeks,
              unit: 'kg',
              planName: 'Upper A',
            ),
      );
    });

    testWidgets('block program renders (${brightness.name})', (tester) async {
      await previewSurface(
        tester,
        name: 'block_program',
        brightness: brightness,
        size: const Size(390, 900),
        open:
            (context) => showBlockProgramEditor(
              context,
              block: strength,
              weekCount: 5,
              initial: program,
              planName: 'Upper A',
              openWeek: 3,
            ),
      );
    });

    testWidgets('block program at large text (${brightness.name})', (
      tester,
    ) async {
      await previewSurface(
        tester,
        name: 'block_program_large',
        brightness: brightness,
        size: const Size(360, 800),
        textScale: 1.3,
        open:
            (context) => showBlockProgramEditor(
              context,
              block: strength,
              weekCount: 5,
              initial: program,
              planName: 'Upper A',
              openWeek: 3,
            ),
        interact: () async {
          await tester.tap(find.byKey(const ValueKey('program-week-4-sets')));
          await tester.pump();
        },
      );
    });

    for (final column in ['load', 'focus']) {
      testWidgets('block program tunes $column (${brightness.name})', (
        tester,
      ) async {
        await previewSurface(
          tester,
          name: 'block_program_$column',
          brightness: brightness,
          size: const Size(390, 900),
          open:
              (context) => showBlockProgramEditor(
                context,
                block: strength,
                weekCount: 5,
                initial: program,
                planName: 'Upper A',
                openWeek: 3,
              ),
          interact: () async {
            await tester.tap(
              find.byKey(
                ValueKey('program-week-${column == 'load' ? 3 : 5}-$column'),
              ),
            );
            await tester.pump();
            if (column == 'load') {
              await tester.tap(find.bySemanticsLabel('More load'));
            }
          },
        );
      });
    }

    testWidgets('repeat block renders (${brightness.name})', (tester) async {
      await previewSurface(
        tester,
        name: 'block_repeat',
        brightness: brightness,
        open:
            (context) =>
                showRepeatBlockDialog(context, block: strength, weekCount: 5),
      );
    });
  }
}
