// The data set behind test/fixtures/hive_2_2_3/. It imports no Hive code, so
// the generator (which wrote the binary boxes with Hive 2.2.3) and the
// compatibility tests (which read them with the current Hive) share one
// definition of "what the boxes must hold".
//
// Every model type appears with all fields set and with every nullable field
// null. Edge values: negative and zero weights, -0.0, fractions that do not
// round-trip through decimal, ints beyond 32 bits, empty and non-ASCII strings,
// empty lists and nested maps.
import 'dart:typed_data';

import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as hs;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';

/// A write to a box: a value, or null to delete the key.
typedef FixtureOp<V> = (Object key, V? value);

/// The state a box ends in after [ops] ran in order.
Map<Object, V> finalState<V>(List<FixtureOp<V>> ops) {
  final state = <Object, V>{};
  for (final (key, value) in ops) {
    if (value == null) {
      state.remove(key);
    } else {
      state[key] = value;
    }
  }
  return state;
}

// Whole milliseconds only: Hive 2.2.3 stores a DateTime as milliseconds.
// The boxes were written on a machine set to UTC. Local times, but the same
// instants wherever the tests run.
final DateTime kLocalStamp =
    DateTime.utc(2026, 3, 14, 9, 26, 53, 589).toLocal();
final DateTime kLocalStamp2 =
    DateTime.utc(2025, 12, 31, 23, 59, 59, 999).toLocal();
final DateTime kUtcStamp = DateTime.utc(2026, 7, 1, 0, 0, 0, 1);
final DateTime kEpochStamp = DateTime.fromMillisecondsSinceEpoch(0);
final DateTime kPreEpochStamp = DateTime.fromMillisecondsSinceEpoch(
  -86400000 * 400 + 123,
);

const int kBigColor = 0xFF4CAF50; // beyond 32-bit signed
const int kBigInt = 4294967296; // 2^32
const int kHugeNegativeInt = -9007199254740991; // -(2^53 - 1)

abstract final class HiveFixtureData {
  // ---- Leaf values ---------------------------------------------------------

  static List<hs.Set> allFieldSets() => [
    hs.Set(
      reps: 8,
      weight: 102.5,
      rpe: 9,
      note: 'Felt strong - 3 reps in tank',
    ),
    hs.Set(reps: 0, weight: 0.0, rpe: null, note: null),
    hs.Set(reps: 12, weight: -22.5, rpe: 7, note: ''), // assisted, empty note
    hs.Set(reps: kBigInt, weight: 0.1 + 0.2, rpe: 10, note: 'Ünïcödé 🏋️ 日本語'),
    hs.Set(reps: -1, weight: -0.0, rpe: 0, note: 'negative reps and zero'),
    hs.Set(reps: 5, weight: 1e-300, rpe: null, note: null),
    hs.Set(reps: 6, weight: 1.7976931348623157e308, rpe: null, note: 'max'),
    hs.Set(reps: kHugeNegativeInt, weight: -100.25, rpe: -3, note: null),
  ];

  static ExerciseTemplate fullTemplate() => ExerciseTemplate(
    name: 'Bench Press',
    exerciseId: 'ex-bench-0001',
    sets: 3,
    setTargets: [
      SetTemplate(reps: 8, weight: 80.5, rpe: 8),
      SetTemplate(reps: 6, weight: -15.0, rpe: null), // assisted target
      SetTemplate(reps: 10, weight: 0.0, rpe: 6),
    ],
    note: 'Pause on chest 1s',
  );

  static ExerciseTemplate bareTemplate() => ExerciseTemplate(
    name: 'Plank',
    sets: 0,
    exerciseId: null,
    setTargets: null,
    note: null,
  );

  static ExerciseTemplate emptyTargetsTemplate() => ExerciseTemplate(
    name: 'Squat – ünï',
    exerciseId: 'ex-squat-0002',
    sets: 5,
    setTargets: [],
    note: '',
  );

  static Exercise fullExercise() => Exercise(
    name: 'Bench Press',
    exerciseId: 'ex-bench-0001',
    sets: allFieldSets(),
    note: 'Top set then back-offs',
  );

  static Exercise bareExercise() =>
      Exercise(name: 'Curl', sets: [], note: null, exerciseId: null);

