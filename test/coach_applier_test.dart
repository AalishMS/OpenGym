import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/coach/coach_applier.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/utils/split_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/coach_fixtures.dart';
import 'support/hive_test_harness.dart';

const String _userId = 'coach-user';
final DateTime _seeded = DateTime(2026, 9, 1);

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open(includeSplits: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ExerciseCatalog.clear();
    await HiveService.clearTrainingData();
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    await Hive.box<Split>(HiveService.splitsBox).clear();
    await Hive.box<SplitPreference>(HiveService.splitPreferencesBox).clear();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  test('an added plan starts at the chosen week, and an edited one keeps its '
      'progress', () async {
    await _seedPushAndPull();
    await TrainingBlockMigration().normalize(ownerId: _userId);
    final repo = TrainingBlockRepository(ownerId: () => _userId);
    final block = await repo.createBlock(
      splitId: kSplitId,
      name: 'Strength',
      weekCount: 2,
    );
    final start = repo.weeksForBlock(kSplitId, block.id).last.id;
    final before = HiveService.progressForPlan(kSplitId, 'a')!;
    await _apply(_editAddRemove(_snapshot()), starts: {'Legs': start});

    final added = HiveService.getPlans(splitId: kSplitId).last;
    expect(added.name, 'Legs');
    expect(
      HiveService.progressForPlan(kSplitId, added.id!)!.activeWeekId,
      start,
    );
    final after = HiveService.progressForPlan(kSplitId, 'a')!;
    expect(after.revision, before.revision);
    expect(after.activeWeekId, before.activeWeekId);
  });

  test('a starting week that is gone fails before writing anything', () async {
    await _seedPushAndPull();
    final proposal = _editAddRemove(_snapshot());
    final before = _fingerprint();
    await expectLater(
      _apply(proposal, starts: {'Legs': 'deleted-week'}),
      throwsStateError,
    );
    expect(_fingerprint(), before);
  });

  test('a first plan in the default split gets a four-week Block 1, and a '
      'later one leaves it alone', () async {
    final defaultId = await _seedDefault();
    await TrainingBlockMigration().normalize(ownerId: _userId);
    expect(HiveService.blocksForSplit(defaultId).single.plannedWeekCount, 1);
    Future<void> add(String name) =>
        _apply(_proposal(_snapshot(splitId: defaultId), plans: [_new(name)]));

    await add('Legs');
    final block = HiveService.blocksForSplit(defaultId).single;
    expect(block.plannedWeekCount, kDefaultBlockWeeks);
    expect(block.dirty, isTrue);

    await add('Arms');
    final after = HiveService.blocksForSplit(defaultId).single;
    expect(after.plannedWeekCount, kDefaultBlockWeeks);
    expect(after.updatedAt, block.updatedAt);
  });

  test('a change to the note alone keeps the effort targets', () async {
    await _seedSplit([
      _owned(
        plan('a', 'Push', [
          ExerciseTemplate(
            name: 'Bench Press',
            sets: 2,
            setTargets: [
              SetTemplate(reps: 8, weight: 60, rpe: 7),
              SetTemplate(reps: 8, weight: 60, rpe: 9),
            ],
          ),
        ], position: 0),
        color: 0,
      ),
    ]);
    final snap = _snapshot();
    final outcome = await _apply(
      _proposal(
        snap,
        plans: [
          CoachPlan(
            existing: snap.plans.single,
            name: 'Push',
            exercises: [
              CoachExercise(
                name: 'Bench Press',
                sets: const [
                  CoachSet(reps: 8, kg: 60),
                  CoachSet(reps: 8, kg: 60),
                ],
                note: 'Pause at the bottom.',
              ),
            ],
          ),
        ],
      ),
    );
    expect(outcome, isA<CoachApplied>());
    final exercise = HiveService.getPlanById('a')!.exercises.single;
    expect(exercise.note, 'Pause at the bottom.');
    expect(exercise.setTargets!.map((set) => set.rpe), [7, 9]);
  });

  test('an edit, an addition and a removal change only those plans, and never '
      'a session', () async {
    await _seedSplit([
      _owned(plan('a', 'Push', [_bench], position: 0), color: 3),
      _owned(plan('b', 'Pull', [_row], position: 1), color: 5),
      _owned(plan('c', 'Core', [_row], position: 2), color: 1),
    ]);
    await HiveService.putSessionRaw(
      session(DateTime(2026, 9, 2), {
        'Bench Press': [(5, 80)],
      }),
    );
    await TrainingBlockRestore().replace(
      graph: TrainingBlockMigration.prepareGraph(
        HiveService.readTrainingGraph(ownerId: _userId).ownedBy(_userId),
        rescue: true,
      ),
      stampRecords: false,
    );
    final sessions = _sessionsFingerprint();
    final untouched = jsonEncode(HiveService.getPlanById('c')!.toJson());
    final outcome = await _apply(_editAddRemove(_snapshot()));
    expect((outcome as CoachApplied).splitId, kSplitId);

    final edited = HiveService.getPlanById('a')!;
    expect(edited.name, 'Push day');
    expect(edited.exercises.single.name, 'Squat');
    expect(edited.exercises.single.setTargets!.map((t) => (t.reps, t.weight)), [
      (5, 100.0),
      (5, 100.0),
    ]);
    expect(edited.position, 0);
    expect(edited.planColor, kPlanColors[3]);
    expect(edited.userId, _userId);
    expect(edited.dirty, isTrue);
    expect(edited.updatedAt!.isAfter(_seeded), isTrue);

    final removed = HiveService.getPlanById('b')!;
    expect(removed.name, 'Pull');
    expect(removed.deletedAt, isNotNull);
    expect(removed.updatedAt, removed.deletedAt);
    expect(removed.dirty, isTrue);

    final plans = HiveService.getPlans(splitId: kSplitId);
    expect(plans.map((plan) => plan.name), ['Push day', 'Core', 'Legs']);
    expect(plans.last.position, 3);
    expect(plans.last.userId, _userId);
    expect(plans.last.dirty, isTrue);
    expect(jsonEncode(HiveService.getPlanById('c')!.toJson()), untouched);
    expect(_sessionsFingerprint(), sessions);
  });

  for (final (name, change, reason)
      in <(String, Future<void> Function(), CoachStaleReason)>[
        (
          'a plan was edited',
          () => HiveService.upsertPlan(
            HiveService.getPlanById('b')!.copyWith(name: 'Pull (edited)'),
          ),
          CoachStaleReason.plansChanged,
        ),
        (
          'a plan was added',
          () => HiveService.putPlanRaw(
            _owned(plan('c', 'Core', [_bench], position: 2), color: 2),
          ),
          CoachStaleReason.plansChanged,
        ),
        (
          'a plan was removed',
          () => HiveService.softDeletePlan('b'),
          CoachStaleReason.plansChanged,
        ),
        (
          'another split became active',
          () async {
            await HiveService.putSplitRaw(
              Split(
                id: 'other',
                name: 'Other',
                userId: _userId,
                createdAt: DateTime(2026, 9, 2),
              ),
            );
            await HiveService.putSplitPreferenceRaw(
              SplitPreference(userId: _userId, activeSplitId: 'other'),
            );
          },
          CoachStaleReason.activeSplitChanged,
        ),
      ]) {
    test('a proposal writes nothing once $name', () async {
      await _seedPushAndPull();
      final proposal = _editAddRemove(_snapshot());
      await change();
      final before = _fingerprint();
      final outcome = await _apply(proposal);
      expect((outcome as CoachApplyStale).reason, reason);
      expect(_fingerprint(), before);
    });
  }

  test(
    'a sync that only clears dirty does not make a proposal stale',
    () async {
      await _seedPushAndPull();
      final proposal = _editAddRemove(_snapshot());
      await HiveService.clearPlanDirty('b');
      expect(await _apply(proposal), isA<CoachApplied>());
    },
  );

  for (final (name, stages, seed, propose) in <
    (
      String,
      List<CoachApplyStage>,
      Future<String> Function(),
      ValidatedProposal Function(CoachSnapshot),
    )
  >[
    (
      'the active split',
      [CoachApplyStage.plansWritten, CoachApplyStage.tombstonesWritten],
      _seedPushAndPull,
      _editAddRemove,
    ),
    (
      'a new split',
      [
        CoachApplyStage.plansWritten,
        CoachApplyStage.splitWritten,
        CoachApplyStage.preferenceWritten,
      ],
      _seedPushAndPull,
      _newSplitProposal,
    ),
    (
      'the reused default split',
      [CoachApplyStage.preferenceWritten],
      _seedDefault,
      _newSplitProposal,
    ),
  ]) {
    for (final stage in stages) {
      test('a failure at ${stage.name} in $name restores everything', () async {
        final proposal = propose(_snapshot(splitId: await seed()));
        final before = _fingerprint();
        final applier = CoachApplier(
          applyHook: (current) async {
            if (current == stage) throw StateError('Injected failure');
          },
        );
        await expectLater(
          applier.apply(proposal, userId: _userId),
          throwsStateError,
        );
        expect(_fingerprint(), before);
      });
    }
  }

  test('a new split becomes active with its plans in order, and the old one '
      'stays as it was', () async {
    await _seedPushAndPull();
    final old = jsonEncode(HiveService.getPlanById('a')!.toJson());
    final splits = SplitProvider(userIdProvider: () => _userId);
    final provider = WorkoutPlanProvider(splits);
    addTearDown(() {
      provider.dispose();
      splits.dispose();
    });
    final applied =
        await splits.applyCoachProposal(_newSplitProposal(_snapshot()))
            as CoachApplied;
    expect(applied.reusedDefaultSplit, isFalse);
    expect(applied.splitId, isNot(kSplitId));

    final split = HiveService.getSplitById(applied.splitId)!;
    expect(split.name, 'Upper lower');
    expect(split.userId, _userId);
    expect(split.dirty, isTrue);
    expect(HiveService.getSplitPreference(_userId)!.dirty, isTrue);
    expect(HiveService.getActiveSplitId(_userId), applied.splitId);
    final plans = HiveService.getPlans(splitId: applied.splitId);
    expect(plans.map((plan) => plan.name), ['Upper', 'Lower', 'Upper B']);
    expect(plans.map((plan) => plan.position), [0, 1, 2]);
    expect(
      plans.every((plan) => plan.dirty == true && plan.userId == _userId),
      isTrue,
    );
    expect(jsonEncode(HiveService.getPlanById('a')!.toJson()), old);

    // The screens show it without a restart.
    expect(splits.activeSplitId, applied.splitId);
    expect(provider.plans, hasLength(3));
  });

  test('a new split takes over an untouched default split', () async {
    final defaultId = await _seedDefault();
    final outcome = await _apply(
      _newSplitProposal(_snapshot(splitId: defaultId)),
    );
    expect((outcome as CoachApplied).reusedDefaultSplit, isTrue);
    final split = HiveService.getSplits().single;
    expect(split.id, defaultId);
    expect(split.name, 'Upper lower');
    expect(HiveService.getPlans(splitId: defaultId), hasLength(3));
  });

  test('a new split past the limit writes nothing', () async {
    await _seedPushAndPull();
    for (var index = 1; index < SplitProvider.maxSplits; index++) {
      await HiveService.putSplitRaw(
        Split(
          id: 'split-extra-$index',
          name: 'Extra $index',
          userId: _userId,
          createdAt: DateTime(2026, 9, 1 + index),
        ),
      );
    }
    final before = _fingerprint();
    await expectLater(_apply(_newSplitProposal(_snapshot())), throwsStateError);
    expect(_fingerprint(), before);
  });
}

