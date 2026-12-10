import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/exercise.dart';
import '../../models/set.dart' as gym;
import '../../providers/settings_provider.dart';
import '../../services/exercise_catalog.dart';
import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/haptics.dart';
import '../../utils/weight_units.dart';
import '../menu_action_label.dart';
import 'exercise_reorder.dart';
import 'plate_sheet.dart';
import 'set_entry_table.dart';

enum _ExerciseAction {
  note,
  plates,
  rename,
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
  final void Function(int exercise, int index, double weight, int reps)?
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
    final title = Semantics(
      header: true,
      // Its own node: without it the set table's words merge into the name.
      container: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Text(name, style: Theme.of(context).textTheme.titleLarge),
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
          if (exercise.note?.trim().isNotEmpty ?? false)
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
          if (exercise.sets.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
              child: Text(
                'No sets added yet',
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
                sets: [
                  for (var i = 0; i < exercise.sets.length; i++)
                    SetEntry(
                      weight: exercise.sets[i].weight,
                      reps: exercise.sets[i].reps,
                      previous:
                          i < previousSets.length && previousSets[i].reps > 0
                              ? '${formatEntryWeight(previousSets[i].weight, weightUnit)} × ${previousSets[i].reps}${isTimed ? ' s' : ''}'
                              : null,
                      rpe: exercise.sets[i].rpe,
                      record:
                          !readOnly &&
                          (recordSetIndexes?.contains(i) ??
                              isRecord(exercise.sets[i], recordWeight)),
                      beatsPrevious:
                          !readOnly &&
                          _beats(
                            exercise.sets[i],
                            i < previousSets.length ? previousSets[i] : null,
                          ),
                    ),
                ],
                onChanged:
                    (index, weight, reps) =>
                        onSetChanged?.call(exerciseIndex, index, weight, reps),
                onRpeChanged:
                    (index, rpe) => onSetRpeChanged(exerciseIndex, index, rpe),
              ),
            ),
          if (!readOnly)
            TextButton.icon(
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
                shape: const RoundedRectangleBorder(
                  borderRadius: AppRadius.button,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
