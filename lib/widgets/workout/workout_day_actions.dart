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
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../exercise_picker_sheet.dart';
import '../motion/app_modals.dart';
import '../sheet_kit.dart';
import 'exercise_day.dart';
import 'set_entry_table.dart';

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

  /// The key of the exercise card at [index] in the week on show, to scroll
  /// a superset to it. Keyed by week too: the week left keeps its cards
  /// while it trades places with the next, and a key can't be in both.
  final Map<(String, int), GlobalKey> _cardKeys = {};

  /// The card keys of [week]'s log. Bound to the week when the log is built,
  /// since its cards are built lazily: a card the week left lays out while
  /// it slides away must not take the week arriving's key.
  GlobalKey Function(int index) cardKeysFor(String week) =>
      (index) => _cardKeys.putIfAbsent((week, index), GlobalKey.new);

  GlobalKey? _shownCardKey(int index) =>
      workout.weeks.isEmpty ? null : _cardKeys[(workout.currentWeek, index)];

  int _scrollRequest = 0;

  Future<void> _scrollTo(int from, int index) async {
    final request = ++_scrollRequest;
    final origin = _shownCardKey(from)?.currentContext;
    if (origin == null) return;
    final position = Scrollable.maybeOf(origin)?.position;
    if (position == null) return;
    final week = workout.currentWeek;
    final duration = AppMotion.of(context, AppMotion.standard);
    // An unusually tall card can put even its neighbour outside the lazy
    // list's cache. Bring the next viewport into layout before aligning it.
    while (mounted &&
        request == _scrollRequest &&
        workout.weeks.isNotEmpty &&
        workout.currentWeek == week) {
      final target = _shownCardKey(index)?.currentContext;
      if (target != null && target.mounted) {
        await Scrollable.ensureVisible(
          target,
          alignment: 0,
          duration: duration,
          curve: AppMotion.move,
        );
        return;
      }
      if (!position.hasContentDimensions || position.viewportDimension <= 0) {
        return;
      }
      final step = position.viewportDimension * (index > from ? 0.8 : -0.8);
      final offset = (position.pixels + step).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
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

  /// A superset moves on to its next exercise once the frame is built,
  /// unless the keypad is still open: it went on to another set, and the
  /// list follows the keys instead.
  void _moveOn(int exercise, SetPointer? next) {
    if (next == null || next.exercise == exercise) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !SetEntryTable.keypadOpen) {
        _scrollTo(exercise, next.exercise);
      }
    });
  }

  /// Opens the keypad on the weight of [set], which can't be logged without
  /// one, bringing its exercise into view.
  void _askWeight(SetPointer set) {
    final week = workout.currentWeek;
    // The tap that asked for it closes an open keypad once it is handled.
    WidgetsBinding.instance
      ..addPostFrameCallback((_) async {
        bool gone() =>
            !mounted || workout.weeks.isEmpty || workout.currentWeek != week;
        if (gone()) return;
        if (_shownCardKey(set.exercise)?.currentContext == null) {
          final shown = [
            for (var i = 0; i < workout.currentSession().exercises.length; i++)
              if (_shownCardKey(i)?.currentContext != null) i,
          ];
          if (shown.isEmpty) return;
          await _scrollTo(shown.first, set.exercise);
          if (gone()) return;
        }
        final card = _shownCardKey(set.exercise)?.currentContext;
        if (card != null && card.mounted) {
          SetEntryTable.editWeight(card, set.set);
        }
      })
      ..ensureVisualUpdate();
  }

  String _name(int index) {
    final e = workout.currentSession().exercises[index];
    return ExerciseCatalog.label(e.name, e.exerciseId);
  }

  ExerciseDayActions get dayActions => ExerciseDayActions(
    onToggleDone: (exercise, set, done) {
      if (done && workout.missingWeights(exercise).contains(set)) {
        _askWeight((exercise: exercise, set: set));
        return;
      }
      _moveOn(exercise, workout.toggleSet(exercise, set, done));
    },
    onSetEntered:
        (exercise, set) => _moveOn(exercise, workout.enterSet(exercise, set)),
    onConfirmExercise: (index) {
      final name = _name(index);
      final before = workout.confirmExercise(index);
      final missing = workout.missingWeights(index).firstOrNull;
      if (missing != null) {
        _askWeight((exercise: index, set: missing));
        return;
      }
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
    // With no usual alternatives the sheet would be a title over a search,
    // so the search opens straight away.
    final picked =
        options.isEmpty
            ? kSearchAllExercises
            : await showSwapTodaySheet(context, name: name, options: options);
    if (picked == null || !mounted) return;
    var choice = picked;
    if (identical(picked, kSearchAllExercises) || picked.exerciseId.isEmpty) {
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
    final chosen = await showLoadTypeSheet(
      context,
      name: _name(index),
      current: current,
    );
    if (chosen == null || chosen == current || !mounted) return;
    final latest = workout.currentSession();
    if (latest.id != session.id || !WorkoutToday.sameRows(latest, session)) {
      return;
    }
    final before = workout.setLoadMode(index, chosen.stored ?? 'weight');
    _undoable('Load type: ${chosen.label}', before);
  }

  /// Finish's question. Null when the lifter cancels or there is nothing to
  /// log.
  ///
  /// A lifter who ticks nothing, or ticks every filled-in row, gets the plain
  /// confirm and every filled-in row is logged. Only a mix asks which: the
  /// ticked rows are the default, because logging sets that were not done
  /// corrupts records and statistics, while a missed set shows at once on
  /// the summary. A set it would log with no weight is asked for first.
  Future<FinishChoice?> askFinish(String? duration) async {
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
    final all = counts.performed + counts.populatedPending;
    final mixed = counts.performed > 0 && counts.populatedPending > 0;
    final missing = WorkoutToday.firstMissingWeight(
      session,
      workout.missingWeights,
    );
    if (missing != null && !mixed) {
      _askWeight(missing);
      return null;
    }
    final choice = await showFinishDialog(
      context,
      duration: duration,
      performed: counts.performed,
      all: all,
      mixed: mixed,
      later: later,
    );
    if (choice == FinishChoice.confirmAll && missing != null) {
      if (mounted) _askWeight(missing);
      return null;
    }
    return choice;
  }
}

/// The marker [showSwapTodaySheet] returns for Search all exercises.
const ({String name, String exerciseId}) kSearchAllExercises = (
  name: '',
  exerciseId: '',
);

/// The swap-for-today sheet: the usual alternatives as a ledger, then a
/// search over the whole library, which returns [kSearchAllExercises].
Future<({String name, String exerciseId})?> showSwapTodaySheet(
  BuildContext context, {
  required String name,
  required List<({String name, String exerciseId})> options,
}) => showFormSheet<({String name, String exerciseId})>(
  context,
  (sheet) => _ListSheet(
    header: SheetHeader(
      title: 'Swap for today',
      description: '$name returns next time.',
    ),
    children: [
      if (options.isNotEmpty) ...[
        SettingGroup(
          children: [
            for (final option in options)
              _SwapRow(
                label: option.name,
                onTap: () => Navigator.pop(sheet, option),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
      // The search meets the gutter, as Home's New plan does; the button's
      // own inset reaches into the margin instead.
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: Transform.translate(
          offset: Offset(
            Directionality.of(sheet) == TextDirection.rtl
                ? AppSpacing.md
                : -AppSpacing.md,
            0,
          ),
          child: TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: accentColor(sheet),
              padding: const EdgeInsetsDirectional.fromSTEB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.lg,
                AppSpacing.sm,
              ),
            ),
            icon: const Icon(LucideIcons.search, size: 18),
            label: const Text('Search all exercises'),
            onPressed: () => Navigator.pop(sheet, kSearchAllExercises),
          ),
        ),
      ),
    ],
  ),
);

/// A sheet that answers with a tap: its header over a short ledger.
class _ListSheet extends StatelessWidget {
  final Widget header;
  final List<Widget> children;

  const _ListSheet({required this.header, required this.children});

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        kSheetGutter,
        0,
        kSheetGutter,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [header, const SizedBox(height: AppSpacing.lg), ...children],
      ),
    ),
  );
}

