import 'dart:async';
import 'dart:math' as math;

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
import '../services/plan_exercise_swap.dart';
import '../services/running_timer_conflicts.dart';
import '../services/sync_service.dart';
import '../services/workout_completion_service.dart';
import '../services/workout_progression_service.dart';
import '../services/workout_session_initializer.dart';
import '../services/workout_timer_notification_service.dart';
import '../utils/haptics.dart';
import '../utils/set_history.dart';
import 'training_block_provider.dart';
import 'workout_plan_provider.dart';
import 'workout_session_provider.dart';

/// A swap made in the workout that the plan could make too: the plan's
/// [occurrence]th listing of movement [from] becomes [to].
class PlanSwapOffer {
  final String from;
  final String fromName;
  final String to;
  final String toName;
  final int occurrence;

  /// The new movement's latest logged sets, for the plan's targets.
  final List<gym.Set> history;

  const PlanSwapOffer({
    required this.from,
    required this.fromName,
    required this.to,
    required this.toName,
    required this.occurrence,
    required this.history,
  });

  bool appliesTo(WorkoutPlan plan) => PlanExerciseSwap.canApply(
    plan,
    from: from,
    to: to,
    occurrence: occurrence,
  );
}

/// What deleting a week would remove, checked before asking.
class WeekDeletion {
  final TrainingWeek week;

  /// Why the week can't be deleted, to tell the user; null when it can.
  final String? blocked;

  /// The workout's logs and drafts in the week.
  final List<WorkoutSession> sessions;

  /// Whether the week is the one on screen.
  final bool selected;

  /// Whether the week on screen has edits that never saved.
  final bool unsavedEdits;

  const WeekDeletion._(
    this.week, {
    this.blocked,
    this.sessions = const [],
    this.selected = false,
    this.unsavedEdits = false,
  });

