import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/workout_session.dart';
import '../../providers/workout_controller.dart';
import '../../services/exercise_catalog.dart';
import '../../services/load_mode.dart';
import '../../services/workout_today.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../theme/spacing.dart';
import '../exercise_picker_sheet.dart';
import '../motion/app_modals.dart';
import 'exercise_day.dart';

/// How Finish logs the rows still pending.
enum FinishChoice {
  /// Log only the sets marked done; the rest stay prescribed for next time.
  performedOnly,

  /// Mark every filled-in pending row done, then log.
  confirmAll,
}

/// The workout screen's today-only flows: confirming sets, skipping,
/// moving for later, swapping for today, breaking a superset, the load type,
/// the progression suggestion and the Finish question. Mixed into the
/// screen's State.
mixin WorkoutDayActions<T extends StatefulWidget> on State<T> {
  WorkoutController get workout;

  /// The key of the exercise card at [index], to scroll a superset to it.
  final Map<int, GlobalKey> _cardKeys = {};

  GlobalKey cardKey(int index) => _cardKeys.putIfAbsent(index, GlobalKey.new);

  int _scrollRequest = 0;

  Future<void> _scrollTo(int from, int index) async {
    final request = ++_scrollRequest;
    final origin = _cardKeys[from]?.currentContext;
    if (origin == null) return;
    final position = Scrollable.maybeOf(origin)?.position;
    if (position == null) return;
    final week = workout.currentWeek;
    final duration = AppMotion.of(context, AppMotion.standard);
    // An unusually tall card can put even its neighbour outside the lazy
    // list's cache. Bring the next viewport into layout before aligning it.
    while (mounted && request == _scrollRequest &&
        workout.weeks.isNotEmpty && workout.currentWeek == week) {
      final target = _cardKeys[index]?.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(
          target,
          alignment: 0,
          duration: duration,
          curve: AppMotion.move,
        );
        return;
      }
      if (!position.hasContentDimensions || position.viewportDimension <= 0) return;
      final step = position.viewportDimension * (index > from ? 0.8 : -0.8);
      final offset = (position.pixels + step).clamp(
        position.minScrollExtent, position.maxScrollExtent,
      );
      if (offset == position.pixels) return;
      position.jumpTo(offset);
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  void _undoable(String message, WorkoutSession before) {
    final after = workout.currentSession();
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () {
            if (mounted) workout.undo(before, after: after);
          },
        ),
      ),
    );
  }

  String _name(int index) {
    final e = workout.currentSession().exercises[index];
    return ExerciseCatalog.label(e.name, e.exerciseId);
  }

  ExerciseDayActions get dayActions => ExerciseDayActions(
    onToggleDone: (exercise, set, done) {
      final next = workout.toggleSet(exercise, set, done);
      if (next != null && next.exercise != exercise) {
        // A superset moves on to its next exercise once the frame is built.
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => mounted ? _scrollTo(exercise, next.exercise) : null,
        );
      }
    },
    onConfirmExercise: (index) {
      final name = _name(index);
      final before = workout.confirmExercise(index);
      _undoable('$name marked done', before);
    },
    onSkip: (index, skipped) {
      final name = _name(index);
      final before = workout.skipToday(index, skipped);
      if (skipped) _undoable('$name skipped today', before);
    },
    onDoLater: (index) {
      final name = _name(index);
      final before = workout.doLater(index);
      _undoable('$name moved to the end for later', before);
    },
    onSwapToday: _swapToday,
    onUndoSwap: (index) => workout.undoSwap(index),
    onUnlink: (index, unlinked) {
      final before = workout.unlinkToday(index, unlinked);
      if (unlinked) _undoable('Superset broken for today', before);
    },
    onChooseLoadMode: _chooseLoadMode,
    onApplySuggestion: (index) {
      final day = workout.dayFor(
        workout.currentSession(),
        index,
        unit: _unit(),
      );
      final suggestion = day.suggestion;
      if (suggestion == null) return;
      final before = workout.applyTargets(index, suggestion.targets);
      _undoable('Applied: ${suggestion.target}', before);
    },
    onKeepSuggestion: (index) => workout.keepTargets(index),
  );

  /// Overridden by the screen with the lifter's unit.
  String _unit() => unitForDay(context);

  String unitForDay(BuildContext context);

  Future<void> _swapToday(int index) async {
    final session = workout.currentSession();
    if (session.isCompleted) return;
    final exercise = session.exercises[index];
    final name = ExerciseCatalog.label(exercise.name, exercise.exerciseId);
    final options = workout.swapAlternatives(exercise);
    const other = (name: '', exerciseId: '');
    final picked = await showAppSheet<({String name, String exerciseId})>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder:
          (sheet) => SafeArea(
            child: SingleChildScrollView(
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        0,
                        AppSpacing.lg,
                        AppSpacing.xs,
                      ),
                      child: Text(
                        'Swap $name for today',
                        style: Theme.of(sheet).textTheme.titleLarge,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.lg,
                        0,
                        AppSpacing.lg,
                        AppSpacing.sm,
                      ),
                      child: Text(
                        '$name comes back next time. To change the plan, use '
                        'Replace exercise instead.',
                        style: Theme.of(sheet).textTheme.bodySmall,
                      ),
                    ),
                    if (options.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.lg,
                          vertical: AppSpacing.sm,
                        ),
                        child: Text(
                          'No usual alternatives yet.',
                          style: TextStyle(color: textSecondaryColor(sheet)),
                        ),
                      ),
                    for (final option in options)
                      ListTile(
                        minTileHeight: 56,
                        leading: Icon(
                          LucideIcons.arrowLeftRight,
                          color: accentColor(sheet),
                        ),
                        title: Text(option.name),
                        onTap: () => Navigator.pop(sheet, option),
                      ),
                    ListTile(
                      minTileHeight: 56,
                      leading: const Icon(LucideIcons.search),
                      title: const Text('Choose another exercise'),
                      onTap: () => Navigator.pop(sheet, other),
                    ),
                  ],
                ),
              ),
            ),
          ),
    );
    if (picked == null || !mounted) return;
    var choice = picked;
    if (identical(picked, other) || picked.exerciseId.isEmpty) {
      final chosen = await pickSingleExercise(
        context,
        title: 'Swap $name for today',
        unavailableExerciseIds: session.exercises.map(
          (e) => ExerciseCatalog.identity(e.name, e.exerciseId),
        ),
        userId: session.userId,
      );
      if (chosen == null || !mounted) return;
      choice = (name: chosen.name, exerciseId: chosen.exerciseId);
    }
    final key = ExerciseCatalog.identity(exercise.name, exercise.exerciseId);
    if (!workout.stillHas(index, key)) return;
    if (workout.hasExercise(choice.exerciseId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${choice.name} is already in this workout.')),
      );
      return;
    }
    final before = workout.swapToday(
      index,
      name: choice.name,
      exerciseId: choice.exerciseId,
    );
    _undoable('${choice.name} in for $name today', before);
  }

  Future<void> _chooseLoadMode(int index) async {
    final session = workout.currentSession();
    final current = workout.dayFor(session, index, unit: _unit()).loadMode;
    final chosen = await showAppDialog<LoadMode>(
      context: context,
      builder:
          (dialog) => SimpleDialog(
            title: Text('Load type for ${_name(index)}'),
            children: [
              for (final mode in LoadMode.values)
                SimpleDialogOption(
                  onPressed: () => Navigator.pop(dialog, mode),
                  child: Row(
                    children: [
                      Icon(
                        mode == current
                            ? LucideIcons.circleCheck
                            : LucideIcons.circle,
                        size: 20,
                        color:
                            mode == current
                                ? accentColor(dialog)
                                : textSecondaryColor(dialog),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(mode.label),
                            Text(switch (mode) {
                              LoadMode.weight => 'Enter the load you lift.',
                              LoadMode.added =>
                                'Enter only added load; 0 is bodyweight.',
                              LoadMode.assisted =>
                                'Enter how much the machine or band helps.',
                            }, style: Theme.of(dialog).textTheme.bodySmall),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
    );
    if (chosen == null || chosen == current || !mounted) return;
    final latest = workout.currentSession();
    if (latest.id != session.id || !WorkoutToday.sameRows(latest, session)) return;
    final before = workout.setLoadMode(index, chosen.stored ?? 'weight');
    _undoable('Load type changed to ${chosen.label}', before);
  }

  /// Finish's question. Null when the lifter cancels or there is nothing to
  /// log; [FinishChoice.performedOnly] needs at least one set done.
  Future<FinishChoice?> askFinish(String duration) async {
    final session = workout.currentSession();
    final counts = WorkoutToday.finishCounts(session);
    if (counts.performed == 0 && counts.populatedPending == 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Nothing to log yet. Mark a set done first.'),
        ),
      );
      return null;
    }
    final later = [
      for (final e in session.exercises)
        if (!WorkoutToday.isSkipped(e) && WorkoutToday.isDeferred(e) &&
            e.sets.any((s) => !s.performed && s.reps > 0))
          ExerciseCatalog.label(e.name, e.exerciseId),
    ];
    String sets(int n) => n == 1 ? '1 set' : '$n sets';
    return showAppDialog<FinishChoice>(
      context: context,
      builder:
          (dialog) => AlertDialog(
            scrollable: true,
            title: const Text('Log workout?'),
            content: Text(
              [
                'Duration $duration. ${sets(counts.performed)} marked done.',
                if (counts.populatedPending > 0)
                  '${sets(counts.populatedPending)} filled in but not marked '
                      'done. Include them if you did them; otherwise they '
                      'stay planned for next time and are not logged.',
                if (later.isNotEmpty)
                  'Still waiting from later: ${later.join(', ')}.',
              ].join('\n\n'),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('Cancel'),
              ),
              if (counts.populatedPending > 0 && counts.performed > 0)
                TextButton(
                  key: const ValueKey('finish-performed-only'),
                  onPressed:
                      () => Navigator.pop(dialog, FinishChoice.performedOnly),
                  child: Text('Log ${sets(counts.performed)}'),
                ),
              FilledButton(
                key: const ValueKey('finish-log'),
                style: FilledButton.styleFrom(
                  backgroundColor: accentFillColor(dialog),
                  foregroundColor: onAccentColor(dialog),
                ),
                onPressed:
                    () => Navigator.pop(
                      dialog,
                      counts.populatedPending > 0
                          ? FinishChoice.confirmAll
                          : FinishChoice.performedOnly,
                    ),
                child: Text(
                  counts.populatedPending > 0
                      ? 'Log all ${counts.performed + counts.populatedPending}'
                      : 'Log workout',
                ),
              ),
            ],
          ),
    );
  }
}
