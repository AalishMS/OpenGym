import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/workout_dialogs.dart';

void main() {
  Widget host(Widget child) => MaterialApp(
    theme: buildTheme(const Color(0xFF7C5CFF), Brightness.dark),
    home: Scaffold(body: child),
  );

  testWidgets('edit set sheet saves drafts, cancels, validates and deletes', (
    tester,
  ) async {
    final original = gym.Set(weight: 60, reps: 8, rpe: 7, note: 'Original');
    gym.Set? saved;
    var deleted = false;
    await tester.pumpWidget(
      host(
        Builder(
          builder:
              (context) => TextButton(
                onPressed:
                    () => WorkoutDialogs.showEditSetDialog(
                      context,
                      set: original,
                      onSave: (value) => saved = value,
                      onDelete: () => deleted = true,
                    ),
                child: const Text('Open'),
              ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tap('Open');
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Prev'), findsNothing);
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();
    await tap('9');
    await tap('0');
    await tap('Next');
    await tap('0');
    await tap('Done');
    await tap('Save');
    expect(saved, isNull);
    expect(
      find.text('Enter a valid weight and at least one rep.'),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('Set 1 Reps'));
    await tester.pumpAndSettle();
    await tap('6');
    await tap('Done');
    await tester.tap(find.bySemanticsLabel('RPE 8'));
    await tester.enterText(find.byType(TextField), 'Controlled tempo');
    await tap('Save');
    expect(saved!.weight, 90);
    expect(saved!.reps, 6);
    expect(saved!.rpe, 8);
    expect(saved!.note, 'Controlled tempo');
    expect(original.weight, 60);
    saved = null;
    await tap('Open');
    await tester.enterText(find.byType(TextField), 'Discard me');
    await tap('Cancel');
    expect(saved, isNull);
    expect(original.note, 'Original');
    await tap('Open');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(deleted, isTrue);
    expect(find.text('Edit set'), findsNothing);
  });

  testWidgets('an exercise note survives a tap outside and Back, not Cancel', (
    tester,
  ) async {
    String? note = 'Seat 4';
    var saves = 0;
    await tester.pumpWidget(
      host(
        Builder(
          builder:
              (context) => TextButton(
                onPressed:
                    () => WorkoutDialogs.showExerciseNoteSheet(
                      context,
                      exerciseName: 'Leg Press',
                      currentNote: note,
                      onSave: (value) {
                        note = value;
                        saves++;
                      },
                    ),
                child: const Text('Open'),
              ),
        ),
      ),
    );
    Future<void> open(String? typed) async {
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      if (typed != null) await tester.enterText(find.byType(TextField), typed);
    }

    Future<void> tapOutside() async {
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
    }

    await open('Seat 5');
    await tapOutside();
    expect(note, 'Seat 5');
    await open('Seat 6');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(note, 'Seat 6');
    await open('Seat 7');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(note, 'Seat 6');
    // Only looking at a note writes nothing.
    saves = 0;
    await open(null);
    await tapOutside();
    expect(saves, 0);
    await open('');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(note, isNull);
  });
}
