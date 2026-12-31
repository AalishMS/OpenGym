import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/theme/app_theme.dart';

import 'support/test_fonts.dart';

void main() {
  setUpAll(loadTestFonts);

  Widget app(Widget child) => MaterialApp(
    theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
    home: Scaffold(body: child),
  );

  /// What Finish finds [session] set against [history].
  List<RecordEvent> recordsOf(
    WorkoutSession session,
    List<WorkoutSession> history,
  ) => const StatisticsAnalyticsService()
      .recordJudge(history)
      .recordsFor(session);

  group('workout summary', () {
    final date = DateTime(2026, 11, 5, 18);
    WorkoutSession push(String id, DateTime date, double weight) =>
        WorkoutSession(
          id: id,
          planId: 'push',
          planName: 'Push',
          date: date,
          weekNumber: 3,
          durationSeconds: 3125,
          isCompleted: true,
          exercises: [
            Exercise(
              name: 'Bench press',
              sets: [
                gym.Set(weight: weight, reps: 5),
                gym.Set(weight: weight, reps: 5),
              ],
            ),
          ],
        );

    Future<void> pumpSummary(WidgetTester tester, {bool record = true}) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(tester.view.reset);
      final pushSession = push('now', date, 105);
      final session = pushSession.copyWith(
        exercises: [
          ...pushSession.exercises,
          Exercise(name: 'Curl', sets: [gym.Set(weight: 0, reps: 10)]),
        ],
      );
      final history = [
        push('last', date.subtract(const Duration(days: 7)), 100),
        push('tuesday', date.subtract(const Duration(days: 2)), 90),
      ];
      await tester.pumpWidget(
        app(
          WorkoutSummaryScreen(
            session: session,
            history: history,
            records: record ? recordsOf(session, history) : const [],
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('leads with the record and marks a first log apart', (
      tester,
    ) async {
      await pumpSummary(tester);
      // Tuesday's Push and this one: the second workout this week.
      expect(find.textContaining('Workout 2 this week'), findsOneWidget);
      expect(find.text('105 kg × 5'), findsOneWidget);
      expect(find.text('New record'), findsOneWidget);
      expect(find.text('Up from 100 kg'), findsOneWidget);
      // A first log is a lift like any other, never a record.
      expect(find.text('Curl'), findsOneWidget);
      expect(find.text('10 reps'), findsOneWidget);
      expect(find.text('First time'), findsOneWidget);
      expect(find.text('52m'), findsOneWidget);
      expect(find.text('3 sets'), findsOneWidget);
      expect(find.text('20 reps'), findsOneWidget);
    });

    testWidgets('without a record the heaviest set leads, against the last '
        'time the plan had the lift', (tester) async {
      await pumpSummary(tester, record: false);
      expect(find.text('New record'), findsNothing);
      expect(find.text('Bench press'), findsOneWidget);
      expect(find.text('105 kg × 5'), findsOneWidget);
      expect(find.text('Heaviest set'), findsOneWidget);
      // Compared with the most recent earlier Push (90 kg), not the older one.
      expect(find.text('+15 kg vs last time'), findsOneWidget);
      expect(find.text('Up from 100 kg'), findsNothing);
    });

    testWidgets('a record on a lighter set shows that set, not the top one', (
      tester,
    ) async {
      WorkoutSession log(String id, DateTime date, double eight, int hold) =>
          push(id, date, 0).copyWith(
            exercises: [
              Exercise(
                name: 'Bench press',
                sets: [
                  gym.Set(weight: 100, reps: 5),
                  gym.Set(weight: eight, reps: 8),
                ],
              ),
              Exercise(name: 'Plank', sets: [gym.Set(weight: 0, reps: hold)]),
            ],
          );
      final history = [
        log('last', date.subtract(const Duration(days: 7)), 80, 45),
      ];
      // The longer hold is a record too, and follows the loaded lift.
      final session = log('now', date, 85, 60);
      await tester.pumpWidget(
        app(
          WorkoutSummaryScreen(
            session: session,
            history: history,
            records: recordsOf(session, history),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('85 kg × 8'), findsOneWidget);
      expect(find.text('100 kg × 5'), findsNothing);
      expect(find.text('New record'), findsOneWidget);
      expect(find.text('8-rep best, up from 80 kg'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          'Plank: 60 seconds, new record, Up from 45 s, +15 s vs last time',
        ),
        findsOneWidget,
      );
    });

    testWidgets('every other lift shows its top set and how it moved', (
      tester,
    ) async {
      // Wide enough for the columns in the square test glyphs.
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 900);
      addTearDown(tester.view.reset);
      WorkoutSession pull(String id, DateTime date, List<Exercise> lifts) =>
          WorkoutSession(
            id: id,
            planId: 'pull',
            planName: 'Pull',
            date: date,
            weekNumber: 2,
            isCompleted: true,
            exercises: lifts,
          );
      Exercise lift(String name, List<(double, int)> sets) => Exercise(
        name: name,
        sets: [
          for (final (weight, reps) in sets)
            gym.Set(weight: weight, reps: reps),
        ],
      );
      final previous = pull(
        'previous',
        date.subtract(const Duration(days: 7)),
        [
          lift('Deadlift', [(135, 5)]),
          lift('Row', [(72.5, 8)]),
          lift('Pulldown', [(60, 12), (60, 10)]),
          lift('Curl', [(20, 9)]),
          lift('Chin-up', [(0, 8)]),
          lift('Shrug', [(40, 12)]),
        ],
      );
      final session = pull('now', date, [
        // Lighter than the deadlift, so it is not the standout.
        lift('Row', [(70, 8), (70, 6)]),
        lift('Deadlift', [(140, 3), (140, 5), (120, 8)]),
        lift('Pulldown', [(55, 15), (60, 12)]),
        lift('Curl', [(20, 10)]),
        // Logged twice: one lift, its best set across both.
        lift('Chin-up', [(0, 6)]),
        lift('Chin-up', [(0, 7)]),
        lift('Shrug', [(45, 10)]),
        lift('Face pull', [(15, 15)]),
        // Nothing performed: not a lift of this workout.
        lift('Hammer curl', [(12, 0)]),
      ]);
      await tester.pumpWidget(
        app(
          WorkoutSummaryScreen(
            session: session,
            history: [previous, session],
            records: [
              RecordEvent(
                exerciseName: 'Shrug',
                session: session,
                achievements: const [
                  RecordAchievement(
                    type: RecordType.heaviestWeight,
                    value: 45,
                    previousValue: 42.5,
                    setWeight: 45,
                    setReps: 10,
                  ),
                ],
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      // The record leads, even though the deadlift is heavier.
      expect(find.text('45 kg × 10'), findsOneWidget);
      expect(find.text('Up from 42.5 kg'), findsOneWidget);
      expect(find.text('70 kg × 8'), findsOneWidget);
      expect(find.text('\u22122.5 kg'), findsOneWidget);
      expect(find.text('140 kg × 5'), findsOneWidget);
      expect(find.text('+5 kg'), findsOneWidget);
      // The same top set as last time says nothing.
      expect(find.text('60 kg × 12'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Pulldown: 60 kg for 12 reps'),
        findsOneWidget,
      );
      // The same weight: the reps decide.
      expect(find.text('+1 rep'), findsOneWidget);
      expect(find.text('Chin-up'), findsOneWidget);
      expect(find.text('7 reps'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Chin-up: 7 reps, \u22121 rep vs last time'),
        findsOneWidget,
      );
      expect(find.text('First time'), findsOneWidget);
      expect(find.text('Hammer curl'), findsNothing);
    });

    testWidgets('added weight after bodyweight training remains a record', (
      tester,
    ) async {
      final previous = WorkoutSession(
        id: 'previous',
        splitId: 'pull',
        planName: 'Pull',
        date: date.subtract(const Duration(days: 7)),
        exercises: [
          Exercise(
            name: 'Pull-up',
            exerciseId: 'pull-up-id',
            sets: [gym.Set(weight: 0, reps: 8)],
          ),
        ],
      );
      final session = previous.copyWith(
        id: 'current',
        date: date,
        exercises: [
          Exercise(
            name: 'Renamed pull-up',
            exerciseId: 'pull-up-id',
            sets: [gym.Set(weight: 10, reps: 8)],
          ),
        ],
      );
      final records = recordsOf(session, [previous]);
      expect(records.single.exerciseId, 'pull-up-id');
      await tester.pumpWidget(
        app(
          WorkoutSummaryScreen(
            session: session,
            records: records,
            history: [previous, session],
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('New record'), findsOneWidget);
      expect(find.text('Renamed pull-up'), findsOneWidget);
      expect(find.text('Up from 0 kg'), findsOneWidget);
      expect(find.text('First time'), findsNothing);
    });

    testWidgets(
      'first logs count performed exercise identities at any weight',
      (tester) async {
        final session = WorkoutSession(
          id: 'current',
          splitId: 'push',
          planName: 'Push',
          date: date,
          exercises: [
            for (final name in ['Push-up', 'Renamed push-up'])
              Exercise(
                name: name,
                exerciseId: 'push-up-id',
                sets: [gym.Set(weight: 0, reps: 10)],
              ),
            Exercise(name: 'Curl', sets: [gym.Set(weight: 20, reps: 10)]),
            Exercise(name: 'Squat', sets: [gym.Set(weight: 50, reps: 0)]),
          ],
        );
        final history = [
          session,
          session.copyWith(id: 'draft', isCompleted: false),
          session.copyWith(id: 'deleted', deletedAt: date),
          session.copyWith(id: 'other-split', splitId: 'other'),
        ];
        await tester.pumpWidget(
          app(
            WorkoutSummaryScreen(
              session: session,
              records: recordsOf(session, const []),
              history: history,
            ),
          ),
        );
        await tester.pumpAndSettle();
        // The two push-ups are one lift; the squat was never performed.
        expect(find.text('First time'), findsNWidgets(2));
        expect(find.text('Push-up'), findsOneWidget);
        expect(find.text('Renamed push-up'), findsNothing);
        expect(find.text('Squat'), findsNothing);
        // The loaded curl leads over the bodyweight push-ups.
        expect(find.text('Heaviest set'), findsOneWidget);
        expect(find.text('20 kg × 10'), findsOneWidget);
        expect(find.text('New record'), findsNothing);
      },
    );
  });
}
