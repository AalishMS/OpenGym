import 'dart:convert';

import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/workout_session.dart';
import 'exercise_catalog.dart';
import 'load_mode.dart';

/// The keys of `Exercise.adjustments`: changes made for one workout only.
/// The next workout is built from this one with all of them undone
/// ([WorkoutToday.restore]), so next week starts from the original lineup.
abstract final class TodayAdjustments {
  /// The exercise is skipped today: none of its rows count, and it stays in
  /// place, folded, until undone.
  static const skipped = 'skipped';

  // Keep mixed prescriptions in order even when a middle row is omitted.
  static const omittedRows = 'omittedRows';

  /// The exercise was moved to the end for later; the value is the index it
  /// held. It goes back there next time.
  static const deferredFrom = 'deferredFrom';

  /// The exercise stands in today for another; the value is that exercise's
  /// JSON, which next time restores.
  static const swappedFrom = 'swappedFrom';

  /// The exercise's superset is broken for today only.
  static const unlinked = 'unlinked';

  /// The answer to today's progression suggestion: `applied` or `kept`.
  static const progression = 'progression';
}

/// Where the next set to do is: [exercise] and [set] indexes.
typedef SetPointer = ({int exercise, int set});

/// What Finish found in a draft.
class FinishCounts {
  /// Sets confirmed as performed.
  final int performed;

  /// Pending rows that have values and could be confirmed at Finish.
  final int populatedPending;

  const FinishCounts(this.performed, this.populatedPending);
}

/// Pure rules for a workout's performed and pending rows and for the
/// changes it makes for today only.
abstract final class WorkoutToday {
  static Map<String, dynamic> _adj(Exercise e) =>
      e.adjustments == null
          ? <String, dynamic>{}
          : Map<String, dynamic>.from(e.adjustments!);

  static bool isSkipped(Exercise e) =>
      e.adjustments?[TodayAdjustments.skipped] == true;

  static bool isDeferred(Exercise e) =>
      e.adjustments?[TodayAdjustments.deferredFrom] is int;

  static bool isSwapped(Exercise e) =>
      e.adjustments?[TodayAdjustments.swappedFrom] is Map;

  /// The name of the exercise this one stands in for today, if any.
  static String? swappedFromName(Exercise e) {
    final from = e.adjustments?[TodayAdjustments.swappedFrom];
    return from is Map ? from['name'] as String? : null;
  }

  static bool isUnlinked(Exercise e) =>
      e.adjustments?[TodayAdjustments.unlinked] == true;

  /// [e] with today's adjustment [key] set to [value], or removed when null.
  static Exercise adjust(Exercise e, String key, Object? value) {
    final map = _adj(e);
    if (value == null) {
      map.remove(key);
    } else {
      map[key] = value;
    }
    return e.copyWith(adjustments: map.isEmpty ? null : map);
  }

  /// A row is counted once it is performed and has reps (or seconds).
  static bool counts(gym.Set set) => set.performed && set.reps > 0;

  /// Whether [e] has a row that counts. Skip today, Swap for today and
  /// Replace from now on leave such an exercise alone: a set marked done is
  /// never thrown away by a menu action.
  static bool hasPerformed(Exercise e) => e.sets.any(counts);

  /// Whether the lifter has begun [session]: its timer ran or a set is marked
  /// done. The timer is optional, so either is enough to finish it. A week
  /// that was only opened is not begun.
  static bool isBegun(WorkoutSession session) =>
      session.hasStarted || session.exercises.any(hasPerformed);

