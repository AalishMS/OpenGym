import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../navigation/workout_destination.dart';
import '../repositories/training_block_repository.dart';
import '../services/exercise_catalog.dart';
import '../services/hive_service.dart';
import '../services/live_record_tracker.dart';
import '../services/running_timer_conflicts.dart';
import '../services/sync_service.dart';
import '../services/workout_completion_service.dart';
import '../services/workout_progression_service.dart';
import '../services/workout_session_edits.dart';
import '../services/workout_session_initializer.dart';
import '../services/workout_timer_notification_service.dart';
import '../utils/haptics.dart';
import '../utils/set_history.dart';
import 'training_block_provider.dart';
import 'workout_plan_provider.dart';
import 'workout_session_provider.dart';

part 'workout_controller_timer.dart';
part 'workout_controller_training.dart';

/// The state behind one open workout: the plan's training weeks and the one
/// on screen, the workout in each week visited, its autosave, the session
/// clock, and the writes that change them. The workout screen reads it and
/// sends it intents; anything that needs the user (a question, a message)
/// comes back through [showMessage] and [confirmPauseOther].
///
/// The selected week's workout is a draft held here and saved through
/// [autoSave]. Structure and session changes from elsewhere (sync, another
/// screen) are applied only while there are no unsaved edits and no save or
/// timer action is in flight, so they never overwrite what is being typed.
class WorkoutController extends ChangeNotifier {
  /// The plan the screen was opened on.
  WorkoutPlan plan;
  WorkoutDestination? destination;

  final WorkoutSessionProvider Function() _sessions;

  /// Shows a short message to the user.
  final void Function(String message) showMessage;

  /// Asks whether to pause [conflict], another workout whose timer is still
  /// saved as running, and start this one.
  final Future<bool> Function(WorkoutSession conflict) confirmPauseOther;

  late final TrainingBlockProvider training;
  late final bool _ownsTraining;
  late final TrainingBlockRepository structure;
  late final WorkoutProgressionService progression;
  late final RunningTimerConflicts _timerConflicts;
  late final LiveRecordTracker _records;

  WorkoutController({
    required this.plan,
    this.destination,
    TrainingBlockProvider? provided,
    required WorkoutSessionProvider Function() sessions,
    required this.showMessage,
    required this.confirmPauseOther,
  }) : _sessions = sessions {
    _ownsTraining = provided == null || provided.splitId != plan.splitId;
    training =
        !_ownsTraining
            ? provided!
            : TrainingBlockProvider(
              splitIdProvider: () => plan.splitId,
              ownerId: () => plan.userId,
            );
    structure = TrainingBlockRepository(ownerId: () => plan.userId);
    progression = WorkoutProgressionService(
      ownerId: () => plan.userId,
      writeSession: (session) => _sessions().upsertSession(session),
    );
    _timerConflicts = RunningTimerConflicts(
      writeSession: (session) => _sessions().upsertSession(session),
    );
    _records = LiveRecordTracker(splitId: () => plan.splitId);
    _loadStructure(initial: true);
    training.addListener(_onTrainingChanged);
  }

  bool _disposed = false;

  List<String> _weeks = [];
  Map<String, TrainingWeek> _weekById = {};
  List<TrainingBlock> _blocks = [];
  Map<String, List<TrainingWeek>> _weeksByBlock = {};
  final Map<String, String> _viewedWeekByBlock = {};
  int _currentWeekIndex = 0;
  final Map<String, WorkoutSession> _weekSessions = {};
  List<WorkoutSession> _previousRows = [];
  final Map<String, List<gym.Set>> _previousSets = {};

  bool _hasUnsavedChanges = false;
  int _draftRevision = 0;
  Future<bool>? _saveFuture;

  final ValueNotifier<DateTime> _now = ValueNotifier(DateTime.now());
  Timer? _ticker;

  /// True when replaying training progress on entry failed.
  bool progressError = false;

  /// True while a save runs.
  bool isSaving = false;

  /// The last save's error, until a save succeeds.
  String? saveError;

  /// True from a navigation's save until it lands, or until the screen
  /// leaves.
  bool isNavigating = false;

  /// What a timer, logging or structure action in flight is doing, for the
  /// progress line; null when none is.
  String? timerAction;

  /// True while Finish's question is open, which needs no progress line.
  bool confirmingFinish = false;

  /// The plan's training weeks, in block order.
  List<String> get weeks => _weeks;
  Map<String, TrainingWeek> get weekById => _weekById;
  List<TrainingBlock> get blocks => _blocks;
  Map<String, List<TrainingWeek>> get weeksByBlock => _weeksByBlock;

