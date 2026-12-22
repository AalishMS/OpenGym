import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';

import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/services/pr_tracking_service.dart';
import 'package:gymapp/theme/app_theme.dart';

void main() {
  // Layout depends on the bundled production glyphs, especially when deciding
  // whether the duration, sets and reps fit on the same line.
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    for (final weight in [
      FontWeight.w400,
      FontWeight.w500,
      FontWeight.w600,
      FontWeight.w700,
      FontWeight.w800,
    ]) {
      GoogleFonts.manrope(fontWeight: weight);
    }
    await GoogleFonts.pendingFonts();
  });

  Future<void> openSummary(
    WidgetTester tester, {
    required Brightness brightness,
    required double scale,
    double width = 360,
  }) async {
    await tester.pumpWidget(const SizedBox.shrink());
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 800);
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
        theme: buildTheme(const Color(0xFF41B9B9), brightness),
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(scale),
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
            PRResult(
              exerciseName: 'Leg press',
              previousPR: 150,
              newPR: 160,
              reps: 8,
            ),
            PRResult(
              exerciseName: 'Lateral raise',
              previousPR: 0,
              newPR: 10,
              reps: 10,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('share headline can be removed without removing earned achievements', (tester) async {
    final session = WorkoutSession(
      id: 'first', date: DateTime(2026), planName: 'Pull', planId: 'p',
      exercises: [Exercise(name: 'Row', sets: [gym.Set(weight: 50, reps: 8)])],
    );
    await tester.pumpWidget(MaterialApp(
      home: WorkoutSummaryScreen(session: session, history: const [], records: const []),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('summary-headline-text')), findsOneWidget);
    // The headline says all the workout earned, so nothing is listed twice.
    expect(find.byKey(const ValueKey('summary-achievements')), findsNothing);
    await tester.tap(find.byTooltip('Share workout'));
    await tester.pumpAndSettle();
    expect(find.text('Headline'), findsOneWidget);
    // Each choice names what it is about.
    expect(find.text('In this split'), findsOneWidget);
    await tester.tap(find.text('None'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Share'));
    // Sharing is under way (its progress runs), so settle by time instead.
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('summary-headline-text')), findsNothing);
    expect(find.byKey(const ValueKey('summary-achievements')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('achievements leave out what the headline and lifts say', (
    tester,
  ) async {
    WorkoutSession log(String id, int day, List<Exercise> exercises) =>
        WorkoutSession(
          id: id,
          date: DateTime(2026, 11, day),
          planName: 'Push',
          planId: 'push',
          splitId: 'split',
          isCompleted: true,
          exercises: exercises,
        );
    Exercise bench(List<gym.Set> sets) => Exercise(
      name: 'Bench Press',
      exerciseId: 'builtin:bench-press',
      sets: sets,
    );
    Exercise row(int reps, {double weight = 60}) => Exercise(
      name: 'Barbell Row',
      exerciseId: 'builtin:barbell-row',
      sets: [gym.Set(weight: weight, reps: reps)],
    );
    final history = [
      // An older, stronger row: today's is no record, only more reps.
      log('old', 1, [row(12, weight: 70)]),
      log('last', 2, [
        bench([gym.Set(weight: 95, reps: 5)]),
        row(8),
      ]),
    ];
    final today = log('today', 3, [
      bench([gym.Set(weight: 100, reps: 3)]),
      row(10),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: WorkoutSummaryScreen(
          session: today,
          history: history,
          records: [
            PRResult(
              exerciseName: 'Bench Press',
              exerciseId: 'builtin:bench-press',
              previousPR: 95,
              newPR: 100,
              reps: 3,
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final headline = find.byKey(const ValueKey('summary-headline-text'));
    expect(
      find.descendant(
        of: headline,
        matching: find.textContaining('New heaviest weight'),
      ),
      findsOneWidget,
    );
    final listed = find.byKey(const ValueKey('summary-achievements'));
    expect(listed, findsOneWidget);
    // The headline's set is said once: its row keeps only the other titles.
    expect(
      find.descendant(of: listed, matching: find.textContaining('First 100')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: listed, matching: find.textContaining('Bench Press')),
      findsNothing,
    );
    expect(
      find.descendant(
        of: listed,
        matching: find.textContaining('New heaviest weight'),
      ),
      findsNothing,
    );
    // Other lifts already reads the row's gain as `+2 reps vs last time`.
    expect(
      find.descendant(of: listed, matching: find.textContaining('+2 reps')),
      findsNothing,
    );
    expect(find.text('+2 reps'), findsOneWidget);
  });

  testWidgets('a full summary fits the Nord without scrolling in both themes', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    for (final brightness in Brightness.values) {
      await openSummary(tester, brightness: brightness, scale: 1.15);
      final scrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(SingleChildScrollView),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scrollable.position.maxScrollExtent, 0);
      final duration = tester.getRect(find.text('3h 49m'));
      final sets = tester.getRect(find.text('11 sets'));
      expect(duration.top, closeTo(sets.top, 1));
      expect(find.text('was 150 kg').hitTestable(), findsOneWidget);
      // The other lift keeps its name, its change and its top set on one row.
      final lift = tester.getRect(find.text('Lateral raise'));
      final topSet = tester.getRect(find.text('10 kg × 10'));
      expect(topSet.height, closeTo(lift.height, 1));
      expect(topSet.center.dy, closeTo(lift.center.dy, 2));
      expect(topSet.left, greaterThan(lift.right));
      expect(find.text('vs last time'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('large text remains readable and can scroll on a small screen', (
    tester,
  ) async {
    addTearDown(tester.view.reset);
    await openSummary(
      tester,
      brightness: Brightness.dark,
      scale: 2,
      width: 320,
    );
    await tester.ensureVisible(find.text('was 150 kg'));
    await tester.pumpAndSettle();
    expect(find.text('was 150 kg').hitTestable(), findsOneWidget);
    // Too narrow for columns: the other lift stacks under its own name.
    await tester.ensureVisible(find.text('10 kg × 10'));
    await tester.pumpAndSettle();
    expect(find.text('vs last time'), findsNothing);
    expect(
      tester.getRect(find.text('10 kg × 10')).top,
      greaterThanOrEqualTo(tester.getRect(find.text('Lateral raise')).bottom),
    );
    expect(tester.takeException(), isNull);
  });
}
