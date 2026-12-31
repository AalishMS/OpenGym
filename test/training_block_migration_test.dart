import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_graph.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';

const splitId = '05120ff6-66b5-48cd-9808-141bcb949f24';
const planId = '00000000-0000-4000-8000-000000000001';
final stamp = DateTime.utc(2025, 1, 1);

/// Runs [at] when each journal phase is reached.
class _WatchedMigration extends TrainingBlockMigration {
  _WatchedMigration(this.at);
  final Future<void> Function(String phase) at;

  @override
  Future<void> checkpoint(
    String? owner,
    Map<String, dynamic> journal,
    String phase,
  ) async {
    await super.checkpoint(owner, journal, phase);
    await at(phase);
  }
}

void main() {
  final storage = HiveTestHarness();
  final repository = TrainingBlockRepository();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      Split(id: splitId, name: 'A', createdAt: stamp),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(id: planId, name: 'Push', exercises: [], splitId: splitId),
    );
  });
  tearDown(storage.close);

  Future<void> session(
    String id,
    int week, {
    bool completed = true,
    bool running = false,
    String? plan = planId,
    String name = 'Push',
    bool deleted = false,
  }) => HiveService.putSessionRaw(
    WorkoutSession(
      id: id,
      date: stamp.add(Duration(days: week)),
      planName: name,
      planId: plan,
      splitId: splitId,
      weekNumber: week,
      isCompleted: completed,
      updatedAt: stamp,
      dirty: false,
      deletedAt: deleted ? stamp : null,
      startedAt: running ? stamp : null,
      timerStartedAt: running ? stamp : null,
      durationSeconds: 72,
      exercises: [
        Exercise(
          name: 'Squat',
          sets: [Set(reps: 8, weight: 80, rpe: 7, note: 'Keep me')],
        ),
      ],
    ),
  );

  group('data an earlier pass already settled', () {
    test('keeps its safety copy when it goes bad later', () async {
      await session('one', 1);
      final migration = TrainingBlockMigration();
      await migration.normalize(ownerId: null);
      final copy = File(migration.snapshotPath(null));
      final good = await copy.readAsString();

      final plan = HiveService.getPlanById(planId)!;
      await HiveService.putPlanRaw(plan.copyWith(splitId: 'missing'));
      await expectLater(
        migration.normalize(ownerId: null),
        throwsA(isA<TrainingPreparationException>()),
      );
      // A workout that would otherwise start a new copy, of the bad data.
      await session('late', 1);
      await expectLater(
        migration.normalize(ownerId: null),
        throwsA(isA<TrainingPreparationException>()),
      );
      expect(await copy.readAsString(), good);

      await HiveService.putPlanRaw(plan);
      await migration.normalize(ownerId: null);
      expect(HiveService.getSessionById('late')!.trainingWeekId, isNotNull);
    });

    test('keeps a workout saved while the pass is writing', () async {
      await session('one', 1);
      await TrainingBlockMigration().normalize(ownerId: null);

      await session('late', 1);
      final repair = _WatchedMigration((phase) async {
        if (phase != 'parents') return;
        await HiveService.upsertSession(
          HiveService.getSessionById('one')!.copyWith(durationSeconds: 1234),
        );
      });
      await repair.normalize(ownerId: null);
      expect(HiveService.getSessionById('one')!.durationSeconds, 1234);
      expect(HiveService.getSessionById('late')!.trainingWeekId, isNotNull);
    });
  });

  test('frozen URL UUID vectors canonicalize UUID case', () {
    expect(
      legacyTrainingBlockId(splitId.toUpperCase()),
      '9dcb7f75-fb0d-5c2b-8cec-c66b46a9386d',
    );
    expect(
      legacyTrainingWeekId(splitId, 3),
      '39e7f177-288f-5c49-bdcc-e0ccf45671de',
    );
    expect(
      workoutProgressId(splitId, planId),
      'fe40b608-43e5-566a-ba8f-1a71159cd1a7',
    );
    expect(
      initialProgressRevision(splitId, planId),
      'f4b5039f-16e7-5024-b662-bf6b0b6f4b01',
    );
  });

  test(
    'sparse union includes tombstones and preserves complete exercise/timer payload',
    () async {
      await session('one', 1);
      await session('three', 3, running: true, completed: false);
      await session('twelve', 12, deleted: true, plan: null, name: 'Removed');
      final before = {
        for (final s in HiveService.getAllSessionsRaw())
          s.id: jsonEncode(s.toJson()),
      };
      await TrainingBlockMigration().normalize(ownerId: null);
      final block = repository.blocksForSplit(splitId).single;
      expect(repository.weeksForBlock(splitId, block.id).map((w) => w.number), [
        1,
        3,
        12,
      ]);
      for (final s in HiveService.getAllSessionsRaw()) {
        final old = jsonDecode(before[s.id]!) as Map<String, dynamic>;
        final current = s.toJson()..remove('trainingWeekId');
        old.remove('trainingWeekId');
        for (final row in current['exercises'] as List) {
          expect(row['exerciseId'], 'builtin:squat');
          row.remove('exerciseId');
        }
        for (final row in old['exercises'] as List) {
          row.remove('exerciseId');
        }
        expect(jsonEncode(current), jsonEncode(old));
        expect(s.updatedAt, stamp);
        expect(s.dirty, isTrue);
      }
      expect(
        repository.progressForPlan(splitId, planId)!.activeWeekId,
        legacyTrainingWeekId(splitId, 3),
      );
      final snapshot = jsonEncode(
        repository.progressForPlan(splitId, planId)!.toJson(),
      );
      await TrainingBlockMigration().normalize(ownerId: null);
      expect(
        jsonEncode(repository.progressForPlan(splitId, planId)!.toJson()),
        snapshot,
      );
      expect(repository.blocksForSplit(splitId), hasLength(1));
      await session('late', 22);
      await TrainingBlockMigration().normalize(ownerId: null);
      expect(repository.weeksForBlock(splitId, block.id).last.number, 22);
      expect(
        jsonEncode(repository.progressForPlan(splitId, planId)!.toJson()),
        snapshot,
      );
    },
  );

  test(
    'migration bootstrap metadata is distinguishable from a structural edit',
    () async {
      await HiveService.putSplitRaw(
        HiveService.getSplitById(
          splitId,
        )!.copyWith(updatedAt: DateTime.utc(2030)),
      );
      await HiveService.putPlanRaw(
        HiveService.getPlanById(
          planId,
        )!.copyWith(updatedAt: DateTime.utc(2030)),
      );
      await TrainingBlockMigration().normalize(ownerId: null);
      expect(repository.blocksForSplit(splitId).single.updatedAt, isNull);
      expect(HiveService.getAllTrainingWeeksRaw().single.updatedAt, isNull);
      expect(repository.progressForPlan(splitId, planId)!.updatedAt, isNull);
    },
  );

  test(
    'unambiguous missing plan resolves; ambiguous and dangling IDs stay historical',
    () async {
      await session('resolved', 1, plan: null);
      await session('dangling', 3, plan: 'gone');
      await HiveService.putPlanRaw(
        WorkoutPlan(id: 'p2', name: 'Pull', exercises: [], splitId: splitId),
      );
      await HiveService.putPlanRaw(
        WorkoutPlan(id: 'p3', name: 'Pull', exercises: [], splitId: splitId),
      );
      await session('ambiguous', 12, plan: null, name: 'Pull');
      await TrainingBlockMigration().normalize(ownerId: null);
      expect(HiveService.getSessionById('resolved')!.planId, planId);
      expect(HiveService.getSessionById('dangling')!.planId, 'gone');
      expect(HiveService.getSessionById('ambiguous')!.planId, isNull);
    },
  );

  for (final (name, sessions, week, state) in [
    (
      'a running draft outranks a later one',
      [
        () => session('running', 1, completed: false, running: true),
        () => session('future', 12, completed: false),
      ],
      1,
      WorkoutProgressState.ready,
    ),
    (
      'the latest draft wins when no timer is running',
      [
        () => session('older', 1, completed: false),
        () => session('newer', 12, completed: false),
      ],
      12,
      WorkoutProgressState.ready,
    ),
    (
      'a completed week moves on, and a deleted log does not count',
      [() => session('done', 3), () => session('deleted', 12, deleted: true)],
      12,
      WorkoutProgressState.ready,
    ),
    (
      'completing the last week waits at the end of the block',
      [() => session('done', 3)],
      3,
      WorkoutProgressState.awaitingBoundary,
    ),
  ]) {
    test('a migrated plan starts where it was: $name', () async {
      for (final save in sessions) {
        await save();
      }
      await TrainingBlockMigration().normalize(ownerId: null);
      final p = repository.progressForPlan(splitId, planId)!;
      expect(p.activeWeekId, legacyTrainingWeekId(splitId, week));
      expect(p.state, state);
    });
  }

  test(
    'invalid weeks are recoverable; foreign cache is never migrated',
    () async {
      await session('bad', 0);
      await expectLater(
        TrainingBlockMigration().normalize(ownerId: null),
        throwsA(isA<TrainingPreparationException>()),
      );
      expect(repository.blocksForSplit(splitId), isEmpty);
      await HiveService.putSplitRaw(
        Split(id: 'foreign', name: 'B', userId: 'B', createdAt: stamp),
      );
      await expectLater(
        TrainingBlockMigration().normalize(ownerId: 'B'),
        throwsA(isA<TrainingPreparationException>()),
      );
      expect(repository.blocksForSplit('foreign'), isEmpty);
    },
  );

  test(
    'offline preparation assigns missing splits before training migration',
    () async {
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'unscoped',
          date: stamp,
          planName: 'Removed',
          exercises: [],
          weekNumber: 3,
        ),
      );
      await AdoptLocalData.prepareOffline();
      final saved = HiveService.getSessionById('unscoped')!;
      expect(saved.splitId, isNotNull);
      expect(saved.trainingWeekId, legacyTrainingWeekId(saved.splitId!, 3));
    },
  );

  test(
    'supplied conflicting week links fail before structure is mutated',
    () async {
      await session('linked', 1);
      final linked = HiveService.getSessionById(
        'linked',
      )!.copyWith(trainingWeekId: 'missing');
      await HiveService.putSessionRaw(linked);
      await expectLater(
        TrainingBlockMigration().normalize(ownerId: null),
        throwsA(isA<TrainingPreparationException>()),
      );
      expect(repository.blocksForSplit(splitId), isEmpty);
      expect(HiveService.getSessionById('linked')!.trainingWeekId, 'missing');
    },
  );

  test(
    'late legacy labels reserve original numbers and rebase random additions with saved values',
    () async {
      await session('one', 1);
      await TrainingBlockMigration().normalize(ownerId: null);
      final block = repository.blocksForSplit(splitId).single;
      final randomWeek = await TrainingBlockRepository(
        ownerId: () => null,
      ).appendWeek(splitId, block.id);
      final randomSession = WorkoutSession(
        id: 'random',
        date: stamp,
        planName: 'Push',
        exercises: [
          Exercise(name: 'Squat', sets: [Set(reps: 9, weight: 100)]),
        ],
        planId: planId,
        splitId: splitId,
        trainingWeekId: randomWeek.id,
        weekNumber: 2,
      );
      await HiveService.putSessionRaw(randomSession);
      await session('late', 2);
      await TrainingBlockMigration().normalize(ownerId: null);
      final saved = HiveService.getSessionById('random')!;
      expect(saved.trainingWeekId, randomWeek.id);
      expect(saved.weekNumber, 3);
      expect(saved.exercises.single.sets.single.weight, 100);
      expect(
        HiveService.getSessionById('late')!.trainingWeekId,
        legacyTrainingWeekId(splitId, 2),
      );
      expect(repository.weeksForBlock(splitId, block.id).map((w) => w.number), [
        1,
        2,
        3,
      ]);
    },
  );

  test(
    'late normalization replaces a successful safety snapshot before touching new inputs',
    () async {
      await session('one', 1);
      await TrainingBlockMigration().normalize(ownerId: null);
      final path = TrainingBlockMigration().snapshotPath(null);
      await session('late-invalid', 0);
      await expectLater(
        TrainingBlockMigration().normalize(ownerId: null),
        throwsA(isA<TrainingPreparationException>()),
      );
      final snapshot =
          jsonDecode(await File(path).readAsString()) as Map<String, dynamic>;
      expect(
        (snapshot['sessions'] as List).map((s) => (s as Map)['id']),
        contains('late-invalid'),
      );
    },
  );

  for (final writtenSessions in [-1, 0, 1]) {
    test(
      'pending rebase recovers after week and $writtenSessions session writes',
      () async {
        await TrainingBlockMigration().normalize(ownerId: null);
        final block = repository.blocksForSplit(splitId).single;
        final week = await TrainingBlockRepository(
          ownerId: () => null,
        ).appendWeek(splitId, block.id);
        for (final id in ['first', 'second']) {
          await HiveService.putSessionRaw(
            WorkoutSession(
              id: id,
              date: stamp,
              planName: 'Push',
              planId: planId,
              splitId: splitId,
              trainingWeekId: week.id,
              weekNumber: 2,
              durationSeconds: 72,
              exercises: [
                Exercise(name: 'Squat', sets: [Set(reps: 8, weight: 80)]),
              ],
            ),
          );
        }
        final target = week.copyWith(number: 3, dirty: true);
        final operations = Hive.box<dynamic>(HiveService.trainingOperationsBox);
        await operations.put('weekRebase', {
          'ownerId': null,
          'previousNumber': 2,
          'week': target.toJson(),
          'dirty': true,
        });
        await operations.flush();
        if (writtenSessions >= 0) await HiveService.putTrainingWeekRaw(target);
        if (writtenSessions == 1) {
          await HiveService.putSessionRaw(
            HiveService.getSessionById('first')!.copyWith(weekNumber: 3),
          );
        }
        await TrainingBlockMigration().normalize(ownerId: null);
        for (final id in ['first', 'second']) {
          final saved = HiveService.getSessionById(id)!;
          expect(saved.trainingWeekId, week.id);
          expect(saved.weekNumber, 3);
          expect(saved.durationSeconds, 72);
          expect(saved.exercises.single.sets.single.weight, 80);
        }
        expect(operations.get('weekRebase'), isNull);
        await TrainingBlockMigration().normalize(ownerId: null);
        expect(repository.weeksForBlock(splitId, block.id).last.id, week.id);
      },
    );
  }

  for (final phase in [
    'snapshot',
    'parents',
    'links',
    'progress',
    'verification',
    'complete',
  ]) {
    test(
      'restart after $phase rolls forward once, retaining original snapshot',
      () async {
        await session('draft', 3, completed: false, running: true);
        await expectLater(
          _WatchedMigration((reached) async {
            if (reached == phase) {
              throw const FileSystemException('Interrupted');
            }
          }).normalize(ownerId: null),
          throwsA(isA<TrainingPreparationException>()),
        );
        final path = TrainingBlockMigration().snapshotPath(null);
        final bytes = await File(path).readAsBytes();
        await TrainingBlockMigration().normalize(ownerId: null);
        expect(await File(path).readAsBytes(), bytes);
        expect(repository.blocksForSplit(splitId), hasLength(1));
        expect(
          repository.progressForPlan(splitId, planId)!.activeWeekId,
          legacyTrainingWeekId(splitId, 3),
        );
        expect(HiveService.getSessionById('draft')!.isTimerRunning, isTrue);
      },
    );
  }

  group('rescuing work from a deleted block', () {
    const u = 'user-1';
    const planA = 'plan-a';
    const planB = 'plan-b';
    final t0 = DateTime.utc(2026, 1, 1);
    final tDelete = DateTime.utc(2026, 11, 16, 12);
    final clock = DateTime.utc(2026, 6, 1);

    Split split0([String id = splitId, DateTime? deleted]) => Split(
      id: id,
      name: 'S-${id.substring(0, 4)}',
      createdAt: t0,
      userId: u,
      updatedAt: t0,
      deletedAt: deleted,
      dirty: false,
    );
    WorkoutPlan plan0(String id, {DateTime? deleted, String sid = splitId}) =>
        WorkoutPlan(
          id: id,
          name: id,
          exercises: [],
          splitId: sid,
          userId: u,
          updatedAt: t0,
          deletedAt: deleted,
          dirty: false,
        );
    TrainingBlock block0(
      String id, {
      int count = 4,
      int position = 0,
      DateTime? deleted,
      String sid = splitId,
      DateTime? durationClock,
      String name = 'Block',
    }) => TrainingBlock(
      id: id,
      splitId: sid,
      name: name,
      position: position,
      createdAt: t0,
      userId: u,
      updatedAt: deleted ?? t0,
      deletedAt: deleted,
      plannedWeekCount: count,
      plannedWeekCountUpdatedAt: durationClock,
      dirty: false,
    );
    TrainingWeek week0(
      String id,
      String blockId,
      int n, {
      DateTime? deleted,
      String sid = splitId,
    }) => TrainingWeek(
      id: id,
      splitId: sid,
      blockId: blockId,
      number: n,
      createdAt: t0,
      userId: u,
      updatedAt: deleted ?? t0,
      deletedAt: deleted,
      dirty: false,
    );
    WorkoutProgress progress0(
      String plan,
      String active,
      List<String> available, {
      String sid = splitId,
      DateTime? deleted,
    }) => WorkoutProgress(
      id: workoutProgressId(sid, plan),
      splitId: sid,
      planId: plan,
      activeWeekId: active,
      availableWeekIds: available,
      state: WorkoutProgressState.ready,
      revision: 'rev-$plan',
      userId: u,
      updatedAt: t0,
      deletedAt: deleted,
      dirty: false,
    );
    WorkoutSession session0(
      String id,
      String plan,
      String weekId,
      int number, {
      String? nextWeekId,
      bool completed = true,
      DateTime? deleted,
    }) => WorkoutSession(
      id: id,
      date: t0.add(Duration(days: number)),
      planName: plan,
      planId: plan,
      splitId: splitId,
      weekNumber: number,
      trainingWeekId: weekId,
      isCompleted: completed,
      completionTransition:
          nextWeekId == null
              ? null
              : {
                'expectedRevision': 'rev-$plan',
                'sourceWeekId': weekId,
                'nextWeekId': nextWeekId,
                'resultRevision': id,
                'committedAt': t0.toIso8601String(),
              },
      exercises: [],
      userId: u,
      updatedAt: t0,
      deletedAt: deleted,
      dirty: false,
    );
    TrainingBlockGraph graph0({
      List<Split>? splits,
      List<WorkoutPlan>? plans,
      required List<TrainingBlock> blocks,
      required List<TrainingWeek> weeks,
      List<WorkoutProgress> progress = const [],
      List<WorkoutSession> sessions = const [],
    }) => TrainingBlockGraph(
      ownerId: u,
      splits: splits ?? [split0()],
      plans: plans ?? [plan0(planA)],
      blocks: blocks,
      weeks: weeks,
      progress: progress,
      sessions: sessions,
    );
    String dump(TrainingBlockGraph g) => jsonEncode(g.toJson());
    TrainingBlockGraph prep(TrainingBlockGraph g) {
      final out = TrainingBlockMigration.prepareGraph(g, rescue: true);
      out.validate();
      return out;
    }

    const x = 'block-x';
    const y = 'block-y';
    final xw1 = lazyTrainingWeekId(splitId, x, 1);
    final xw2 = lazyTrainingWeekId(splitId, x, 2);
    final xw3 = lazyTrainingWeekId(splitId, x, 3);
    final yw1 = lazyTrainingWeekId(splitId, y, 1);
    final xPrime = rescuedTrainingBlockId(x);
    String xpw(int n) => lazyTrainingWeekId(splitId, xPrime, n);

    /// Block X deleted elsewhere, Y live. Weeks 1..3 of X exist (tombstoned as
    /// the server does it); Y has Week 1.
    TrainingBlockGraph deleted({
      List<WorkoutProgress>? progress,
      List<WorkoutSession> sessions = const [],
      List<TrainingBlock> extraBlocks = const [],
      List<TrainingWeek> extraWeeks = const [],
    }) => graph0(
      blocks: [
        block0(
          x,
          position: 0,
          deleted: tDelete,
          durationClock: clock,
          name: 'Bulk',
        ),
        block0(y, position: 1),
        ...extraBlocks,
      ],
      weeks: [
        week0(xw1, x, 1, deleted: tDelete),
        week0(xw2, x, 2, deleted: tDelete),
        week0(xw3, x, 3, deleted: tDelete),
        week0(yw1, y, 1),
        ...extraWeeks,
      ],
      progress:
          progress ??
          [
            progress0(planA, yw1, [yw1]),
          ],
      sessions: sessions,
    );

    test('live progress alone moves into a rescued block', () {
      final out = prep(
        deleted(
          progress: [
            progress0(planA, xw2, [xw1, xw2]),
          ],
        ),
      );
      final rescued = out.blocks.singleWhere((b) => b.id == xPrime);
      expect(rescued.deletedAt, isNull);
      expect(rescued.dirty, isTrue);
      expect(rescued.name, 'Bulk');
      expect(rescued.position, 0);
      expect(rescued.plannedWeekCount, 4);
      expect(rescued.plannedWeekCountUpdatedAt, clock);
      expect(rescued.userId, u);
      final weeks =
          out.weeks.where((w) => w.blockId == xPrime).toList()
            ..sort((a, b) => a.number.compareTo(b.number));
      expect(weeks.map((w) => (w.id, w.number, w.dirty, w.deletedAt)), [
        (xpw(1), 1, true, null),
        (xpw(2), 2, true, null),
      ]);
      final p = out.progress.single;
      expect(p.activeWeekId, xpw(2));
      expect(p.availableWeekIds, [xpw(1), xpw(2)]);
      // It must win last-write-wins on the server, whose stored row still
      // points into the deleted block: a new revision derived from the old one
      // and the successor, and a time one millisecond after the row's own, never
      // the deletion's.
      expect(p.revision, rescuedProgressRevision('rev-$planA', xPrime));
      expect(p.revision, isNot('rev-$planA'));
      expect(p.updatedAt, t0.add(const Duration(milliseconds: 1)));
      expect(p.deletedAt, isNull);
      expect(p.dirty, isTrue);
      // The deleted block itself stays deleted.
      expect(out.blocks.singleWhere((b) => b.id == x).deletedAt, tDelete);
    });

    test('progress and sessions together move to the same weeks', () {
      final out = prep(
        deleted(
          progress: [
            progress0(planA, xw2, [xw1, xw2]),
          ],
          sessions: [session0('s1', planA, xw1, 1, nextWeekId: xw2)],
        ),
      );
      final s = out.sessions.single;
      expect(s.id, 's1');
      expect(s.dirty, isTrue);
      expect(s.updatedAt, t0);
      expect(s.trainingWeekId, xpw(1));
      expect(s.completionTransition!['sourceWeekId'], xpw(1));
      expect(s.completionTransition!['nextWeekId'], xpw(2));
      expect(s.completionTransition!['resultRevision'], 's1');
      expect(s.completionTransition!['expectedRevision'], 'rev-$planA');
      expect(out.progress.single.activeWeekId, xpw(2));
      expect(out.weeks.where((w) => w.blockId == xPrime).map((w) => w.number), [
        1,
        2,
      ]);
    });

    test('two replicas rescuing the same block produce identical rows', () {
      TrainingBlockGraph replica(String sessionId) => prep(
        deleted(
          progress: [
            progress0(planA, xw2, [xw1, xw2]),
          ],
          sessions: [session0(sessionId, planA, xw1, 1, nextWeekId: xw2)],
        ),
      );
      final a = replica('mine-1');
      final b = replica('mine-2');
      String rows(TrainingBlockGraph g) => jsonEncode([
        for (final blk in g.blocks.where((b) => b.id == xPrime)) blk.toJson(),
        for (final w in g.weeks.where((w) => w.blockId == xPrime)) w.toJson(),
      ]);
      expect(rows(a), rows(b));
      expect(rows(a), contains(xPrime));
      expect(
        rescuedTrainingBlockId(x),
        rescuedTrainingBlockId(x.toUpperCase()),
      );
    });

    test('Clear All Data rescues nothing', () {
      final live = graph0(
        blocks: [block0(x), block0(y, position: 1)],
        weeks: [week0(xw1, x, 1), week0(yw1, y, 1)],
        progress: [
          progress0(planA, xw1, [xw1]),
        ],
        sessions: [session0('s1', planA, xw1, 1)],
      );
      final cleared = prep(live.clearWorkouts());
      expect(cleared.blocks.map((b) => b.id), isNot(contains(xPrime)));
      expect(cleared.sessions.single.deletedAt, isNotNull);
      expect(cleared.progress.single.deletedAt, isNotNull);
      expect(cleared.blocks.where((b) => b.deletedAt == null), hasLength(1));
    });

    test('split-scoped: another split is untouched', () {
      const other = '99999999-9999-4999-8999-999999999999';
      final ox = lazyTrainingWeekId(other, 'o-block', 1);
      final g = deleted(
        progress: [
          progress0(planA, xw1, [xw1]),
        ],
        extraBlocks: [block0('o-block', sid: other)],
        extraWeeks: [week0(ox, 'o-block', 1, sid: other)],
      ).copyWith(
        splits: [split0(), split0(other)],
        plans: [plan0(planA), plan0('plan-o', sid: other)],
        progress: [
          progress0(planA, xw1, [xw1]),
          progress0('plan-o', ox, [ox], sid: other),
        ],
      );
      final out = prep(g);
      expect(
        out.progress.singleWhere((p) => p.planId == 'plan-o').dirty,
        isFalse,
      );
      expect(out.blocks.where((b) => b.splitId == other), hasLength(1));
    });

    test(
      'heal raises a count below the highest live week and keeps the clock',
      () {
        final g = graph0(
          blocks: [block0(y, count: 4, durationClock: clock)],
          weeks: [
            for (var n = 1; n <= 5; n++)
              week0(lazyTrainingWeekId(splitId, y, n), y, n),
          ],
          progress: [
            progress0(planA, lazyTrainingWeekId(splitId, y, 5), [
              for (var n = 1; n <= 5; n++) lazyTrainingWeekId(splitId, y, n),
            ]),
          ],
        );
        final out = prep(g);
        final b = out.blocks.single;
        expect(b.plannedWeekCount, 5);
        expect(b.plannedWeekCountUpdatedAt, clock);
        expect(b.updatedAt, t0);
        expect(b.dirty, isTrue);
        expect(dump(prep(out)), dump(out));
      },
    );

    // A rescued progress row has to win last-write-wins on the server.
    test('a rescued progress row gets a new revision and a time one '
        'millisecond after its own, the same on every replica, never the '
        'bootstrap revision and never the deletion\'s time', () {
      final late = tDelete.add(const Duration(hours: 5));
      final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      for (final updated in [t0, late, null]) {
        final row = progress0(planA, xw2, [xw1, xw2]).copyWith(
          updatedAt: updated,
          revision: initialProgressRevision(splitId, planA),
        );
        final first = prep(deleted(progress: [row])).progress.single;
        final second = prep(deleted(progress: [row])).progress.single;
        expect(first.revision, second.revision);
        expect(first.updatedAt, second.updatedAt);
        expect(first.revision, isNot(row.revision));
        expect(first.revision, isNot(initialProgressRevision(splitId, planA)));
        expect(
          first.updatedAt,
          (updated ?? epoch).add(const Duration(milliseconds: 1)),
        );
        expect(first.updatedAt!.isAfter(updated ?? epoch), isTrue);
      }
    });

    test('a block whose rescue does not validate is skipped, and the other '
        'one is still rescued', () {
      const z = 'block-z';
      final zw1 = lazyTrainingWeekId(splitId, z, 1);
      final zPrime = rescuedTrainingBlockId(z);
      addTearDown(
        () => TrainingBlockMigration.extraValidationForTesting = null,
      );
      TrainingBlockMigration.extraValidationForTesting = (g) {
        if (g.blocks.any((b) => b.id == zPrime && b.deletedAt == null)) {
          throw const FormatException('injected');
        }
      };
      final r = TrainingBlockMigration.prepareGraphReporting(
        deleted(
          sessions: [
            session0('sx', planA, xw1, 1),
            session0('sz', planA, zw1, 1),
          ],
          extraBlocks: [block0(z, deleted: tDelete, position: 2)],
          extraWeeks: [week0(zw1, z, 1, deleted: tDelete)],
        ),
      );
      expect(r.report.rescued, [x]);
      expect(r.report.skipped.keys, [z]);
      final sx = r.graph.sessions.singleWhere((s) => s.id == 'sx');
      final sz = r.graph.sessions.singleWhere((s) => s.id == 'sz');
      expect(sx.deletedAt, isNull);
      expect(sx.trainingWeekId, xpw(1));
      expect(sz.deletedAt, isNotNull);
      expect(r.graph.blocks.map((b) => b.id), isNot(contains(zPrime)));
    });

    // Random graphs from fixed seeds. A well-formed graph has distinct week
    // numbers in each block and evidence between different weeks; the malformed
    // generator breaks that on purpose, which makes some rescues skip.
    ({TrainingBlockGraph g, bool splitDeleted})? generate(
      int seed, {
      required bool wellFormed,
    }) {
      final blockIds = ['b0', 'b1', 'b2', 'b3'];
      final r = Random(seed);
      T pick<T>(List<T> items) => items[r.nextInt(items.length)];
      bool chance(double p) => r.nextDouble() < p;
      final splitDeleted = chance(0.1);
      final plans = [
        plan0(planA),
        if (chance(0.7)) plan0(planB, deleted: chance(0.5) ? tDelete : null),
      ];
      // Blocks, some tombstoned, some holding a derived rescue id so that
      // derivations collide.
      final blocks = <TrainingBlock>[];
      final ids = <String>{};
      for (var i = 0; i < 1 + r.nextInt(3); i++) {
        final id =
            i == 0 || !chance(0.25)
                ? blockIds[i]
                : rescuedTrainingBlockId(blockIds[i - 1]);
        if (!ids.add(id)) continue;
        blocks.add(
          block0(
            id,
            position: i,
            count: 1 + r.nextInt(4),
            deleted: chance(0.5) ? tDelete : null,
          ),
        );
      }
      if (chance(0.2) && blocks.any((b) => b.deletedAt != null)) {
        final id = rescuedTrainingBlockId(
          rescuedTrainingBlockId(blocks.first.id),
        );
        if (ids.add(id)) {
          blocks.add(block0(id, position: 9, deleted: tDelete));
        }
      }
      if (blocks.every((b) => b.deletedAt != null) && chance(0.8)) {
        blocks.add(block0('b9', position: 8));
      }
      final weeks = <TrainingWeek>[];
      for (final b in blocks) {
        final count = r.nextInt(4);
        final numbers = [1, 2, 3]..shuffle(r);
        for (var k = 0; k < count; k++) {
          final n =
              wellFormed ? numbers[k] : 1 + (chance(0.3) ? 0 : r.nextInt(3));
          final id =
              chance(0.5)
                  ? lazyTrainingWeekId(splitId, b.id, n)
                  : '${b.id}-w$k-$n';
          if (weeks.any((w) => w.id == id)) continue;
          weeks.add(
            week0(
              id,
              b.id,
              n,
              // Weeks only go with their block, unless the graph is malformed.
              deleted:
                  b.deletedAt != null || (!wellFormed && chance(0.3))
                      ? tDelete
                      : null,
            ),
          );
        }
      }
      if (weeks.isEmpty) return null;
      final sessions = <WorkoutSession>[];
      for (var i = 0; i < r.nextInt(5); i++) {
        final w = pick(weeks);
        final planChoice = r.nextInt(4);
        final plan = planChoice == 0 ? null : (planChoice == 1 ? planB : planA);
        final sameBlock =
            weeks
                .where(
                  (o) =>
                      o.blockId == w.blockId &&
                      o.id != w.id &&
                      (!wellFormed || o.number != w.number),
                )
                .toList();
        final evidenceNext =
            sameBlock.isNotEmpty && chance(0.5) ? pick(sameBlock) : null;
        var session = session0(
          's$i',
          plan ?? planA,
          w.id,
          w.number,
          nextWeekId: evidenceNext?.id,
          completed: evidenceNext != null || chance(0.5),
          deleted: chance(0.2) ? tDelete : null,
        );
        if (plan == null) session = session.copyWith(planId: null);
        sessions.add(session);
      }
      final progress = <WorkoutProgress>[];
      for (final plan in plans) {
        if (chance(0.15)) continue;
        final active = pick(weeks);
        final available =
            {
              active.id,
              for (final w in weeks)
                if (chance(0.3)) w.id,
            }.toList();
        progress.add(
          progress0(
            plan.id!,
            active.id,
            available,
            deleted: plan.deletedAt != null || chance(0.15) ? tDelete : null,
          ),
        );
      }
      return (
        g: graph0(
          splits: [split0(splitId, splitDeleted ? tDelete : null)],
          plans: plans,
          blocks: blocks,
          weeks: weeks,
          sessions: sessions,
          progress: progress,
        ),
        splitDeleted: splitDeleted,
      );
    }

    /// Deleted blocks of a live split which a live session or the active week
    /// of live progress of a live plan points into.
    List<String> referencedBlocks(TrainingBlockGraph g, bool splitDeleted) => [
      if (!splitDeleted)
        for (final b in g.blocks)
          if (b.deletedAt != null)
            if (() {
              final ids = {
                for (final w in g.weeks)
                  if (w.blockId == b.id) w.id,
              };
              return g.sessions.any(
                    (s) =>
                        s.deletedAt == null &&
                        (ids.contains(s.trainingWeekId) ||
                            ids.contains(
                              s.completionTransition?['sourceWeekId'],
                            ) ||
                            ids.contains(
                              s.completionTransition?['nextWeekId'],
                            )),
                  ) ||
                  g.progress.any(
                    (p) =>
                        p.deletedAt == null &&
                        g.plans.any(
                          (pl) => pl.id == p.planId && pl.deletedAt == null,
                        ) &&
                        ids.contains(p.activeWeekId),
                  );
            }())
              b.id,
    ];

    void fuzz({required bool wellFormed}) {
      var referencedGraphs = 0;
      var rescues = 0;
      var skips = 0;
      var fallbacks = 0;
      var thrownByBaseline = 0;
      for (var seed = 0; seed < 600; seed++) {
        final made = generate(seed, wellFormed: wellFormed);
        if (made == null) continue;
        final g = made.g;
        final reason = 'seed $seed';
        String baseline;
        try {
          baseline = dump(TrainingBlockMigration.prepareGraphWithoutRescue(g));
        } catch (e) {
          baseline = 'throws $e';
          thrownByBaseline++;
        }
        ({TrainingBlockGraph graph, BlockRescueReport report}) result;
        try {
          result = TrainingBlockMigration.prepareGraphReporting(g);
          result.graph.validate();
        } catch (e) {
          // Rescue is never the reason: the plain path throws the same way.
          expect('throws $e', baseline, reason: reason);
          continue;
        }
        final out = result.graph;
        final report = result.report;
        final referenced = referencedBlocks(g, made.splitDeleted).toSet();
        if (referenced.isNotEmpty) referencedGraphs++;
        rescues += report.rescued.length;
        skips += report.skipped.length;
        fallbacks += report.fallbacks;
        // (i) No live session is tombstoned unless its block's rescue was
        // skipped (or its split was deleted, or only its own week was).
        final weekBlock = {for (final w in g.weeks) w.id: w.blockId};
        final blockById = {for (final b in g.blocks) b.id: b};
        for (final before in g.sessions.where((s) => s.deletedAt == null)) {
          final after = out.sessions.singleWhere((s) => s.id == before.id);
          if (after.deletedAt == null || made.splitDeleted) continue;
          final block = blockById[weekBlock[before.trainingWeekId]]!;
          expect(
            block.deletedAt == null || report.skipped.containsKey(block.id),
            isTrue,
            reason:
                '$reason: ${before.id} lost although block ${block.id} was '
                'not skipped',
          );
        }
        if (wellFormed) {
          // (ii) A well-formed graph never skips, never falls back, and every
          // referenced block is rescued.
          expect(report.skipped, isEmpty, reason: reason);
          expect(report.fallbacks, 0, reason: reason);
          expect(
            report.rescued.toSet().containsAll(referenced),
            isTrue,
            reason: '$reason: ${report.rescued} vs $referenced',
          );
        } else if (referenced.isEmpty) {
          expect(report.rescued, isEmpty, reason: reason);
        }
        if (referenced.isEmpty) expect(dump(out), baseline, reason: reason);
        // (iii) The result validates and a second run changes nothing.
        expect(out.validate, returnsNormally, reason: reason);
        final again = TrainingBlockMigration.prepareGraphReporting(out);
        expect(dump(again.graph), dump(out), reason: reason);
        expect(again.report.rescued, isEmpty, reason: reason);
      }
      expect(referencedGraphs, greaterThan(20));
      expect(rescues, greaterThan(20));
      if (wellFormed) {
        expect(skips, 0);
        expect(fallbacks, 0);
      } else {
        expect(skips, greaterThan(0));
        expect(thrownByBaseline, greaterThan(0));
      }
    }

    test(
      'well-formed random graphs: every referenced block is rescued, '
      'none is skipped, no live workout is lost, results validate and a '
      'second run changes nothing',
      () => fuzz(wellFormed: true),
    );

    test(
      'malformed random graphs: rescue is never the reason preparation '
      'throws, skips happen only where expected, results validate and a '
      'second run changes nothing',
      () => fuzz(wellFormed: false),
    );
  });
}
