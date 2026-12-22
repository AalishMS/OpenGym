import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

/// A split provider whose active split the test moves by hand.
class _MovableSplit extends SplitProvider {
  _MovableSplit(this._id) : super(userIdProvider: () => null);
  String? _id;

  @override
  String? get activeSplitId => _id;

  void moveTo(String? id) {
    _id = id;
    notifyListeners();
  }
}

void main() {
  final hiveHarness = HiveTestHarness();
  final start = DateTime(2025, 1, 1);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open(includeSplits: true);
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  setUp(() async {
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
  });

  WorkoutSession session(
    String id, {
    required int day,
    bool completed = true,
    String? splitId,
    String plan = 'Push',
    int reps = 5,
    int hour = 0,
  }) => WorkoutSession(
    id: id,
    planName: plan,
    splitId: splitId,
    date: start.add(Duration(days: day, hours: hour)),
    isCompleted: completed,
    exercises: [
      Exercise(name: 'Bench Press', sets: [Set(reps: reps, weight: 60)]),
    ],
  );

  Future<void> seed(int count, {String? splitId}) async {
    await HiveService.putSessionsRaw({
      for (var i = 0; i < count; i++)
        's$i': session('s$i', day: i, splitId: splitId),
    });
  }

  /// What a full reload would show, to compare the incremental list with.
  List<String?> reloaded({String? splitId}) => [
    for (final s in HiveService.getCompletedSessions(splitId: splitId)) s.id,
  ];

  List<String?> shown(WorkoutSessionProvider p) => [
    for (final s in p.sessions) s.id,
  ];

  test('logging a set in a 2,000 session history reads nothing', () async {
    await seed(2000);
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);
    expect(provider.sessions, hasLength(2000));
    final list = provider.sessions;
    final scans = HiveService.sessionScans;
    final reloads = provider.fullReloads;

    // A workout in progress autosaves after every set.
    final draft = session('draft', day: 3000, completed: false);
    for (var set = 1; set <= 10; set++) {
      await provider.upsertSession(draft.copyWith(timerStartedAt: start));
    }

    expect(
      HiveService.sessionScans,
      scans,
      reason: 'a draft write must not read or sort the history',
    );
    expect(provider.fullReloads, reloads);
    expect(provider.rowUpdates, 10);
    expect(
      identical(provider.sessions, list),
      isTrue,
      reason: 'a draft is not in the list, so the list is the same list',
    );
  });

  test('a sync that brings nothing keeps the list, and any change replaces '
      'it', () async {
    await seed(20);
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);
    var notified = 0;
    provider.addListener(() => notified++);

    final list = provider.sessions;
    provider.loadSessions();
    expect(identical(provider.sessions, list), isTrue);
    expect(notified, 1, reason: 'a reload is still announced');

    // A pull stores what it received as a new row.
    await HiveService.putSessionRaw(session('s3', day: 3, reps: 12));
    provider.loadSessions();
    expect(identical(provider.sessions, list), isFalse);
    final pulled = provider.sessions.firstWhere((s) => s.id == 's3');
    expect(pulled.exercises.single.sets.single.reps, 12);

    // A renamed exercise changes no workout, only the names shown for them.
    final beforeRename = provider.sessions;
    await ExerciseCatalog.put(
      ExerciseDefinition(id: 'custom', name: 'Renamed', updatedAt: start),
    );
    provider.loadSessions();
    expect(identical(provider.sessions, beforeRename), isFalse);
  });

  test('a finished workout is inserted in order without a reload', () async {
    await seed(2000);
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);
    final scans = HiveService.sessionScans;
    final reloads = provider.fullReloads;
    final before = provider.sessions;

    await provider.upsertSession(session('newest', day: 5000));
    await provider.upsertSession(
      session('middle', day: 1000, hour: 5, plan: 'Pull'),
    );
    await provider.upsertSession(session('oldest', day: -5));

    expect(HiveService.sessionScans, scans);
    expect(provider.fullReloads, reloads);
    expect(identical(provider.sessions, before), isFalse);
    expect(provider.sessions, hasLength(2003));
    expect(provider.sessions.first.id, 'newest');
    expect(provider.sessions.last.id, 'oldest');
    expect(shown(provider), reloaded());
  });

  test('editing keeps the slot, a new date moves it, delete removes', () async {
    await seed(50);
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);

    await provider.upsertSession(session('s10', day: 10, reps: 12));
    expect(provider.sessions.firstWhere((s) => s.id == 's10').exercises, [
      isA<Exercise>().having((e) => e.sets.single.reps, 'reps', 12),
    ]);
    expect(shown(provider), reloaded());

    await provider.upsertSession(session('s10', day: 400));
    expect(provider.sessions.first.id, 's10');
    expect(shown(provider), reloaded());

    await provider.deleteSession('s10');
    expect(provider.sessions.any((s) => s.id == 's10'), isFalse);
    expect(provider.sessions, hasLength(49));
    expect(shown(provider), reloaded());
  });

  test('rows with the same date keep their order when one is edited', () async {
    await HiveService.putSessionsRaw({
      for (final id in ['a', 'b', 'c']) id: session(id, day: 7),
    });
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);
    final order = shown(provider);

    await provider.upsertSession(session(order[1]!, day: 7, reps: 9));

    expect(shown(provider), order);
  });

  test('rows sharing a date land where a full reload puts them', () async {
    final day = start.add(const Duration(days: 40));
    WorkoutSession tied(String id, {DateTime? startedAt}) => WorkoutSession(
      id: id,
      planName: 'Push',
      date: day,
      startedAt: startedAt,
      exercises: const [],
    );
    final rows = [
      tied('b'),
      tied('d', startedAt: day.add(const Duration(hours: 1))),
      tied('a', startedAt: day.add(const Duration(hours: 1))),
      tied('c', startedAt: day.add(const Duration(hours: 3))),
      tied('e'),
    ];
    await seed(30);
    // Every order of arrival ends in the one order a reload gives.
    for (final order in [
      rows,
      rows.reversed.toList(),
      [rows[2], rows[4], rows[0], rows[3], rows[1]],
    ]) {
      await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
      await seed(30);
      final provider = WorkoutSessionProvider();
      for (final row in order) {
        await provider.upsertSession(row);
      }
      expect(shown(provider), reloaded());
      // Editing one of them keeps its place.
      await provider.upsertSession(tied('d', startedAt: rows[1].startedAt));
      expect(shown(provider), reloaded());
      provider.dispose();
    }
  });

  test('a tombstone is hidden and a draft never shows', () async {
    await seed(5);
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);

    await provider.upsertSession(session('wip', day: 99, completed: false));
    expect(provider.sessions.any((s) => s.id == 'wip'), isFalse);

    // Finishing it brings it into the list.
    await provider.upsertSession(session('wip', day: 99));
    expect(provider.sessions.first.id, 'wip');

    // A draft deleted while it was never in the list changes nothing.
    final list = provider.sessions;
    await provider.upsertSession(session('gone', day: 98, completed: false));
    await provider.deleteSession('gone');
    expect(identical(provider.sessions, list), isTrue);

    await provider.deleteSession('wip');
    expect(provider.sessions.any((s) => s.id == 'wip'), isFalse);
    expect(shown(provider), reloaded());
  });

  test('a split change and loadSessions still do a full reload', () async {
    for (final id in ['one', 'two']) {
      await HiveService.putSplitRaw(
        Split(id: id, name: id, createdAt: DateTime(2026)),
      );
    }
    await HiveService.putSessionsRaw({
      'a': session('a', day: 1, splitId: 'one'),
      'b': session('b', day: 2, splitId: 'two'),
      'c': session('c', day: 3, splitId: 'one'),
    });
    final splits = _MovableSplit('one');
    addTearDown(splits.dispose);
    final provider = WorkoutSessionProvider(splits);
    addTearDown(provider.dispose);
    expect(shown(provider), ['c', 'a']);

    // Another split's row is not shown, and a row of this split is.
    await provider.upsertSession(session('x', day: 9, splitId: 'two'));
    expect(shown(provider), ['c', 'a']);
    await provider.upsertSession(session('y', day: 9, splitId: 'one'));
    expect(shown(provider), ['y', 'c', 'a']);

    final reloads = provider.fullReloads;
    splits.moveTo('two');
    expect(provider.fullReloads, reloads + 1);
    expect(shown(provider), ['x', 'b']);

    // A write that bypassed the provider, as a sync pull does, appears on the
    // full reload that the pull asks for.
    await HiveService.putSessionRaw(session('pulled', day: 50, splitId: 'two'));
    expect(provider.sessions.any((s) => s.id == 'pulled'), isFalse);
    provider.loadSessions();
    expect(provider.fullReloads, reloads + 2);
    expect(shown(provider), ['pulled', 'x', 'b']);
  });

  test('deleting a plan week reloads, as it changes many rows', () async {
    await HiveService.putSessionsRaw({
      for (var i = 0; i < 3; i++)
        'w$i': session('w$i', day: i).copyWith(weekNumber: 4),
    });
    final provider = WorkoutSessionProvider();
    addTearDown(provider.dispose);
    final reloads = provider.fullReloads;

    await provider.deleteSessionsForPlanWeek('Push', 4, null);

    expect(provider.fullReloads, reloads + 1);
    expect(provider.sessions, isEmpty);
  });
}