  // ---- splits / split_preferences -----------------------------------------

  static List<FixtureOp<Split>> splitOps() => [
    (
      'split-full',
      Split(
        id: 'split-full',
        name: 'Push / Pull / Legs',
        createdAt: kLocalStamp,
        userId: 'user-1',
        updatedAt: kUtcStamp,
        deletedAt: kLocalStamp2,
        dirty: true,
      ),
    ),
    ('split-bare', Split(id: 'split-bare', name: '', createdAt: kEpochStamp)),
    (
      'split-clean',
      Split(
        id: 'split-clean',
        name: 'Upper/Lower – 日本語',
        createdAt: kPreEpochStamp,
        userId: 'user-2',
        updatedAt: kLocalStamp,
        deletedAt: null,
        dirty: false,
      ),
    ),
  ];

  static List<FixtureOp<SplitPreference>> splitPreferenceOps() => [
    (
      'user-1',
      SplitPreference(
        userId: 'user-1',
        activeSplitId: 'split-full',
        updatedAt: kLocalStamp,
        dirty: true,
      ),
    ),
    (
      'local',
      SplitPreference(
        userId: 'local',
        activeSplitId: 'split-bare',
        updatedAt: null,
        dirty: null,
      ),
    ),
    (
      'user-2',
      SplitPreference(
        userId: 'user-2',
        activeSplitId: 'split-clean',
        updatedAt: kUtcStamp,
        dirty: false,
      ),
    ),
  ];

  // ---- workout_plans: has overwritten and deleted keys, never compacted ----

  static List<FixtureOp<WorkoutPlan>> planOps() => [
    (
      'plan-full',
      WorkoutPlan(
        name: 'Push day',
        exercises: [fullTemplate(), bareTemplate(), emptyTargetsTemplate()],
        planColor: kBigColor,
        id: 'plan-full',
        userId: 'user-1',
        updatedAt: kLocalStamp,
        deletedAt: kUtcStamp,
        dirty: true,
        splitId: 'split-full',
        position: 3,
      ),
    ),
    (
      'plan-doomed',
      WorkoutPlan(
        name: 'To be deleted',
        exercises: [fullTemplate()],
        id: 'plan-doomed',
      ),
    ),
    (
      'plan-bare',
      WorkoutPlan(
        name: 'Bare',
        exercises: [],
        planColor: null,
        id: null,
        userId: null,
        updatedAt: null,
        deletedAt: null,
        dirty: null,
        splitId: null,
        position: null,
      ),
    ),
    (
      'plan-rewritten',
      WorkoutPlan(name: 'Old version', exercises: [], id: 'plan-rewritten'),
    ),
    ('plan-doomed', null),
    (
      'plan-rewritten',
      WorkoutPlan(
        name: 'Rewritten',
        exercises: [bareTemplate()],
        planColor: -1,
        id: 'plan-rewritten',
        userId: 'user-2',
        updatedAt: kLocalStamp2,
        dirty: false,
        splitId: 'split-clean',
        position: 0,
      ),
    ),
    (
      'plan-clean',
      WorkoutPlan(
        name: 'Lower',
        exercises: [emptyTargetsTemplate(), fullTemplate()],
        planColor: 0,
        id: 'plan-clean',
        userId: 'user-2',
        updatedAt: kPreEpochStamp,
        deletedAt: null,
        dirty: false,
        splitId: 'split-clean',
        position: kBigInt,
      ),
    ),
  ];

  // ---- workout_sessions: compacted after deletes and overwrites -----------

  static WorkoutSession fullSession() => WorkoutSession(
    date: kLocalStamp,
    planName: 'Push day',
    exercises: [fullExercise(), bareExercise()],
    weekNumber: 4,
    id: 'session-full',
    userId: 'user-1',
    planId: 'plan-full',
    updatedAt: kUtcStamp,
    deletedAt: kLocalStamp2,
    dirty: true,
    splitId: 'split-full',
    isCompleted: false,
    startedAt: kLocalStamp2,
    timerStartedAt: kUtcStamp,
    durationSeconds: 3725,
    trainingWeekId: 'week-full',
    completionTransition: {
      'expectedRevision': 'rev-1',
      'sourceWeekId': 'week-full',
      'nextWeekId': null,
      'resultRevision': 'rev-2',
      'committedAt': '2026-03-14T09:26:53.589',
      'nested': {
        'list': [1, 2.5, true, null, 'x', <String, dynamic>{}],
      },
    },
    planExerciseIds: ['ex-bench-0001', 'ex-squat-0002', ''],
  );

