import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/statistics_format.dart';
import 'package:gymapp/widgets/statistics/statistics_widgets.dart';
import 'package:provider/provider.dart';

class _Sessions extends WorkoutSessionProvider {
  List<WorkoutSession> data;
  _Sessions(this.data);
  @override
  void loadSessions() {}
  @override
  List<WorkoutSession> get sessions => data;
  void add(WorkoutSession session) {
    data = [...data, session];
    notifyListeners();
  }
}

void main() {
  const analytics = StatisticsAnalyticsService();
  final now = DateTime(2026, 9, 5);
  WorkoutSession session(
    String id,
    DateTime date, {
    String split = 'a',
    bool completed = true,
    DateTime? deleted,
    String name = 'Bench press',
  }) => WorkoutSession(
    id: id,
    date: date,
    splitId: split,
    isCompleted: completed,
    deletedAt: deleted,
    planName: 'Push day',
    exercises: [
      Exercise(
        name: name,
        sets: [gym.Set(weight: 80, reps: 5), gym.Set(weight: 90, reps: 0)],
      ),
      Exercise(name: 'Overhead press', sets: [gym.Set(weight: 40, reps: 10)]),
    ],
  );

  test(
    'weekly volume filters individual sets, fills gaps, and excludes ineligible data',
    () {
      final data = [
        session('first', DateTime(2026, 8, 17), name: ' BENCH PRESS '),
        session('last', now),
        session('other-split', now, split: 'b'),
        session('draft', now, completed: false),
        session('deleted', now, deleted: now),
      ];
      final weeks = analytics.weeklyVolume(
        data,
        exerciseName: 'Bench press',
        splitId: 'a',
        now: now,
      );
      expect(weeks.map((week) => week.volumeLoad), [400, 0, 400]);
      expect(
        analytics
            .weeklyVolume(data, splitId: 'a', now: now)
            .map((week) => week.volumeLoad),
        [800, 0, 800],
      );
      expect(analytics.exerciseNames(data), ['Bench Press', 'Overhead Press']);
      expect(analytics.latestExercise(data), 'Bench Press');
      expect(analytics.weeklyVolume([], now: now).single.volumeLoad, 0);
    },
  );

  test('ISO week-year boundaries and exact unit values', () {
    expect(isoWeek(DateTime(2021, 1, 1)), (year: 2020, week: 53));
    expect(isoWeek(DateTime(2018, 12, 31)), (year: 2019, week: 1));
    expect(formatIsoWeek(DateTime(2021, 1, 4)), 'W1');
    expect(formatExactVolume(12450, 'kg'), '12,450 kg');
    expect(formatExactVolume(0, 'kg'), '0 kg');
    expect(
      formatChartExerciseValue(80.25, ExerciseMetric.bestWeight, 'kg'),
      '80.25 kg',
    );
  });

  test('volume shows whole units, estimates one decimal, lifted weights their '
      'exact value', () {
    const volume = ExerciseMetric.sessionVolume;
    const e1rm = ExerciseMetric.estimatedOneRepMax;
    const best = ExerciseMetric.bestWeight;
    for (final (value, metric, unit, shown) in [
      (28087.25, volume, 'kg', '28,087 kg'),
      (400.5, volume, 'kg', '401 kg'),
      (100.0, volume, 'lbs', '220 lbs'),
      (159.4333, e1rm, 'kg', '159.4 kg'),
      (119.98, e1rm, 'kg', '120 kg'),
      (1234.56, e1rm, 'kg', '1,234.6 kg'),
      (101.0, e1rm, 'lbs', '222.7 lbs'),
      (43.75, best, 'kg', '43.75 kg'),
      // Lifted pounds round to a quarter pound: 43.75 kg is 96.45 lbs.
      (43.75, best, 'lbs', '96.5 lbs'),
    ]) {
      expect(formatChartExerciseValue(value, metric, unit), shown);
    }
  });

  test('a change carries a true sign, or none when it rounds to nothing', () {
    for (final (change, unit, shown) in [
      (17.3333, 'kg', '+17.3 kg'),
      (-2.5, 'kg', '\u22122.5 kg'),
      (5.0, 'lbs', '+11 lbs'),
      (0.02, 'kg', '0 kg'),
    ]) {
      expect(
        formatSignedChange(
          change,
          (v) => formatProgressValue(
            v,
            ExerciseMetric.estimatedOneRepMax,
            ProgressFallback.none,
            unit,
          ),
        ),
        shown,
      );
    }
  });

  test(
    'exercise history starts at its first performed week, including zero load',
    () {
      final first = session('unrelated', DateTime(2025, 1, 1), name: 'Squat');
      final zero = WorkoutSession(
        id: 'bodyweight',
        date: now,
        planName: 'Upper',
        exercises: [
          Exercise(name: 'Pull up', sets: [gym.Set(weight: 0, reps: 10)]),
        ],
      );
      final result = analytics.weeklyVolume(
        [first, zero],
        exerciseName: 'pull up',
        now: now,
      );
      expect(result.length, 1);
      expect(result.single.volumeLoad, 0);
      expect(analytics.latestExercise([first, zero]), 'Pull up');
      expect(
        analytics
            .weeklyVolume(
              [session('a', now), session('b', now)],
              exerciseName: 'bench press',
              now: now,
            )
            .single
            .volumeLoad,
        800,
      );
    },
  );

  Widget host(Widget child) => MaterialApp(
    theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
    home: Scaffold(
      body: Padding(padding: const EdgeInsets.all(16), child: child),
    ),
  );

  testWidgets('each view keeps its own exercise filter, and a new workout '
      'updates the totals', (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = _Sessions([session('one', DateTime.now())]);
    await tester.pumpWidget(
      ChangeNotifierProvider<WorkoutSessionProvider>.value(
        value: data,
        child: host(const StatsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Weekly training'), findsOneWidget);
    expect(find.byKey(const ValueKey('progress-exercise')), findsNothing);
    expect(find.text('Recent records'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('weekly-exercise-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bench Press').last);
    await tester.pumpAndSettle();
    expect(find.text('400 kg'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('statistics-tab-Strength')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('progress-exercise'))).data,
      'Bench Press',
    );
    expect(find.text('Weekly training'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('statistics-tab-Overview')));
    await tester.pumpAndSettle();
    expect(find.text('Bench Press'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('weekly-exercise-picker')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All exercises').last);
    await tester.pumpAndSettle();
    expect(find.text('800 kg'), findsOneWidget);

    data.add(session('two', DateTime.now()));
    await tester.pumpAndSettle();
    expect(find.text('1,600 kg'), findsOneWidget);
  });

  testWidgets('records show whole workouts, back to the first', (tester) async {
    const lifts = ['Squat', 'Bench press', 'Row', 'Overhead press', 'Curl'];
    // A baseline, then four workouts that beat it on all five lifts.
    final data = _Sessions([
      for (var i = 0; i < 5; i++)
        WorkoutSession(
          id: 'w$i',
          date: DateTime(2026, 8, 1 + i),
          planName: 'Full body',
          exercises: [
            for (final lift in lifts)
              Exercise(name: lift, sets: [gym.Set(weight: 50.0 + i, reps: 5)]),
          ],
        ),
    ]);
    await tester.pumpWidget(
      ChangeNotifierProvider<WorkoutSessionProvider>.value(
        value: data,
        child: host(const StatsScreen()),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('statistics-tab-Records')));
    await tester.pumpAndSettle();
    // Twelve would stop inside the third workout.
    expect(find.byType(RecordWorkoutHeader), findsNWidgets(3));
    expect(find.byType(RecordEventRow), findsNWidgets(15));

    final earlier = find.text('Show earlier records');
    await tester.ensureVisible(earlier);
    await tester.tap(earlier);
    await tester.pumpAndSettle();
    expect(find.byType(RecordWorkoutHeader), findsNWidgets(4));
    expect(find.byType(RecordEventRow), findsNWidgets(20));
    expect(earlier, findsNothing);
  });

  testWidgets('a record row says what it beat', (tester) async {
    await tester.pumpWidget(
      host(
        RecordEventRow(
          event: RecordEvent(
            exerciseName: 'Bench press',
            session: session('record', now),
            achievements: [
              const RecordAchievement(
                type: RecordType.heaviestWeight,
                value: 100,
                previousValue: 95,
                setWeight: 100,
                setReps: 3,
              ),
            ],
          ),
          weightUnit: 'kg',
        ),
      ),
    );
    expect(find.text('100 kg × 3'), findsOneWidget);
    expect(find.text('Up from 95 kg'), findsOneWidget);
  });
}
