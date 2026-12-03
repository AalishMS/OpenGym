import 'dart:math' as math;

import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/workout_plan.dart';
import '../models/workout_session.dart';
import 'exercise_catalog.dart';
import 'plan_exercise_swap.dart';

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
    );
    return session.copyWith(exercises: updatedExercises);
  }

  /// Adds a set to the exercise at [index], copying its last set's weight,
  /// reps and RPE. An exercise with no sets starts from [lastLogged], the
  /// movement's last set logged in this plan before, or 8 reps at 0.
  static WorkoutSession addSet(
    WorkoutSession session,
    int index, {
    required gym.Set? Function() lastLogged,
  }) {
    final exercise = session.exercises[index];

    // Duplicate the last set's values, or fall back to defaults.
    final gym.Set newSet;
    if (exercise.sets.isNotEmpty) {
      final last = exercise.sets.last;
      newSet = gym.Set(reps: last.reps, weight: last.weight, rpe: last.rpe);
    } else {
      final planSet = lastLogged();
      newSet = gym.Set(reps: planSet?.reps ?? 8, weight: planSet?.weight ?? 0);
    }

    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[index] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: [...exercise.sets, newSet],
      note: exercise.note,
    );
    return session.copyWith(exercises: updatedExercises);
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
    updatedSets[setIndex] = gym.Set(
      reps: reps,
      weight: weight,
      rpe: set.rpe,
      note: set.note,
    );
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
    updatedSets[setIndex] = gym.Set(
      reps: set.reps,
      weight: set.weight,
      rpe: rpe,
      note: set.note,
    );
    return _withSets(session, index, updatedSets);
  }

  static WorkoutSession _withSets(
    WorkoutSession session,
    int index,
    List<gym.Set> sets,
  ) {
    final exercise = session.exercises[index];
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[index] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: sets,
      note: exercise.note,
    );
    return session.copyWith(exercises: updatedExercises);
  }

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
  /// weight 0 with the replaced exercise's reps when it has none. RPE, set
  /// notes and the exercise note are cleared. Returns the edited workout and
  /// the same swap as an offer for the plan.
  static ({WorkoutSession session, PlanSwapOffer offer}) replace(
    WorkoutSession session,
    int index, {
    required Exercise replaced,
    required String name,
    required String exerciseId,
    required List<gym.Set> history,
  }) {
    final replacedId = _key(replaced);
    final updated = List<Exercise>.from(session.exercises);
    updated[index] = Exercise(
      name: name,
      exerciseId: exerciseId,
      sets: [
        for (var i = 0; i < replaced.sets.length; i++)
          history.isEmpty
              ? gym.Set(weight: 0, reps: replaced.sets[i].reps)
              : gym.Set(
                weight: history[math.min(i, history.length - 1)].weight,
                reps: history[math.min(i, history.length - 1)].reps,
              ),
      ],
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