  /// The waiting rows of [e] with no weight yet, by index: those at 0 in a
  /// weighted exercise. They are not logged without asking, since 0 kg is
  /// rarely what was lifted.
  ///
  /// A set done at 0 in this workout, or in [previous] (the exercise's last
  /// log), says 0 is how the lifter logs it, as for a bodyweight exercise of
  /// their own. Added load, assistance and holds read 0 as bodyweight.
  static Set<int> missingWeights(
    Exercise e, {
    Iterable<gym.Set> previous = const [],
  }) {
    final rows = {
      for (final (index, set) in e.sets.indexed)
        if (!set.performed && set.weight == 0) index,
    };
    if (rows.isEmpty ||
        ExerciseCatalog.isTimed(e.name, e.exerciseId) ||
        e.sets.followedBy(previous).any((s) => counts(s) && s.weight == 0) ||
        LoadMode.resolve(
              name: e.name,
              exerciseId: e.exerciseId,
              stored: e.loadMode,
              weights: e.sets.map((s) => s.weight),
            ) !=
            LoadMode.weight) {
      return const {};
    }
    return rows;
  }

  /// The first row Finish would log with no weight, [missing] being each
  /// exercise's [missingWeights]. Null when there is none.
  static SetPointer? firstMissingWeight(
    WorkoutSession session,
    Set<int> Function(int exercise) missing,
  ) {
    for (final (index, e) in session.exercises.indexed) {
      if (isSkipped(e)) continue;
      for (final row in missing(index)) {
        if (e.sets[row].reps > 0) return (exercise: index, set: row);
      }
    }
    return null;
  }

  /// The superset group the exercise belongs to today, if it still has one.
  static String? groupOf(Exercise e) =>
      e.supersetGroup == null || isUnlinked(e) || isSkipped(e)
          ? null
          : e.supersetGroup;

  /// Runs of neighbouring exercises in the same group, as index lists. An
  /// exercise on its own is a run of one.
  static List<List<int>> runs(List<Exercise> exercises) {
    final result = <List<int>>[];
    for (var i = 0; i < exercises.length; i++) {
      final group = groupOf(exercises[i]);
      if (group != null &&
          result.isNotEmpty &&
          groupOf(exercises[result.last.last]) == group) {
        result.last.add(i);
      } else {
        result.add([i]);
      }
    }
    return result;
  }

  /// The run [index] is in, when it is a superset of two or more.
  static List<int>? supersetOf(List<Exercise> exercises, int index) {
    for (final run in runs(exercises)) {
      if (run.contains(index)) return run.length > 1 ? run : null;
    }
    return null;
  }

  /// The first pending row with values, in the order the workout is done:
  /// a superset round by round, everything else exercise by exercise.
  /// Skipped exercises are passed over. Null when nothing is pending.
  static SetPointer? nextSet(WorkoutSession session) {
    if (session.isCompleted) return null;
    final exercises = session.exercises;
    for (final run in runs(exercises)) {
      final rounds = run
          .map((i) => exercises[i].sets.length)
          .fold<int>(0, (a, b) => a > b ? a : b);
      if (run.length == 1) {
        final i = run.single;
        if (isSkipped(exercises[i])) continue;
        final set = exercises[i].sets.indexWhere((s) => !s.performed);
        if (set >= 0) return (exercise: i, set: set);
        continue;
      }
      for (var round = 0; round < rounds; round++) {
        for (final i in run) {
          final sets = exercises[i].sets;
          if (round < sets.length && !sets[round].performed) {
            return (exercise: i, set: round);
          }
        }
      }
    }
    return null;
  }

  /// Where the workout goes after the set at ([exercise], [set]) is
  /// confirmed: in a superset, the same round of the next exercise in it,
  /// else the next exercise's first pending row. Null when it stays.
  static SetPointer? advanceAfter(
    WorkoutSession session,
    int exercise,
    int set,
  ) {
    final run = supersetOf(session.exercises, exercise);
    if (run == null) return null;
    // Stay in the current pairing even with other unfinished exercises
    // earlier in the list. Start with the round that was just tapped.
    final rounds = run.map((i) => session.exercises[i].sets.length)
        .reduce((a, b) => a > b ? a : b);
    for (var offset = 0; offset < rounds; offset++) {
      final round = (set + offset) % rounds;
      for (final i in run) {
        final sets = session.exercises[i].sets;
        if (round < sets.length && !sets[round].performed) {
          return (exercise: i, set: round);
        }
      }
    }
    return null;
  }

