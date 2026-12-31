import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/exercise.dart';
import '../../models/set.dart' as gym;
import '../../providers/settings_provider.dart';
import '../../services/exercise_catalog.dart';
import '../../services/load_mode.dart';
import '../../services/workout_today.dart';
import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/haptics.dart';
import '../../utils/weight_units.dart';
import '../app_button.dart';
import '../coach/coach_ask_sheet.dart';
import '../coach/coach_button.dart';
import '../menu_action_label.dart';
import 'exercise_day.dart';
import 'exercise_reorder.dart';
import 'plate_sheet.dart';
import 'set_entry_table.dart';

enum _ExerciseAction {
  note,
  plates,
  askCoach,
  loadMode,
  rename,
  markAllDone,
  doLater,
  skip,
  swapToday,
  unlink,
  replace,
  moveUp,
  moveDown,
  deleteExercise,
}

/// An expanded exercise section in the continuous workout log.
class ExerciseCard extends StatelessWidget {
  final Exercise exercise;
  final int exerciseIndex;
  final bool reorderable;
  final bool readOnly;

  /// Drops the top inset for the first exercise in a log, which sits straight
  /// under a header rule rather than under the exercise above it.
  final bool first;
  final Color accent;
  final List<gym.Set> previousSets;
  final VoidCallback? onEntryFinished;
  final VoidCallback? onMoveUp;
  final VoidCallback? onMoveDown;
  final void Function(int exercise, int index, double? weight, int reps)?
  onSetChanged;
  final void Function(int exercise, int index, int? rpe) onSetRpeChanged;
  final void Function(int) onAddSet;
  final void Function(int, int) onDeleteSet;
  final void Function(int) onAddNote;
  final void Function(int) onRename;

  /// Swaps another exercise into this workout. Hidden when null.
  final void Function(int)? onReplace;
  final void Function(int) onDeleteExercise;

  /// The heaviest weight logged for this exercise before this workout, or
  /// null without history. A set entered above it is marked as a record.
  final double? recordWeight;

  /// The sets the shared record rules mark as records, by set index. When
  /// given, it decides the marks instead of [recordWeight], so a live mark
  /// is exactly what Finish, History and Stats will report.
  final Set<int>? recordSetIndexes;

  /// Today's state in a live workout or a log: guidance, superset, the
  /// suggestion, performed rows and today's changes. Null in other hosts.
  final ExerciseDay? day;
  final ExerciseDayActions? dayActions;

  const ExerciseCard({
    super.key,
    required this.exercise,
    required this.exerciseIndex,
    this.reorderable = false,
    this.readOnly = false,
    this.first = false,
    required this.accent,
    this.previousSets = const [],
    this.onEntryFinished,
    this.onMoveUp,
    this.onMoveDown,
    this.onSetChanged,
    required this.onSetRpeChanged,
    required this.onAddSet,
    required this.onDeleteSet,
    required this.onAddNote,
    required this.onRename,
    this.onReplace,
    required this.onDeleteExercise,
    this.recordWeight,
    this.recordSetIndexes,
    this.day,
    this.dayActions,
  });

  /// Whether [set] would be a record if logged as entered. Matches Finish:
  /// the heaviest weight for the exercise, with reps performed.
  static bool isRecord(gym.Set set, double? recordWeight) =>
      set.reps > 0 && recordWeight != null && set.weight > recordWeight;

  static bool _beats(gym.Set set, gym.Set? previous) =>
      previous != null &&
      previous.reps > 0 &&
      set.reps > 0 &&
      (set.weight > previous.weight ||
          (set.weight == previous.weight && set.reps > previous.reps));

  /// Opens the plate calculator on [kilograms], or on the first set weight.
  Future<void> _showPlates(BuildContext context, [double? kilograms]) =>
      showPlateSheet(
        context,
        exerciseName: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        exerciseId: ExerciseCatalog.identity(
          exercise.name,
          exercise.exerciseId,
        ),
        weights: [for (final set in exercise.sets) set.weight],
        initialWeight: kilograms,
      );

