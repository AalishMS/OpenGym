import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../services/exercise_catalog.dart';
import '../data/plan_colors.dart';
import '../models/exercise.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../navigation/app_navigation_observer.dart';
import '../navigation/workout_destination.dart';
import '../providers/training_block_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../providers/workout_controller.dart';
import '../providers/workout_session_provider.dart';
import '../services/workout_session_edits.dart';
import '../services/tutorial_preferences.dart';
import '../services/workout_timer_notification_service.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/spacing.dart';
import '../utils/format.dart';
import '../utils/haptics.dart';
import '../widgets/app_header.dart';
import '../widgets/exercise_picker_sheet.dart';
import '../widgets/exercise_rename_dialog.dart';
import '../widgets/motion/app_modals.dart';
import '../widgets/persistence_dialog.dart';
import '../widgets/workout/exercise_reorder.dart';
import '../widgets/workout/plan_swipe_region.dart';
import '../widgets/workout/plan_switch_motion.dart';
import '../widgets/workout/set_entry_table.dart';
import '../widgets/workout/training_block_dialogs.dart';
import '../widgets/workout/training_block_strip.dart';
import '../widgets/workout/training_boundary_sheet.dart';
import '../widgets/workout/workout_confirm_dialogs.dart';
import '../widgets/workout/workout_dialogs.dart';
import '../widgets/workout/workout_exercise_list.dart';
import '../widgets/workout/workout_header.dart';
import '../widgets/workout/workout_header_actions.dart';
import '../widgets/workout/workout_save_status.dart';
import '../widgets/workout/workout_time_dialog.dart';
import 'workout_summary_screen.dart';

class WorkoutScreen extends StatefulWidget {
  final WorkoutPlan plan;
  final int planIndex;
  final WorkoutDestination? destination;
  final bool showLogConfirmationOnOpen;

  /// Set when opened from Home's Next up card; the plan name flies in.
  final String? heroTag;

  const WorkoutScreen({
    super.key,
    required this.plan,
    required this.planIndex,
    this.destination,
    this.showLogConfirmationOnOpen = false,
    this.heroTag,
  });

  @override
  State<WorkoutScreen> createState() => _WorkoutScreenState();
}

