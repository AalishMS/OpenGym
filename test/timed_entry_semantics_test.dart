import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/widgets/workout/exercise_card.dart';

import 'support/hive_test_harness.dart';
import 'support/test_fonts.dart';

void main() {
  final storage = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    await storage.open();
  });
  tearDownAll(storage.close);

  testWidgets('a hold is logged in seconds, not reps', (tester) async {
    final semantics = tester.ensureSemantics();

    int? changed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ExerciseCard(
            exercise: Exercise(
              name: 'Plank',
              sets: [gym.Set(weight: 0, reps: 30)],
            ),
            exerciseIndex: 0,
            accent: ThemeData().colorScheme.primary,
            previousSets: [gym.Set(weight: 0, reps: 25)],
            onSetChanged: (_, _, _, reps) => changed = reps,
            onSetRpeChanged: (_, _, _) {},
            onAddSet: (_) {},
            onDeleteSet: (_, _) {},
            onAddNote: (_) {},
            onRename: (_) {},
            onDeleteExercise: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('Seconds'), findsOneWidget);
    expect(find.text('0 × 25 s'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Set 1 Seconds'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('4'));
    await tester.pump();
    expect(changed, 4);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    semantics.dispose();
  });
}
