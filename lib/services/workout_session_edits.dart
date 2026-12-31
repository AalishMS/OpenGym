import 'dart:math' as math;

import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/workout_plan.dart';
import '../models/workout_session.dart';
import 'exercise_catalog.dart';
import 'plan_exercise_swap.dart';
import 'workout_today.dart';

/// A swap made in the workout that the plan could make too: the plan's
/// [occurrence]th listing of movement [from] becomes [to].
class PlanSwapOffer {
  final String from;
  final String fromName;
  final String to;
  final String toName;
  final int occurrence;

  /// The new movement's latest logged sets, for the plan's targets.
  final List<gym.Set> history;

  const PlanSwapOffer({
    required this.from,
    required this.fromName,
    required this.to,
    required this.toName,
    required this.occurrence,
    required this.history,
  });

  /// Whether [plan] lists [from] at that occurrence and not [to] yet.
  bool appliesTo(WorkoutPlan plan) => PlanExerciseSwap.canApply(
    plan,
    from: from,
    to: to,
    occurrence: occurrence,
  );

  /// [plan] with the swap made.
  WorkoutPlan applyTo(WorkoutPlan plan) => PlanExerciseSwap.apply(
    plan,
    from: from,
    to: to,
    name: toName,
    occurrence: occurrence,
    history: history,
  );

  /// A workout's record of its plan's lineup with the swap made, or null
  /// when it keeps no lineup.
  List<String>? lineupIn(WorkoutSession session) => PlanExerciseSwap.inLineup(
    session.planExerciseIds,
    from: from,
    to: to,
    occurrence: occurrence,
  );
}

/// The edits the workout screen makes to a workout's exercises and sets. Each
/// returns an edited copy and leaves the workout it was given as it was.
abstract final class WorkoutSessionEdits {
  static String _key(Exercise e) =>
      ExerciseCatalog.identity(e.name, e.exerciseId);

  /// Whether [session] already has movement [exerciseId].
  static bool has(WorkoutSession session, String exerciseId) {
    final wanted = ExerciseCatalog.canonicalId(exerciseId);
    return session.exercises.any((e) => _key(e) == wanted);
  }

  /// Whether the exercise at [index] is still movement [exerciseId] in a
  /// workout that can change.
  static bool stillHas(WorkoutSession session, int index, String exerciseId) =>
      !session.isCompleted &&
      index < session.exercises.length &&
      _key(session.exercises[index]) == exerciseId;

  /// Adds movement [exerciseId], with no sets, after the others. Null when
  /// [session] already has it.
  static WorkoutSession? addExercise(
    WorkoutSession session,
    String name,
    String exerciseId,
  ) {
    if (session.exercises.any((exercise) => _key(exercise) == exerciseId)) {
      return null;
    }
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises.add(
      Exercise(name: name, exerciseId: exerciseId, sets: [], note: null),
    );
    return session.copyWith(exercises: updatedExercises);
  }

  /// Removes every listing of movement [exerciseId].
  static WorkoutSession removeExercise(
    WorkoutSession session,
    String exerciseId,
  ) => session.copyWith(
    exercises:
        session.exercises
            .where((exercise) => _key(exercise) != exerciseId)
            .toList(),
  );

  /// Removes the exercise at [index].
  static WorkoutSession removeExerciseAt(WorkoutSession session, int index) {
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises.removeAt(index);
    return session.copyWith(exercises: updatedExercises);
  }