Future<CoachApplyOutcome> _apply(
  ValidatedProposal proposal, {
  Map<String, String> starts = const {},
}) => const CoachApplier().apply(
  proposal,
  userId: _userId,
  startingWeekIds: starts,
);

CoachPlan _new(String name) =>
    CoachPlan(existing: null, name: name, exercises: [_coachSquat]);

/// Edits the first plan, adds Legs, and removes the second plan.
ValidatedProposal _editAddRemove(CoachSnapshot snapshot) => _proposal(
  snapshot,
  plans: [
    CoachPlan(
      existing: snapshot.plans.first,
      name: 'Push day',
      exercises: [_coachSquat],
    ),
    _new('Legs'),
  ],
  removed: [snapshot.plans[1]],
);

Future<String> _seedPushAndPull() async {
  await _seedSplit([
    _owned(plan('a', 'Push', [_bench], position: 0), color: 0),
    _owned(plan('b', 'Pull', [_row], position: 1), color: 1),
  ]);
  return kSplitId;
}

final _bench = template('Bench Press', [(8, 60), (8, 60)]);
final _row = template('Barbell Row', [(10, 50)]);
final _coachSquat = CoachExercise(
  name: 'Squat',
  sets: const [CoachSet(reps: 5, kg: 100), CoachSet(reps: 5, kg: 100)],
  note: 'Brace hard.',
);