  /// Whether confirming the set at ([exercise], [set]) finished a superset
  /// round: every exercise in the run has that round performed.
  static bool roundComplete(WorkoutSession session, int exercise, int set) {
    final run = supersetOf(session.exercises, exercise);
    if (run == null) return false;
    return run.every((i) {
      final sets = session.exercises[i].sets;
      return set >= sets.length || sets[set].performed;
    });
  }

  static FinishCounts finishCounts(WorkoutSession session) {
    var performed = 0, pending = 0;
    for (final e in session.exercises) {
      final skipped = isSkipped(e);
      for (final s in e.sets) {
        if (counts(s)) {
          performed++;
        } else if (!skipped && !s.performed && s.reps > 0) {
          pending++;
        }
      }
    }
    return FinishCounts(performed, pending);
  }

  /// The draft as it is logged. Performed rows stay, even in a skipped
  /// exercise; pending rows with values are confirmed when
  /// [confirmRemaining], and otherwise (with empty rows and the pending rows
  /// of a skipped exercise) move to `Exercise.unperformed`, which no
  /// statistic reads but the next workout starts from. Of today's changes
  /// the log keeps only what the next workout needs to undo them.
  static WorkoutSession finalize(
    WorkoutSession session, {
    required bool confirmRemaining,
  }) => session.copyWith(
    exercises: [
      for (final e in session.exercises) _finalizeExercise(e, confirmRemaining),
    ],
  );

  static Exercise _finalizeExercise(Exercise e, bool confirmRemaining) {
    final kept = <gym.Set>[], left = <gym.Set>[...?e.unperformed];
    final skipped = isSkipped(e);
    final omitted = <int>[];
    for (final (index, set) in e.sets.indexed) {
      if (counts(set)) {
        kept.add(set);
      } else if (!skipped && confirmRemaining && set.reps > 0) {
        kept.add(set.copyWith(done: true));
      } else {
        omitted.add(index);
        left.add(skipped ? set.copyWith(done: false) : set);
      }
    }
    final logged = e.copyWith(
      sets: kept,
      unperformed: left.isEmpty ? null : left,
      adjustments: _forNextTime(e.adjustments),
    );
    if (omitted.isEmpty || omitted.first >= kept.length) return logged;
    return adjust(logged, TodayAdjustments.omittedRows, omitted);
  }

  /// The adjustments a log keeps: a swap and a move for later, which the
  /// next workout undoes, and where left-out rows sat. A skip, a broken
  /// superset and the answer to the suggestion were for today only.
  static Map<String, dynamic>? _forNextTime(Map<String, dynamic>? adjustments) {
    if (adjustments == null) return null;
    final kept = {
      for (final key in const [
        TodayAdjustments.swappedFrom,
        TodayAdjustments.deferredFrom,
        TodayAdjustments.omittedRows,
      ])
        if (adjustments.containsKey(key)) key: adjustments[key],
    };
    return kept.isEmpty ? null : kept;
  }

  /// [e], a logged exercise, with [set] added. When the log left rows for
  /// next time, the set added is the first of them done late: it leaves
  /// `unperformed`, so the next workout still has the plan's count.
  static Exercise withLoggedSet(Exercise e, gym.Set set) {
    final sets = [...e.sets, set];
    final left = e.unperformed;
    if (left == null || left.isEmpty) return e.copyWith(sets: sets);
    final rest = left.sublist(1);
    final omitted = omittedRowsOf(e);
    return adjust(
      e.copyWith(sets: sets, unperformed: rest.isEmpty ? null : rest),
      TodayAdjustments.omittedRows,
      omitted.length > 1 ? omitted.sublist(1) : null,
    );
  }

  /// Where the rows a log left out sat among its rows, when it saved them.
  /// Empty when they all came after the logged ones.
  static List<int> omittedRowsOf(Exercise e) {
    final indexes = e.adjustments?[TodayAdjustments.omittedRows];
    if (indexes is! List || indexes.length != (e.unperformed?.length ?? 0)) {
      return const [];
    }
    final rows = <int>[];
    for (final i in indexes) {
      if (i is! int) return const [];
      rows.add(i);
    }
    return rows;
  }

