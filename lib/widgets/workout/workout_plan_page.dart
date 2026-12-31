import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../../models/workout_progress.dart';
import '../../providers/settings_provider.dart';
import '../../providers/workout_controller.dart';
import '../../providers/workout_session_provider.dart';
import '../../screens/workout_summary_screen.dart';
import '../../services/workout_timer_notification_service.dart';
import '../../services/workout_today.dart';
import '../../theme/app_theme.dart';
import '../../utils/format.dart';
import '../../utils/haptics.dart';
import 'exercise_reorder.dart';
import 'set_entry_table.dart';
import 'training_boundary_sheet.dart';
import 'week_slide.dart';
import 'workout_confirm_dialogs.dart';
import 'workout_day_actions.dart';
import 'workout_dialogs.dart';
import 'workout_exercise_actions.dart';
import 'workout_exercise_list.dart';
import 'workout_gestures_hint.dart';
import 'workout_save_status.dart';
import 'workout_time_dialog.dart';
import 'workout_week_actions.dart';

/// One plan's workout as a page of the workout pager (`WorkoutScreen`): its
/// log, the notices and save feedback above it, and every flow that acts on
/// it. The pager owns the header, the plan tabs and the week bar, and asks
/// the current page for what they show and do.
///
/// A page is built before it is seen, as the neighbour a swipe will bring
/// in, and kept once built, so a plan swiped away keeps its edits, its
/// scroll position and any save still running. Only the [active] page asks
/// anything of the user: the block's boundary question and the log
/// confirmation wait until it is shown. A page off show doesn't rebuild for
/// its workout's changes; the pager calls [WorkoutPlanPageState.freshen]
/// before bringing it into sight.
class WorkoutPlanPage extends StatefulWidget {
  /// The workout this page shows; the pager owns it.
  final WorkoutController controller;

  /// Whether this is the page on show, whose plan the header names. A
  /// listenable, so a page coming on show or going from it never rebuilds
  /// its log on the frame the pages start to settle.
  final ValueListenable<bool> active;

  /// Asks to finish the workout the first time this page is shown.
  final bool showLogConfirmationOnOpen;

  /// Starts the session clock the first time this page is shown.
  final bool startTimerOnOpen;

  /// Leaves the workout screen once the other pages have saved, as deleting
  /// this page's log does.
  final Future<void> Function() onLeaveScreen;

  /// Replays training progress for this page's workout. The pager shares
  /// one replay between its pages; [again] asks for a new one, after one
  /// failed.
  final Future<bool> Function({required bool again}) replay;

  const WorkoutPlanPage({
    super.key,
    required this.controller,
    required this.active,
    required this.onLeaveScreen,
    required this.replay,
    this.showLogConfirmationOnOpen = false,
    this.startTimerOnOpen = false,
  });

  @override
  State<WorkoutPlanPage> createState() => WorkoutPlanPageState();
}