  /// Sets the note of the exercise at [index].
  static WorkoutSession withNote(
    WorkoutSession session,
    int index,
    String? note,
  ) {
    final exercise = session.exercises[index];
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[index] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: exercise.sets,
      note: note,
      unperformed: exercise.unperformed,
      supersetGroup: exercise.supersetGroup,
      adjustments: exercise.adjustments,
      loadMode: exercise.loadMode,
    );
    return session.copyWith(exercises: updatedExercises);
  }

  /// Adds a set to the exercise at [index], copying its last set's weight,
  /// reps and RPE. An exercise with no sets starts from [lastLogged], the
  /// movement's last set logged in this plan before, or 8 reps at 0. On a
  /// log that left rows for next time, the set is the first of them, done
  /// late (see [WorkoutToday.withLoggedSet]).
  static WorkoutSession addSet(
    WorkoutSession session,
    int index, {
    required gym.Set? Function() lastLogged,
  }) {
    final exercise = session.exercises[index];

    // Duplicate the last set's values, or fall back to defaults.
    // A row added to a draft is pending until confirmed; one added to a log
    // is a set that was performed.
    final bool? done = session.isCompleted ? null : false;
    final left = session.isCompleted ? exercise.unperformed?.firstOrNull : null;
    final gym.Set newSet;
    if (left != null && left.reps > 0) {
      newSet = gym.Set(reps: left.reps, weight: left.weight, rpe: left.rpe);
    } else if (exercise.sets.isNotEmpty) {
      final last = exercise.sets.last;
      newSet = gym.Set(
        reps: last.reps,
        weight: last.weight,
        rpe: last.rpe,
        done: done,
      );
    } else {
      final planSet = lastLogged();
      newSet = gym.Set(
        reps: planSet?.reps ?? 8,
        weight: planSet?.weight ?? 0,
        done: done,
      );
    }
    if (session.isCompleted) {
      return _withExercise(
        session,
        index,
        WorkoutToday.withLoggedSet(exercise, newSet),
      );
    }
    return _withSets(session, index, [...exercise.sets, newSet]);
  }

  /// Removes set [setIndex] of the exercise at [index].
  static WorkoutSession deleteSet(
    WorkoutSession session,
    int index,
    int setIndex,
  ) {
    final exercise = session.exercises[index];
    final updatedSets = List<gym.Set>.from(exercise.sets)..removeAt(setIndex);
    return _withSets(session, index, updatedSets);
  }

  /// Sets the weight and reps of set [setIndex], keeping its RPE and note.
  static WorkoutSession withSetValues(
    WorkoutSession session,
    int index,
    int setIndex,
    double weight,
    int reps,
  ) {
    final sets = session.exercises[index].sets;
    final set = sets[setIndex];
    final updatedSets = List<gym.Set>.from(sets);
    updatedSets[setIndex] = set.copyWith(reps: reps, weight: weight);
    return _withSets(session, index, updatedSets);
  }

  /// Sets the RPE of set [setIndex], keeping its weight, reps and note.
  static WorkoutSession withSetRpe(
    WorkoutSession session,
    int index,
    int setIndex,
    int? rpe,
  ) {
    final sets = session.exercises[index].sets;
    final set = sets[setIndex];
    final updatedSets = List<gym.Set>.from(sets);
    updatedSets[setIndex] = set.copyWith(rpe: rpe);
    return _withSets(session, index, updatedSets);
  }

  static WorkoutSession _withSets(
    WorkoutSession session,
    int index,
    List<gym.Set> sets,
  ) {
    final exercise = session.exercises[index];
    return _withExercise(session, index, exercise.copyWith(sets: sets));
  }

  static WorkoutSession _withExercise(
    WorkoutSession session,
    int index,
    Exercise exercise,
  ) {
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[index] = exercise;
    return session.copyWith(exercises: updatedExercises);
  }

  /// Marks set [setIndex] performed, or pending again. A set marked done
  /// says the lifter is past the ones before it, so the exercise's earlier
  /// rows still waiting with values are marked done too, as planned, except
  /// one with no weight yet ([WorkoutToday.missingWeights], which [previous]
  /// is for). Taking a set back is that set alone.
  static WorkoutSession withSetDone(
    WorkoutSession session,
    int index,
    int setIndex,
    bool done, {
    Iterable<gym.Set> previous = const [],
  }) {
    final exercise = session.exercises[index];
    final sets = List<gym.Set>.from(exercise.sets);
    sets[setIndex] = sets[setIndex].copyWith(done: done);
    if (done) {
      final missing = WorkoutToday.missingWeights(
        exercise.copyWith(sets: sets),
        previous: previous,
      );
      for (var i = 0; i < setIndex; i++) {
        if (!sets[i].performed && sets[i].reps > 0 && !missing.contains(i)) {
          sets[i] = sets[i].copyWith(done: true);
        }
      }
    }
    return _withSets(session, index, sets);
  }

  /// Confirms every pending row of the exercise at [index] that has values,
  /// leaving out one with no weight yet as [withSetDone] does.
  static WorkoutSession confirmExercise(
    WorkoutSession session,
    int index, {
    Iterable<gym.Set> previous = const [],
  }) {
    final exercise = session.exercises[index];
    final missing = WorkoutToday.missingWeights(exercise, previous: previous);
    final sets = [
      for (final (i, set) in exercise.sets.indexed)
        !set.performed && set.reps > 0 && !missing.contains(i)
            ? set.copyWith(done: true)
            : set,
    ];
    return _withSets(session, index, sets);
  }

  /// Skips the exercise at [index] for today, or takes the skip back. An
  /// exercise with a set marked done is not skipped.
  static WorkoutSession withSkipped(
    WorkoutSession session,
    int index,
    bool skipped,
  ) {
    final exercise = session.exercises[index];
    if (skipped && WorkoutToday.hasPerformed(exercise)) return session;
    return _withExercise(
      session,
      index,
      WorkoutToday.adjust(
        exercise,
        TodayAdjustments.skipped,
        skipped ? true : null,
      ),
    );
  }

  /// Moves the exercise at [index] to the end for later today. Next time it
  /// is back in its place.
  static WorkoutSession deferToEnd(WorkoutSession session, int index) {
    final exercises = List<Exercise>.from(session.exercises);
    final exercise = exercises.removeAt(index);
    if (WorkoutToday.isDeferred(exercise)) return session;
    // Earlier deferrals left gaps in the original lineup.
    var from = index;
    final gaps = [
      for (final row in exercises)
        if (row.adjustments?[TodayAdjustments.deferredFrom] case final int i) i,
    ]..sort();
    for (final gap in gaps) {
      if (gap <= from) from++;
    }
    exercises.add(
      WorkoutToday.adjust(exercise, TodayAdjustments.deferredFrom, from),
    );
    return session.copyWith(exercises: exercises);
  }

  /// Breaks the superset of the exercise at [index] for today, or rejoins
  /// it. The whole run breaks together.
  static WorkoutSession withUnlinked(
    WorkoutSession session,
    int index,
    bool unlinked,
  ) {
    final group = session.exercises[index].supersetGroup;
    if (group == null) return session;
    return session.copyWith(
      exercises: [
        for (final e in session.exercises)
          e.supersetGroup == group
              ? WorkoutToday.adjust(
                e,
                TodayAdjustments.unlinked,
                unlinked ? true : null,
              )
              : e,
      ],
    );
  }

  /// Swaps [name] in for the exercise at [index] for today only. Its pending
  /// rows take [history], the new movement's latest logged sets, else they
  /// start empty. Next time the original is back. An exercise with a set
  /// marked done is not swapped.
  static WorkoutSession swapForToday(
    WorkoutSession session,
    int index, {
    required String name,
    required String exerciseId,
    required List<gym.Set> history,
  }) {
    final replaced = session.exercises[index];
    if (WorkoutToday.hasPerformed(replaced)) return session;
    final original =
        replaced.adjustments?[TodayAdjustments.swappedFrom] is Map
            ? replaced.adjustments![TodayAdjustments.swappedFrom]
            : WorkoutToday.snapshot(replaced);
    final deferred = replaced.adjustments?[TodayAdjustments.deferredFrom];
    final count = math.max(1, replaced.sets.length);
    final swapped = Exercise(
      name: name,
      exerciseId: exerciseId,
      sets: [
        for (var i = 0; i < count; i++)
          history.isEmpty
              ? gym.Set(weight: 0, reps: 0, done: false)
              : gym.Set(
                weight: history[math.min(i, history.length - 1)].weight,
                reps: history[math.min(i, history.length - 1)].reps,
                done: false,
              ),
      ],
      supersetGroup: replaced.supersetGroup,
      adjustments: {
        TodayAdjustments.swappedFrom: original,
        TodayAdjustments.deferredFrom: ?deferred,
      },
    );
    return _withExercise(session, index, swapped);
  }

  /// Takes back today's swap at [index]: the original exercise returns.
  static WorkoutSession undoSwap(WorkoutSession session, int index) {
    final restored =
        WorkoutToday.restore(
          session.copyWith(exercises: [session.exercises[index]]),
        ).exercises.single;
    final deferred =
        session.exercises[index].adjustments?[TodayAdjustments.deferredFrom];
    return _withExercise(
      session,
      index,
      deferred == null
          ? restored
          : WorkoutToday.adjust(
            restored,
            TodayAdjustments.deferredFrom,
            deferred,
          ),
    );
  }

  /// Sets how the exercise at [index] reads its weight column.
  static WorkoutSession withLoadMode(
    WorkoutSession session,
    int index,
    String? mode,
  ) => _withExercise(
    session,
    index,
    session.exercises[index].copyWith(
      loadMode: mode,
      sets: [
        for (final row in session.exercises[index].sets)
          row.copyWith(weight: mode == 'assisted' ? -row.weight.abs() : row.weight.abs()),
      ],
    ),
  );

  /// Replaces the pending rows of the exercise at [index] with [targets]
  /// (by row), leaving performed rows alone, and records the answer.
  static WorkoutSession applyTargets(
    WorkoutSession session,
    int index,
    List<gym.Set> targets,
  ) {
    final exercise = session.exercises[index];
    final sets = [
      for (var i = 0; i < exercise.sets.length; i++)
        exercise.sets[i].performed || i >= targets.length
            ? exercise.sets[i]
            : exercise.sets[i].copyWith(
              weight: targets[i].weight,
              reps: targets[i].reps,
            ),
      for (var i = exercise.sets.length; i < targets.length; i++)
        targets[i].copyWith(done: false),
    ];
    return _withExercise(
      session,
      index,
      WorkoutToday.adjust(
        exercise.copyWith(sets: sets),
        TodayAdjustments.progression,
        'applied',
      ),
    );
  }

  /// Keeps today's values and records that the suggestion was declined.
  static WorkoutSession keepTargets(WorkoutSession session, int index) =>
      _withExercise(
        session,
        index,
        WorkoutToday.adjust(
          session.exercises[index],
          TodayAdjustments.progression,
          'kept',
        ),
      );

  /// Moves the exercise at [oldIndex] to [newIndex]. Null when either is out
  /// of range or the move changes nothing. [newIndex] may be one past the
  /// last exercise: the final drop slot can land after the non-draggable Add
  /// exercise tile.
  static WorkoutSession? reorder(
    WorkoutSession session,
    int oldIndex,
    int newIndex,
  ) {
    final exerciseCount = session.exercises.length;
    if (oldIndex < 0 || oldIndex >= exerciseCount) return null;
    if (newIndex < 0 || newIndex > exerciseCount) return null;
    final exercises = List<Exercise>.from(session.exercises);
    final exercise = exercises.removeAt(oldIndex);
    exercises.insert(newIndex.clamp(0, exercises.length), exercise);
    if (oldIndex == exercises.indexOf(exercise)) return null;
    return session.copyWith(exercises: exercises);
  }

  /// Swaps movement [exerciseId], called [name], in for the exercise at
  /// [index], which was [replaced] when the user chose to, keeping its set
  /// count. Sets take [history], the new movement's latest logged sets, or
  /// start empty when it has none. RPE, set notes, the exercise note and the
  /// load type belong to the old movement and are cleared; today's swap or move for later carries over. Returns the
  /// edited workout and the same swap as an offer for the plan, or null when
  /// the exercise has a set marked done.
  static ({WorkoutSession session, PlanSwapOffer offer})? replace(
    WorkoutSession session,
    int index, {
    required Exercise replaced,
    required String name,
    required String exerciseId,
    required List<gym.Set> history,
  }) {
    final current = session.exercises[index];
    if (WorkoutToday.hasPerformed(current)) return null;
    final replacedId = _key(replaced);
    // So next time the plan's exercise is back, in its place.
    final today = {
      TodayAdjustments.swappedFrom:
          ?current.adjustments?[TodayAdjustments.swappedFrom],
      TodayAdjustments.deferredFrom:
          ?current.adjustments?[TodayAdjustments.deferredFrom],
    };
    final updated = List<Exercise>.from(session.exercises);
    updated[index] = Exercise(
      name: name,
      exerciseId: exerciseId,
      sets: [
        for (var i = 0; i < replaced.sets.length; i++)
          history.isEmpty
              ? gym.Set(
                weight: 0,
                reps: 0,
                done: session.isCompleted ? null : false,
              )
              : gym.Set(
                weight: history[math.min(i, history.length - 1)].weight,
                reps: history[math.min(i, history.length - 1)].reps,
                done: session.isCompleted ? null : false,
              ),
      ],
      supersetGroup: replaced.supersetGroup,
      adjustments: today.isEmpty ? null : today,
    );
    // Which listing of the movement this was, for a plan that has it twice.
    final occurrence =
        session.exercises
            .take(index)
            .where((e) => _key(e) == replacedId)
            .length;
    return (
      session: session.copyWith(exercises: updated),
      offer: PlanSwapOffer(
        from: replacedId,
        fromName: ExerciseCatalog.label(replaced.name, replaced.exerciseId),
        to: exerciseId,
        toName: name,
        occurrence: occurrence,
        history: history,
      ),
    );
  }
}