  static WorkoutSession bareSession() => WorkoutSession(
    date: kEpochStamp,
    planName: '',
    exercises: [],
    weekNumber: 1,
    id: null,
    userId: null,
    planId: null,
    updatedAt: null,
    deletedAt: null,
    dirty: null,
    splitId: null,
    isCompleted: true,
    startedAt: null,
    timerStartedAt: null,
    durationSeconds: null,
    trainingWeekId: null,
    completionTransition: null,
    planExerciseIds: null,
  );

  static List<FixtureOp<WorkoutSession>> sessionOps() => [
    ('session-full', fullSession()),
    ('session-doomed-1', fullSession()),
    ('session-bare', bareSession()),
    (
      'session-rewritten',
      WorkoutSession(date: kLocalStamp, planName: 'v1', exercises: []),
    ),
    ('session-doomed-2', bareSession()),
    ('session-doomed-1', null),
    (
      'session-rewritten',
      WorkoutSession(
        date: kPreEpochStamp,
        planName: 'Rewritten – ünï',
        exercises: [fullExercise()],
        weekNumber: kBigInt,
        id: 'session-rewritten',
        userId: 'user-2',
        planId: 'plan-clean',
        updatedAt: kLocalStamp,
        dirty: false,
        splitId: 'split-clean',
        isCompleted: true,
        startedAt: kLocalStamp2,
        durationSeconds: 0,
        trainingWeekId: 'week-clean',
        completionTransition: {},
        planExerciseIds: [],
      ),
    ),
    ('session-doomed-2', null),
    (
      'session-negative',
      WorkoutSession(
        date: kLocalStamp2,
        planName: 'Assisted',
        exercises: [
          Exercise(
            name: 'Assisted pull-up',
            sets: [
              hs.Set(reps: 10, weight: -35.0),
              hs.Set(reps: 8, weight: -30.5, rpe: 8),
            ],
          ),
        ],
        weekNumber: 2,
        id: 'session-negative',
      ),
    ),
  ];

  // ---- training_blocks / weeks / progress ---------------------------------

  static List<FixtureOp<TrainingBlock>> blockOps() => [
    (
      'block-full',
      TrainingBlock(
        id: 'block-full',
        splitId: 'split-full',
        name: 'Hypertrophy 1',
        position: 2,
        createdAt: kLocalStamp,
        userId: 'user-1',
        updatedAt: kUtcStamp,
        deletedAt: kLocalStamp2,
        dirty: true,
        plannedWeekCount: 6,
        plannedWeekCountUpdatedAt: kLocalStamp2,
      ),
    ),
    (
      'block-bare',
      TrainingBlock(
        id: 'block-bare',
        splitId: 'split-bare',
        name: '',
        position: 0,
        createdAt: kEpochStamp,
      ),
    ),
    (
      'block-clean',
      TrainingBlock(
        id: 'block-clean',
        splitId: 'split-clean',
        name: 'Strength – 日本語',
        position: -1,
        createdAt: kPreEpochStamp,
        userId: 'user-2',
        updatedAt: kLocalStamp,
        dirty: false,
        plannedWeekCount: 0,
        plannedWeekCountUpdatedAt: null,
      ),
    ),
  ];

  static List<FixtureOp<TrainingWeek>> weekOps() => [
    (
      'week-full',
      TrainingWeek(
        id: 'week-full',
        splitId: 'split-full',
        blockId: 'block-full',
        number: 3,
        createdAt: kLocalStamp,
        userId: 'user-1',
        updatedAt: kUtcStamp,
        deletedAt: kLocalStamp2,
        dirty: true,
      ),
    ),
    (
      'week-bare',
      TrainingWeek(
        id: 'week-bare',
        splitId: 'split-bare',
        blockId: 'block-bare',
        number: 1,
        createdAt: kEpochStamp,
      ),
    ),
    (
      'week-clean',
      TrainingWeek(
        id: 'week-clean',
        splitId: 'split-clean',
        blockId: 'block-clean',
        number: kBigInt,
        createdAt: kPreEpochStamp,
        userId: 'user-2',
        updatedAt: kLocalStamp,
        dirty: false,
      ),
    ),
  ];