/// An alternative in the swap ledger: its name, as the load type rows read.
class _SwapRow extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _SwapRow({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    borderRadius: AppRadius.card,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              fontWeight: FontWeight.w500,
              color: textPrimaryColor(context),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The load type chooser: tapping a row answers at once.
Future<LoadMode?> showLoadTypeSheet(
  BuildContext context, {
  required String name,
  required LoadMode current,
}) => showFormSheet<LoadMode>(
  context,
  (sheet) => _ListSheet(
    header: SheetHeader(title: 'Load type', description: name),
    children: [
      SettingGroup(
        children: [
          for (final mode in LoadMode.values)
            ChoiceRow(
              title: mode.label,
              detail: switch (mode) {
                LoadMode.weight => null,
                LoadMode.added => '0 is bodyweight',
                LoadMode.assisted => 'Enter the assistance',
              },
              selected: mode == current,
              onTap: () => Navigator.pop(sheet, mode),
            ),
        ],
      ),
    ],
  ),
);

/// Finish's confirmation. [mixed] offers logging every filled-in set or only
/// those marked done. [duration] is null when the timer never ran.
Future<FinishChoice?> showFinishDialog(
  BuildContext context, {
  required String? duration,
  required int performed,
  required int all,
  required bool mixed,
  List<String> later = const [],
}) {
  String sets(int n) => n == 1 ? '1 set' : '$n sets';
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
              '$performed of $all sets marked done. The rest stay planned.'
            else
              [?duration, sets(all)].join(' · '),
            if (later.isNotEmpty) 'Left for later: ${later.join(', ')}.',
          ].join('\n\n'),
        ),
        // Stacked on a narrow phone or at large text, the default sits on
        // top and Cancel at the bottom.
        actionsOverflowDirection: VerticalDirection.up,
        actions: [
          if (mixed)
            // Three answers stack full width, the default first, as one
            // finished column rather than a ragged right edge.
            SizedBox(
              width: double.infinity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FilledButton(
                    key: const ValueKey('finish-performed-only'),
                    style: primary,
                    onPressed:
                        () => Navigator.pop(dialog, FinishChoice.performedOnly),
                    child: Text('Log ${sets(performed)}'),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton(
                    key: const ValueKey('finish-log'),
                    onPressed:
                        () => Navigator.pop(dialog, FinishChoice.confirmAll),
                    child: Text('Log all $all'),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  TextButton(
                    onPressed: () => Navigator.pop(dialog),
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            )
          else ...[
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const ValueKey('finish-log'),
              style: primary,
              // Nothing marked logs every filled-in row; everything marked
              // logs the same rows either way.
              onPressed: () => Navigator.pop(dialog, FinishChoice.confirmAll),
              child: const Text('Log workout'),
            ),
          ],
        ],
      );
    },
  );
}