WorkoutPlan _owned(WorkoutPlan plan, {required int color}) => plan.copyWith(
  userId: _userId,
  dirty: false,
  planColor: kPlanColors[color],
  exercises: [
    for (final e in plan.exercises)
      e.copyWith(exerciseId: ExerciseCatalog.identity(e.name, e.exerciseId)),
  ],
);

/// The split `kSplitId`, active for the user, holding [plans].
Future<void> _seedSplit(List<WorkoutPlan> plans) async {
  await HiveService.putSplitRaw(
    Split(
      id: kSplitId,
      name: 'Push Pull Legs',
      userId: _userId,
      createdAt: _seeded,
      updatedAt: _seeded,
      dirty: false,
    ),
  );
  await HiveService.putSplitPreferenceRaw(
    SplitPreference(
      userId: _userId,
      activeSplitId: kSplitId,
      updatedAt: _seeded,
      dirty: false,
    ),
  );
  await HiveService.putPlansRaw({for (final plan in plans) plan.id!: plan});
}

/// The user's untouched `My Split`, active, with no plans or sessions.
Future<String> _seedDefault() async {
  final id = defaultSplitIdForUser(_userId);
  await HiveService.putSplitRaw(
    Split(
      id: id,
      name: 'My Split',
      userId: _userId,
      createdAt: _seeded,
      updatedAt: _seeded,
      dirty: false,
    ),
  );
  await HiveService.putSplitPreferenceRaw(
    SplitPreference(
      userId: _userId,
      activeSplitId: id,
      updatedAt: _seeded,
      dirty: false,
    ),
  );
  return id;
}

