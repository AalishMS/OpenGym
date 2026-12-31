import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../data/workout_presets.dart';
import '../models/exercise.dart';
import '../models/exercise_template.dart';
import '../models/set.dart' as gym;
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../navigation/workout_destination.dart';
import '../repositories/training_block_repository.dart';
import '../services/block_program.dart';
import '../services/exercise_catalog.dart';
import '../services/hive_service.dart';
import '../services/live_record_tracker.dart';
import '../services/load_mode.dart';
import '../services/load_progression.dart';
import '../services/running_timer_conflicts.dart';
import '../services/sync_service.dart';
import '../services/training_week_session_resolver.dart';
import '../services/workout_completion_service.dart';
import '../services/workout_progression_service.dart';
import '../services/workout_session_edits.dart';
import '../services/workout_session_initializer.dart';
import '../services/workout_timer_notification_service.dart';
import '../services/workout_today.dart';
import '../utils/haptics.dart';
import '../utils/set_history.dart';
import '../widgets/workout/exercise_day.dart';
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
  final String Function()? weightUnit;

  /// Shows a short message to the user.
  final void Function(String message) showMessage;

  /// Asks whether to pause [conflict], another workout whose timer is still
  /// saved as running, and start this one.
  final Future<bool> Function(WorkoutSession conflict) confirmPauseOther;

  /// Closes the workout on screen, which another device has deleted.
  final VoidCallback? onDeletedElsewhere;

  /// The app's training store, which follows the active split.
  final TrainingBlockProvider? _shared;
  late TrainingBlockProvider _training;

  /// The training of the plan's own split: the shared store while it holds
  /// that split, else one of this workout's own. The active split can change
  /// under an open workout (a sync, a split made with the Coach), so read it
  /// again after an await.
  TrainingBlockProvider get training => _training;
  late final TrainingBlockRepository structure;
  late final WorkoutProgressionService progression;
  late final RunningTimerConflicts _timerConflicts;
  late final LiveRecordTracker _records;

  WorkoutController({
    required this.plan,
    this.destination,
    this.weightUnit,
    TrainingBlockProvider? provided,
    required this._sessions,
    required this.showMessage,
    required this.confirmPauseOther,
    this.onDeletedElsewhere,
  }) : _shared = provided {
    _training = _sharedFits ? _shared! : _openOwnTraining();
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
    _shared?.addListener(_onSharedChanged);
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
  /// The name of the block the week on show belongs to.
  String get blockName =>
      _blocks.firstWhere((b) => b.id == selectedWeek.blockId).name;
  bool canUseTimer(WorkoutSession session) =>
      activeSlot ||
      (!session.isCompleted && session.trainingWeekId == currentWeek &&
          _loggedIn(currentWeek) != null) ||
      (destination?.sessionId == session.id &&
          session.id != null &&
          WorkoutToday.isBegun(session));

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
    _shared?.removeListener(_onSharedChanged);
    if (!identical(_training, _shared)) _training.dispose();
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

  /// Drops the previews of weeks not yet saved, so they are built again
  /// from the plan and its programs as they are now: a page kept beside the
  /// one where a program was saved for every plan shows its loads. Only
  /// while nothing is being edited or saved here.
  void refreshPreviews() {
    if (_disposed || _hasUnsavedChanges || isSaving || timerAction != null) {
      return;
    }
    final before = _weekSessions.length;
    _weekSessions.removeWhere(
      (_, s) =>
          !s.isCompleted &&
          s.id != null &&
          HiveService.getSessionById(s.id!) == null,
    );
    if (_weekSessions.length != before) _notify();
  }

  /// Unfinished workout [id] was saved, and nothing else changed. Shows it if
  /// it is the one on screen and the save came from elsewhere, such as its
  /// timer's notification: the workout's own saves run while it is busy.
  void draftSaved(String id) {
    if (_disposed || _hasUnsavedChanges || isSaving || timerAction != null) {
      return;
    }
    final saved = HiveService.getSessionById(id);
    if (saved == null ||
        _weeks.isEmpty ||
        saved.planId != plan.id ||
        saved.trainingWeekId != currentWeek) {
      return;
    }
    _loadSessionForCurrentWeek();
    _notify();
  }

  bool get _sharedFits {
    final shared = _shared;
    return shared != null && shared.splitId == plan.splitId;
  }

  TrainingBlockProvider _openOwnTraining() => TrainingBlockProvider(
    splitIdProvider: () => plan.splitId,
    ownerId: () => plan.userId,
  )..addListener(_onTrainingChanged);

  /// The shared store reloaded, perhaps for another split. The workout moves
  /// to the store that holds its own split at once, even with edits unsaved or
  /// a save in flight: only taking in what the store holds waits for those.
  void _onSharedChanged() {
    if (_disposed) return;
    final own = identical(_training, _shared) ? null : _training;
    if (_sharedFits) {
      _training = _shared!;
      own?.dispose();
    } else if (own == null) {
      _training = _openOwnTraining();
    } else {
      return; // Another split's news.
    }
    _onTrainingChanged();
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
    restAfterRound = null;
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
            : [
              // A repeated week's earlier log in the same slot comes first.
              ..._repeatedLogs(saved),
              // Week 1 compares with the week its rows are built from, not
              // the deload or peak the last block ended on. Movements that
              // workout lacks fall through to the earlier logs.
              if (selectedWeek.number == 1) ?_inheritedLog(),
              ...training.previous(
                plan.id!,
                currentWeek,
                excludingSessionId: saved?.id,
              ),
            ];
    _previousSets.clear();
    _comparison = null;
    _records.reset();
  }

  /// The selected week's other logs, newest first, when [shown] repeats the
  /// week: a workout not logged yet, or logged after them.
  List<WorkoutSession> _repeatedLogs(WorkoutSession? shown) {
    final planId = plan.id;
    if (planId == null) return const [];
    return [
      for (final s in training.sessionsForSlot(planId, currentWeek))
        if (s.isCompleted &&
            s.deletedAt == null &&
            s.id != shown?.id &&
            (shown == null ||
                !shown.isCompleted ||
                s.date.isBefore(shown.date)))
          s,
    ]..sort(TrainingWeekSessionResolver.recency);
  }

  /// The logged workout the selected week's rows are built from: a repeated
  /// week's own earlier log, else [_inheritedLog]. Null when there is none.
  WorkoutSession? _rowsSource({WorkoutSession? shown}) =>
      _repeatedLogs(shown).firstOrNull ?? _inheritedLog();

  /// The log the selected week takes over from another week: Week 1 of a
  /// repeated block, the repeated block's Week 1; otherwise
  /// [TrainingBlockProvider.source]: the last block's Week 1 for a Week 1,
  /// the week before for the rest.
  WorkoutSession? _inheritedLog() {
    final planId = plan.id;
    if (planId == null) return null;
    final repeatOf = BlockProgram.of(livePlan, selectedWeek.blockId).repeatOf;
    final original = selectedWeek.number == 1 && repeatOf != null
        ? training.weeksByBlock[repeatOf]?.firstOrNull
        : null;
    return original == null
        ? training.source(planId, currentWeek)
        : training.sessionsForSlot(planId, original.id)
            .where((s) => s.isCompleted)
            .fold<WorkoutSession?>(null, (last, s) =>
                last == null || s.date.isAfter(last.date) ? s : last);
  }

  /// The workout this week's progression suggestions compare against, once
  /// worked out for the week on screen.
  ({WorkoutSession? session})? _comparison;

  /// The workout today's rows were built from, when the comparison means
  /// something: not when it was a deload or the program scaled its loads to
  /// reach today's, which would suggest less than the program asks for.
  WorkoutSession? _comparisonFor(WorkoutSession shown) {
    if (_comparison case (:final session)) return session;
    final source = _rowsSource(shown: shown);
    final from = _weekOf(source?.trainingWeekId);
    final deload =
        from != null &&
        (BlockProgram.of(livePlan, from.blockId).week(from.number)?.isDeload ??
            false);
    final scaled =
        from != null &&
        (BlockProgramApplier.ratio(
                      plan: livePlan,
                      week: selectedWeek,
                      source: from,
                    ) -
                    1)
                .abs() >
            0.0001;
    final found = from == null || deload || scaled ? null : source;
    _comparison = (session: found);
    return found;
  }

  TrainingWeek? _weekOf(String? weekId) =>
      weekId == null
          ? null
          : _weekById[weekId] ?? HiveService.getTrainingWeekById(weekId);

  /// [planId]'s latest log in [weekId], if any.
  WorkoutSession? _latestLog(String planId, String weekId) =>
      (training
              .sessionsForSlot(planId, weekId)
              .where((s) => s.isCompleted && s.deletedAt == null)
              .toList()
            ..sort(TrainingWeekSessionResolver.recency))
          .firstOrNull;

  /// What the exercise at [index] of [session] did in [source]: the same
  /// listing, matched by identity and occurrence as [templateFor] matches
  /// the plan's, after undoing that workout's today-only changes.
  static List<gym.Set> _setsIn(
    WorkoutSession source,
    WorkoutSession session,
    int index,
  ) {
    final e = session.exercises[index];
    final key = ExerciseCatalog.identity(e.name, e.exerciseId);
    final occurrence =
        session.exercises
            .take(index)
            .where((x) => ExerciseCatalog.identity(x.name, x.exerciseId) == key)
            .length;
    final listings = [
      for (final x in WorkoutToday.restore(source).exercises)
        if (ExerciseCatalog.identity(x.name, x.exerciseId) == key) x,
    ];
    return occurrence < listings.length
        ? listings[occurrence].sets
        : const [];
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

  /// The sets logged for a movement in this plan's earlier workouts: the
  /// latest one, except that a block's Week 1 looks first at the workout its
  /// rows are built from.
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

  WorkoutSession? _loggedIn(String weekId) {
    final planId = plan.id;
    if (planId == null) return null;
    final slot = training.sessionsForSlot(planId, weekId);
    return slot.where((s) => s.isCompleted).firstOrNull;
  }

  bool canRepeatWeek(String weekId) =>
      _loggedIn(weekId) != null &&
      (progress?.activeWeekId != weekId ||
          progress?.state == WorkoutProgressState.awaitingBoundary);

  /// Keep the existing log and its progress evidence. A second session in
  /// the same slot has a fresh identity, starts pending and owns its timer.
  Future<void> repeatWeek(String weekId) async {
    if (busy || !canRepeatWeek(weekId)) return;
    await selectWeek(weekId);
    if (_disposed || currentWeek != weekId || !canRepeatWeek(weekId)) return;
    final latest = training.destination(plan.id!, weekId);
    if (latest == null) return;
    final selected = currentSession();
    if (!selected.isCompleted) return;
    if (!latest.isCompleted) {
      _weekSessions[weekId] = latest;
      _loadSessionForCurrentWeek();
      _notify();
      return;
    }
    final repeat = WorkoutSessionInitializer.initialize(
      plan: livePlan,
      week: selectedWeek,
      previousSession: selected,
      lastSession: selected,
    );
    updateSession(repeat);
    if (await autoSave() && !_disposed) {
      _loadSessionForCurrentWeek();
      _notify();
    }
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
    // An edit begun while the replay ran keeps its week and draft; the
    // structure is read again once it has saved.
    if (_hasUnsavedChanges || isSaving) return true;
    _loadStructure(initial: true);
    progressError = false;
    _notify();
    return true;
  }

  /// As [replayProgress], after another workout on the same screen has run
  /// the replay: progress is replayed for the whole account, so this one
  /// only reads the structure it left, without reloading the shared store
  /// for every workout listening to it.
  bool adoptReplay() {
    if (_disposed) return false;
    if (_hasUnsavedChanges || isSaving) return true;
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
    if (existingSession != null) return existingSession;
    final planId = plan.id;
    final source = _rowsSource();
    final built = WorkoutSessionInitializer.initialize(
      plan: livePlan,
      week: selectedWeek,
      previousSession: source,
      lastSession:
          planId == null
              ? null
              : training.previous(planId, currentWeek).firstOrNull,
    );
    // The block's program for this week: loads scaled from the week the rows
    // were copied from, and its working sets.
    final sourceWeekId =
        source != null && source.isCompleted && source.deletedAt == null
            ? source.trainingWeekId
            : null;
    final sourceWeek = _weekOf(sourceWeekId);
    // Later weeks of a block scale from its first logged week, so rounding
    // does not build up week on week.
    final startWeek =
        sourceWeek == null ||
                sourceWeek.blockId != selectedWeek.blockId ||
                sourceWeek.number <= 1
            ? null
            : training.weeksByBlock[selectedWeek.blockId]
                ?.where((w) => w.number == 1)
                .firstOrNull;
    final start =
        planId == null || startWeek == null
            ? null
            : _latestLog(planId, startWeek.id);
    return BlockProgramApplier.apply(
      built,
      unit: weightUnit?.call() ?? 'kg',
      plan: livePlan,
      week: selectedWeek,
      source: sourceWeek,
      baseline: start,
      baselineWeek: start == null ? null : startWeek,
    );
  }

  /// This week's program for the plan, if the block has one.
  WeekProgram? get weekProgram {
    final week = _weekById[currentWeek];
    if (week == null) return null;
    return BlockProgram.of(livePlan, week.blockId).week(week.number);
  }

  /// Saves [program] for [blockId] in this plan, or in every plan of the
  /// split when [allPlans]. Plans keep their own programs otherwise.
  Future<void> saveBlockProgram(
    String blockId,
    BlockProgram program, {
    required bool allPlans,
    required WorkoutPlanProvider plans,
  }) => SyncService.instance.runExclusiveLocalMutation(() async {
    if (savedPlan == null || training.blockById[blockId] == null) {
      throw StateError('The plan or block was deleted.');
    }
    final targets =
        allPlans
            ? HiveService.getPlans(
              splitId: plan.splitId,
            ).where((p) => p.deletedAt == null).toList()
            : [?savedPlan];
    for (final target in targets) {
      final updated =
          BlockProgram.store(target, blockId, program)
            ..updatedAt = SyncClock.now()
            ..dirty = true;
      await plans.updatePlan(updated);
    }
    // Only invalidate unsaved previews. An existing draft may already
    // contain a lifter's changes, even if its timer hasn't been started.
    if (!_disposed && !_hasUnsavedChanges && !isSaving) {
      _weekSessions.removeWhere((id, s) =>
          _weekById[id]?.blockId == blockId && !s.isCompleted && s.id != null &&
          HiveService.getSessionById(s.id!) == null);
      _notify();
    }
  });

  /// Repeats [source] as a new block with the same length and each
  /// plan's program copied, starting [loadPercent] heavier. Only Week 1 is
  /// allocated; no log or progress changes.
  Future<TrainingBlock> repeatBlock(
    TrainingBlock source, {
    required String name,
    required int weekCount,
    required double loadPercent,
    required WorkoutPlanProvider plans,
  }) async {
    final created = await createBlock(name, weekCount);
    await SyncService.instance.runExclusiveLocalMutation(() async {
      for (final target in HiveService.getPlans(splitId: plan.splitId)) {
        if (target.deletedAt != null) continue;
        final from = BlockProgram.of(target, source.id);
        final copy = BlockProgram(
          weeks: from.weeks,
          startLoadPercent:
              ((1 + from.startLoadPercent / 100) * (1 + loadPercent / 100) -
                  1) *
              100,
          repeatOf: source.id,
        );
        final updated =
            BlockProgram.store(target, created.id, copy)
              ..updatedAt = SyncClock.now()
              ..dirty = true;
        await plans.updatePlan(updated);
      }
    });
    return created;
  }

  /// Replaces the selected week's workout with an edited copy, unsaved.
  void updateSession(WorkoutSession session) {
    if (currentSession().deletedAt != null) return _deletedElsewhere();
    _weekSessions[currentWeek] = session;
    _hasUnsavedChanges = true;
    _draftRevision++;
    _notify();
  }

  bool _toldDeleted = false;

  /// The workout on screen was deleted on another device, so what is typed
  /// here has nowhere to go: says so once, and closes it.
  void _deletedElsewhere() {
    if (_disposed || _toldDeleted) return;
    _toldDeleted = true;
    showMessage('This workout was deleted on another device.');
    // A move to another week or out of the screen is already under way.
    if (!isNavigating) onDeletedElsewhere?.call();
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
          if (saved.deletedAt != null) _deletedElsewhere();
          return true;
        }
        if (!_hasUnsavedChanges && saved == null) return true;
        final hasSets = session.exercises.any((e) => e.sets.isNotEmpty);
        if (!hasSets && !_hasUnsavedChanges) return true;
        // The timer is saved as it changes, here or from its notification,
        // so an older copy of it never comes back with an edit.
        if (saved != null && !session.isCompleted) {
          session = session.copyWith(
            startedAt: saved.startedAt ?? session.startedAt,
            date: saved.startedAt == null ? session.date : saved.date,
            timerStartedAt: saved.timerStartedAt,
            durationSeconds: saved.durationSeconds,
          );
          _syncTicker(session);
        }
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
  /// its latest logged sets in this split. Null, with nothing changed, when
  /// the exercise has a set marked done.
  PlanSwapOffer? replaceExercise(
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
    final replacement = WorkoutSessionEdits.replace(
      current,
      index,
      replaced: replaced,
      name: name,
      exerciseId: exerciseId,
      history: history,
    );
    if (replacement == null) return null;
    updateSession(replacement.session);
    return replacement.offer;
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

  /// Rows whose weight the lifter typed as 0, which is a weight: they are
  /// not asked for another. Only for as long as the screen is open; a set
  /// done at 0 says the same from then on.
  final Set<({String week, String exercise, int set})> _typedZeros = {};

  ({String week, String exercise, int set}) _rowOf(int index, int set) {
    final exercise = currentSession().exercises[index];
    return (
      week: currentWeek,
      exercise: ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
      set: set,
    );
  }

  /// The waiting rows of the exercise at [index] that have no weight yet
  /// ([WorkoutToday.missingWeights]): marking one done, or finishing with it,
  /// asks for the weight first.
  Set<int> missingWeights(int index) {
    final session = currentSession();
    if (session.isCompleted) return const {};
    final exercise = session.exercises[index];
    final missing = WorkoutToday.missingWeights(
      exercise,
      previous: _previousOf(exercise),
    );
    return missing.isEmpty || _typedZeros.isEmpty
        ? missing
        : {
          for (final set in missing)
            if (!_typedZeros.contains(_rowOf(index, set))) set,
        };
  }

  List<gym.Set> _previousOf(Exercise e) =>
      previousFor(ExerciseCatalog.identity(e.name, e.exerciseId));

  void deleteSet(int exerciseIndex, int setIndex) {
    // The rows below move up, so a typed 0 no longer names its row.
    final exercise = _rowOf(exerciseIndex, setIndex).exercise;
    _typedZeros.removeWhere((row) => row.exercise == exercise);
    updateSession(
      WorkoutSessionEdits.deleteSet(currentSession(), exerciseIndex, setIndex),
    );
    autoSave();
  }

  void changeSetValues(
    int exerciseIndex,
    int setIndex,
    double? weight,
    int reps,
  ) {
    _noteEntering(exerciseIndex);
    final row = _rowOf(exerciseIndex, setIndex);
    weight == 0 ? _typedZeros.add(row) : _typedZeros.remove(row);
    updateSession(
      WorkoutSessionEdits.withSetValues(
        currentSession(),
        exerciseIndex,
        setIndex,
        weight ?? 0,
        reps,
      ),
    );
    // Persist once entry closes so PR dialogs never interrupt typing.
  }

  void changeSetRpe(int exerciseIndex, int setIndex, int? rpe) {
    _noteEntering(exerciseIndex);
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

  // Performed and pending rows, and today-only changes.

  /// Marks set [setIndex] of exercise [exerciseIndex] performed or pending.
  /// Returns where a superset goes next once it is performed, if anywhere.
  SetPointer? setDone(int exerciseIndex, int setIndex, bool done) {
    if (done && currentSession().exercises[exerciseIndex].sets[setIndex].reps <= 0) {
      showMessage('Enter reps or seconds before marking this set done.');
      return null;
    }
    final before = currentSession();
    final edited = _datedWhenBegun(
      before,
      WorkoutSessionEdits.withSetDone(
        before,
        exerciseIndex,
        setIndex,
        done,
        previous: _previousOf(before.exercises[exerciseIndex]),
      ),
    );
    updateSession(edited);
    autoSave();
    if (done) {
      Haptics.confirm();
      celebrateNewRecords();
      return WorkoutToday.advanceAfter(edited, exerciseIndex, setIndex);
    }
    return null;
  }

  /// [edited] dated now when it begins the workout: its first set was marked
  /// done and its timer never ran. Start dates a timed workout the same way,
  /// so a draft first opened days ago is logged on the day it was done.
  WorkoutSession _datedWhenBegun(
    WorkoutSession before,
    WorkoutSession edited,
  ) =>
      !WorkoutToday.isBegun(before) && WorkoutToday.isBegun(edited)
          ? edited.copyWith(date: DateTime.now())
          : edited;

  /// Applies [edit] to the workout and saves; returns the workout as it was,
  /// for an undo.
  WorkoutSession _edit(WorkoutSession Function(WorkoutSession) edit) {
    final before = currentSession();
    updateSession(edit(before));
    autoSave();
    return before;
  }

  /// Puts back [before], the workout as an edit found it, unless the workout
  /// has since become another one (a week change, a log).
  void undo(WorkoutSession before, {required WorkoutSession after}) {
    if (_disposed || timerAction != null || _weeks.isEmpty) return;
    final current = currentSession();
    // Undo should never rewind another set, the timer or a sync update.
    if (!WorkoutToday.sameRows(current, after)) return;
    if (current.id != before.id || current.isCompleted != before.isCompleted) {
      return;
    }
    updateSession(current.copyWith(exercises: before.exercises));
    autoSave();
  }

  WorkoutSession confirmExercise(int index) {
    final before = _edit(
      (s) => _datedWhenBegun(
        s,
        WorkoutSessionEdits.confirmExercise(
          s,
          index,
          previous: _previousOf(s.exercises[index]),
        ),
      ),
    );
    Haptics.confirm();
    celebrateNewRecords();
    return before;
  }

  WorkoutSession skipToday(int index, bool skipped) =>
      _edit((s) => WorkoutSessionEdits.withSkipped(s, index, skipped));

  WorkoutSession doLater(int index) =>
      _edit((s) => WorkoutSessionEdits.deferToEnd(s, index));

  WorkoutSession unlinkToday(int index, bool unlinked) =>
      _edit((s) => WorkoutSessionEdits.withUnlinked(s, index, unlinked));

  WorkoutSession setLoadMode(int index, String? mode) =>
      _edit((s) => WorkoutSessionEdits.withLoadMode(s, index, mode));

  WorkoutSession applyTargets(int index, List<gym.Set> targets) =>
      _edit((s) => WorkoutSessionEdits.applyTargets(s, index, targets));

  WorkoutSession keepTargets(int index) =>
      _edit((s) => WorkoutSessionEdits.keepTargets(s, index));

  WorkoutSession undoSwap(int index) =>
      _edit((s) => WorkoutSessionEdits.undoSwap(s, index));

  /// Swaps [name] in for today only; next time the original is back.
  WorkoutSession swapToday(
    int index, {
    required String name,
    required String exerciseId,
  }) {
    final history = previousExerciseSets(
      HiveService.getCompletedSessions(splitId: plan.splitId),
      exerciseId,
      splitId: plan.splitId,
      excludingSessionId: currentSession().id,
    );
    return _edit(
      (s) => WorkoutSessionEdits.swapForToday(
        s,
        index,
        name: name,
        exerciseId: exerciseId,
        history: history,
      ),
    );
  }

  /// The lifter changed set [setIndex]'s weight, reps or RPE and the keys
  /// have left it: a set entered is a set done. Only a waiting set with reps
  /// (or seconds) and a weight in a workout that can be logged now is marked,
  /// and quietly left alone otherwise, so passing through a row never nags.
  /// Returns
  /// where a superset goes next, as [toggleSet] does.
  SetPointer? enterSet(int exerciseIndex, int setIndex) {
    // The keypad closes after a tap has been handled, and that tap may have
    // brought up another week: its rows are not the ones that were changed.
    if (_disposed || _weeks.isEmpty || currentWeek != _entering?.week) {
      return null;
    }
    final session = currentSession();
    if (session.isCompleted || !canUseTimer(session)) return null;
    if (exerciseIndex >= session.exercises.length) return null;
    final exercise = session.exercises[exerciseIndex];
    // Nor may it be another exercise's set that is ticked, if the lineup
    // changed under the keys.
    if (ExerciseCatalog.identity(exercise.name, exercise.exerciseId) !=
        _entering?.exercise) {
      return null;
    }
    if (WorkoutToday.isSkipped(exercise) || setIndex >= exercise.sets.length) {
      return null;
    }
    final set = exercise.sets[setIndex];
    if (set.performed || set.reps <= 0) return null;
    if (missingWeights(exerciseIndex).contains(setIndex)) return null;
    return toggleSet(exerciseIndex, setIndex, true);
  }

  /// The week and the exercise whose sets the keypad last changed.
  ({String week, String exercise})? _entering;

  void _noteEntering(int exerciseIndex) {
    final exercise = currentSession().exercises[exerciseIndex];
    _entering = (
      week: currentWeek,
      exercise: ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
    );
  }

  /// The last exercise of a superset whose round the lifter just finished,
  /// until the next set is confirmed or undone.
  int? restAfterRound;

  /// Marks a set and moves the superset on (see [setDone]); remembers a
  /// finished round so the card can say to rest.
  SetPointer? toggleSet(int exerciseIndex, int setIndex, bool done) {
    final next = setDone(exerciseIndex, setIndex, done);
    final session = currentSession();
    final run = WorkoutToday.supersetOf(session.exercises, exerciseIndex);
    restAfterRound =
        done &&
                run != null &&
                next != null &&
                WorkoutToday.roundComplete(session, exerciseIndex, setIndex)
            ? next.exercise
            : null;
    _notify();
    return next;
  }

  /// What the exercise at [index] of [session] shows beyond its rows.
  ExerciseDay dayFor(
    WorkoutSession session,
    int index, {
    required String unit,
    SetPointer? next,
  }) {
    final e = session.exercises[index];
    // Rows are confirmed only in a workout that can be logged now: a week
    // that cannot start has no ticks to save into a draft never finished.
    final live = !session.isCompleted && canUseTimer(session);
    final template = templateFor(session, index);
    // A log may still carry a skip from before logs dropped them.
    final skipped = live && WorkoutToday.isSkipped(e);
    final mode = LoadMode.resolve(
      name: e.name,
      exerciseId: e.exerciseId,
      stored: e.loadMode,
      weights: [...e.sets.map((s) => s.weight)],
    );
    final run = WorkoutToday.supersetOf(session.exercises, index);
    String? label;
    if (run != null) {
      final rounds = run
          .map((i) => session.exercises[i].sets.length)
          .fold<int>(0, math.max);
      var round = rounds;
      for (var r = 0; r < rounds; r++) {
        if (run.any((i) {
          final sets = session.exercises[i].sets;
          return r < sets.length && !sets[r].performed;
        })) {
          round = r + 1;
          break;
        }
      }
      final position = run.indexOf(index) + 1;
      label =
          live && rounds > 0
              ? 'Superset ${e.supersetGroup} · $position of ${run.length} · '
                  'Round ${math.min(round, rounds)} of $rounds'
              : 'Superset ${e.supersetGroup} · $position of ${run.length}';
    }
    ProgressionSuggestion? suggestion;
    final rule = ProgressionRule.fromMap(template?.progression);
    final program = weekProgram;
    final prescribedLoad = program != null &&
        (program.isDeload || program.loadPercent != 0);
    if (live &&
        !prescribedLoad &&
        !skipped &&
        rule.model != ProgressionModel.manual &&
        e.adjustments?[TodayAdjustments.progression] == null &&
        e.sets.any((s) => !s.performed)) {
      final comparison = _comparisonFor(session);
      final found = LoadProgression.suggest(
        rule: rule,
        last:
            comparison == null
                ? const []
                : _setsIn(comparison, session, index),
        rowCount: e.sets.length,
        mode: mode,
        unit: unit,
        timed: ExerciseCatalog.isTimed(e.name, e.exerciseId),
        plan: template?.setTargets,
      );
      if (found != null && LoadProgression.changes(found, e.sets)) {
        suggestion = found;
      }
    }
    return ExerciseDay(
      guidance: template?.guidanceLine,
      supersetLabel: label,
      restAfterRound: live && restAfterRound == index,
      nextSet: next?.exercise == index ? next!.set : null,
      suggestion: suggestion,
      stepKg: rule.stepKg,
      loadMode: mode,
      missingWeights: missingWeights(index),
      live: live,
      skipped: skipped,
      deferred: WorkoutToday.isDeferred(e),
      swappedFrom: WorkoutToday.swappedFromName(e),
      unlinked: WorkoutToday.isUnlinked(e),
      inPlanSuperset: e.supersetGroup != null,
      previousOmitted: _previousOmitted(e),
    );
  }

  /// Where the log that Previous comes from left rows out, so Previous
  /// lines up with the rows the next workout put back in their places.
  List<int> _previousOmitted(Exercise e) {
    final id = ExerciseCatalog.identity(e.name, e.exerciseId);
    final source = exerciseFromOrderedHistory(_previousRows, id);
    // Only for the very sets Previous shows.
    if (source == null || !identical(source.sets, previousFor(id))) {
      return const [];
    }
    return WorkoutToday.omittedRowsOf(source);
  }

  /// Movements to swap in for [exercise] today: the substitutions presets
  /// list for it, and what was swapped in for it before in this split.
  List<({String name, String exerciseId})> swapAlternatives(Exercise exercise) {
    final key = ExerciseCatalog.identity(exercise.name, exercise.exerciseId);
    final label = ExerciseCatalog.label(exercise.name, exercise.exerciseId);
    final found = <String, String>{};
    for (final session in HiveService.getCompletedSessions(
      splitId: plan.splitId,
    )) {
      for (final e in session.exercises) {
        final from = e.adjustments?[TodayAdjustments.swappedFrom];
        if (from is! Map) continue;
        final fromKey = ExerciseCatalog.identity(
          '${from['name'] ?? ''}',
          from['exerciseId'] as String?,
        );
        if (fromKey != key) continue;
        found.putIfAbsent(
          ExerciseCatalog.identity(e.name, e.exerciseId),
          () => ExerciseCatalog.label(e.name, e.exerciseId),
        );
      }
    }
    final mapped = <String>[
      ...?workoutPresetSubstitutions[label],
      for (final entry in workoutPresetSubstitutions.entries)
        if (entry.value.contains(label)) entry.key,
    ];
    for (final name in mapped) {
      final definition = ExerciseCatalog.findByName(name);
      if (definition == null) continue;
      found.putIfAbsent(definition.id, () => definition.name);
    }
    found.remove(key);
    final inWorkout = {
      for (final e in currentSession().exercises)
        ExerciseCatalog.identity(e.name, e.exerciseId),
    };
    return [
      for (final entry in found.entries)
        if (!inWorkout.contains(entry.key))
          (name: entry.value, exerciseId: entry.key),
    ];
  }

  /// The plan's template for the exercise at [index] in [session], matched
  /// by identity and occurrence, or null when the plan does not list it.
  ExerciseTemplate? templateFor(WorkoutSession session, int index) {
    final key = ExerciseCatalog.identity(
      session.exercises[index].name,
      session.exercises[index].exerciseId,
    );
    final occurrence =
        session.exercises
            .take(index)
            .where((e) => ExerciseCatalog.identity(e.name, e.exerciseId) == key)
            .length;
    var seen = 0;
    for (final template in livePlan.exercises) {
      if (ExerciseCatalog.identity(template.name, template.exerciseId) != key) {
        continue;
      }
      if (seen++ == occurrence) return template;
    }
    return null;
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