  /// Ticks once a second while the session clock runs.
  ValueListenable<DateTime> get now => _now;
  bool get hasUnsavedChanges => _hasUnsavedChanges;

  /// The save in flight, if any.
  Future<bool>? get pendingSave => _saveFuture;

  /// Whether a save, a navigation or a timer action is in flight.
  bool get busy => isSaving || isNavigating || timerAction != null;

  String get currentWeek => _weeks[_currentWeekIndex];
  TrainingWeek get selectedWeek => _weekById[currentWeek]!;
  WorkoutProgress? get progress => training.progressByPlan[plan.id];
  bool get activeSlot =>
      progress?.activeWeekId == currentWeek &&
      progress?.state == WorkoutProgressState.ready;
  String get contextLabel =>
      '${_blocks.firstWhere((b) => b.id == selectedWeek.blockId).name} · Week ${selectedWeek.number}';
  bool canUseTimer(WorkoutSession session) =>
      activeSlot ||
      (destination?.sessionId == session.id &&
          session.id != null &&
          session.hasStarted);

  /// Add week is the next step from any week once the block is finished: the
  /// plus goes to the finished week before offering the choices.
  bool get canAddWeek =>
      progress?.state == WorkoutProgressState.awaitingBoundary;

  /// The plan as saved now. A sync from another device can rewrite the saved
  /// plan while this screen is open, so a week opened afterwards must not be
  /// built from the copy this screen was pushed with.
  WorkoutPlan get livePlan => savedPlan ?? plan;

  /// The plan in storage, or null once it has been deleted or has left this
  /// split. Anything that writes the plan must start from this and never
  /// from [livePlan]'s fallback, which would save the copy this screen was
  /// pushed with over a deletion.
  WorkoutPlan? get savedPlan {
    final id = plan.id;
    final saved = id == null ? null : HiveService.getPlanById(id);
    return saved != null &&
            saved.deletedAt == null &&
            saved.splitId == plan.splitId
        ? saved
        : null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _ticker?.cancel();
    _now.dispose();
    training.removeListener(_onTrainingChanged);
    if (_ownsTraining) training.dispose();
    super.dispose();
  }

  // Structure and the week on screen.

  /// Reloads training when the saved sessions change, unless that would
  /// overwrite edits in progress.
  void reloadFromSessions() {
    if (_disposed || _hasUnsavedChanges || isSaving || timerAction != null) {
      return;
    }
    training.reload();
  }

  void _onTrainingChanged() {
    if (_disposed || _hasUnsavedChanges || isSaving || timerAction != null) {
      return;
    }
    _loadStructure();
    _notify();
  }

  void _loadStructure({bool initial = false}) {
    final selected = _weeks.isEmpty ? null : currentWeek;
    _blocks = training.blocks;
    _weekById = training.weekById;
    _weeksByBlock = training.weeksByBlockForPlan(plan.id ?? '');
    _weeks = [
      for (final block in _blocks)
        for (final week in _weeksByBlock[block.id] ?? <TrainingWeek>[]) week.id,
    ];
    if (_weeks.isEmpty) return;
    if (!_hasUnsavedChanges) {
      _weekSessions.removeWhere(
        (_, session) =>
            session.id != null &&
            HiveService.getSessionById(session.id!) == null,
      );
    }
    final intent = destination;
    final exact =
        intent?.sessionId == null
            ? null
            : HiveService.getSessionById(intent!.sessionId!);
    final requested =
        initial ? exact?.trainingWeekId ?? intent?.weekId : selected;
    final target =
        requested != null && _weeks.contains(requested)
            ? requested
            : training.progressByPlan[plan.id]?.activeWeekId;
    _currentWeekIndex =
        target != null && _weeks.contains(target) ? _weeks.indexOf(target) : 0;
    if (initial &&
        exact != null &&
        exact.deletedAt == null &&
        exact.trainingWeekId == currentWeek) {
      _weekSessions[currentWeek] = exact;
    }
    _loadSessionForCurrentWeek();
  }