/// What the Coach would see for the active split right now.
CoachSnapshot _snapshot({String splitId = kSplitId}) {
  final splits = HiveService.getSplits();
  return CoachSnapshot(
    splitId: splitId,
    splitName: HiveService.getSplitById(splitId)!.name,
    plans: HiveService.getPlans(splitId: splitId),
    splitNames: [for (final split in splits) split.name],
    maxSplits: SplitProvider.maxSplits,
    customExercises: const [],
  );
}

ValidatedProposal _proposal(
  CoachSnapshot snapshot, {
  required List<CoachPlan> plans,
  List<WorkoutPlan> removed = const [],
}) => ValidatedProposal(
  target: CoachTarget.activeSplit,
  newSplitName: null,
  plans: plans,
  removedPlans: removed,
  snapshot: snapshot,
);

ValidatedProposal _newSplitProposal(CoachSnapshot snapshot) =>
    ValidatedProposal(
      target: CoachTarget.newSplit,
      newSplitName: 'Upper lower',
      plans: [
        for (final name in ['Upper', 'Lower', 'Upper B']) _new(name),
      ],
      removedPlans: const [],
      snapshot: snapshot,
    );

/// Every record in every box, including the fields `toJson` leaves out.
String _fingerprint() => jsonEncode({
  'plans': {
    for (final plan in HiveService.getAllPlansRaw())
      plan.id: {...plan.toJson(), 'userId': plan.userId, 'dirty': plan.dirty},
  },
  'splits': {
    for (final split in Hive.box<Split>(HiveService.splitsBox).values)
      split.id: {
        ...split.toJson(),
        'userId': split.userId,
        'dirty': split.dirty,
      },
  },
  'preferences': {
    for (final preference
        in Hive.box<SplitPreference>(HiveService.splitPreferencesBox).values)
      preference.userId: {
        'activeSplitId': preference.activeSplitId,
        'updatedAt': preference.updatedAt?.toIso8601String(),
        'dirty': preference.dirty,
      },
  },
  'sessions': _sessionsFingerprint(),
});

String _sessionsFingerprint() => jsonEncode({
  for (final session in HiveService.getAllSessionsRaw())
    session.id: {
      ...session.toJson(),
      'userId': session.userId,
      'dirty': session.dirty,
    },
});