  /// An empty week has nothing to lose, so it goes without a dialog.
  bool get needsConfirmation => sessions.isNotEmpty || unsavedEdits;
}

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
    final session = currentSession();
    final normalizedName = exerciseId;
    if (session.exercises.any(
      (exercise) =>
          ExerciseCatalog.identity(exercise.name, exercise.exerciseId) ==
          normalizedName,
    )) {
      return;
    }
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises.add(
      Exercise(name: name, exerciseId: exerciseId, sets: [], note: null),
    );
    updateSession(session.copyWith(exercises: updatedExercises));
    autoSave();
  }

  void removeExercise(String exerciseId) {
    final session = currentSession();
    final normalizedName = exerciseId;
    final updatedExercises =
        session.exercises
            .where(
              (exercise) =>
                  ExerciseCatalog.identity(
                    exercise.name,
                    exercise.exerciseId,
                  ) !=
                  normalizedName,
            )
            .toList();
    updateSession(session.copyWith(exercises: updatedExercises));
    autoSave();
  }

  /// Removes the exercise at [index] from [from], the workout as it was
  /// when the user asked.
  Future<void> removeExerciseAt(WorkoutSession from, int index) async {
    final updatedExercises = List<Exercise>.from(from.exercises);
    updatedExercises.removeAt(index);
    updateSession(from.copyWith(exercises: updatedExercises));
    await autoSave();
  }

  /// Sets the note of the exercise at [index] in [from], the workout as it
  /// was when the note was opened.
  void setExerciseNote(WorkoutSession from, int index, String? note) {
    final exercise = from.exercises[index];
    final updatedExercises = List<Exercise>.from(from.exercises);
    updatedExercises[index] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: exercise.sets,
      note: note,
    );
    updateSession(from.copyWith(exercises: updatedExercises));
    autoSave();
  }

  /// Whether the exercise at [index] is still movement [exerciseId] in a
  /// workout that can change.
  bool stillHas(int index, String exerciseId) {
    final current = currentSession();
    return !current.isCompleted &&
        index < current.exercises.length &&
        ExerciseCatalog.identity(
              current.exercises[index].name,
              current.exercises[index].exerciseId,
            ) ==
            exerciseId;
  }

  /// Whether the workout already has movement [exerciseId].
  bool hasExercise(String exerciseId) {
    final wanted = ExerciseCatalog.canonicalId(exerciseId);
    return currentSession().exercises.any(
      (e) => ExerciseCatalog.identity(e.name, e.exerciseId) == wanted,
    );
  }

  /// Swaps another movement into this workout, keeping the set count. Like
  /// any lineup change, the next week carries the swap over. The plan keeps
  /// its own lineup unless the user also changes it (see [swapInPlan]).
  ///
  /// Sets take the new movement's latest logged weights and reps in this
  /// split, or weight 0 with the [replaced] exercise's reps when it has none.
  /// RPE, set notes and the exercise note are cleared. The replacement gets
  /// the chosen catalog identity, so its own history and measurement apply.
  PlanSwapOffer replaceExercise(
    int index, {
    required Exercise replaced,
    required String name,
    required String exerciseId,
  }) {
    String key(Exercise e) => ExerciseCatalog.identity(e.name, e.exerciseId);
    final replacedId = key(replaced);
    final current = currentSession();
    final history = previousExerciseSets(
      HiveService.getCompletedSessions(splitId: plan.splitId),
      // A catalog ID resolves exactly like a stored occurrence identity.
      exerciseId,
      splitId: plan.splitId,
      excludingSessionId: current.id,
    );
    final updated = List<Exercise>.from(current.exercises);
    updated[index] = Exercise(
      name: name,
      exerciseId: exerciseId,
      sets: [
        for (var i = 0; i < replaced.sets.length; i++)
          history.isEmpty
              ? gym.Set(weight: 0, reps: replaced.sets[i].reps)
              : gym.Set(
                weight: history[math.min(i, history.length - 1)].weight,
                reps: history[math.min(i, history.length - 1)].reps,
              ),
      ],
    );
    // Which listing of the movement this was, for a plan that has it twice.
    final occurrence =
        current.exercises.take(index).where((e) => key(e) == replacedId).length;
    updateSession(current.copyWith(exercises: updated));
    return PlanSwapOffer(
      from: replacedId,
      fromName: ExerciseCatalog.label(replaced.name, replaced.exerciseId),
      to: exerciseId,
      toName: name,
      occurrence: occurrence,
      history: history,
    );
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
        final plan = savedPlan;
        if (plan == null || !offer.appliesTo(plan)) {
          throw StateError('The plan changed.');
        }
        await plans.updatePlan(
          PlanExerciseSwap.apply(
            plan,
            from: offer.from,
            to: offer.to,
            name: offer.toName,
            occurrence: offer.occurrence,
            history: offer.history,
          ),
        );
      });

  /// Records that this workout has seen the plan's swap, which keeps the
  /// next week from reading the replacement as an exercise the plan gained
  /// since.
  Future<void> adoptPlanSwap(PlanSwapOffer offer) async {
    final session = currentSession();
    final lineup = PlanExerciseSwap.inLineup(
      session.planExerciseIds,
      from: offer.from,
      to: offer.to,
      occurrence: offer.occurrence,
    );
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

    // Duplicate the last set's values, or fall back to defaults.
    final gym.Set newSet;
    if (exercise.sets.isNotEmpty) {
      final last = exercise.sets.last;
      newSet = gym.Set(reps: last.reps, weight: last.weight, rpe: last.rpe);
    } else {
      final planSet =
          previousFor(
            ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
          ).lastOrNull;
      newSet = gym.Set(reps: planSet?.reps ?? 8, weight: planSet?.weight ?? 0);
    }

    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[exerciseIndex] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: [...exercise.sets, newSet],
      note: exercise.note,
    );
    updateSession(session.copyWith(exercises: updatedExercises));
    autoSave();
  }

  void deleteSet(int exerciseIndex, int setIndex) {
    final session = currentSession();
    final exercise = session.exercises[exerciseIndex];
    final updatedSets = List<gym.Set>.from(exercise.sets)..removeAt(setIndex);
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[exerciseIndex] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: updatedSets,
      note: exercise.note,
    );
    updateSession(session.copyWith(exercises: updatedExercises));
    autoSave();
  }

  void changeSetValues(
    int exerciseIndex,
    int setIndex,
    double weight,
    int reps,
  ) {
    final session = currentSession();
    final exercise = session.exercises[exerciseIndex];
    final set = exercise.sets[setIndex];

    final updatedSets = List<gym.Set>.from(exercise.sets);
    final updatedSet = gym.Set(
      reps: reps,
      weight: weight,
      rpe: set.rpe,
      note: set.note,
    );
    updatedSets[setIndex] = updatedSet;
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[exerciseIndex] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: updatedSets,
      note: exercise.note,
    );

    updateSession(session.copyWith(exercises: updatedExercises));
    // Persist once entry closes so PR dialogs never interrupt typing.
  }

  void changeSetRpe(int exerciseIndex, int setIndex, int? rpe) {
    final session = currentSession();
    final exercise = session.exercises[exerciseIndex];
    final set = exercise.sets[setIndex];
    final updatedSets = List<gym.Set>.from(exercise.sets);
    updatedSets[setIndex] = gym.Set(
      reps: set.reps,
      weight: set.weight,
      rpe: rpe,
      note: set.note,
    );
    final updatedExercises = List<Exercise>.from(session.exercises);
    updatedExercises[exerciseIndex] = Exercise(
      name: exercise.name,
      exerciseId: exercise.exerciseId,
      sets: updatedSets,
      note: exercise.note,
    );
    updateSession(session.copyWith(exercises: updatedExercises));
    // Persist once entry closes, matching weight and rep edits.
  }

  void reorderExercises(int oldIndex, int newIndex) {
    final session = currentSession();
    final exerciseCount = session.exercises.length;
    if (oldIndex < 0 || oldIndex >= exerciseCount) return;
    // The final drop slot can land after the non-draggable Add exercise tile.
    if (newIndex < 0 || newIndex > exerciseCount) return;
    final exercises = List<Exercise>.from(session.exercises);
    final exercise = exercises.removeAt(oldIndex);
    exercises.insert(newIndex.clamp(0, exercises.length), exercise);
    if (oldIndex == exercises.indexOf(exercise)) return;
    updateSession(session.copyWith(exercises: exercises));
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

  // The session clock, logging and discarding.

  /// Starts or pauses the session clock, after saving entered sets.
  Future<void> toggleTimer() async {
    if (timerAction != null || isNavigating || isSaving) return;
    final current = currentSession();
    if (current.isCompleted) return;
    timerAction =
        current.isTimerRunning ? 'Pausing workout' : 'Starting workout';
    _notify();
    try {
      await _persistTimerChange(current);
    } catch (error) {
      debugPrint('Failed to change workout timer: $error');
      if (_disposed) return;
      showMessage(
        'Could not change the timer. Your workout is still here. Try again.',
      );
    } finally {
      if (!_disposed) {
        timerAction = null;
        _notify();
      }
    }
  }

  Future<void> _persistTimerChange(WorkoutSession current) async {
    // Save entered sets first. Timer state is published only after its write.
    if (!await autoSave() || _disposed) return;
    current = currentSession();
    if (!canUseTimer(current)) return;
    if (current.isCompleted || current.deletedAt != null) return;
    final week = currentWeek;
    if (current.id != null && HiveService.getSessionById(current.id!) == null) {
      // Start is an explicit draft-creation action. Persist its stable identity
      // before asking about another timer, then re-read it after confirmation.
      _hasUnsavedChanges = true;
      _draftRevision++;
      if (!await autoSave() || _disposed) return;
      current = currentSession();
    }

    if (current.isTimerRunning) {
      final paused = current.copyWith(
        timerStartedAt: null,
        durationSeconds: current.elapsedSeconds(),
      );
      await _sessions().upsertSession(paused);
      _weekSessions[week] = paused;
      _syncTicker(paused);
      _hasUnsavedChanges = false;
      await _updateTimerNotification(
        () => WorkoutTimerNotificationService.instance.pause(paused),
      );
      _notify();
      return;
    }

    var other = await _timerConflicts.otherRunning(
      current.id,
      isActive: () => !_disposed,
    );
    if (_disposed) return;
    while (other != null) {
      final conflict = other;
      final switchWorkout = await confirmPauseOther(conflict);
      if (!switchWorkout || _disposed) return;
      final paused = await _timerConflicts.pause(conflict);
      if (paused != null) {
        await _updateTimerNotification(
          () => WorkoutTimerNotificationService.instance.pause(paused),
        );
      }
      if (_disposed) return;
      other = await _timerConflicts.otherRunning(
        current.id,
        isActive: () => !_disposed,
      );
      if (_disposed) return;
    }

    // The current draft can also change through sync while confirmation is
    // open. Never overwrite newer sets or restart a finished/deleted session.
    if (current.id != null) {
      final latest = HiveService.getSessionById(current.id!);
      if ((latest == null && current.hasStarted) || latest?.deletedAt != null) {
        showMessage('This workout was deleted. Reopen it from Home.');
        return;
      }
      if (latest != null) {
        current = latest;
        _weekSessions[week] = latest;
        _syncTicker(latest);
      }
      if (latest?.isCompleted == true || latest?.isTimerRunning == true) {
        _notify();
        return;
      }
    }

    final now = DateTime.now();
    final started = current.copyWith(
      date: current.startedAt == null ? now : current.date,
      startedAt: current.startedAt ?? now,
      timerStartedAt: now,
      durationSeconds: current.durationSeconds ?? 0,
      planId: plan.id,
      splitId: plan.splitId,
    );
    await _sessions().upsertSession(started);
    _weekSessions[week] = started;
    _syncTicker(started);
    _hasUnsavedChanges = false;
    Haptics.confirm();
    await _updateTimerNotification(() async {
      final notificationsAllowed =
          current.hasStarted ||
          await WorkoutTimerNotificationService.instance.requestPermission();
      await WorkoutTimerNotificationService.instance.show(started);
      if (!notificationsAllowed && !_disposed) {
        showMessage(
          'Allow notifications to use workout timer controls outside the app.',
        );
      }
    });
    _notify();
  }

  Future<void> _updateTimerNotification(Future<void> Function() update) async {
    try {
      await update();
    } catch (error) {
      debugPrint('Failed to update timer notification: $error');
      if (!_disposed) {
        showMessage(
          'Workout saved. Notification controls could not be updated. Use the timer here.',
        );
      }
    }
  }

  /// Finish's question is open: logging is in flight, with no progress line.
  void beginLogging() {
    timerAction = 'Logging workout';
    confirmingFinish = true;
    _notify();
  }

  /// Finish was confirmed; the progress line shows while it logs.
  void loggingConfirmed() {
    confirmingFinish = false;
    _notify();
  }

  void endLogging() {
    timerAction = null;
    confirmingFinish = false;
    _notify();
  }

  /// Logs [draft] and reveals any weeks it unlocks, keeping the log on
  /// screen. Returns null when nothing was logged because the save failed,
  /// the workout can no longer be finished here or the screen has gone.
  /// Throws when logging fails.
  Future<WorkoutCompletionResult?> complete(WorkoutSession draft) async {
    final provider = _sessions();
    if (!await autoSave() || _disposed) return null;
    if (!canUseTimer(draft)) return null;
    final result = await progression.complete(draft.id!);
    provider.loadSessions();
    training.reload();
    SyncService.instance.scheduleSync();
    _weekSessions[currentWeek] = result.session;
    progressError = result.progressPending;
    // The listener defers structural updates while logging is in progress.
    // Reveal newly available weeks while keeping the completed log selected.
    _loadStructure();
    await _updateTimerNotification(
      WorkoutTimerNotificationService.instance.dismiss,
    );
    if (_disposed) return null;
    _notify();
    return result;
  }

  /// Deletes [draft] and its timer notification, and opens the week again as
  /// a fresh visit would: the same starting values reopening it would show.
  Future<void> discard(WorkoutSession draft) async {
    _ticker?.cancel();
    _ticker = null;
    if (draft.id != null) {
      await _sessions().deleteSession(draft.id!);
      final notification =
          await WorkoutTimerNotificationService.instance.snapshot();
      if (notification?.sessionId == draft.id) {
        await WorkoutTimerNotificationService.instance.dismiss();
      }
    }
    final clean = _initializeSession();
    _weekSessions[currentWeek] = clean;
    _hasUnsavedChanges = false;
    _notify();
  }

  /// Deletes the logged workout [id], once any save in flight has landed
  /// (it would otherwise write the log back).
  Future<void> deleteLog(String id) async {
    final pending = _saveFuture;
    if (pending != null) await pending;
    await _sessions().deleteSession(id);
  }

  /// The log on screen was deleted and the screen is leaving: edits that
  /// never saved belong to it.
  void leaveDeletedLog() {
    isNavigating = true;
    _hasUnsavedChanges = false;
    _draftRevision++;
    saveError = null;
    _notify();
  }

  // Training blocks and weeks.

  /// Saves the workout, then runs a structure [write] with [label] on the
  /// progress line, and reloads the structure after it.
  Future<T> structureMutation<T>(
    Future<T> Function() write, {
    String label = 'Saving blocks',
  }) async {
    if (timerAction != null || !await autoSave() || _disposed) {
      throw StateError('Save the workout before changing blocks.');
    }
    timerAction = label;
    _notify();
    try {
      final result = await write();
      if (_disposed) return result;
      training.reload();
      _loadStructure();
      SyncService.instance.scheduleSync();
      return result;
    } finally {
      if (!_disposed) {
        timerAction = null;
        _notify();
      }
    }
  }

  Future<TrainingBlock> createBlock(String name, int weekCount) =>
      structureMutation(
        () => structure.createBlock(
          splitId: plan.splitId!,
          name: name,
          weekCount: weekCount,
        ),
      );

  Future<TrainingBlock> updateBlock(
    String blockId,
    String name,
    int? weekCount,
  ) => structureMutation(
    () => structure.updateBlock(
      splitId: plan.splitId!,
      blockId: blockId,
      name: name,
      weekCount: weekCount,
    ),
  );

  Future<void> deleteBlock(String blockId) => structureMutation(
    () => structure.deleteBlock(splitId: plan.splitId!, blockId: blockId),
    label: 'Deleting block',
  );

  Future<void> reorderBlocks(List<String> ids) =>
      structureMutation(() => structure.reorderBlocks(plan.splitId!, ids));

  /// Forgets which week was last viewed in [blockId], once it is deleted.
  void forgetViewedWeek(String blockId) => _viewedWeekByBlock.remove(blockId);

  /// Why weeks after [active], the workout's active week, are still locked.
  String lockedWeeksMessage(TrainingWeek active) {
    final block = training.blockById[active.blockId];
    final planned =
        block?.plannedWeekCount ??
        training.weeksByBlock[active.blockId]?.lastOrNull?.number ??
        active.number;
    final number = active.number;
    final inBlock = block == null ? '' : ' in ${block.name}';
    final logged = savedSessionForWeek(active.id)?.isCompleted ?? false;
    return logged
        ? 'Week $number is logged. Tap Continue to unlock the next week.'
        : number < planned
        ? 'Week $number of $planned$inBlock. '
            'Log Week $number to unlock Week ${number + 1}.'
        : 'Week $number is the last planned week$inBlock. '
            'Log it to add a week or move on.';
  }

  /// Checks deleting this workout's logs in [weekId], after reloading the
  /// structure. Null when the week no longer exists.
  WeekDeletion? checkWeekDeletion(String planId, String weekId) {
    training.reload();
    final week = training.weekById[weekId];
    if (week == null) return null;
    final reached = training.reachedWeekIds(planId);
    if (!reached.contains(weekId)) {
      return WeekDeletion._(
        week,
        blocked: 'Week ${week.number} has no workout to delete.',
      );
    }
    if (reached.length == 1) {
      return WeekDeletion._(week, blocked: "You can't delete the only week.");
    }
    final sessions = training.sessionsForSlot(planId, weekId);
    final selected = weekId == currentWeek;
    return WeekDeletion._(
      week,
      sessions: sessions,
      selected: selected,
      unsavedEdits: selected && _hasUnsavedChanges,
    );
  }

  /// Deletes this workout's logs in [weekId] and hides its tab. The week
  /// itself is shared across the split, so other workouts keep theirs.
  Future<void> removeWeek(String planId, String weekId) =>
      structureMutation(() async {
        await progression.removeWeek(planId: planId, weekId: weekId);
        _weekSessions.remove(weekId);
      }, label: 'Deleting week');

  /// Tidies up after [deletion]: reloads the sessions and dismisses the timer
  /// notification of a draft that was deleted.
  Future<void> settleRemovedWeek(WeekDeletion deletion) async {
    _sessions().loadSessions();
    // Only an unfinished draft can own the running timer notification.
    final drafts = deletion.sessions
        .where((s) => !s.isCompleted)
        .map((s) => s.id);
    if (drafts.isEmpty) return;
    final notification =
        await WorkoutTimerNotificationService.instance.snapshot();
    if (drafts.contains(notification?.sessionId)) {
      await WorkoutTimerNotificationService.instance.dismiss();
    }
  }

  /// Keeps [session], the completed log, and moves on to choosing the next
  /// week. Throws when progress changed meanwhile.
  Future<void> continueCompleted(
    WorkoutSession session,
    String revision,
  ) async {
    await progression.continueCompleted(
      sessionId: session.id!,
      expectedRevision: revision,
    );
    if (!_disposed) selectProgress();
    SyncService.instance.scheduleSync();
  }

  /// A boundary choice landed: follow progress to the chosen week.
  void boundaryChosen() {
    if (!_disposed) selectProgress();
    SyncService.instance.scheduleSync();
  }

  /// A boundary choice failed: reload, since what it was offered from may
  /// have changed.
  void boundaryFailed() {
    if (!_disposed) training.reload();
  }
}