  static List<FixtureOp<WorkoutProgress>> progressOps() => [
    (
      'progress-full',
      WorkoutProgress(
        id: 'progress-full',
        splitId: 'split-full',
        planId: 'plan-full',
        activeWeekId: 'week-full',
        state: WorkoutProgressState.awaitingBoundary,
        revision: 'rev-uuid-1',
        userId: 'user-1',
        updatedAt: kUtcStamp,
        deletedAt: kLocalStamp2,
        dirty: true,
        availableWeekIds: ['week-full', 'week-clean', ''],
      ),
    ),
    (
      'progress-bare',
      WorkoutProgress(
        id: 'progress-bare',
        splitId: 'split-bare',
        planId: 'plan-bare',
        activeWeekId: 'week-bare',
        state: WorkoutProgressState.ready,
        revision: '',
      ),
    ),
    (
      'progress-clean',
      WorkoutProgress(
        id: 'progress-clean',
        splitId: 'split-clean',
        planId: 'plan-clean',
        activeWeekId: 'week-clean',
        state: WorkoutProgressState.ready,
        revision: 'rev-uuid-3',
        userId: 'user-2',
        updatedAt: kLocalStamp,
        dirty: false,
        availableWeekIds: [],
      ),
    ),
  ];

  // ---- raw / dynamic boxes -------------------------------------------------

  /// `exercise_definitions`: plain maps, keyed by definition id.
  static List<FixtureOp<Map<String, dynamic>>> exerciseDefinitionOps() => [
    (
      'ex-custom-1',
      ExerciseDefinition(
        id: 'ex-custom-1',
        name: 'Zercher squat',
        aliases: ['Zercher', 'Zercher Squat – ünï'],
        category: 'Legs',
        builtIn: false,
        mergedIntoId: 'ex-squat-0002',
        userId: 'user-1',
        updatedAt: kUtcStamp,
        dirty: true,
      ).toJson(),
    ),
    (
      'ex-builtin-override',
      const ExerciseDefinition(
        id: 'ex-builtin-override',
        name: 'Bench',
        builtIn: true,
      ).toJson(),
    ),
    (
      'ex-merged-away',
      const ExerciseDefinition(id: 'ex-merged-away', name: 'Gone').toJson(),
    ),
    ('ex-merged-away', null),
  ];

  /// The intents keep local times as text with no zone, so the boxes hold the
  /// clock of the UTC machine that wrote them.
  static Map<String, dynamic> _asWritten(Map<String, dynamic> json) =>
      json.map((key, value) {
        final time =
            value is String && !value.endsWith('Z')
                ? DateTime.tryParse(value)
                : null;
        return MapEntry(
          key,
          time == null
              ? value
              : time.toUtc().toIso8601String().replaceFirst('Z', ''),
        );
      });

  /// `training_operations`: the app's pending-intent maps (as it writes them
  /// today) plus one entry per primitive/collection type Hive can hold, and an
  /// int key.
  static List<FixtureOp<Object?>> operationOps() {
    final week = finalState(weekOps())['week-full']!;
    final block = finalState(blockOps())['block-full']!;
    final progress = finalState(progressOps())['progress-full']!;
    return [
      (
        'weekRebase',
        {
          'ownerId': 'user-1',
          'previousNumber': 2,
          'week': _asWritten(week.toJson()),
          'dirty': true,
        },
      ),
      (
        'boundary',
        {
          'ownerId': 'user-1',
          'action': 'advance',
          'planId': 'plan-full',
          'expectedRevision': 'rev-uuid-1',
          'sourceWeekId': 'week-full',
          'block': _asWritten(block.toJson()),
          'weeks': [_asWritten(week.toJson()), _asWritten(week.toJson())],
          'progress': _asWritten(progress.toJson()),
        },
      ),
      (
        'create',
        {
          'ownerId': null,
          'block': _asWritten(block.toJson()),
          'weeks': <Map<String, dynamic>>[],
        },
      ),
      (
        'types',
        {
          'int': 42,
          'negInt': -7,
          'bigInt': kBigInt,
          'double': 3.5,
          'negZero': -0.0,
          'bool': true,
          'false': false,
          'null': null,
          'string': 'ünï 🏋️',
          'empty': '',
          'list': [1, 'two', 3.0, null, true, <dynamic>[]],
          'nested': {
            'a': {
              'b': [
                {'c': 1},
              ],
            },
          },
          'dateTime': kLocalStamp,
          'bytes': Uint8List.fromList([0, 1, 2, 254, 255]),
          'intList': [1, 2, 3],
          'doubleList': [1.5, -2.5],
          'stringList': ['a', 'b'],
          'boolList': [true, false],
        },
      ),
      (7, 'integer key'),
      ('gone', 'soon deleted'),
      ('gone', null),
    ];
  }