class WorkoutPlanPageState extends State<WorkoutPlanPage>
    with
        WorkoutWeekActions<WorkoutPlanPage>,
        WorkoutExerciseActions<WorkoutPlanPage>,
        WorkoutDayActions<WorkoutPlanPage> {
  @override
  String unitForDay(BuildContext context) =>
      SettingsProvider.unitOf(context, listen: false);

  WorkoutController get _c => widget.controller;

  @override
  WorkoutController get workout => _c;

  /// The last save error shown, kept while its line folds away.
  String? _shownSaveError;

  /// The progress replay this page starts the first time it is about to be
  /// seen, which its first showing waits for.
  Future<bool>? _firstReplay;

  /// Whether the workout changed while this page was off show.
  bool _stale = false;
  bool _shownBefore = false;
  bool _didShowInitialLogConfirmation = false;
  bool _didStartInitialTimer = false;

  @override
  void initState() {
    super.initState();
    _c.addListener(_onChanged);
    _wasActive = widget.active.value;
    widget.active.addListener(_activeChanged);
    if (widget.active.value) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active.value) unawaited(_shown());
      });
    }
  }

  bool _wasActive = false;

  @override
  void didUpdateWidget(WorkoutPlanPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onChanged);
      widget.controller.addListener(_onChanged);
    }
    if (oldWidget.active != widget.active) {
      oldWidget.active.removeListener(_activeChanged);
      widget.active.addListener(_activeChanged);
      _activeChanged();
    }
  }

  void _activeChanged() {
    final active = widget.active.value;
    if (active == _wasActive) return;
    _wasActive = active;
    if (active) {
      // A week changed while this page was off show was never seen to go,
      // so the page comes on show with it at rest.
      if (_shownWeek != null &&
          _c.weeks.isNotEmpty &&
          _shownWeek != _c.currentWeek) {
        _shownWeek = _c.currentWeek;
        _weekSeen = false;
        _stale = true;
      }
      freshen();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.active.value) unawaited(_shown());
      });
    } else {
      // A today-only Undo belongs to the workout on show.
      withdrawDayUndo();
    }
  }

  @override
  void dispose() {
    // A today-only Undo would otherwise outlive the workout it changes.
    withdrawDayUndo();
    widget.active.removeListener(_activeChanged);
    _c.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (!widget.active.value) {
      _stale = true;
      return;
    }
    setState(() {});
  }

  /// Whether this page has read its progress, or begun to.
  bool get replayed => _firstReplay != null;

  /// Whether [freshen] has anything to do.
  bool get needsFreshening => _stale || !replayed;

  /// This page is about to come into sight, or the pager has a quiet frame
  /// for it: it catches up with its workout, and reads its progress the
  /// first time, so the notices it shows are there as it slides in.
  void freshen() {
    if (!mounted) return;
    _firstReplay ??= _replay();
    if (!_stale) return;
    _stale = false;
    setState(() {});
  }

  Future<bool> _replay({bool again = false}) async {
    if (_c.weeks.isEmpty) return false;
    try {
      return await widget.replay(again: again);
    } catch (_) {
      if (mounted) _c.progressFailed();
      return false;
    }
  }

  /// This page has come on show: the questions a workout asks on entry.
  /// Progress is replayed once, the first time the page is about to be seen:
  /// replaying reloads the plan's weeks, which would drop edits a page
  /// swiped away and back still has unsaved.
  Future<void> _shown() async {
    final replayed =
        _shownBefore ? !_c.progressError : await (_firstReplay ??= _replay());
    _shownBefore = true;
    if (!mounted || !widget.active.value) return;
    if (replayed &&
        !widget.showLogConfirmationOnOpen &&
        (_c.destination?.isActive ?? true)) {
      try {
        await maybeBoundaryPrompt();
      } catch (_) {
        if (mounted) _c.progressFailed();
      }
    }
    if (!mounted || !widget.active.value) return;
    if (widget.showLogConfirmationOnOpen && !_didShowInitialLogConfirmation) {
      _didShowInitialLogConfirmation = true;
      // stopWorkout handles its own failures and resets the logging state.
      unawaited(stopWorkout());
    }
    if (widget.startTimerOnOpen && !_didStartInitialTimer) {
      _didStartInitialTimer = true;
      await _startTimer();
    }
  }

  /// Starts the clock for Home's *Start workout*, by the same path as the
  /// header's *Start*. Not while it already runs, since that would pause it,
  /// nor on a week that can't be logged now (a finished block's, whose
  /// question was closed).
  Future<void> _startTimer() async {
    // The clock waits for a save, and a set may have been entered already.
    await _c.pendingSave;
    if (!mounted || !widget.active.value || _c.weeks.isEmpty) return;
    final session = _c.currentSession();
    if (session.isTimerRunning || !_c.canUseTimer(session)) return;
    await _c.toggleTimer();
  }

  Future<void> _retryProgress() async {
    if (await _replay(again: true) && mounted && widget.active.value) {
      await maybeBoundaryPrompt();
    }
  }

  Future<void> stopWorkout() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    // A set still in the keypad is entered before the sets are counted.
    SetEntryTable.closeKeypad();
    final draft = _c.currentSession();
    if (draft.isCompleted || !WorkoutToday.isBegun(draft)) return;
    final duration =
        draft.hasStarted ? formatDuration(draft.elapsedSeconds()) : null;
    _c.beginLogging();
    try {
      final choice = await askFinish(duration);
      if (choice == null || !mounted) {
        await WorkoutTimerNotificationService.instance.acknowledgeStop();
        return;
      }
      _c.loggingConfirmed();
      // Undo belongs to the draft; the log is not undone that way.
      withdrawDayUndo();
      try {
        final result = await _c.complete(
          draft,
          confirmRemaining: choice == FinishChoice.confirmAll,
        );
        if (result == null || !mounted) return;
        Haptics.celebrate();
        // Said once, here. The notice left on the log is not a live region,
        // so opening or switching to a logged workout stays quiet.
        unawaited(
          SemanticsService.sendAnnouncement(
            View.of(context),
            _c.progress?.state == WorkoutProgressState.awaitingBoundary
                ? 'Workout logged. Block complete.'
                : 'Workout logged.',
            Directionality.of(context),
          ),
        );
        unawaited(
          Navigator.of(context).push(
            WorkoutSummaryScreen.route(
              session: result.session,
              records: result.personalRecords,
              planColor: _c.plan.planColor,
            ),
          ),
        );
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Workout could not be logged. Your draft is unchanged.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) _c.endLogging();
    }
  }

  Future<void> discardCurrentWorkout() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    final draft = _c.currentSession();
    if (draft.isCompleted) return;
    if (!await WorkoutConfirmDialogs.discard(context, draft) || !mounted) {
      return;
    }
    await _c.discard(draft);
  }

  /// Corrects when a logged workout started and how long it took. Sets and
  /// exercises are edited in place like a draft's.
  Future<void> editWorkoutTime() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    final session = _c.currentSession();
    if (!session.isCompleted) return;
    final edited = await showWorkoutTimeDialog(
      context,
      start: session.startedAt ?? session.date,
      durationSeconds: session.durationSeconds ?? 0,
    );
    if (edited == null || !mounted) return;
    await _c.setWorkoutTime(
      session.id,
      start: edited.start,
      durationSeconds: edited.durationSeconds,
    );
  }

  /// Deletes this log from History, Stats and records, then leaves: the log
  /// is what the screen was showing, so it returns to where it came from.
  /// Progress is left alone, the same as deleting the log anywhere else.
  Future<void> deleteLoggedWorkout() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    SetEntryTable.closeKeypad();
    final session = _c.currentSession();
    final id = session.id;
    if (!session.isCompleted || id == null) return;
    // Read before the dialog: the delete must still run if the screen goes
    // while the dialog is open.
    final sessions = context.read<WorkoutSessionProvider>();
    final deleted = await WorkoutDialogs.showDeleteLoggedWorkoutDialog(
      context,
      planName: session.planName,
      date: session.date,
      delete: () => _c.deleteLog(id, sessions),
    );
    if (!deleted || !mounted) return;
    // Edits that never saved belong to the deleted log.
    _c.leaveDeletedLog();
    await widget.onLeaveScreen();
  }

  /// The week the log last showed, to tell which way the next one is.
  String? _shownWeek;

  /// Whether the last change of week went to a later week.
  bool _weekForward = true;

  /// Whether the last change of week was made where the reader could see
  /// it, so the log slides to it rather than landing at rest.
  bool _weekSeen = false;

  /// Notes a change of week on this build. A change the reader can't see
  /// (this page off show, or the screen covered) lands at rest, so a page
  /// swiped back to doesn't play a slide it was not there for.
  void _followWeek(BuildContext context, String week) {
    final shown = _shownWeek;
    _shownWeek = week;
    if (shown == null || shown == week) return;
    _weekSeen = widget.active.value && TickerMode.valuesOf(context).enabled;
    final from = _c.weeks.indexOf(shown);
    _weekForward = from < 0 || _c.weeks.indexOf(week) >= from;
  }

  @override
  Widget build(BuildContext context) {
    if (_c.weeks.isEmpty) {
      return const Center(child: Text('This workout is no longer available.'));
    }
    final session = _c.currentSession();
    if (_c.saveError != null) _shownSaveError = _c.saveError;
    final liveRecords = _c.recordMarks(session);
    final nextSet = WorkoutToday.nextSet(session);
    final unit = SettingsProvider.unitOf(context);
    final accent = accentColor(context);
    final week = _c.currentWeek;
    _followWeek(context, week);
    return ColoredBox(
      color: backgroundColor(context),
      child: Column(
        children: [
          if (_c.progressError)
            TrainingProgressNotice(
              icon: LucideIcons.circleAlert,
              isError: true,
              message: "Progress didn't load.",
              actionLabel: 'Try again',
              onAction: _retryProgress,
            ),
          WorkoutProgressLine(
            label:
                _c.isSaving || (_c.timerAction != null && !_c.confirmingFinish)
                    ? _c.timerAction ?? 'Saving workout'
                    : null,
          ),
          WorkoutSaveErrorLine(
            open: _c.saveError != null,
            message: _shownSaveError ?? '',
            onRetry: _c.isSaving ? null : _c.autoSave,
          ),
          Expanded(
            // Another week slides in beside the one on show, along the week
            // bar's own direction: a later week comes in from the end side.
            // Its notice goes with it, since the notice is the week's.
            child: WeekSlide(
              identity: week,
              forward: _weekForward,
              animate: _weekSeen,
              child: Column(
                key: ValueKey(week),
                children: [
                  if (!_c.progressError &&
                      session.isCompleted &&
                      _c.progress?.activeWeekId == _c.currentWeek)
                    _c.progress?.state == WorkoutProgressState.awaitingBoundary
                        ? TrainingProgressNotice(
                          icon: LucideIcons.flagTriangleRight,
                          message: 'Block complete.',
                          actionLabel: 'Choose next week',
                          onAction: maybeBoundaryPrompt,
                        )
                        : TrainingProgressNotice(
                          icon: LucideIcons.circleCheck,
                          message: 'Workout logged.',
                          actionLabel: 'Continue',
                          onAction: continueCompleted,
                        ),
                  Expanded(
                    child: ExerciseReorderScope(
                      items: WorkoutExerciseList.reorderItems(
                        session.exercises,
                      ),
                      onReorder: dragExercise,
                      child: WorkoutExerciseList(
                        // Once: the gestures nobody can guess, and how a set is
                        // marked done.
                        header: WorkoutGesturesHint(
                          show: !session.isCompleted,
                          ticks: _c.canUseTimer(session),
                        ),
                        weekNote: switch (_c.weekProgram) {
                          final p? when !p.isEmpty => p.describe(),
                          _ => null,
                        },
                        session: session,
                        weekId: _c.currentWeek,
                        accent: accent,
                        recordSetIndexes: liveRecords,
                        previousSetsFor: _c.previousFor,
                        onAddExercise: addExercise,
                        onMove: moveExercise,
                        onSetChanged: _c.changeSetValues,
                        onSetRpeChanged: _c.changeSetRpe,
                        onEntryFinished: () {
                          if (!mounted) return;
                          _c.celebrateNewRecords();
                          _c.autoSave();
                        },
                        onAddSet: _c.addSet,
                        onDeleteSet: _c.deleteSet,
                        onAddNote: editExerciseNote,
                        onRename: renameExercise,
                        onReplace: session.isCompleted ? null : replaceExercise,
                        onDeleteExercise: deleteExercise,
                        dayFor:
                            (index) => _c.dayFor(
                              session,
                              index,
                              unit: unit,
                              next: nextSet,
                            ),
                        dayActions: dayActions,
                        cardKey: cardKeysFor(week),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