  /// [previous], the sets a log kept, at the rows they were planned in: the
  /// next workout puts left-out rows back at [omitted] (see
  /// [omittedRowsOf]), and those rows have no Previous.
  static List<gym.Set?> alignPrevious(
    List<gym.Set> previous,
    List<int> omitted,
  ) {
    if (omitted.isEmpty) return previous;
    final gaps = omitted.toSet();
    final rows = <gym.Set?>[];
    var next = 0;
    while (next < previous.length) {
      rows.add(gaps.contains(rows.length) ? null : previous[next++]);
    }
    return rows;
  }

  /// Whether [a] and [b] have the same exercises and rows.
  static bool sameRows(WorkoutSession a, WorkoutSession b) =>
      a.exercises.length == b.exercises.length &&
      [
        for (var i = 0; i < a.exercises.length; i++)
          jsonEncode(a.exercises[i]) == jsonEncode(b.exercises[i]),
      ].every((same) => same);

  /// [session] as the record rules should judge it while it is live: pending
  /// rows read as empty, so only performed work can be a record. Set indexes
  /// are kept, so marks still point at the right rows.
  static WorkoutSession performedView(WorkoutSession session) {
    if (session.isCompleted) return session;
    return session.copyWith(
      exercises: [
        for (final e in session.exercises)
          e.copyWith(
            sets: [
              for (final s in e.sets)
                s.performed && !isSkipped(e) ? s : gym.Set(reps: 0, weight: 0),
            ],
          ),
      ],
    );
  }

  /// The prescription [e] leaves for next time: its rows, then those it left
  /// unperformed.
  static List<gym.Set> prescription(Exercise e) => [
    ...e.sets,
    ...?e.unperformed,
  ];

  /// [session] with today's changes undone: swaps give back the exercise
  /// they replaced, moved exercises go back to their place, skips and
  /// broken supersets are forgotten. The next workout is built from this.
  static WorkoutSession restore(WorkoutSession session) {
    if (!session.exercises.any((e) => e.adjustments != null)) return session;
    final list = <({Exercise exercise, int? from})>[];
    for (final e in session.exercises) {
      final adj = e.adjustments ?? const {};
      var restored = e;
      final original = adj[TodayAdjustments.swappedFrom];
      if (original is Map) {
        try {
          restored = Exercise.fromJson(_stringMap(original));
        } on Object {
          restored = e;
        }
      }
      final indexes = adj[TodayAdjustments.omittedRows];
      final omitted = restored.unperformed;
      if (indexes is List && omitted != null && omitted.length == indexes.length) {
        final rows = [...restored.sets];
        for (final (i, row) in omitted.indexed) {
          final at = indexes[i];
          rows.insert(at is int ? at.clamp(0, rows.length) : rows.length, row);
        }
        restored = restored.copyWith(sets: rows, unperformed: null);
      }
      list.add((
        exercise: restored.copyWith(adjustments: null),
        from: adj[TodayAdjustments.deferredFrom] as int?,
      ));
    }
    final inPlace = [
      for (final item in list)
        if (item.from == null) item.exercise,
    ];
    final moved = [
      for (final item in list)
        if (item.from != null) item,
    ]..sort((a, b) => a.from!.compareTo(b.from!));
    for (final item in moved) {
      final at = item.from!.clamp(0, inPlace.length);
      inPlace.insert(at, item.exercise);
    }
    return session.copyWith(exercises: inPlace);
  }

  static Map<String, dynamic> _stringMap(Map map) => {
    for (final entry in map.entries)
      '${entry.key}': switch (entry.value) {
        final Map inner => _stringMap(inner),
        final List list => [
          for (final item in list) item is Map ? _stringMap(item) : item,
        ],
        final value => value,
      },
  };

  /// JSON of [e] safe to keep inside another exercise's adjustments.
  static Map<String, dynamic> snapshot(Exercise e) =>
      _stringMap(e.copyWith(adjustments: null).toJson());
}