  void _loadSessionForCurrentWeek() {
    if (_weeks.isEmpty) return;
    _viewedWeekByBlock[selectedWeek.blockId] = currentWeek;
    final saved = savedSessionForWeek(currentWeek);
    if (saved != null) {
      _weekSessions[currentWeek] = saved;
      _syncTicker(saved);
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
    _previousRows =
        plan.id == null
            ? []
            : training.previous(
              plan.id!,
              currentWeek,
              excludingSessionId: saved?.id,
            );
    _previousSets.clear();
    _records.reset();
  }

  /// The saved workout for [week], newest copy first.
  WorkoutSession? savedSessionForWeek(String week) {
    final selected = _weekSessions[week];
    if (selected != null) {
      final latest =
          selected.id == null ? null : HiveService.getSessionById(selected.id!);
      return latest ?? selected;
    }
    if (plan.id == null) return null;
    return training.destination(plan.id!, week);
  }

  /// The sets logged for a movement in this plan's earlier workouts.
  List<gym.Set> previousFor(String name) => _previousSets.putIfAbsent(
    name.trim().toLowerCase(),
    () => exerciseSetsFromOrderedHistory(_previousRows, name),
  );

  void _syncTicker(WorkoutSession session) {
    if (session.isTimerRunning) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_disposed) _now.value = DateTime.now();
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  /// Shows [weekId], after saving the week on screen.
  Future<void> selectWeek(String weekId) async {
    await saveBeforeNavigation(() {
      training.reload();
      if (!_weeks.contains(weekId)) return;
      _currentWeekIndex = _weeks.indexOf(weekId);
      _notify();
      _loadSessionForCurrentWeek();
    });
  }

  /// Shows the week last viewed in [blockId], or its first.
  Future<void> selectBlock(String blockId) async {
    final weeks = _weeksByBlock[blockId] ?? <TrainingWeek>[];
    if (weeks.isEmpty) return;
    final remembered = _viewedWeekByBlock[blockId];
    final target =
        weeks.where((week) => week.id == remembered).firstOrNull ?? weeks.first;
    await selectWeek(target.id);
  }

  /// Returns to the workout's active week, after its progress changed.
  void selectProgress() {
    if (_disposed) return;
    training.reload();
    _loadStructure();
    final active = progress?.activeWeekId;
    if (active != null && _weeks.contains(active)) {
      _currentWeekIndex = _weeks.indexOf(active);
      _loadSessionForCurrentWeek();
    }
    _notify();
  }

  /// Replays training progress on entry and reloads the structure. Throws
  /// when the replay fails; returns false once the screen has gone.
  Future<bool> replayProgress() async {
    await progression.replay();
    if (_disposed) return false;
    training.reload();
    _loadStructure(initial: true);
    progressError = false;
    _notify();
    return true;
  }

  void progressFailed() {
    progressError = true;
    _notify();
  }

  // The draft and its autosave.

  /// The selected week's workout, built the first time it is read.
  WorkoutSession currentSession() {
    if (_weekSessions[currentWeek] case final session?) return session;
    final session = _initializeSession(
      existingSession: savedSessionForWeek(currentWeek),
    );
    _weekSessions[currentWeek] = session;
    return session;
  }

  /// Builds the selected week's workout, or returns [existingSession] when it
  /// is saved. A week with no saved data carries over the exercises of this
  /// plan's last logged workout, with the plan's edits since applied, and
  /// starts from the previous week's logged sets. Saved drafts and logs are
  /// never changed.
  WorkoutSession _initializeSession({WorkoutSession? existingSession}) {
    final planId = plan.id;
    return WorkoutSessionInitializer.initialize(
      plan: livePlan,
      week: selectedWeek,
      existingSession: existingSession,
      previousSession:
          planId == null ? null : training.source(planId, currentWeek),
      lastSession:
          planId == null
              ? null
              : training.previous(planId, currentWeek).firstOrNull,
    );
  }

  /// Replaces the selected week's workout with an edited copy, unsaved.
  void updateSession(WorkoutSession session) {
    if (currentSession().deletedAt != null) return;
    _weekSessions[currentWeek] = session;
    _hasUnsavedChanges = true;
    _draftRevision++;
    _notify();
  }

  /// Saves the selected week's workout. Concurrent calls share one save,
  /// which keeps writing until no edit is left unsaved.
  Future<bool> autoSave() =>
      _saveFuture ??= _persistDraft().whenComplete(() => _saveFuture = null);

  Future<bool> _persistDraft() async {
    final provider = _sessions();
    isSaving = true;
    saveError = null;
    _notify();
    try {
      while (!_disposed) {
        var session = currentSession();
        if (!_hasUnsavedChanges) return true;
        final saved =
            session.id == null ? null : HiveService.getSessionById(session.id!);
        if (saved != null &&
            (saved.deletedAt != null ||
                (saved.isCompleted && !session.isCompleted))) {
          // A synced deletion/completion must also survive Back's autosave.
          // Edits to a log that is already completed here save normally.
          _weekSessions[currentWeek] = saved;
          _hasUnsavedChanges = false;
          return true;
        }
        if (!_hasUnsavedChanges && saved == null) return true;
        final hasSets = session.exercises.any((e) => e.sets.isNotEmpty);
        if (!hasSets && !_hasUnsavedChanges) return true;
        final revision = _draftRevision;
        final week = currentWeek;
        // Keep the identity assigned by the first write for subsequent edits.
        session = session.copyWith(
          planId: plan.id,
          // A log keeps the name it was recorded under if the plan is renamed.
          planName: session.isCompleted ? session.planName : plan.name,
          weekNumber: _weekById[week]!.number,
          trainingWeekId: week,
          splitId: plan.splitId,
        );
        _weekSessions[week] = session;
        await provider.upsertSession(session);
        if (revision == _draftRevision) {
          _hasUnsavedChanges = false;
          // A structural reload may have been deferred while this edit was
          // unsaved. Rebuild from the canonical row after persisting its values.
          if (!identical(_weekById, training.weekById)) {
            _loadStructure();
          }
          return true;
        }
        // Edits made during that write must be flushed before navigation.
      }
    } catch (exception) {
      debugPrint('Failed to save workout draft: $exception');
      _hasUnsavedChanges = true;
      if (!_disposed) {
        saveError = 'Could not save the workout. Your edits are still here.';
        _notify();
        showMessage(
          'Could not save the workout. Your edits are still here. Try again.',
        );
      }
    } finally {
      if (!_disposed) {
        isSaving = false;
        _notify();
      }
    }
    return false;
  }

  /// Saves, then runs [navigate] if the save worked. Navigation stays locked
  /// until then, and afterwards when it [leavesScreen].
  Future<void> saveBeforeNavigation(
    VoidCallback navigate, {
    bool leavesScreen = false,
  }) async {
    if (isNavigating || timerAction != null || _disposed) return;
    isNavigating = true;
    _notify();
    final saved = await autoSave();
    if (_disposed) return;
    if (saved) navigate();
    if (!saved || !leavesScreen) {
      isNavigating = false;
      _notify();
    }
  }

  /// Drops the selected week's unsaved edits, which belong to something
  /// being deleted, so they can't be saved back.
  void dropDraftEdits() {
    _hasUnsavedChanges = false;
    _draftRevision++;
    saveError = null;
    _notify();
  }

  // Edits to the workout.

  /// The workout's records as entered, by exercise index: the set indexes
  /// that would be heaviest-weight records. The records it is first shown
  /// with are noted, so only new ones are celebrated.
  Map<int, Set<int>> recordMarks(WorkoutSession session) {
    _records.noteShown(session);
    return _records.marksFor(session);
  }

  /// Runs when a value entry closes: a set that has just become a record
  /// gets the record haptic along with its PR mark.
  void celebrateNewRecords() {
    if (_records.celebrate(currentSession())) Haptics.celebrate();
  }

  /// Forgets cached history after a movement was renamed or merged, which
  /// changes where Previous values and records come from.
  void forgetHistory() {
    _previousSets.clear();
    _records.reset();
    _notify();
  }

  void addExercise(String name, String exerciseId) {
    final edited = WorkoutSessionEdits.addExercise(
      currentSession(),
      name,
      exerciseId,
    );
    if (edited == null) return;
    updateSession(edited);
    autoSave();
  }

  void removeExercise(String exerciseId) {
    updateSession(
      WorkoutSessionEdits.removeExercise(currentSession(), exerciseId),
    );
    autoSave();
  }

  /// Removes the exercise at [index] from [from], the workout as it was
  /// when the user asked.
  Future<void> removeExerciseAt(WorkoutSession from, int index) async {
    updateSession(WorkoutSessionEdits.removeExerciseAt(from, index));
    await autoSave();
  }

  /// Sets the note of the exercise at [index] in [from], the workout as it
  /// was when the note was opened.
  void setExerciseNote(WorkoutSession from, int index, String? note) {
    updateSession(WorkoutSessionEdits.withNote(from, index, note));
    autoSave();
  }

  /// Whether the exercise at [index] is still movement [exerciseId] in a
  /// workout that can change.
  bool stillHas(int index, String exerciseId) =>
      WorkoutSessionEdits.stillHas(currentSession(), index, exerciseId);

  /// Whether the workout already has movement [exerciseId].
  bool hasExercise(String exerciseId) =>
      WorkoutSessionEdits.has(currentSession(), exerciseId);

  /// Swaps another movement into this workout, keeping the set count (see
  /// [WorkoutSessionEdits.replace]). Like any lineup change, the next week
  /// carries the swap over. The plan keeps its own lineup unless the user
  /// also changes it (see [swapInPlan]). The new movement's sets come from
  /// its latest logged sets in this split.
  PlanSwapOffer replaceExercise(
    int index, {
    required Exercise replaced,
    required String name,
    required String exerciseId,
  }) {
    final current = currentSession();
    final history = previousExerciseSets(
      HiveService.getCompletedSessions(splitId: plan.splitId),
      // A catalog ID resolves exactly like a stored occurrence identity.
      exerciseId,
      splitId: plan.splitId,
      excludingSessionId: current.id,
    );
    final (:session, :offer) = WorkoutSessionEdits.replace(
      current,
      index,
      replaced: replaced,
      name: name,
      exerciseId: exerciseId,
      history: history,
    );
    updateSession(session);
    return offer;
  }

  /// The saved plan, when [offer] can be made in it. Nothing is offered when
  /// the plan has no such exercise to swap (it was added in a workout) or
  /// already lists the replacement.
  WorkoutPlan? planForSwap(PlanSwapOffer offer) {
    final offered = savedPlan;
    return offered != null && offer.appliesTo(offered) ? offered : null;
  }

  /// Makes [offer] in the saved plan. Read and written under the sync gate: a
  /// sync may have changed or deleted the plan while the question was open,
  /// and one landing between the check and the write would be undone.
  Future<void> swapInPlan(PlanSwapOffer offer, WorkoutPlanProvider plans) =>
      SyncService.instance.runExclusiveLocalMutation(() async {
        final saved = savedPlan;
        if (saved == null || !offer.appliesTo(saved)) {
          throw StateError('The plan changed.');
        }
        await plans.updatePlan(offer.applyTo(saved));
      });

  /// Records that this workout has seen the plan's swap, which keeps the
  /// next week from reading the replacement as an exercise the plan gained
  /// since.
  Future<void> adoptPlanSwap(PlanSwapOffer offer) async {
    final session = currentSession();
    final lineup = offer.lineupIn(session);
    if (!session.isCompleted &&
        lineup != null &&
        !listEquals(lineup, session.planExerciseIds)) {
      updateSession(session.copyWith(planExerciseIds: lineup));
      await autoSave();
    }
  }

  void addSet(int exerciseIndex) {
    final session = currentSession();
    final exercise = session.exercises[exerciseIndex];
    updateSession(
      WorkoutSessionEdits.addSet(
        session,
        exerciseIndex,
        lastLogged:
            () =>
                previousFor(
                  ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
                ).lastOrNull,
      ),
    );
    autoSave();
  }

  void deleteSet(int exerciseIndex, int setIndex) {
    updateSession(
      WorkoutSessionEdits.deleteSet(currentSession(), exerciseIndex, setIndex),
    );
    autoSave();
  }

  void changeSetValues(
    int exerciseIndex,
    int setIndex,
    double weight,
    int reps,
  ) {
    updateSession(
      WorkoutSessionEdits.withSetValues(
        currentSession(),
        exerciseIndex,
        setIndex,
        weight,
        reps,
      ),
    );
    // Persist once entry closes so PR dialogs never interrupt typing.
  }

  void changeSetRpe(int exerciseIndex, int setIndex, int? rpe) {
    updateSession(
      WorkoutSessionEdits.withSetRpe(
        currentSession(),
        exerciseIndex,
        setIndex,
        rpe,
      ),
    );
    // Persist once entry closes, matching weight and rep edits.
  }

  void reorderExercises(int oldIndex, int newIndex) {
    final reordered = WorkoutSessionEdits.reorder(
      currentSession(),
      oldIndex,
      newIndex,
    );
    if (reordered == null) return;
    updateSession(reordered);
    autoSave();
  }

  /// Corrects when the logged workout [sessionId] started and how long it
  /// took.
  Future<void> setWorkoutTime(
    String? sessionId, {
    required DateTime start,
    required int durationSeconds,
  }) async {
    final current = currentSession();
    if (!current.isCompleted || current.id != sessionId) return;
    updateSession(
      current.copyWith(
        date: start,
        startedAt: current.startedAt == null ? null : start,
        durationSeconds: durationSeconds,
      ),
    );
    // Records compare against workouts logged before this one.
    _records.rejudge();
    await autoSave();
  }
}