  void _onAction(BuildContext context, _ExerciseAction action) {
    switch (action) {
      case _ExerciseAction.note:
        onAddNote(exerciseIndex);
      case _ExerciseAction.plates:
        _showPlates(context);
      case _ExerciseAction.askCoach:
        showCoachAskSheet(
          context,
          exercise: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        );
      case _ExerciseAction.loadMode:
        dayActions?.onChooseLoadMode(exerciseIndex);
      case _ExerciseAction.markAllDone:
        dayActions?.onConfirmExercise(exerciseIndex);
      case _ExerciseAction.doLater:
        dayActions?.onDoLater(exerciseIndex);
      case _ExerciseAction.skip:
        dayActions?.onSkip(exerciseIndex, !(day?.skipped ?? false));
      case _ExerciseAction.swapToday:
        dayActions?.onSwapToday(exerciseIndex);
      case _ExerciseAction.unlink:
        dayActions?.onUnlink(exerciseIndex, !(day?.unlinked ?? false));
      case _ExerciseAction.rename:
        onRename(exerciseIndex);
      case _ExerciseAction.replace:
        onReplace?.call(exerciseIndex);
      case _ExerciseAction.moveUp:
        onMoveUp?.call();
      case _ExerciseAction.moveDown:
        onMoveDown?.call();
      case _ExerciseAction.deleteExercise:
        onDeleteExercise(exerciseIndex);
    }
  }

  /// The name and the note pick the exercise up to move when held. The row
  /// that rises always starts from the name, the [anchor].
  Widget _reorderHold({required Widget child, bool anchor = true}) =>
      reorderable && !readOnly
          ? ExerciseReorderHold(
            index: exerciseIndex,
            anchor: anchor,
            child: child,
          )
          : child;

  @override
  Widget build(BuildContext context) {
    final weightUnit = SettingsProvider.unitOf(context);
    final isTimed = ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId);
    final name = ExerciseCatalog.label(exercise.name, exercise.exerciseId);
    final day = this.day;
    final actions = dayActions;
    final live = day?.live ?? false;
    final mode =
        day?.loadMode ??
        LoadMode.resolve(
          name: exercise.name,
          exerciseId: exercise.exerciseId,
          stored: exercise.loadMode,
          weights: exercise.sets.map((s) => s.weight),
        );
    final skipped = day?.skipped ?? false;
    final pendingFilled =
        live
            ? exercise.sets.where((s) => !s.performed && s.reps > 0).length
            : 0;
    // Skip and Swap would set the sets marked done aside: leaving the other
    // rows unticked finishes the exercise instead.
    final anyDone = live && WorkoutToday.hasPerformed(exercise);
    final previous = WorkoutToday.alignPrevious(
      previousSets,
      day?.previousOmitted ?? const [],
    );
    String? previousLabel(int row) {
      final last = row < previous.length ? previous[row] : null;
      if (last == null || last.reps <= 0) return null;
      return '${formatEntryWeight(mode.shown(last.weight), weightUnit)} × ${last.reps}${isTimed ? ' s' : ''}';
    }

    final leftOver = live ? 0 : exercise.unperformed?.length ?? 0;
    final ticks = live && actions != null && !readOnly;
    final missing = day?.missingWeights ?? const <int>{};
    void toggle(int set, bool done) {
      // A light tick for a set done; taking it back is silent, and so is a
      // set that opens the keypad for its weight, which ticks itself.
      if (done && !missing.contains(set)) Haptics.selection();
      actions!.onToggleDone(exerciseIndex, set, done);
    }

