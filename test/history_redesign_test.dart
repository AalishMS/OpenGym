import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/statistics_format.dart';
import 'package:gymapp/widgets/history/history_journal_data.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/test_fonts.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    await loadBundledFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    await hiveHarness.open(includeSplits: true);
  });

  tearDownAll(() async {
    await hiveHarness.close();
    await Supabase.instance.dispose();
  });

  /// Saves [sessions] where opening a workout looks them up. None has a plan
  /// or a week, so each opens in the editor, as a workout whose plan was
  /// deleted does.
  Future<void> store(WidgetTester tester, List<WorkoutSession> sessions) =>
      tester.runAsync(() async {
        await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
        if (HiveService.getSplitById('a') == null) {
          await HiveService.putSplitRaw(
            gym.Split(id: 'a', name: 'Split A', createdAt: DateTime(2026)),
          );
        }
        for (final session in sessions) {
          await HiveService.putSessionRaw(session.copyWith());
        }
      });

  WorkoutSession session({
    required String id,
    required String name,
    required DateTime date,
    String splitId = 'a',
    bool completed = true,
    DateTime? deletedAt,
    String exerciseName = 'Bench Press',
    double weight = 80,
    int reps = 5,
    String? exerciseNote,
    String? setNote,
  }) => WorkoutSession(
    id: id,
    planName: name,
    date: date,
    splitId: splitId,
    isCompleted: completed,
    deletedAt: deletedAt,
    weekNumber: 4,
    exercises: [
      Exercise(
        name: exerciseName,
        note: exerciseNote,
        sets: [Set(weight: weight, reps: reps, note: setNote)],
      ),
    ],
  );

  Widget host(
    WorkoutSessionProvider provider, {
    Widget screen = const HistoryScreen(),
    Size size = const Size(390, 800),
    double textScale = 1,
  }) => MultiProvider(
    providers: [
      ChangeNotifierProvider<WorkoutSessionProvider>.value(value: provider),
      ChangeNotifierProvider(create: (_) => SettingsProvider()),
    ],
    child: MaterialApp(
      key: ValueKey('history-host-${identityHashCode(provider)}'),
      theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: SizedBox(width: size.width, height: size.height, child: screen),
      ),
    ),
  );

  /// A History over [sessions] whose rows open their workouts.
  Future<_Sessions> pumpHistory(
    WidgetTester tester,
    List<WorkoutSession> sessions, {
    double textScale = 1,
  }) async {
    await store(tester, sessions);
    final provider = _Sessions(sessions);
    await tester.pumpWidget(host(provider, textScale: textScale));
    await tester.pump();
    return provider;
  }

  test('groups by month and year newest first and keeps same-day workouts', () {
    final data = buildHistoryJournalData([
      session(id: 'aug', name: 'August', date: DateTime(2026, 8, 31, 18)),
      session(
        id: 'sep-old-year',
        name: 'Old September',
        date: DateTime(2025, 9, 1),
      ),
      session(
        id: 'same-late',
        name: 'Evening',
        date: DateTime(2026, 9, 11, 18),
      ),
      session(
        id: 'same-early',
        name: 'Morning',
        date: DateTime(2026, 9, 11, 7),
      ),
    ]);

    expect(
      data.groups.map((group) => historyMonthLabel(group.month, group.year)),
      ['September 2026', 'August 2026', 'September 2025'],
    );
    expect(
      data.groups.first.workouts.map((workout) => workout.session.planName),
      ['Evening', 'Morning'],
    );
  });

  test(
    'searches workout and exercise names and excludes ineligible sessions',
    () {
      final sessions = [
        session(id: 'push', name: 'Push Day', date: DateTime(2026, 9, 2)),
        session(
          id: 'pull',
          name: 'Back session',
          date: DateTime(2026, 9, 1),
          exerciseName: 'Lat Pulldown',
        ),
        session(
          id: 'draft',
          name: 'Draft match',
          date: DateTime(2026, 9, 3),
          completed: false,
        ),
        session(
          id: 'deleted',
          name: 'Deleted match',
          date: DateTime(2026, 9, 4),
          deletedAt: DateTime(2026, 9, 5),
        ),
        session(
          id: 'other-split',
          name: 'Other match',
          date: DateTime(2026, 9, 6),
          splitId: 'b',
        ),
      ];

      expect(
        buildHistoryJournalData(
          sessions,
          query: ' PUSH ',
          splitId: 'a',
        ).groups.single.workouts.single.session.id,
        'push',
      );
      final byExercise =
          buildHistoryJournalData(
            sessions,
            query: 'pulldown',
            splitId: 'a',
          ).groups.single.workouts.single;
      expect(byExercise.session.id, 'pull');
      // Found by an exercise, so the row names it.
      expect(byExercise.matchedExercises, [
        ExerciseCatalog.label('Lat Pulldown', null),
      ]);
      // Found by its name, so nothing more needs explaining.
      expect(
        buildHistoryJournalData(
          sessions,
          query: ' PUSH ',
          splitId: 'a',
        ).groups.single.workouts.single.matchedExercises,
        isEmpty,
      );
      final all = buildHistoryJournalData(sessions, splitId: 'a');
      expect(all.eligibleSessions, hasLength(2));
      expect(
        all.groups
            .expand((group) => group.workouts)
            .map((workout) => workout.matchedExercises),
        everyElement(isEmpty),
      );
    },
  );

  test(
    'summaries retain fractional volume and historical records before search',
    () {
      final first = session(
        id: 'first',
        name: 'Foundation',
        date: DateTime(2026, 8, 1),
        weight: 12.25,
        reps: 3,
      );
      final later = session(
        id: 'later',
        name: 'Later',
        date: DateTime(2026, 8, 8),
        weight: 20,
        reps: 3,
      );
      final data = buildHistoryJournalData([later, first], query: 'Foundation');
      final summary = data.groups.single.workouts.single;

      expect(summary.statistics.totalSets, 1);
      expect(summary.statistics.volumeLoad, 36.75);
      // The first workout with a lift only sets its baseline.
      expect(summary.hasPersonalRecord, isFalse);

      // The search hides the baseline workout, but the later one is still
      // judged against it.
      final found =
          buildHistoryJournalData([
            later,
            first,
          ], query: 'Later').groups.single.workouts.single;
      expect(found.hasPersonalRecord, isTrue);
    },
  );

  testWidgets('journal search clears and split changes reset the query', (
    tester,
  ) async {
    final provider = _Sessions([
      session(id: 'a', name: 'Push Day', date: DateTime(2026, 9, 1)),
    ]);
    await tester.pumpWidget(host(provider));
    await tester.pump();

    await tester.enterText(
      find.byKey(const ValueKey('history-search-field')),
      'missing',
    );
    await tester.pump();
    expect(find.text('No matching workouts'), findsOneWidget);
    await tester.tap(find.text('Clear search'));
    // The ledger crosses back in place of the empty state.
    await tester.pumpAndSettle();
    expect(find.text('Push Day'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('history-search-field')),
      'Push',
    );
    provider.replaceSplit('b', [
      session(
        id: 'b',
        name: 'Pull Day',
        date: DateTime(2026, 9, 2),
        splitId: 'b',
      ),
    ]);
    await tester.pump();
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('history-search-field')))
          .controller
          ?.text,
      isEmpty,
    );
    expect(find.text('Pull Day'), findsOneWidget);
  });

  test('a duration under a minute is unknown', () {
    expect(knownDurationSeconds(null), isNull);
    expect(knownDurationSeconds(0), isNull);
    expect(knownDurationSeconds(59), isNull);
    expect(knownDurationSeconds(60), 60);
    expect(knownDurationSeconds(1800), 1800);
  });

  testWidgets('a successful edit returns to History; a failed one keeps it', (
    tester,
  ) async {
    final provider = await pumpHistory(tester, [
      session(id: 'edit', name: 'Original', date: DateTime(2026, 9, 11)),
    ]);
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    expect(find.text('Edit workout'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('workout-name-field')),
      'Updated',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Edit workout'), findsNothing);
    expect(find.text('Updated'), findsOneWidget);
    expect(find.text('Workout updated'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));

    await tester.tap(find.text('Updated'));
    await tester.pumpAndSettle();
    provider.failUpdate = true;
    await tester.enterText(
      find.byKey(const ValueKey('workout-name-field')),
      'Recoverable draft',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Edit workout'), findsOneWidget);
    expect(find.textContaining('Your edits are still here'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const ValueKey('workout-name-field')))
          .controller
          ?.text,
      'Recoverable draft',
    );
  });

  testWidgets('editor confirms exercise deletion and saves only on Save', (
    tester,
  ) async {
    final original = session(
      id: 'exercise-delete',
      name: 'Push',
      date: DateTime(2026, 9, 11),
    );
    final provider = await pumpHistory(tester, [original]);
    await tester.tap(find.text('Push'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Delete Bench Press'));
    await tester.pumpAndSettle();
    expect(find.text('Delete exercise?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Bench Press'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete Bench Press'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('No exercises in this workout'), findsOneWidget);
    expect(provider.sessions.single.exercises, hasLength(1));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(provider.sessions.single.exercises, isEmpty);
    expect(find.text('Week 4 · No sets logged'), findsOneWidget);
  });

  testWidgets(
    'editor marks real records, and has set details and confirmed deletion',
    (tester) async {
      final original = session(
        id: 'set-delete',
        name: 'Push',
        date: DateTime(2026, 9, 11),
      ).copyWith(
        exercises: [
          Exercise(
            name: 'Bench Press',
            sets: [
              Set(weight: 80, reps: 5, rpe: 9),
              Set(weight: 60, reps: 8, rpe: 7, note: 'New PR!'),
            ],
          ),
        ],
      );
      final provider = await pumpHistory(tester, [
        original,
        session(
          id: 'earlier',
          name: 'Bench',
          date: DateTime(2026, 9, 4),
          weight: 75,
        ),
      ]);
      Exercise saved() =>
          provider.sessions
              .firstWhere((session) => session.id == original.id)
              .exercises
              .single;
      await tester.tap(find.text('Push'));
      await tester.pumpAndSettle();
      // 80 kg beat 75. What a note says is only a note.
      expect(find.byIcon(LucideIcons.trophy), findsOneWidget);
      expect(find.text('New PR!'), findsOneWidget);

      await tester.tap(find.byTooltip('Set 2 details'));
      await tester.pumpAndSettle();
      expect(find.text('Edit set'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller?.text,
        'New PR!',
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete set').first);
      await tester.pumpAndSettle();
      expect(find.text('Delete set?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Delete set'), findsNWidgets(2));

      await tester.tap(find.byTooltip('Delete set').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(OutlinedButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Delete set'), findsOneWidget);
      expect(find.byIcon(LucideIcons.trophy), findsNothing);
      expect(saved().sets, hasLength(2));
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      final remaining = saved().sets.single;
      expect(remaining.weight, 60);
      expect(remaining.reps, 8);
      expect(remaining.rpe, 7);
      expect(remaining.note, 'New PR!');
      expect(original.exercises.single.sets, hasLength(2));
    },
  );

  testWidgets(
    'history edits timed sets in seconds and keeps saved values until Save',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1000, 900);
      addTearDown(tester.view.reset);
      final original = session(
        id: 'hold',
        name: 'Core',
        date: DateTime(2026, 9, 12),
        exerciseName: 'Plank',
        weight: 0,
        reps: 45,
      );
      final provider = _Sessions([
        original,
        session(
          id: 'previous-hold',
          name: 'Core',
          date: DateTime(2026, 9, 11),
          exerciseName: 'Plank',
          weight: 0,
          reps: 30,
        ),
      ]);
      await tester.pumpWidget(
        host(
          provider,
          screen: EditSessionScreen(session: original),
          size: const Size(1000, 900),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Seconds'), findsOneWidget);
      expect(find.text('30 s'), findsOneWidget);
      expect(find.text('Reps'), findsNothing);
      await tester.tap(find.bySemanticsLabel('Set 1 Seconds'));
      await tester.pumpAndSettle();
      for (final digit in ['6', '0']) {
        await tester.tap(find.widgetWithText(InkWell, digit).last);
        await tester.pump();
      }
      await tester.tap(
        find.descendant(
          of: find.bySemanticsLabel('Hide keypad'),
          matching: find.byType(InkWell),
        ),
      );
      await tester.pumpAndSettle();
      expect(provider.sessions.first.exercises.single.sets.single.reps, 45);
      await tester.tap(find.byTooltip('Set 1 details'));
      await tester.pumpAndSettle();
      expect(find.text('Seconds'), findsNWidgets(2));
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(provider.sessions.first.exercises.single.sets.single.reps, 60);
      expect(original.exercises.single.sets.single.reps, 45);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('delete supports cancel, failure retry, and confirmed removal', (
    tester,
  ) async {
    final provider = await pumpHistory(tester, [
      session(id: 'delete', name: 'Delete Me', date: DateTime(2026, 9, 11)),
    ]);
    await tester.tap(find.text('Delete Me'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Workout actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete workout'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('“Delete Me” from 11 Sep 2026 will be removed'),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Edit workout'), findsOneWidget);

    provider.failDelete = true;
    await tester.tap(find.byTooltip('Workout actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete workout'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(OutlinedButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Could not delete'), findsOneWidget);
    expect(find.text('Delete workout?'), findsOneWidget);

    provider.failDelete = false;
    await tester.tap(find.widgetWithText(OutlinedButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('No workouts yet'), findsOneWidget);
  });

  testWidgets('journal, editor and empty state fit at large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.reset);
    await pumpHistory(tester, [
      session(
        id: 'visual',
        name: 'Long lower-body training session',
        date: DateTime(2026, 9, 11),
        exerciseName: 'Single-leg Romanian deadlift',
        exerciseNote: 'Use a slow lowering phase and keep the hips level.',
        setNote: 'Left side first, then match repetitions on the right.',
      ),
    ], textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Long Lower-body Training Session'));
    await tester.pumpAndSettle();
    expect(find.text('Edit workout'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(host(_Sessions([]), textScale: 2));
    await tester.pump();
    expect(find.text('No workouts yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _Sessions extends WorkoutSessionProvider {
  _Sessions(List<WorkoutSession> sessions) : _sessions = List.of(sessions);

  List<WorkoutSession> _sessions;
  String _splitId = 'a';
  bool failUpdate = false;
  bool failDelete = false;

  @override
  List<WorkoutSession> get sessions => List.unmodifiable(_sessions);

  @override
  String? get activeSplitId => _splitId;

  void replaceSplit(String splitId, List<WorkoutSession> sessions) {
    _splitId = splitId;
    _sessions = List.of(sessions);
    notifyListeners();
  }

  @override
  Future<void> upsertSession(WorkoutSession updated) async {
    if (failUpdate) throw StateError('update failed');
    final index = _sessions.indexWhere((session) => session.id == updated.id);
    _sessions[index] = updated;
    notifyListeners();
  }

  @override
  Future<void> deleteSession(String id) async {
    if (failDelete) throw StateError('delete failed');
    _sessions.removeWhere((session) => session.id == id);
    notifyListeners();
  }
}
