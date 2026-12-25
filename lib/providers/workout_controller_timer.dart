part of 'workout_controller.dart';

/// The session clock, logging and discarding: the [WorkoutController]
/// actions that start, pause and finish a workout and keep the timer
/// notification in step. A part of the controller's library, so it shares
/// the controller's draft without widening its API.
extension WorkoutTimerActions on WorkoutController {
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
  Future<WorkoutCompletionResult?> complete(
    WorkoutSession draft, {
    required bool confirmRemaining,
  }) async {
    final provider = _sessions();
    if (!await autoSave() || _disposed) return null;
    if (!canUseTimer(draft)) return null;
    final result = await progression.complete(
      draft.id!,
      expectedDraft: draft,
      confirmRemaining: confirmRemaining,
    );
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
    final stored =
        draft.id == null ? null : HiveService.getSessionById(draft.id!);
    if (stored != null && stored.isCompleted && stored.deletedAt == null) {
      // Another device logged it while this one was asking.
      _weekSessions[currentWeek] = stored;
      _hasUnsavedChanges = false;
      _notify();
      showMessage('This workout was finished on another device.');
      return;
    }
    if (draft.id != null) {
      await _sessions().deleteSession(draft.id!);
      final notification =
          await WorkoutTimerNotificationService.instance.snapshot();
      if (notification?.sessionId == draft.id) {
        await WorkoutTimerNotificationService.instance.dismiss();
      }
    }
    final clean = _loggedIn(currentWeek) ?? _initializeSession();
    _weekSessions[currentWeek] = clean;
    _hasUnsavedChanges = false;
    _notify();
  }

  /// Deletes the logged workout [id], once any save in flight has landed
  /// (it would otherwise write the log back). [sessions] is read by the
  /// caller before it asks, so the delete doesn't depend on the screen still
  /// being mounted.
  Future<void> deleteLog(String id, WorkoutSessionProvider sessions) async {
    final pending = _saveFuture;
    if (pending != null) await pending;
    await sessions.deleteSession(id);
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
}