    // The set the button under the table marks done: this exercise's first
    // one still waiting.
    final waiting =
        ticks && !skipped ? exercise.sets.indexWhere((s) => !s.performed) : -1;
    final addSet = TextButton.icon(
      onPressed: () {
        Haptics.selection();
        onAddSet(exerciseIndex);
      },
      icon: const Icon(LucideIcons.plus, size: 16),
      label: const Text('Add set'),
      style: TextButton.styleFrom(
        foregroundColor: accent,
        minimumSize: const Size(96, 48),
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.button),
      ),
    );
    final title = Semantics(
      header: true,
      // Its own node: without it the set table's words merge into the name.
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Text(
          name,
          // A skipped exercise reads as set aside.
          style:
              skipped
                  ? Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: textSecondaryColor(context),
                  )
                  : Theme.of(context).textTheme.titleLarge,
        ),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(
        top: first ? 0 : AppSpacing.sm,
        bottom: AppSpacing.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (readOnly)
            title
          else
            SetEntryHeading(
              tick: ticks,
              title: _reorderHold(child: title),
              action: PopupMenuButton<_ExerciseAction>(
                tooltip: 'Exercise actions for $name',
                icon: Icon(
                  LucideIcons.ellipsis,
                  size: 20,
                  color: textSecondaryColor(context),
                ),
                constraints: const BoxConstraints(minWidth: 180),
                onSelected: (action) => _onAction(context, action),
                itemBuilder:
                    (context) => [
                      // The note and the plates for today, then what the
                      // exercise is, then where it sits; Delete stays last.
                      const PopupMenuItem(
                        value: _ExerciseAction.note,
                        height: 48,
                        child: MenuActionLabel(
                          icon: LucideIcons.stickyNote,
                          label: 'Exercise note',
                        ),
                      ),
                      // Seconds are not loaded on a bar.
                      if (!isTimed)
                        const PopupMenuItem(
                          value: _ExerciseAction.plates,
                          height: 48,
                          child: MenuActionLabel(
                            icon: LucideIcons.weight,
                            label: 'Plate calculator',
                          ),
                        ),
                      if (coachAvailable(context))
                        const PopupMenuItem(
                          value: _ExerciseAction.askCoach,
                          height: 48,
                          child: MenuActionLabel(
                            icon: LucideIcons.messageSquareText,
                            label: 'Ask the Coach',
                          ),
                        ),
                      if (!isTimed && actions != null)
                        const PopupMenuItem(
                          value: _ExerciseAction.loadMode,
                          height: 48,
                          child: MenuActionLabel(
                            icon: LucideIcons.scale,
                            label: 'Load type',
                          ),
                        ),
                      // Today only: what the next workout undoes.
                      if (live && actions != null) ...[
                        MenuActionLabel.divider,
                        if (!skipped && pendingFilled > 0)
                          const PopupMenuItem(
                            value: _ExerciseAction.markAllDone,
                            height: 48,
                            child: MenuActionLabel(
                              icon: LucideIcons.checkCheck,
                              label: 'Mark all sets done',
                            ),
                          ),
                        if (!skipped && !(day?.deferred ?? false))
                          const PopupMenuItem(
                            value: _ExerciseAction.doLater,
                            height: 48,
                            child: MenuActionLabel(
                              icon: LucideIcons.clock,
                              label: 'Do later',
                            ),
                          ),
                        if (skipped || !anyDone)
                          PopupMenuItem(
                            value: _ExerciseAction.skip,
                            height: 48,
                            child: MenuActionLabel(
                              icon: LucideIcons.skipForward,
                              label: skipped ? 'Undo skip' : 'Skip today',
                            ),
                          ),
                        if (!skipped && !anyDone)
                          const PopupMenuItem(
                            value: _ExerciseAction.swapToday,
                            height: 48,
                            child: MenuActionLabel(
                              icon: LucideIcons.arrowLeftRight,
                              label: 'Swap for today',
                            ),
                          ),
                        if (day?.inPlanSuperset ?? false)
                          PopupMenuItem(
                            value: _ExerciseAction.unlink,
                            height: 48,
                            child: MenuActionLabel(
                              icon:
                                  day!.unlinked
                                      ? LucideIcons.link
                                      : LucideIcons.unlink,
                              label:
                                  day.unlinked
                                      ? 'Rejoin superset'
                                      : 'Break superset today',
                            ),
                          ),
                        MenuActionLabel.divider,
                      ],
                      const PopupMenuItem(
                        value: _ExerciseAction.rename,
                        height: 48,
                        child: MenuActionLabel(
                          icon: LucideIcons.pencilLine,
                          label: 'Rename exercise',
                        ),
                      ),
                      if (onReplace != null)
                        const PopupMenuItem(
                          value: _ExerciseAction.replace,
                          height: 48,
                          child: MenuActionLabel(
                            icon: LucideIcons.replace,
                            label: 'Replace exercise',
                          ),
                        ),
                      if (onMoveUp != null)
                        const PopupMenuItem(
                          value: _ExerciseAction.moveUp,
                          height: 48,
                          child: MenuActionLabel(
                            icon: LucideIcons.arrowUp,
                            label: 'Move up',
                          ),
                        ),
                      if (onMoveDown != null)
                        const PopupMenuItem(
                          value: _ExerciseAction.moveDown,
                          height: 48,
                          child: MenuActionLabel(
                            icon: LucideIcons.arrowDown,
                            label: 'Move down',
                          ),
                        ),
                      // A rule and the error colour set the one irreversible
                      // action apart.
                      MenuActionLabel.divider,
                      const PopupMenuItem(
                        value: _ExerciseAction.deleteExercise,
                        height: 48,
                        child: MenuActionLabel(
                          icon: LucideIcons.trash2,
                          label: 'Delete exercise',
                          destructive: true,
                        ),
                      ),
                    ],
              ),
            ),
          if (live && day?.swappedFrom != null && actions != null)
            DayBanner(
              icon: LucideIcons.arrowLeftRight,
              text: 'Swapped in for ${day!.swappedFrom} today',
              action: 'Undo',
              onAction: () => actions.onUndoSwap(exerciseIndex),
            ),
          if (live && skipped && actions != null)
            DayBanner(
              icon: LucideIcons.skipForward,
              text: 'Skipped today',
              action: 'Undo',
              onAction: () => actions.onSkip(exerciseIndex, false),
            ),
          if (live && !skipped && (day?.deferred ?? false))
            const DayNote(icon: LucideIcons.clock, text: 'Moved to later'),
          if (!skipped && day?.supersetLabel != null)
            DayNote(
              icon: LucideIcons.link,
              text: day!.supersetLabel!,
              accent: true,
            ),
          if (day?.guidance != null) DayNote(text: day!.guidance!),
          if (!skipped && day?.suggestion != null && actions != null)
            SuggestionPanel(
              suggestion: day!.suggestion!,
              onApply: () => actions.onApplySuggestion(exerciseIndex),
              onKeep: () => actions.onKeepSuggestion(exerciseIndex),
            ),
          if (skipped)
            const SizedBox.shrink()
          else if (exercise.note?.trim().isNotEmpty ?? false)
            _reorderHold(
              anchor: false,
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: SizedBox(
                  width: double.infinity,
                  child: Text(
                    exercise.note!,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            ),
          if (skipped)
            const SizedBox.shrink()
          else if (exercise.sets.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(
                leftOver > 0
                    ? 'Not logged. ${leftOver == 1 ? '1 set stays' : '$leftOver sets stay'} planned for next time.'
                    : 'No sets added yet',
                style: TextStyle(color: textSecondaryColor(context)),
              ),
            )
          else
            IgnorePointer(
              ignoring: readOnly,
              child: SetEntryTable(
                continuousLog: true,
                isTimed: isTimed,
                weightUnit: weightUnit,
                onShowPlates:
                    isTimed
                        ? null
                        : (kilograms) => _showPlates(context, kilograms),
                onEntryFinished: onEntryFinished,
                onDelete:
                    readOnly
                        ? null
                        : (index) => onDeleteSet(exerciseIndex, index),
                onToggleDone: ticks ? toggle : null,
                onEntered:
                    ticks
                        ? (set) => actions.onSetEntered(exerciseIndex, set)
                        : null,
                weightLabel: mode.columnLabel(weightUnit),
                stepKg: day?.stepKg,
                ratesSets: previousSets.any((set) => set.rpe != null),
                sets: [
                  for (var i = 0; i < exercise.sets.length; i++)
                    SetEntry(
                      weight:
                          missing.contains(i)
                              ? null
                              : mode.shown(exercise.sets[i].weight),
                      reps: exercise.sets[i].reps,
                      pending: live && !exercise.sets[i].performed,
                      next: live && day?.nextSet == i,
                      previous: previousLabel(i),
                      rpe: exercise.sets[i].rpe,
                      record:
                          !readOnly &&
                          (recordSetIndexes?.contains(i) ??
                              isRecord(exercise.sets[i], recordWeight)),
                      beatsPrevious:
                          !readOnly &&
                          exercise.sets[i].performed &&
                          _beats(
                            exercise.sets[i],
                            i < previous.length ? previous[i] : null,
                          ),
                    ),
                ],
                onChanged:
                    (index, weight, reps) => onSetChanged?.call(
                      exerciseIndex,
                      index,
                      weight == null ? null : mode.toStored(weight),
                      reps,
                    ),
                onRpeChanged:
                    (index, rpe) => onSetRpeChanged(exerciseIndex, index, rpe),
              ),
            ),
          if (!skipped && (day?.restAfterRound ?? false))
            const DayNote(
              icon: LucideIcons.timer,
              text: 'Round done. Rest, then go again.',
              accent: true,
            ),
          if (!readOnly && !skipped)
            waiting < 0
                ? addSet
                // The button is the big target for the set just finished;
                // the set's own number does the same, and takes it back.
                : SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      addSet,
                      _SetDoneButton(
                        key: ValueKey('set-done-button-$exerciseIndex'),
                        set: waiting,
                        // Filled only where the workout is up to, so one
                        // button on the screen says where you are.
                        current: day?.nextSet == waiting,
                        onPressed: () => toggle(waiting, true),
                      ),
                    ],
                  ),
                ),
        ],
      ),
    );
  }
}

/// Marks an exercise's next waiting set done, from under its table.
class _SetDoneButton extends StatelessWidget {
  final int set;
  final bool current;
  final VoidCallback onPressed;

  const _SetDoneButton({
    super.key,
    required this.set,
    required this.current,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    // The label wraps rather than running out of the card at large text.
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(LucideIcons.check, size: 16),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child: Text('Set ${set + 1} done', textAlign: TextAlign.center),
        ),
      ],
    );
    return Semantics(
      label: 'Mark set ${set + 1} done',
      // Its own node: otherwise the label merges into the card's.
      container: true,
      button: true,
      excludeSemantics: true,
      onTap: onPressed,
      child:
          current
              ? AppButton.primary(
                label: '',
                onPressed: onPressed,
                child: content,
              )
              : AppButton.tonal(
                label: '',
                onPressed: onPressed,
                child: content,
              ),
    );
  }
}
