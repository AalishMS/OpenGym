import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/exercise.dart';
import '../../providers/workout_controller.dart';
import '../../providers/workout_plan_provider.dart';
import '../../services/exercise_catalog.dart';
import '../../services/tutorial_preferences.dart';
import '../../services/workout_session_edits.dart';
import '../../services/workout_today.dart';
import '../../utils/format.dart';
import '../exercise_picker_sheet.dart';
import '../exercise_rename_dialog.dart';
import '../motion/app_modals.dart';
import '../persistence_dialog.dart';
import 'workout_dialogs.dart';

/// The workout screen's exercise flows, what an exercise's menu and the log's
/// Add exercise open: the picker, rename and merge, replace (and the offer
/// to change the plan too), notes, reordering and delete. Mixed into the
/// screen's State, so the flows keep its context and lifetime.
mixin WorkoutExerciseActions<T extends StatefulWidget> on State<T> {
  /// The workout the flows act on.
  WorkoutController get workout;

  void addExercise() {
    final session = workout.currentSession();
    showExercisePickerSheet(
      context,
      selectedExerciseNames: const <String>[],
      alreadyAddedExerciseNames: session.exercises.map(
        (exercise) => exercise.name,
      ),
      userId: session.userId,
      alreadyAddedExerciseIds: session.exercises.map(
        (e) => ExerciseCatalog.identity(e.name, e.exerciseId),
      ),
      onAdd: (_) {},
      onRemove: (_) {},
      onAddIdentified: workout.addExercise,
      onRemoveIdentified:
          (name, exerciseId) => workout.removeExercise(exerciseId),
    );
  }

  /// Renames the movement everywhere, or merges it into the movement that
  /// already has the typed name. Nothing in this workout is rewritten: every
  /// occurrence shows its movement's catalog name, so the new name appears
  /// here, in other weeks and in past logs at once.
  Future<void> renameExercise(int exerciseIndex) async {
    final session = workout.currentSession();
    final exercise = session.exercises[exerciseIndex];
    final outcome = await showExerciseRenameDialog(
      context,
      exerciseId: ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
      currentName: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
      userId: session.userId ?? workout.plan.userId,
    );
    if (outcome == null || !mounted) return;
    // A merge changes which history Previous values and records come from.
    workout.forgetHistory();
    if (outcome case ExerciseMerged(:final into)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Merged into ${into.name}')));
    }
  }

  /// Swaps another movement into this workout (see
  /// [WorkoutController.replaceExercise]), then offers the swap to the plan.
  Future<void> replaceExercise(int exerciseIndex) async {
    final session = workout.currentSession();
    if (session.isCompleted) return;
    final replaced = session.exercises[exerciseIndex];
    String key(Exercise e) => ExerciseCatalog.identity(e.name, e.exerciseId);
    if (WorkoutToday.hasPerformed(replaced)) {
      _cannotReplace(replaced);
      return;
    }
    final picked = await pickSingleExercise(
      context,
      title:
          'Replace ${ExerciseCatalog.label(replaced.name, replaced.exerciseId)}',
      unavailableExerciseIds: session.exercises.map(key),
      userId: session.userId,
    );
    if (picked == null || !mounted) return;
    if (!workout.stillHas(exerciseIndex, key(replaced))) return;
    if (workout.hasExercise(picked.exerciseId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${picked.name} is already in this workout.')),
      );
      return;
    }
    final offer = workout.replaceExercise(
      exerciseIndex,
      replaced: replaced,
      name: picked.name,
      exerciseId: picked.exerciseId,
    );
    if (offer == null) {
      // A set was marked done while the picker was open.
      _cannotReplace(replaced);
      return;
    }
    if (!await workout.autoSave() || !mounted) return;
    await _offerPlanSwap(offer);
  }

  /// Replace keeps the sets marked done: the lifter unticks them first.
  void _cannotReplace(Exercise exercise) {
    final name = ExerciseCatalog.label(exercise.name, exercise.exerciseId);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('$name has sets marked done. Untick them to replace it.'),
      ),
    );
  }

  /// After a swap in the workout, asks whether the plan should have it too.
  ///
  /// The workout, and the weeks that carry it over, already have the swap;
  /// the plan keeps its own lineup unless the user says otherwise here.
  Future<void> _offerPlanSwap(PlanSwapOffer offer) async {
    final offered = workout.planForSwap(offer);
    if (offered == null) return;
    final plans = context.read<WorkoutPlanProvider>();
    final planName = titleCase(offered.name);
    final changed = await showAppDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder:
          (_) => PersistenceDialog(
            title: 'Also change the plan?',
            content: Text(
              '${offer.toName} replaced ${offer.fromName} in this workout. '
              'Change it in the $planName plan too?',
            ),
            cancelLabel: 'Keep plan',
            actionLabel: 'Change plan',
            progressLabel: 'Changing plan',
            failureMessage:
                'Could not change the plan. Try again or keep the plan.',
            onPersist: () => workout.swapInPlan(offer, plans),
          ),
    );
    if (changed != true || !mounted) return;
    await workout.adoptPlanSwap(offer);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$planName plan now has ${offer.toName}')),
    );
  }

  void editExerciseNote(int exerciseIndex) {
    final session = workout.currentSession();
    final exercise = session.exercises[exerciseIndex];

    unawaited(
      WorkoutDialogs.showExerciseNoteSheet(
        context,
        exerciseName: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        currentNote: exercise.note,
        onSave: (note) => workout.setExerciseNote(session, exerciseIndex, note),
      ),
    );
  }

  /// Move up or Move down from Edit exercise. Someone reaching for these is
  /// looking for a way to reorder, so the first time, say that the name can be
  /// held and dragged instead.
  void moveExercise(int oldIndex, int newIndex) {
    workout.reorderExercises(oldIndex, newIndex);
    unawaited(_offerReorderTip());
  }

  Future<void> _offerReorderTip() async {
    try {
      if (!await TutorialPreferences.takeExerciseReorderTip()) return;
    } catch (error) {
      debugPrint('Could not read the reorder tip preference: $error');
      return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(
            'Tip: hold an exercise\'s name and drag it to reorder.',
          ),
        ),
      );
  }

  /// An exercise dragged into a new place, by holding its name.
  void dragExercise(int oldIndex, int newIndex) {
    workout.reorderExercises(oldIndex, newIndex);
    TutorialPreferences.markExerciseReorderLearned().catchError(
      (Object error) =>
          debugPrint('Could not save the reorder tip preference: $error'),
    );
  }

  Future<void> deleteExercise(int exerciseIndex) async {
    final session = workout.currentSession();
    final exercise = session.exercises[exerciseIndex];
    final confirmed = await WorkoutDialogs.showDeleteExerciseDialog(
      context,
      exerciseName: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
      carriesOver: !session.isCompleted && workout.activeSlot,
    );

    if (confirmed && mounted) {
      await workout.removeExerciseAt(session, exerciseIndex);
    }
  }
}