  // ---- legacy: boxes written before ids became keys ------------------------
  //
  // Auto-increment int keys (`box.add`), plans and sessions without ids, split
  // ids, owners or sync stamps. HiveService.init re-keys them on first launch.

  static List<WorkoutPlan> legacyPlans() => [
    WorkoutPlan(
      name: 'Push',
      exercises: [
        ExerciseTemplate(name: 'Bench Press', sets: 3),
        ExerciseTemplate(
          name: 'Dip',
          sets: 2,
          setTargets: [SetTemplate(reps: 10, weight: -20.0)],
        ),
      ],
      planColor: 0xFF2196F3,
    ),
    WorkoutPlan(name: 'Pull', exercises: [], position: 1),
  ];

  static List<WorkoutSession> legacySessions() => [
    WorkoutSession(
      date: kLocalStamp2,
      planName: 'push',
      exercises: [
        Exercise(name: 'Bench Press', sets: [hs.Set(reps: 8, weight: 60.0)]),
      ],
      weekNumber: 2,
    ),
    WorkoutSession(date: kLocalStamp, planName: 'Unknown plan', exercises: []),
  ];
}

// ---------------------------------------------------------------------------
// Describing values for comparison
// ---------------------------------------------------------------------------

/// Reduces a stored value to plain data that [equals] can compare exactly,
/// keeping the distinctions a round trip could lose: int vs double, -0.0,
/// the exact double bits, a DateTime's instant (milliseconds) and UTC flag, a map's key
/// types, and every Hive field of every model.
Object? describeValue(Object? v) {
  switch (v) {
    case null:
      return null;
    case bool():
      return v;
    case int():
      return 'int:$v';
    case double():
      final bits = (ByteData(8)
        ..setFloat64(0, v)).getUint64(0).toRadixString(16);
      return 'double:$v/$bits';
    case String():
      return v;
    case DateTime():
      return 'dt:${v.millisecondsSinceEpoch}${v.isUtc ? 'Z' : ''}';
    case Uint8List():
      return 'bytes:${v.join(',')}';
    case List():
      return [for (final e in v) describeValue(e)];
    case Map():
      return {
        for (final e in v.entries)
          '${e.key.runtimeType}:${e.key}': describeValue(e.value),
      };
    case hs.Set():
      return {
        'type': 'Set',
        'reps': describeValue(v.reps),
        'weight': describeValue(v.weight),
        'rpe': describeValue(v.rpe),
        'note': describeValue(v.note),
      };
    case SetTemplate():
      return {
        'type': 'SetTemplate',
        'reps': describeValue(v.reps),
        'weight': describeValue(v.weight),
        'rpe': describeValue(v.rpe),
      };
    case Exercise():
      return {
        'type': 'Exercise',
        'name': describeValue(v.name),
        'sets': describeValue(v.sets),
        'note': describeValue(v.note),
        'exerciseId': describeValue(v.exerciseId),
      };
    case ExerciseTemplate():
      return {
        'type': 'ExerciseTemplate',
        'name': describeValue(v.name),
        'sets': describeValue(v.sets),
        'setTargets': describeValue(v.setTargets),
        'note': describeValue(v.note),
        'exerciseId': describeValue(v.exerciseId),
      };
    case Split():
      return {
        'type': 'Split',
        'id': describeValue(v.id),
        'name': describeValue(v.name),
        'userId': describeValue(v.userId),
        'createdAt': describeValue(v.createdAt),
        'updatedAt': describeValue(v.updatedAt),
        'deletedAt': describeValue(v.deletedAt),
        'dirty': describeValue(v.dirty),
      };
    case SplitPreference():
      return {
        'type': 'SplitPreference',
        'userId': describeValue(v.userId),
        'activeSplitId': describeValue(v.activeSplitId),
        'updatedAt': describeValue(v.updatedAt),
        'dirty': describeValue(v.dirty),
      };
    case WorkoutPlan():
      return {
        'type': 'WorkoutPlan',
        'name': describeValue(v.name),
        'exercises': describeValue(v.exercises),
        'planColor': describeValue(v.planColor),
        'id': describeValue(v.id),
        'userId': describeValue(v.userId),
        'updatedAt': describeValue(v.updatedAt),
        'deletedAt': describeValue(v.deletedAt),
        'dirty': describeValue(v.dirty),
        'splitId': describeValue(v.splitId),
        'position': describeValue(v.position),
      };
    case WorkoutSession():
      return {
        'type': 'WorkoutSession',
        'date': describeValue(v.date),
        'planName': describeValue(v.planName),
        'exercises': describeValue(v.exercises),
        'weekNumber': describeValue(v.weekNumber),
        'id': describeValue(v.id),
        'userId': describeValue(v.userId),
        'planId': describeValue(v.planId),
        'updatedAt': describeValue(v.updatedAt),
        'deletedAt': describeValue(v.deletedAt),
        'dirty': describeValue(v.dirty),
        'splitId': describeValue(v.splitId),
        'isCompleted': describeValue(v.isCompleted),
        'startedAt': describeValue(v.startedAt),
        'timerStartedAt': describeValue(v.timerStartedAt),
        'durationSeconds': describeValue(v.durationSeconds),
        'trainingWeekId': describeValue(v.trainingWeekId),
        'completionTransition': describeValue(v.completionTransition),
        'planExerciseIds': describeValue(v.planExerciseIds),
      };
    case TrainingBlock():
      return {
        'type': 'TrainingBlock',
        'id': describeValue(v.id),
        'splitId': describeValue(v.splitId),
        'name': describeValue(v.name),
        'position': describeValue(v.position),
        'createdAt': describeValue(v.createdAt),
        'userId': describeValue(v.userId),
        'updatedAt': describeValue(v.updatedAt),
        'deletedAt': describeValue(v.deletedAt),
        'dirty': describeValue(v.dirty),
        'plannedWeekCount': describeValue(v.plannedWeekCount),
        'plannedWeekCountUpdatedAt': describeValue(v.plannedWeekCountUpdatedAt),
      };
    case TrainingWeek():
      return {
        'type': 'TrainingWeek',
        'id': describeValue(v.id),
        'splitId': describeValue(v.splitId),
        'blockId': describeValue(v.blockId),
        'number': describeValue(v.number),
        'createdAt': describeValue(v.createdAt),
        'userId': describeValue(v.userId),
        'updatedAt': describeValue(v.updatedAt),
        'deletedAt': describeValue(v.deletedAt),
        'dirty': describeValue(v.dirty),
      };
    case WorkoutProgress():
      return {
        'type': 'WorkoutProgress',
        'id': describeValue(v.id),
        'splitId': describeValue(v.splitId),
        'planId': describeValue(v.planId),
        'activeWeekId': describeValue(v.activeWeekId),
        'state': describeValue(v.state),
        'revision': describeValue(v.revision),
        'userId': describeValue(v.userId),
        'updatedAt': describeValue(v.updatedAt),
        'deletedAt': describeValue(v.deletedAt),
        'dirty': describeValue(v.dirty),
        'availableWeekIds': describeValue(v.availableWeekIds),
      };
  }
  throw ArgumentError('Cannot describe ${v.runtimeType}');
}

/// Describes a whole box's contents, keyed by key (with its type).
Map<String, Object?> describeBox(Map<Object?, Object?> contents) => {
  for (final e in contents.entries)
    '${e.key.runtimeType}:${e.key}': describeValue(e.value),
};
