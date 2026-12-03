part of 'workout_controller.dart';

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

/// Where a plan can go once its block's last week is logged, for the
/// boundary choices. Read again whenever the training structure changes.
class TrainingBoundaryChoices {
  /// The finished week, or null once progress has no active week.
  final TrainingWeek? source;
  final String? blockName;

  /// The next week, when the block already supplies it.
  final TrainingWeek? supplied;

  /// True when the block was made longer after this workout reached its
  /// end: the next week is already planned, just not allocated yet.
  final bool planned;

  /// The block after this one, and its first week, when there is one.
  final TrainingBlock? nextBlock;
  final TrainingWeek? nextWeek;

  /// True once progress has moved on since the choices were offered.
  final bool stale;

  const TrainingBoundaryChoices._({
    required this.source,
    required this.blockName,
    required this.supplied,
    required this.planned,
    required this.nextBlock,
    required this.nextWeek,
    required this.stale,
  });
}

/// Training blocks and weeks: the [WorkoutController] actions that change
/// the split's structure or the workout's progress through it. A part of the
/// controller's library, so it shares the controller's draft without
/// widening its API.
extension WorkoutTrainingActions on WorkoutController {
  /// Saves the workout, then runs a structure [write] with [label] on the
  /// progress line, and reloads the structure after it.
  Future<T> structureMutation<T>(
    Future<T> Function() write, {
    String label = 'Saving blocks',
  }) async {
    if (timerAction != null || !await autoSave() || _disposed) {
      throw StateError('Save the workout before changing blocks.');
    }
    // Held now: the screen may be gone by the time the write ends.
    final sessions = _sessions();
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
      // A structure change can tombstone logged workouts (a deleted week or
      // block) before a later step throws, or the screen can close after it.
      // The provider's list is kept a row at a time, so reload it whatever
      // happened; History, Stats and Home read it. Before timerAction clears,
      // so the workout screen's own listener skips it.
      sessions.loadSessions();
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

  /// Tidies up after [deletion]: dismisses the timer notification of a draft
  /// that was deleted. ([structureMutation] has already reloaded the sessions.)
  Future<void> settleRemovedWeek(WeekDeletion deletion) async {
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

  /// The boundary choices offered at progress [revision].
  TrainingBoundaryChoices boundaryChoices(String revision) {
    final current = progress;
    final source = current == null ? null : _weekById[current.activeWeekId];
    final supplied =
        source == null
            ? <TrainingWeek>[]
            : (training.weeksByBlock[source.blockId] ?? <TrainingWeek>[])
                .where(
                  (w) =>
                      w.number == source.number + 1 &&
                      w.number <=
                          (training
                                  .blockById[source.blockId]
                                  ?.plannedWeekCount ??
                              w.number),
                )
                .toList();
    final planned =
        source != null &&
        supplied.isEmpty &&
        (training.blockById[source.blockId]?.plannedWeekCount ?? 0) >
            source.number;
    final blockIndex =
        source == null ? -1 : _blocks.indexWhere((b) => b.id == source.blockId);
    final nextBlock =
        blockIndex >= 0 && blockIndex + 1 < _blocks.length
            ? _blocks[blockIndex + 1]
            : null;
    return TrainingBoundaryChoices._(
      source: source,
      blockName:
          source == null ? null : training.blockById[source.blockId]?.name,
      supplied: supplied.firstOrNull,
      planned: planned,
      nextBlock: nextBlock,
      nextWeek:
          nextBlock == null ? null : _weeksByBlock[nextBlock.id]?.firstOrNull,
      stale:
          current?.revision != revision ||
          current?.state != WorkoutProgressState.awaitingBoundary,
    );
  }

  /// Moves on to [destinationWeekId] from the block's end at [revision].
  Future<void> chooseBoundary(String revision, String destinationWeekId) =>
      progression.chooseBoundary(
        planId: plan.id!,
        expectedRevision: revision,
        destinationWeekId: destinationWeekId,
      );

  /// Adds the next week to the block, from its end at [revision].
  Future<void> extendBoundary(String revision) =>
      progression.extendBoundary(planId: plan.id!, expectedRevision: revision);

  /// Starts a new block after this one, from its end at [revision].
  Future<TrainingBlock> createBoundary(
    String revision,
    String name,
    int weekCount,
  ) => progression.createBoundary(
    planId: plan.id!,
    expectedRevision: revision,
    name: name,
    weekCount: weekCount,
  );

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
