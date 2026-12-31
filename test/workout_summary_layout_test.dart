import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/theme/app_theme.dart';

import 'support/test_fonts.dart';

void main() {
  setUpAll(loadBundledFonts);

  Future<void> openSummary(WidgetTester tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 800);
    final session = WorkoutSession(
      id: 'current',
      planId: 'legs',
      planName: 'Legs and shoulders',
      date: DateTime(2026, 11, 5),
      weekNumber: 3,
      durationSeconds: 13740,
      isCompleted: true,
      exercises: [
        Exercise(
          name: 'Leg press',
          sets: List.generate(10, (_) => gym.Set(weight: 20, reps: 8)),
        ),
        Exercise(name: 'Lateral raise', sets: [gym.Set(weight: 10, reps: 10)]),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF41B9B9), Brightness.dark),
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: const TextScaler.linear(2),
                padding: const EdgeInsets.only(top: 32, bottom: 24),
              ),
              child: child!,
            ),
        home: WorkoutSummaryScreen(
          session: session,
          history: [
            session.copyWith(
              id: 'previous',
              date: session.date.subtract(const Duration(days: 7)),
              exercises: [session.exercises.first],
            ),
          ],
          records: [
            RecordEvent(
              exerciseName: 'Leg press',
              session: session,
              achievements: const [
                RecordAchievement(
                  type: RecordType.heaviestWeight,
                  value: 160,
                  previousValue: 150,
                  setWeight: 160,
                  setReps: 8,
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('large text remains readable and can scroll on a small screen', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    await openSummary(tester);
    await tester.ensureVisible(find.text('Up from 150 kg'));
    await tester.pumpAndSettle();
    expect(find.text('Up from 150 kg').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('10 kg × 10'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
