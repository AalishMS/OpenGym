import 'dart:async';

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

  /// The Undo on screen for a today-only change, until it times out or is
  /// withdrawn.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _undo;
  ScaffoldMessengerState? _undoMessenger;

  void _undoable(String message, WorkoutSession before) {
    final after = workout.currentSession();
    // The queue is cleared and the showing snackbar removed rather than
    // hidden, so this Undo shows at once and stays the current snackbar:
    // withdrawing it then hides it, not whatever came after.
    final messenger =
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..removeCurrentSnackBar();
    late final ScaffoldFeatureController<SnackBar, SnackBarClosedReason> undo;
    undo = messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        // The messenger outlives this screen: an Undo that persisted would
        // follow the lifter onto the summary and Home, still live.
        persist: false,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: 'Undo',
          textColor: accentColor(context),
          onPressed: () {
            // A withdrawn Undo stays tappable while it fades out.
            if (!mounted || !identical(_undo, undo)) return;
            workout.undo(before, after: after);
          },
        ),
      ),
    );
    _undo = undo;
    _undoMessenger = messenger;
    undo.closed.then((_) {
      if (identical(_undo, undo)) _undo = null;
    });
  }

  /// Takes a today-only Undo off screen: the workout was logged or the
  /// screen is going. Safe to call from `dispose`.
  void withdrawDayUndo() {
    final messenger = _undoMessenger;
    if (_undo == null || messenger == null) return;
    _undo = null;
    // Not while the tree is locked for disposal.
    scheduleMicrotask(() {
      if (messenger.mounted) messenger.hideCurrentSnackBar();
    });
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
    onUndoSwap: (index) {
      // Sets done on the stand-in go with it, so this can be undone too.
      final before = workout.undoSwap(index);
      _undoable('${_name(index)} is back', before);
    },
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
  /// log.
  ///
  /// A lifter who ticks nothing, or ticks every filled-in row, gets the plain
  /// confirm and every filled-in row is logged. Only a mix asks which: the
  /// ticked rows are the default, because logging sets that were not done
  /// corrupts records and statistics, while a missed set shows at once on
  /// the summary.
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
        if (!WorkoutToday.isSkipped(e) &&
            WorkoutToday.isDeferred(e) &&
            e.sets.any((s) => !s.performed && s.reps > 0))
          ExerciseCatalog.label(e.name, e.exerciseId),
    ];
    String sets(int n) => n == 1 ? '1 set' : '$n sets';
    final all = counts.performed + counts.populatedPending;
    final mixed = counts.performed > 0 && counts.populatedPending > 0;
    final laterLine =
        later.isEmpty ? null : 'Left for later: ${later.join(', ')}.';
    return showAppDialog<FinishChoice>(
      context: context,
      builder: (dialog) {
        final primary = FilledButton.styleFrom(
          backgroundColor: accentFillColor(dialog),
          foregroundColor: onAccentColor(dialog),
        );
        return AlertDialog(
          scrollable: true,
          title: const Text('Log workout?'),
          content: Text(
            [
              if (mixed)
                '${counts.performed} of ${sets(all)} are marked done. Sets '
                    'you leave out stay planned for next time.'
              else
                'Duration $duration · ${sets(all)}.',
              ?laterLine,
            ].join('\n\n'),
          ),
          // Stacked on a narrow phone or at large text, the default sits on
          // top and Cancel at the bottom.
          actionsOverflowDirection: VerticalDirection.up,
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            if (mixed) ...[
              TextButton(
                key: const ValueKey('finish-log'),
                onPressed:
                    () => Navigator.pop(dialog, FinishChoice.confirmAll),
                child: Text('Log all $all'),
              ),
              FilledButton(
                key: const ValueKey('finish-performed-only'),
                style: primary,
                onPressed:
                    () => Navigator.pop(dialog, FinishChoice.performedOnly),
                child: Text('Log ${sets(counts.performed)}'),
              ),
            ] else
              FilledButton(
                key: const ValueKey('finish-log'),
                style: primary,
                // Nothing ticked logs every filled-in row; everything ticked
                // logs the same rows either way.
                onPressed:
                    () => Navigator.pop(dialog, FinishChoice.confirmAll),
                child: const Text('Log workout'),
              ),
          ],
        );
      },
    );
  }
}
