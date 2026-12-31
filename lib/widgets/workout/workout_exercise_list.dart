import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/exercise.dart';
import '../../models/set.dart' as gym;
import '../../models/workout_session.dart';
import '../../services/exercise_catalog.dart';
import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import 'exercise_card.dart';
import 'exercise_day.dart';
import 'exercise_reorder.dart';
import 'set_entry_table.dart';

/// The workout's log: one [ExerciseCard] per exercise, ruled off from the
/// next, then Add exercise, then room for the entry keypad when it is open.
class WorkoutExerciseList extends StatelessWidget {
  final WorkoutSession session;

  /// The training week shown. The scroll view is keyed by it, so another
  /// week starts from the top.
  final String weekId;
  final Color accent;

  /// Sets that would be records if the workout were logged as entered, by
  /// exercise index.
  final Map<int, Set<int>> recordSetIndexes;

  /// The sets logged last time for an exercise identity.
  final List<gym.Set> Function(String identity) previousSetsFor;
  final VoidCallback onAddExercise;

  /// Move up or Move down from an exercise's menu.
  final void Function(int oldIndex, int newIndex) onMove;
  final void Function(int exercise, int index, double? weight, int reps)
  onSetChanged;
  final void Function(int exercise, int index, int? rpe) onSetRpeChanged;
  final VoidCallback onEntryFinished;
  final void Function(int) onAddSet;
  final void Function(int, int) onDeleteSet;
  final void Function(int) onAddNote;
  final void Function(int) onRename;

  /// Null for a logged workout, which keeps its movements.
  final void Function(int)? onReplace;
  final void Function(int) onDeleteExercise;

  /// Today's state of each exercise, and its handlers. Null leaves the
  /// cards as plain logs.
  final ExerciseDay Function(int index)? dayFor;
  final ExerciseDayActions? dayActions;

  /// A key for each card, so a superset can scroll to its next exercise.
  final GlobalKey Function(int index)? cardKey;

  /// This week's program line from the block, shown above the first exercise.
  final String? weekNote;

  /// Scrolls with the log, above everything in it: the one-time hint.
  final Widget? header;

  const WorkoutExerciseList({
    super.key,
    required this.session,
    required this.weekId,
    required this.accent,
    required this.recordSetIndexes,
    required this.previousSetsFor,
    required this.onAddExercise,
    required this.onMove,
    required this.onSetChanged,
    required this.onSetRpeChanged,
    required this.onEntryFinished,
    required this.onAddSet,
    required this.onDeleteSet,
    required this.onAddNote,
    required this.onRename,
    required this.onReplace,
    required this.onDeleteExercise,
    this.dayFor,
    this.dayActions,
    this.cardKey,
    this.weekNote,
    this.header,
  });

  /// The rows an [ExerciseReorderScope] lifts while an exercise is dragged.
  static List<ExerciseReorderItem> reorderItems(List<Exercise> exercises) => [
    for (final exercise in exercises)
      ExerciseReorderItem(
        name: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        detail: switch (exercise.sets.length) {
          0 => 'No sets',
          1 => '1 set',
          final count => '$count sets',
        },
      ),
  ];

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      key: ValueKey(weekId),
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      slivers: [
        if (header case final header?) SliverToBoxAdapter(child: header),
        if (weekNote case final note?)
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.sm,
              AppSpacing.lg,
              0,
            ),
            sliver: SliverToBoxAdapter(
              child: DayNote(
                key: const ValueKey('week-program'),
                icon: LucideIcons.calendarRange,
                text: note,
                accent: true,
              ),
            ),
          ),
        // One gutter keeps the exercise tables aligned as a log.
        // No top inset, and the first exercise drops its own:
        // its title sits snug under the plan tabs' rule.
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.sm,
          ),
          // Holding an exercise's name moves it, through
          // the ExerciseReorderScope around the log.
          sliver: SliverList.builder(
            itemCount: session.exercises.length + 1,
            itemBuilder: (context, index) {
              if (index == session.exercises.length) {
                return TextButton.icon(
                  key: const ValueKey('add_exercise_button'),
                  onPressed: onAddExercise,
                  icon: const Icon(LucideIcons.plus, size: 18),
                  label: const Text('Add exercise'),
                  style: TextButton.styleFrom(
                    foregroundColor: accent,
                    minimumSize: const Size.fromHeight(48),
                    shape: const RoundedRectangleBorder(
                      borderRadius: AppRadius.button,
                    ),
                  ),
                );
              }

              final exercise = session.exercises[index];

              return Container(
                // Numeric edits replace the exercise snapshot;
                // retain the row and its active keypad across them.
                key: ValueKey((weekId, index, exercise.name)),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: hairlineColor(context)),
                  ),
                ),
                child: ExerciseCard(
                  key: cardKey?.call(index),
                  day: dayFor?.call(index),
                  dayActions: dayActions,
                  exercise: exercise,
                  exerciseIndex: index,
                  first: index == 0,
                  reorderable: true,
                  onMoveUp: index > 0 ? () => onMove(index, index - 1) : null,
                  onMoveDown:
                      index < session.exercises.length - 1
                          ? () => onMove(index, index + 1)
                          : null,
                  accent: accent,
                  previousSets: previousSetsFor(
                    ExerciseCatalog.identity(
                      exercise.name,
                      exercise.exerciseId,
                    ),
                  ),
                  onSetChanged: onSetChanged,
                  onSetRpeChanged: onSetRpeChanged,
                  recordSetIndexes: recordSetIndexes[index] ?? const <int>{},
                  onEntryFinished: onEntryFinished,
                  onAddSet: onAddSet,
                  onDeleteSet: onDeleteSet,
                  onAddNote: onAddNote,
                  onRename: onRename,
                  onReplace: onReplace,
                  onDeleteExercise: onDeleteExercise,
                ),
              );
            },
          ),
        ),
        ValueListenableBuilder<double>(
          valueListenable: SetEntryTable.keyboardHeight,
          builder:
              (context, height, _) =>
                  SliverToBoxAdapter(child: SizedBox(height: height)),
        ),
      ],
    );
  }
}