class _WorkoutScreenState extends State<WorkoutScreen>
    with TickerProviderStateMixin, AppRouteParticipant<WorkoutScreen>
    implements WorkoutNavigationTarget {
  @override
  Future<void> leaveRoute() => _handleBack();

  @override
  WorkoutNavigationTarget get workoutTarget => this;

  @override
  bool displaysSession(String sessionId) =>
      _c.weeks.isNotEmpty &&
      _c.savedSessionForWeek(_c.currentWeek)?.id == sessionId;

  @override
  bool get canHandleNotification =>
      mounted && !_c.isSaving && !_c.isNavigating && _c.timerAction == null;

  @override
  Future<bool> handleNotification({
    required bool requestLogConfirmation,
  }) async {
    if (!canHandleNotification) return false;
    if (requestLogConfirmation) await _stopWorkout();
    return true;
  }

  /// The workout's state and the writes that change it.
  late final WorkoutController _c;
  bool _boundaryShowing = false;

  /// The last save error shown, kept while its line folds away.
  String? _shownSaveError;
  WorkoutSessionProvider? _sessionProvider;
  bool _didShowInitialLogConfirmation = false;

  /// The log's own sideways motion: following a plan swipe, settling back,
  /// and leaving when the plan changes.
  late final WorkoutLogMotion _log = WorkoutLogMotion(this);

  /// True from the moment a plan switch starts until it fails: the log is
  /// on its way out, so it leaves the semantics tree.
  bool _leaving = false;

  /// True once the chosen plan's workout has been pushed over this one. The
  /// work feedback that stays in place (the progress line, a save error) is
  /// hidden then, so none of it shows through the arriving page.
  bool _handedOver = false;

  /// Scrolls the plan tabs. A switch starts the next workout's strip where
  /// this one stands, so the tabs hold still through it.
  ScrollController? _planTabs;

  @override
  void initState() {
    super.initState();
    _c = WorkoutController(
      plan: widget.plan,
      destination: widget.destination,
      provided: context.read<TrainingBlockProvider?>(),
      sessions: () => context.read<WorkoutSessionProvider>(),
      showMessage: _showMessage,
      confirmPauseOther:
          (conflict) =>
              WorkoutConfirmDialogs.pauseOtherAndStart(context, conflict),
    )..addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      _sessionProvider =
          context.read<WorkoutSessionProvider>()
            ..addListener(_c.reloadFromSessions);
      await _prepareEntry();
      if (!mounted) return;
      if (widget.showLogConfirmationOnOpen && !_didShowInitialLogConfirmation) {
        _didShowInitialLogConfirmation = true;
        _stopWorkout();
      }
    });
  }

  @override
  void didUpdateWidget(WorkoutScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _c
      ..plan = widget.plan
      ..destination = widget.destination;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _planTabs ??= ScrollController(
      initialScrollOffset: PlanSwitchArrival.maybeOf(context)?.tabOffset ?? 0,
    );
  }

  @override
  void dispose() {
    _sessionProvider?.removeListener(_c.reloadFromSessions);
    _c
      ..removeListener(_onChanged)
      ..dispose();
    _log.dispose();
    _planTabs?.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {});

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _handleBack() async {
    if (_c.isNavigating || _c.timerAction != null || !mounted) return;
    // The keypad owns a LocalHistoryEntry. A pop consumes that entry without
    // leaving this route, so it must not set the screen's navigation lock.
    if (ModalRoute.of(context)?.willHandlePopInternally ?? false) {
      Navigator.pop(context);
      return;
    }
    await _c.saveBeforeNavigation(
      () => Navigator.pop(context),
      leavesScreen: true,
    );
  }

  int _currentPlanIndex(List<WorkoutPlan> plans) => plans.indexWhere(
    (plan) =>
        identical(plan, widget.plan) ||
        (widget.plan.id != null && plan.id == widget.plan.id) ||
        (widget.plan.key != null && plan.key == widget.plan.key),
  );

  void _updatePlanSwipe(double distance) {
    if (MediaQuery.disableAnimationsOf(context) || _leaving) return;
    final plans = context.read<WorkoutPlanProvider>().plans;
    final index = _currentPlanIndex(plans);
    _log.follow(
      distance,
      towardPlan: distance < 0 ? index < plans.length - 1 : index > 0,
    );
  }

  /// Springs the log back to rest after a plan swipe that didn't switch, or
  /// a switch whose save failed, carrying the finger's release [velocity].
  void _settlePlanSwipe([double velocity = 0]) {
    if (!mounted) return;
    if (_leaving) setState(() => _leaving = false);
    if (MediaQuery.disableAnimationsOf(context)) {
      _log.rest();
    } else {
      _log.settle(velocity);
    }
  }

  /// Switches to [plan], the plan at [index]: the current workout is saved,
  /// then the chosen plan's workout replaces this one. A swipe passes the
  /// finger's release [velocity] for the log to carry on out with; a tab tap
  /// starts it from rest.
  Future<void> _switchPlan(
    WorkoutPlan plan,
    int index, [
    double velocity = 0,
  ]) async {
    final currentIndex = _currentPlanIndex(
      context.read<WorkoutPlanProvider>().plans,
    );
    if (index == currentIndex) return;
    if (_c.isNavigating || _c.timerAction != null) {
      // Busy, so nothing switches; a log that followed the finger goes back.
      _settlePlanSwipe(velocity);
      return;
    }
    final direction = index > currentIndex ? 1.0 : -1.0;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (!reduceMotion) {
      // The log leaves at once, before the save, so the hand's motion never
      // stalls; the chosen plan's log comes in over it when it is pushed.
      setState(() => _leaving = true);
      _log.leave(
        direction: direction,
        velocity: velocity,
        distance: AppMotion.swipeShift(MediaQuery.sizeOf(context).width),
      );
    }
    final replaced = ModalRoute.of(context);
    final tabs = _planTabs;
    await _c.saveBeforeNavigation(() {
      setState(() => _handedOver = true);
      Navigator.pushReplacement(
        context,
        PlanSwitchRoute(
          direction: direction,
          replacing: replaced,
          reduceMotion: reduceMotion,
          fromIndex: currentIndex,
          tabOffset: tabs != null && tabs.hasClients ? tabs.offset : 0,
          builder: (_) => WorkoutScreen(plan: plan, planIndex: index),
        ),
      );
    }, leavesScreen: true);
    // A failed save pushes nothing: the log comes back.
    if (mounted && !_c.isNavigating) _settlePlanSwipe();
  }

  Future<void> _stopWorkout() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    final draft = _c.currentSession();
    if (draft.isCompleted || !draft.hasStarted) return;
    final duration = formatDuration(draft.elapsedSeconds());
    _c.beginLogging();
    try {
      final confirmed = await WorkoutConfirmDialogs.logWorkout(
        context,
        duration: duration,
      );
      if (!confirmed || !mounted) {
        await WorkoutTimerNotificationService.instance.acknowledgeStop();
        return;
      }
      _c.loggingConfirmed();

      try {
        final result = await _c.complete(draft);
        if (result == null || !mounted) return;
        Haptics.celebrate();
        unawaited(
          Navigator.of(context).push(
            WorkoutSummaryScreen.route(
              session: result.session,
              records: result.personalRecords,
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

  Future<void> _discardCurrentWorkout() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    final draft = _c.currentSession();
    if (draft.isCompleted) return;
    if (!await WorkoutConfirmDialogs.discard(context, draft) || !mounted) {
      return;
    }
    await _c.discard(draft);
  }

  void _addEmptyExercise() {
    final session = _c.currentSession();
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
      onAddIdentified: _c.addExercise,
      onRemoveIdentified: (name, exerciseId) => _c.removeExercise(exerciseId),
    );
  }

  /// Renames the movement everywhere, or merges it into the movement that
  /// already has the typed name. Nothing in this workout is rewritten: every
  /// occurrence shows its movement's catalog name, so the new name appears
  /// here, in other weeks and in past logs at once.
  Future<void> _showExerciseRenameDialog(int exerciseIndex) async {
    final session = _c.currentSession();
    final exercise = session.exercises[exerciseIndex];
    final outcome = await showExerciseRenameDialog(
      context,
      exerciseId: ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
      currentName: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
      userId: session.userId ?? widget.plan.userId,
    );
    if (outcome == null || !mounted) return;
    // A merge changes which history Previous values and records come from.
    _c.forgetHistory();
    if (outcome case ExerciseMerged(:final into)) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Merged into ${into.name}')));
    }
  }

  /// Swaps another movement into this workout (see
  /// [WorkoutController.replaceExercise]), then offers the swap to the plan.
  Future<void> _replaceExercise(int exerciseIndex) async {
    final session = _c.currentSession();
    if (session.isCompleted) return;
    final replaced = session.exercises[exerciseIndex];
    String key(Exercise e) => ExerciseCatalog.identity(e.name, e.exerciseId);
    final picked = await pickSingleExercise(
      context,
      title:
          'Replace ${ExerciseCatalog.label(replaced.name, replaced.exerciseId)}',
      unavailableExerciseIds: session.exercises.map(key),
      userId: session.userId,
    );
    if (picked == null || !mounted) return;
    if (!_c.stillHas(exerciseIndex, key(replaced))) return;
    if (_c.hasExercise(picked.exerciseId)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${picked.name} is already in this workout.')),
      );
      return;
    }
    final offer = _c.replaceExercise(
      exerciseIndex,
      replaced: replaced,
      name: picked.name,
      exerciseId: picked.exerciseId,
    );
    if (!await _c.autoSave() || !mounted) return;
    await _offerPlanSwap(offer);
  }

  /// After a swap in the workout, asks whether the plan should have it too.
  ///
  /// The workout, and the weeks that carry it over, already have the swap;
  /// the plan keeps its own lineup unless the user says otherwise here.
  Future<void> _offerPlanSwap(PlanSwapOffer offer) async {
    final offered = _c.planForSwap(offer);
    if (offered == null) return;
    final plans = context.read<WorkoutPlanProvider>();
    final planName = offered.name;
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
            onPersist: () => _c.swapInPlan(offer, plans),
          ),
    );
    if (changed != true || !mounted) return;
    await _c.adoptPlanSwap(offer);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('$planName plan now has ${offer.toName}')),
    );
  }

  void _addExerciseNote(int exerciseIndex) {
    final session = _c.currentSession();
    final exercise = session.exercises[exerciseIndex];

    WorkoutDialogs.showExerciseNoteDialog(
      context,
      currentNote: exercise.note,
      onSave: (note) => _c.setExerciseNote(session, exerciseIndex, note),
    );
  }

  /// Move up or Move down from an exercise's menu. Someone reaching for these
  /// is looking for a way to reorder, so the first time, say that the name
  /// can be held and dragged instead.
  void _moveExercise(int oldIndex, int newIndex) {
    _c.reorderExercises(oldIndex, newIndex);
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
  void _dragExercise(int oldIndex, int newIndex) {
    _c.reorderExercises(oldIndex, newIndex);
    TutorialPreferences.markExerciseReorderLearned().catchError(
      (Object error) =>
          debugPrint('Could not save the reorder tip preference: $error'),
    );
  }

  void _deleteExercise(int exerciseIndex) async {
    final session = _c.currentSession();
    final exercise = session.exercises[exerciseIndex];
    final confirmed = await WorkoutDialogs.showDeleteExerciseDialog(
      context,
      exerciseName: ExerciseCatalog.label(exercise.name, exercise.exerciseId),
      carriesOver: !session.isCompleted && _c.activeSlot,
    );

    if (confirmed && mounted) {
      await _c.removeExerciseAt(session, exerciseIndex);
    }
  }

  Future<void> _prepareEntry() async {
    if (_c.weeks.isEmpty) return;
    try {
      if (!await _c.replayProgress()) return;
      if (!widget.showLogConfirmationOnOpen &&
          (widget.destination?.isActive ?? true)) {
        await _maybeBoundaryPrompt();
      }
    } catch (_) {
      if (mounted) _c.progressFailed();
    }
  }

  Future<void> _createBlock() async {
    final result = await TrainingBlockDialogs.create(
      context,
      onSave: _c.createBlock,
    );
    if (result == null || !mounted) return;
    final first = _c.weeksByBlock[result.id]?.firstOrNull;
    if (first != null) await _c.selectWeek(first.id);
  }

  /// The plus always answers. At a finished block it opens the boundary
  /// choices, going to the finished week first if another one is on screen;
  /// before that it says which log unlocks the next week.
  Future<void> _addWeek(String blockId) async {
    final progress = _c.progress;
    final active = progress == null ? null : _c.weekById[progress.activeWeekId];
    if (progress == null || active == null || !_c.weeks.contains(active.id)) {
      _showWeekMessage('Weeks unlock as you log workouts.');
      return;
    }
    if (progress.state != WorkoutProgressState.awaitingBoundary) {
      _explainLockedWeeks(active);
      return;
    }
    if (active.id != _c.currentWeek) {
      await _c.selectWeek(active.id);
      if (!mounted || active.id != _c.currentWeek) return;
    } else if (!await _c.autoSave() || !mounted) {
      return;
    }
    await _maybeBoundaryPrompt();
  }

  void _explainLockedWeeks(TrainingWeek active) {
    final number = active.number;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(_c.lockedWeeksMessage(active)),
          action:
              active.id == _c.currentWeek
                  ? null
                  : SnackBarAction(
                    label: 'Go to Week $number',
                    textColor: accentColor(context),
                    onPressed: () => _c.selectWeek(active.id),
                  ),
        ),
      );
  }

  Future<void> _editBlock(String blockId) async {
    final block = _c.blocks.where((b) => b.id == blockId).firstOrNull;
    if (block == null) return;
    final splitId = widget.plan.splitId!;
    final lifecycle = TrainingBlockLifecycle.of(
      _c.structure,
      splitId: splitId,
      delete: (block) => _c.deleteBlock(block.id),
    );
    final lifecycleOn = lifecycle.available();
    final blocker = lifecycleOn ? lifecycle.deleteBlocker(block) : null;
    final viewed = _c.weeks.isEmpty ? null : _c.currentWeek;
    final result = await TrainingBlockDialogs.edit(
      context,
      block,
      currentWeekCount: trainingBlockLength(
        block,
        _c.training.weeksByBlock[blockId] ?? const <TrainingWeek>[],
      ),
      minimumWeekCount: lifecycleOn ? lifecycle.minimumWeekCount(block) : null,
      onSave: (name, count) => _c.updateBlock(blockId, name, count),
      onDelete: lifecycleOn ? () => lifecycle.delete(block) : null,
      deleteUnavailableReason:
          blocker == null ? null : TrainingBlockDialogs.blockerMessage(blocker),
    );
    if (!mounted || result is! TrainingBlockDeleted) return;
    _c.forgetViewedWeek(blockId);
    // A workout can view a block other than the one its progress is in. When
    // that block is deleted, return to the workout's active week.
    if (viewed != null && !_c.weeks.contains(viewed)) _c.selectProgress();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('${result.name} deleted')));
  }

  Future<void> _reorderBlocks() => TrainingBlockDialogs.reorder(
    context,
    _c.blocks,
    onSave: _c.reorderBlocks,
  );

  void _showWeekActions(String weekId) {
    final week = _c.weekById[weekId];
    if (week == null) return;
    WorkoutDialogs.showWeekActions(
      context,
      week: week.number,
      blockName: _c.blocks.firstWhere((b) => b.id == week.blockId).name,
      onDelete: () => _deleteWeek(weekId),
    );
  }

  void _showWeekMessage(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  /// Deletes this workout's logs in a week and hides its tab. The week itself
  /// is shared across the split, so other workouts keep theirs.
  Future<void> _deleteWeek(String weekId) async {
    final planId = widget.plan.id;
    if (planId == null || _c.timerAction != null || _c.isNavigating) return;
    // An autosave still in flight would write the week back after the delete.
    final pendingSave = _c.pendingSave;
    if (pendingSave != null) await pendingSave;
    if (!mounted) return;
    final deletion = _c.checkWeekDeletion(planId, weekId);
    if (deletion == null) return;
    if (deletion.blocked case final reason?) {
      _showWeekMessage(reason);
      return;
    }
    if (deletion.needsConfirmation) {
      final confirmed = await WorkoutDialogs.showDeleteWeekDialog(
        context,
        week: deletion.week.number,
        logged: deletion.sessions.any((s) => s.isCompleted),
      );
      if (!confirmed || !mounted) return;
    }
    // Drop the deleted draft's edits so they can't be saved back.
    if (deletion.selected) _c.dropDraftEdits();
    try {
      await _c.removeWeek(planId, weekId);
    } catch (_) {
      if (mounted) _showWeekMessage("Couldn't delete the week. Try again.");
      return;
    }
    if (!mounted) return;
    // A block left with no reached weeks still offers its first week as a
    // browsing entry, so the deleted tab can survive the reload. Follow
    // progress instead of leaving the deleted week on screen.
    if (deletion.selected) _c.selectProgress();
    await _c.settleRemovedWeek(deletion);
  }

  Future<void> _continueCompleted() async {
    final session = _c.currentSession();
    final revision = _c.progress?.revision;
    if (revision == null) return;
    final confirmed = await WorkoutConfirmDialogs.continueCompleted(context);
    if (!confirmed || !mounted) return;
    try {
      await _c.continueCompleted(session, revision);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Training progress changed. Open the workout again.'),
          ),
        );
      }
    }
  }

  Future<void> _maybeBoundaryPrompt() async {
    if (!mounted ||
        _c.weeks.isEmpty ||
        _boundaryShowing ||
        _c.progress?.state != WorkoutProgressState.awaitingBoundary ||
        _c.progress?.activeWeekId != _c.currentWeek) {
      return;
    }
    _boundaryShowing = true;
    final revision = _c.progress!.revision;
    var saving = false;
    String? error;
    try {
      await showAppSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder:
            (sheet) => StatefulBuilder(
              builder:
                  (sheet, setSheetState) => ListenableBuilder(
                    listenable: _c.training,
                    builder: (sheet, _) {
                      final current = _c.progress;
                      final source =
                          current == null
                              ? null
                              : _c.weekById[current.activeWeekId];
                      final supplied =
                          source == null
                              ? <TrainingWeek>[]
                              : (_c.training.weeksByBlock[source.blockId] ??
                                      <TrainingWeek>[])
                                  .where(
                                    (w) =>
                                        w.number == source.number + 1 &&
                                        w.number <=
                                            (_c
                                                    .training
                                                    .blockById[source.blockId]
                                                    ?.plannedWeekCount ??
                                                w.number),
                                  )
                                  .toList();
                      final planned =
                          source != null &&
                          supplied.isEmpty &&
                          (_c
                                      .training
                                      .blockById[source.blockId]
                                      ?.plannedWeekCount ??
                                  0) >
                              source.number;
                      final blockIndex =
                          source == null
                              ? -1
                              : _c.blocks.indexWhere(
                                (b) => b.id == source.blockId,
                              );
                      final nextBlock =
                          blockIndex >= 0 && blockIndex + 1 < _c.blocks.length
                              ? _c.blocks[blockIndex + 1]
                              : null;
                      final nextWeek =
                          nextBlock == null
                              ? null
                              : _c.weeksByBlock[nextBlock.id]?.firstOrNull;
                      final stale =
                          current?.revision != revision ||
                          current?.state !=
                              WorkoutProgressState.awaitingBoundary;
                      Future<void> choose(
                        Future<void> Function() action,
                      ) async {
                        if (saving) return;
                        setSheetState(() {
                          saving = true;
                          error = null;
                        });
                        try {
                          await action();
                          if (sheet.mounted) Navigator.pop(sheet);
                          _c.boundaryChosen();
                        } catch (_) {
                          _c.boundaryFailed();
                          if (sheet.mounted) {
                            setSheetState(
                              () =>
                                  error =
                                      'Training choices changed or could not be saved. Try again.',
                            );
                          }
                        } finally {
                          if (sheet.mounted) {
                            setSheetState(() => saving = false);
                          }
                        }
                      }

                      final blockName =
                          source == null
                              ? null
                              : _c.training.blockById[source.blockId]?.name;
                      Future<void> createBlock() async {
                        final block = await TrainingBlockDialogs.create(
                          sheet,
                          onSave:
                              (name, count) => _c.progression.createBoundary(
                                planId: widget.plan.id!,
                                expectedRevision: revision,
                                name: name,
                                weekCount: count,
                              ),
                        );
                        if (block != null && sheet.mounted) {
                          Navigator.pop(sheet);
                          _c.boundaryChosen();
                        }
                      }

                      return PopScope(
                        canPop: !saving,
                        child: SafeArea(
                          child: TrainingBoundarySheet(
                            message:
                                source == null || blockName == null
                                    ? 'Choose where ${widget.plan.name} '
                                        'goes next.'
                                    : 'You finished Week ${source.number} of '
                                        '$blockName. Choose where '
                                        '${widget.plan.name} goes next.',
                            staleMessage:
                                stale
                                    ? 'Training progress changed. Close and '
                                        'open the workout again.'
                                    : null,
                            saving: saving,
                            error: error,
                            onDismiss: () => Navigator.pop(sheet),
                            options: [
                              if (supplied.isNotEmpty)
                                TrainingBoundaryOption(
                                  icon: LucideIcons.arrowRight,
                                  title:
                                      'Continue to Week ${supplied.first.number}',
                                  detail:
                                      'Week ${supplied.first.number} is ready'
                                      '${blockName == null ? '' : ' in $blockName'}.',
                                  onTap:
                                      () => choose(
                                        () => _c.progression.chooseBoundary(
                                          planId: widget.plan.id!,
                                          expectedRevision: revision,
                                          destinationWeekId: supplied.first.id,
                                        ),
                                      ),
                                )
                              else
                                TrainingBoundaryOption(
                                  icon:
                                      planned
                                          ? LucideIcons.arrowRight
                                          : LucideIcons.plus,
                                  // The block was made longer after this
                                  // workout reached its end: the next week is
                                  // already planned, just not allocated yet.
                                  title:
                                      planned
                                          ? 'Continue to Week '
                                              '${source.number + 1}'
                                          : 'Add week',
                                  detail:
                                      source == null || blockName == null
                                          ? 'Keep going in this block.'
                                          : 'Keep going in $blockName with '
                                              'Week ${source.number + 1}.',
                                  onTap:
                                      () => choose(
                                        () => _c.progression.extendBoundary(
                                          planId: widget.plan.id!,
                                          expectedRevision: revision,
                                        ),
                                      ),
                                ),
                              if (supplied.isEmpty && nextWeek != null)
                                TrainingBoundaryOption(
                                  icon: LucideIcons.chevronsRight,
                                  title: 'Move to ${nextBlock!.name}',
                                  detail:
                                      'Start Week ${nextWeek.number} of '
                                      '${nextBlock.name}.',
                                  onTap:
                                      () => choose(
                                        () => _c.progression.chooseBoundary(
                                          planId: widget.plan.id!,
                                          expectedRevision: revision,
                                          destinationWeekId: nextWeek.id,
                                        ),
                                      ),
                                ),
                              if (supplied.isEmpty && nextWeek == null)
                                TrainingBoundaryOption(
                                  icon: LucideIcons.layersPlus,
                                  title: 'Create block',
                                  detail:
                                      blockName == null
                                          ? 'Start a new phase of training.'
                                          : 'Start a new block after '
                                              '$blockName.',
                                  onTap: createBlock,
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
            ),
      );
    } finally {
      _boundaryShowing = false;
    }
  }

  /// Corrects when a logged workout started and how long it took. Sets and
  /// exercises are edited in place like a draft's.
  Future<void> _editWorkoutTime() async {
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
  Future<void> _deleteLoggedWorkout() async {
    if (_c.timerAction != null || _c.isNavigating || _c.isSaving) return;
    SetEntryTable.closeKeypad();
    final session = _c.currentSession();
    final id = session.id;
    if (!session.isCompleted || id == null) return;
    final deleted = await WorkoutDialogs.showDeleteLoggedWorkoutDialog(
      context,
      planName: session.planName,
      date: session.date,
      delete: () => _c.deleteLog(id),
    );
    if (!deleted || !mounted) return;
    // Edits that never saved belong to the deleted log.
    _c.leaveDeletedLog();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    navigationStateChanged();
    if (_c.weeks.isEmpty) {
      return Scaffold(
        appBar: AppHeader(
          title: Text(widget.plan.name),
          leading: AppBackButton(onPressed: () => Navigator.pop(context)),
        ),
        body: const Center(child: Text('This workout is no longer available.')),
      );
    }
    final session = _c.currentSession();
    if (_c.saveError != null) _shownSaveError = _c.saveError;
    final liveRecords = _c.recordMarks(session);
    final accent = accentColor(context);

    final planProvider = context.watch<WorkoutPlanProvider>();
    final plans = planProvider.plans;
    final currentPlanIndex = _currentPlanIndex(plans);
    final activePlan =
        currentPlanIndex >= 0 ? plans[currentPlanIndex] : widget.plan;
    final ValueChanged<double>? onNextPlan =
        currentPlanIndex >= 0 && currentPlanIndex < plans.length - 1
            ? (velocity) => _switchPlan(
              plans[currentPlanIndex + 1],
              currentPlanIndex + 1,
              velocity,
            )
            : null;
    final ValueChanged<double>? onPreviousPlan =
        currentPlanIndex > 0
            ? (velocity) => _switchPlan(
              plans[currentPlanIndex - 1],
              currentPlanIndex - 1,
              velocity,
            )
            : null;
    // Arriving by a plan switch, this page lets the workout it replaces show
    // through its body until it has landed, so the leaving log is seen going
    // as this one comes in over it. The header and the bars are opaque.
    final arrival = PlanSwitchArrival.maybeOf(context);
    final arriving = arrival?.arriving ?? false;
    // Everything in the body that belongs to this plan's workout moves as
    // one page: the notices and the log.
    Widget page(Widget child) => PlanLogTransition(
      motion: _log,
      arrival: arriving ? arrival!.animation : kAlwaysCompleteAnimation,
      arrivingFrom:
          arriving
              ? arrival!.direction *
                  AppMotion.swipeShift(MediaQuery.sizeOf(context).width)
              : 0,
      leaving: _leaving,
      child: child,
    );
    final planColor = planColorOf(activePlan.planColor, context);
    final timerBase = Theme.of(context).textTheme.bodySmall!;
    final timerStyle = AppTypography.figures(
      fontSize: timerBase.fontSize,
      fontWeight: FontWeight.w600,
      height: timerBase.height,
    );
    final titleStyle = Theme.of(context).textTheme.headlineSmall!;
    final textScaler = MediaQuery.textScalerOf(context);
    // Give the two-line title breathing room without returning to the tall
    // header. Grow with accessibility text while keeping the same padding.
    final toolbarHeight = (textScaler.scale(titleStyle.fontSize!) *
                (titleStyle.height ?? 1) +
            textScaler.scale(timerStyle.fontSize!) * (timerStyle.height ?? 1) +
            AppSpacing.xs +
            AppSpacing.sm * 2)
        .clamp(kToolbarHeight + AppSpacing.sm, double.infinity);

    return PopScope(
      // A logged workout can be edited too, so unsaved edits (a failed
      // autosave, an entry still open) leave through the save flow.
      canPop:
          session.isCompleted &&
          !_c.hasUnsavedChanges &&
          !_c.isNavigating &&
          !_c.isSaving &&
          _c.timerAction == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) _handleBack();
      },
      child: AbsorbPointer(
        absorbing: _c.isNavigating || _c.timerAction != null,
        child: Scaffold(
          backgroundColor:
              arriving ? Colors.transparent : backgroundColor(context),
          appBar: AppHeader(
            toolbarHeight: toolbarHeight,
            titleSpacing: AppSpacing.sm,
            leading: AppBackButton(
              onPressed: _handleBack,
              enabled:
                  !_c.isSaving && _c.timerAction == null && !_c.isNavigating,
            ),
            title: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // A swipe here moves the log too; the title holds still and
                // changes in place when the plan does.
                PlanSwipeRegion(
                  onNextPlan: onNextPlan,
                  onPreviousPlan: onPreviousPlan,
                  onDragProgress: _updatePlanSwipe,
                  onDragCancel: _settlePlanSwipe,
                  child: WorkoutPlanTitle(
                    plan: activePlan,
                    color: planColor,
                    heroTag:
                        activePlan.id == widget.plan.id ? widget.heroTag : null,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                WorkoutSessionMeta(
                  label: _c.contextLabel,
                  session: session,
                  now: _c.now,
                  timerStyle: timerStyle,
                ),
              ],
            ),
            actions: [
              if (!session.isCompleted) ...[
                WorkoutTimerButton(
                  running: session.isTimerRunning,
                  // Once the clock has run, the header drops to icons so the
                  // clock, Finish and the title can share one row; large text
                  // on a narrow phone needs the room before that.
                  compact:
                      session.hasStarted ||
                      (MediaQuery.sizeOf(context).width < 400 &&
                          textScaler.scale(1) > 1.5),
                  onPressed:
                      _c.isSaving ||
                              _c.timerAction != null ||
                              !_c.canUseTimer(session)
                          ? null
                          : _c.toggleTimer,
                ),
                // Nothing to finish before Start, so Finish waits for it.
                if (session.hasStarted)
                  FinishWorkoutButton(
                    // Large text on a narrow phone needs the label's room
                    // for the title, so Finish falls back to its icon.
                    compact:
                        MediaQuery.sizeOf(context).width < 400 &&
                        textScaler.scale(1) > 1.3,
                    onPressed:
                        !_c.isSaving &&
                                _c.timerAction == null &&
                                _c.canUseTimer(session)
                            ? _stopWorkout
                            : null,
                  )
                else
                  const SizedBox(width: AppSpacing.xs),
              ],
              WorkoutActionsMenu(
                logged: session.isCompleted,
                canDelete: session.id != null,
                onDiscard: _discardCurrentWorkout,
                onEditTime: _editWorkoutTime,
                onDelete: _deleteLoggedWorkout,
              ),
            ],
            bottom:
                plans.isEmpty
                    ? null
                    : WorkoutPlanTabs(
                      accent: accent,
                      plans: plans,
                      selectedIndex: currentPlanIndex,
                      controller: _planTabs,
                      previousIndex: arriving ? arrival!.fromIndex : null,
                      onSelect: _switchPlan,
                    ),
          ),
          bottomNavigationBar: _buildWeekNavBar(accent),
          body: Column(
            children: [
              if (_c.progressError)
                page(
                  TrainingProgressNotice(
                    icon: LucideIcons.circleAlert,
                    isError: true,
                    message: "Progress didn't load.",
                    actionLabel: 'Try again',
                    onAction: _prepareEntry,
                  ),
                ),
              if (!_c.progressError &&
                  session.isCompleted &&
                  _c.progress?.activeWeekId == _c.currentWeek)
                page(
                  _c.progress?.state == WorkoutProgressState.awaitingBoundary
                      ? TrainingProgressNotice(
                        icon: LucideIcons.flagTriangleRight,
                        message: 'Block complete.',
                        actionLabel: 'Choose next week',
                        onAction: _maybeBoundaryPrompt,
                      )
                      : TrainingProgressNotice(
                        icon: LucideIcons.circleCheck,
                        message: 'Workout logged.',
                        actionLabel: 'Continue',
                        onAction: _continueCompleted,
                      ),
                ),

              WorkoutProgressLine(
                label:
                    _c.isSaving ||
                            (_c.timerAction != null && !_c.confirmingFinish)
                        ? _c.timerAction ?? 'Saving workout'
                        : null,
                hidden: _handedOver,
              ),
              WorkoutSaveErrorLine(
                open: _c.saveError != null,
                message: _shownSaveError ?? '',
                onRetry: _c.isSaving ? null : _c.autoSave,
                hidden: _handedOver,
              ),
              Expanded(
                child: ExerciseReorderScope(
                  items: WorkoutExerciseList.reorderItems(session.exercises),
                  onReorder: _dragExercise,
                  child: PlanSwipeRegion(
                    onNextPlan: onNextPlan,
                    onPreviousPlan: onPreviousPlan,
                    onDragProgress: _updatePlanSwipe,
                    onDragCancel: _settlePlanSwipe,
                    child: page(
                      WorkoutExerciseList(
                        session: session,
                        weekId: _c.currentWeek,
                        accent: accent,
                        recordSetIndexes: liveRecords,
                        previousSetsFor: _c.previousFor,
                        onAddExercise: _addEmptyExercise,
                        onMove: _moveExercise,
                        onSetChanged: _c.changeSetValues,
                        onSetRpeChanged: _c.changeSetRpe,
                        onEntryFinished: () {
                          if (!mounted) return;
                          _c.celebrateNewRecords();
                          _c.autoSave();
                        },
                        onAddSet: _c.addSet,
                        onDeleteSet: _c.deleteSet,
                        onAddNote: _addExerciseNote,
                        onRename: _showExerciseRenameDialog,
                        onReplace:
                            session.isCompleted ? null : _replaceExercise,
                        onDeleteExercise: _deleteExercise,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Fixed block and Add week controls frame the scrolling week tabs.
  Widget _buildWeekNavBar(Color accent) => SafeArea(
    top: false,
    child: TrainingBlockStrip(
      blocks: _c.blocks,
      weeksByBlock: _c.weeksByBlock,
      selectedWeekId: _c.currentWeek,
      enabled: !_c.isSaving && !_c.isNavigating && _c.timerAction == null,
      canAddWeek: _c.canAddWeek,
      activeWeekId: _c.progress?.activeWeekId,
      onSelectWeek: _c.selectWeek,
      onSelectBlock: _c.selectBlock,
      onEditBlock: _editBlock,
      onReorderBlocks: _reorderBlocks,
      onAddWeek: _addWeek,
      onDeleteWeek: widget.plan.id == null ? null : _showWeekActions,
      onCreateBlock: _createBlock,
    ),
  );
}
