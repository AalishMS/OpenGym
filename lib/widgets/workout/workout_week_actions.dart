import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/exercise_template.dart';
import '../../models/training_block.dart';
import '../../models/training_week.dart';
import '../../models/workout_progress.dart';
import '../../providers/settings_provider.dart';
import '../../providers/workout_controller.dart';
import '../../providers/workout_plan_provider.dart';
import '../../services/block_program.dart';
import '../../services/hive_service.dart';
import '../../theme/app_theme.dart';
import '../motion/app_modals.dart';
import 'block_program_sheets.dart';
import 'block_review_sheet.dart';
import 'training_block_dialogs.dart';
import 'training_block_strip.dart';
import 'training_boundary_prompt.dart';
import 'workout_confirm_dialogs.dart';
import 'workout_dialogs.dart';

/// The workout screen's training block and week flows: the week bar and
/// what its controls open, Continue on a logged workout, and the choices at
/// the end of a block. Mixed into the screen's State, so the flows keep its
/// context and lifetime.
mixin WorkoutWeekActions<T extends StatefulWidget> on State<T> {
  /// The workout the flows act on.
  WorkoutController get workout;

  bool _boundaryShowing = false;

  /// Fixed block and Add week controls frame the scrolling week tabs.
  Widget buildWeekBar() => SafeArea(
    top: false,
    child: TrainingBlockStrip(
      blocks: workout.blocks,
      weeksByBlock: workout.weeksByBlock,
      selectedWeekId: workout.currentWeek,
      enabled:
          !workout.isSaving &&
          !workout.isNavigating &&
          workout.timerAction == null,
      canAddWeek: workout.canAddWeek,
      activeWeekId: workout.progress?.activeWeekId,
      onSelectWeek: workout.selectWeek,
      onSelectBlock: workout.selectBlock,
      onEditBlock: _editBlock,
      onReorderBlocks: _reorderBlocks,
      onAddWeek: _addWeek,
      onDeleteWeek: workout.plan.id == null ? null : _showWeekActions,
      onCreateBlock: _createBlock,
      onProgramBlock: workout.plan.id == null ? null : _programBlock,
      onReviewBlock: workout.plan.id == null ? null : _reviewBlock,
      onRepeatBlock: workout.plan.id == null ? null : _repeatBlock,
    ),
  );

  TrainingBlock? _block(String blockId) =>
      workout.blocks.where((b) => b.id == blockId).firstOrNull;

  int _lengthOf(TrainingBlock block) => trainingBlockLength(
    block,
    workout.training.weeksByBlock[block.id] ?? const <TrainingWeek>[],
  );

  /// The number of [block]'s week on screen, else the plan's active week if
  /// it is in [block]; null when neither is.
  int? _weekShownIn(TrainingBlock block) {
    final weeks = workout.weeksByBlock[block.id] ?? const <TrainingWeek>[];
    for (final id in [workout.currentWeek, workout.progress?.activeWeekId]) {
      final match = weeks.where((w) => w.id == id).firstOrNull;
      if (match != null) return match.number;
    }
    return null;
  }

  Future<void> _programBlock(String blockId) async {
    final block = _block(blockId);
    if (block == null) return;
    final plans = context.read<WorkoutPlanProvider>();
    final edit = await showBlockProgramEditor(
      context,
      block: block,
      weekCount: _lengthOf(block),
      initial: BlockProgram.of(workout.livePlan, blockId),
      planName: workout.livePlan.name,
      openWeek: _weekShownIn(block),
      plannedSets: _typicalSets(workout.livePlan.exercises),
    );
    if (edit == null || !mounted) return;
    try {
      await workout.saveBlockProgram(
        blockId,
        edit.program,
        allPlans: edit.allPlans,
        plans: plans,
      );
    } catch (error) {
      debugPrint('Saving program failed: $error');
      if (mounted) _showWeekMessage('Couldn\'t save the program. Try again.');
      return;
    }
    if (mounted) _showWeekMessage('Program saved');
  }

  Future<void> _reviewBlock(String blockId) async {
    final block = _block(blockId);
    if (block == null) return;
    final plan = workout.livePlan;
    await showBlockReview(
      context,
      block: block,
      compared: BlockReview.comparedWith(plan, block, workout.blocks),
      weeks: BlockReview.build(
        plan: plan,
        block: block,
        blocks: workout.blocks,
        weeksByBlock: workout.training.weeksByBlock,
        sessions: HiveService.getCompletedSessions(splitId: plan.splitId),
        weekCount: _lengthOf(block),
      ),
      unit: SettingsProvider.unitOf(context, listen: false),
      planName: plan.name,
    );
  }

  Future<void> _repeatBlock(String blockId) async {
    final block = _block(blockId);
    if (block == null) return;
    final plans = context.read<WorkoutPlanProvider>();
    final weekCount = _lengthOf(block);
    final choice = await showRepeatBlockDialog(
      context,
      block: block,
      weekCount: weekCount,
    );
    if (choice == null || !mounted) return;
    final TrainingBlock created;
    try {
      created = await workout.repeatBlock(
        block,
        name: choice.name,
        weekCount: weekCount,
        loadPercent: choice.loadPercent,
        plans: plans,
      );
    } catch (error) {
      debugPrint('Repeating block failed: $error');
      if (mounted) _showWeekMessage('Could not finish copying the block. Check your blocks.');
      return;
    }
    if (!mounted) return;
    final first = workout.weeksByBlock[created.id]?.firstOrNull;
    if (first != null) await workout.selectWeek(first.id);
  }

  Future<void> _createBlock() async {
    final result = await TrainingBlockDialogs.create(
      context,
      onSave: workout.createBlock,
    );
    if (result == null || !mounted) return;
    final first = workout.weeksByBlock[result.id]?.firstOrNull;
    if (first != null) await workout.selectWeek(first.id);
  }

  /// The plus always answers. At a finished block it opens the boundary
  /// choices, going to the finished week first if another one is on screen;
  /// before that it says which log unlocks the next week.
  Future<void> _addWeek(String blockId) async {
    final progress = workout.progress;
    final active =
        progress == null ? null : workout.weekById[progress.activeWeekId];
    if (progress == null ||
        active == null ||
        !workout.weeks.contains(active.id)) {
      _showWeekMessage('Weeks unlock as you log workouts.');
      return;
    }
    if (progress.state != WorkoutProgressState.awaitingBoundary) {
      _explainLockedWeeks(active);
      return;
    }
    if (active.id != workout.currentWeek) {
      await workout.selectWeek(active.id);
      if (!mounted || active.id != workout.currentWeek) return;
    } else if (!await workout.autoSave() || !mounted) {
      return;
    }
    await maybeBoundaryPrompt();
  }

  void _explainLockedWeeks(TrainingWeek active) {
    final number = active.number;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(workout.lockedWeeksMessage(active)),
          action:
              active.id == workout.currentWeek
                  ? null
                  : SnackBarAction(
                    label: 'Go to Week $number',
                    textColor: accentColor(context),
                    onPressed: () => workout.selectWeek(active.id),
                  ),
        ),
      );
  }

  Future<void> _editBlock(String blockId) async {
    final block = workout.blocks.where((b) => b.id == blockId).firstOrNull;
    if (block == null) return;
    final splitId = workout.plan.splitId!;
    final lifecycle = TrainingBlockLifecycle.of(
      workout.structure,
      splitId: splitId,
      delete: (block) => workout.deleteBlock(block.id),
    );
    final lifecycleOn = lifecycle.available();
    final blocker = lifecycleOn ? lifecycle.deleteBlocker(block) : null;
    final viewed = workout.weeks.isEmpty ? null : workout.currentWeek;
    final result = await TrainingBlockDialogs.edit(
      context,
      block,
      currentWeekCount: trainingBlockLength(
        block,
        workout.training.weeksByBlock[blockId] ?? const <TrainingWeek>[],
      ),
      minimumWeekCount: lifecycleOn ? lifecycle.minimumWeekCount(block) : null,
      onSave: (name, count) => workout.updateBlock(blockId, name, count),
      onDelete: lifecycleOn ? () => lifecycle.delete(block) : null,
      deleteUnavailableReason:
          blocker == null ? null : TrainingBlockDialogs.blockerMessage(blocker),
    );
    if (!mounted || result is! TrainingBlockDeleted) return;
    workout.forgetViewedWeek(blockId);
    // A workout can view a block other than the one its progress is in. When
    // that block is deleted, return to the workout's active week.
    if (viewed != null && !workout.weeks.contains(viewed)) {
      workout.selectProgress();
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('${result.name} deleted')));
  }

  Future<void> _reorderBlocks() => TrainingBlockDialogs.reorder(
    context,
    workout.blocks,
    onSave: workout.reorderBlocks,
  );

  void _showWeekActions(String weekId) {
    final week = workout.weekById[weekId];
    if (week == null) return;
    WorkoutDialogs.showWeekActions(
      context,
      week: week.number,
      blockName: workout.blocks.firstWhere((b) => b.id == week.blockId).name,
      onRepeat: workout.canRepeatWeek(weekId)
          ? () => workout.repeatWeek(weekId)
          : null,
      onDelete: () => _deleteWeek(weekId),
    );
  }

  void _showWeekMessage(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  /// Deletes this workout's logs in a week and hides its tab. The week itself
  /// is shared across the split, so other workouts keep theirs.
  Future<void> _deleteWeek(String weekId) async {
    final planId = workout.plan.id;
    if (planId == null || workout.timerAction != null || workout.isNavigating) {
      return;
    }
    // An autosave still in flight would write the week back after the delete.
    final pendingSave = workout.pendingSave;
    if (pendingSave != null) await pendingSave;
    if (!mounted) return;
    final deletion = workout.checkWeekDeletion(planId, weekId);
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
    if (deletion.selected) workout.dropDraftEdits();
    try {
      await workout.removeWeek(planId, weekId);
    } catch (_) {
      if (mounted) _showWeekMessage("Couldn't delete the week. Try again.");
      return;
    }
    if (!mounted) return;
    // A block left with no reached weeks still offers its first week as a
    // browsing entry, so the deleted tab can survive the reload. Follow
    // progress instead of leaving the deleted week on screen.
    if (deletion.selected) workout.selectProgress();
    await workout.settleRemovedWeek(deletion);
  }

  Future<void> continueCompleted() async {
    final session = workout.currentSession();
    final revision = workout.progress?.revision;
    if (revision == null) return;
    final confirmed = await WorkoutConfirmDialogs.continueCompleted(context);
    if (!confirmed || !mounted) return;
    try {
      await workout.continueCompleted(session, revision);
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

  /// Offers where the plan goes next once its block's last week is logged.
  Future<void> maybeBoundaryPrompt() async {
    if (!mounted ||
        workout.weeks.isEmpty ||
        _boundaryShowing ||
        workout.progress?.state != WorkoutProgressState.awaitingBoundary ||
        workout.progress?.activeWeekId != workout.currentWeek) {
      return;
    }
    _boundaryShowing = true;
    final revision = workout.progress!.revision;
    try {
      await showAppSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder:
            (sheet) =>
                TrainingBoundaryPrompt(controller: workout, revision: revision),
      );
    } finally {
      _boundaryShowing = false;
    }
  }
}

/// The working-set count most of a plan's [exercises] use, where a program's
/// set keys step from while a week keeps the plan's own count.
int _typicalSets(List<ExerciseTemplate> exercises) {
  final counts = <int, int>{};
  for (final exercise in exercises) {
    counts.update(exercise.sets, (n) => n + 1, ifAbsent: () => 1);
  }
  if (counts.isEmpty) return 3;
  final most = counts.entries.reduce((a, b) => b.value > a.value ? b : a);
  return most.key.clamp(1, 10);
}
