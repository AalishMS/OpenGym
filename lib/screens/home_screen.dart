import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../data/plan_colors.dart';
import '../models/exercise_template.dart';
import '../models/workout_plan.dart';
import '../models/workout_session.dart';
import '../navigation/open_workout.dart';
import '../navigation/workout_destination.dart';
import '../providers/settings_provider.dart';
import '../providers/split_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../providers/workout_session_provider.dart';
import '../services/hive_service.dart';
import '../services/live_session_index.dart';
import '../services/unfinished_workouts.dart';
import '../services/workout_today.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import '../utils/format.dart';
import '../utils/memo.dart';
import '../utils/plan_stats.dart';
import '../widgets/action_progress.dart';
import '../widgets/app_button.dart';
import '../widgets/app_wordmark.dart';
import '../widgets/coach/coach_button.dart';
import '../widgets/home/delete_plan_dialog.dart';
import '../widgets/home/home_plan_row.dart';
import '../widgets/home/plan_grid.dart';
import '../widgets/home/training_snapshot.dart';
import '../widgets/home/up_next_card.dart';
import '../widgets/motion/app_modals.dart';
import '../widgets/motion/collapsible.dart';
import '../widgets/motion/state_switcher.dart';
import '../widgets/motion/surface_fade.dart';
import '../widgets/persistence_dialog.dart';
import '../widgets/plan_color_picker.dart';
import '../widgets/splits/preset_browser_dialog.dart';
import '../widgets/splits/split_switcher.dart';
import '../widgets/tab_gate.dart';
import '../widgets/workout/training_block_actions.dart';
import '../widgets/workout/training_block_dialogs.dart';
import 'plan_editor_screen.dart';

class HomeScreen extends StatefulWidget {
  final VoidCallback? onOpenWeeklyTraining;
  final ValueChanged<WorkoutSession>? onOpenLastWorkout;
  final GlobalKey? tutorialPlanKey;
  final ScrollController? tutorialScrollController;
  final bool tutorialActive;
  final bool active;
  final int resetRequest;

  const HomeScreen({
    this.onOpenWeeklyTraining,
    this.onOpenLastWorkout,
    this.tutorialPlanKey,
    this.tutorialScrollController,
    this.tutorialActive = false,
    this.active = true,
    this.resetRequest = 0,
    super.key,
  });

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  /// What Home works out from the plans and the completed sessions, kept
  /// until one of them changes. A set logged mid-workout changes neither.
  final _planStats = Memo<List<PlanStat>>();
  final _snapshot = Memo<Widget>();
  bool _managing = false;

  /// Bumped when Manage is cleared for the app rather than by the user (the
  /// tab left, Home reselected, the tour starting). It rekeys the regions
  /// Manage moves, so they settle at once instead of folding open on a page
  /// nobody is looking at, or under a tour that is measuring them.
  int _manageReset = 0;
  bool _splitMenuOpen = false;
  bool _splitMenuBackGesture = false;
  bool _mutatingPlan = false;

  /// Brings what is not a row or a text button back in to the page's own
  /// edges, inside a list laid out wider for those.
  static const _contentEdges = EdgeInsets.symmetric(
    horizontal: HomePlanRow.bleed,
  );

  Future<void> _persistPlanAction({
    required String title,
    required String action,
    required String progress,
    required String message,
    required String success,
    required Future<void> Function() persist,
    bool destructive = false,
    bool startImmediately = false,
  }) async {
    if (_mutatingPlan) return;
    _mutatingPlan = true;
    try {
      final saved = await showAppDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder:
            (_) => PersistenceDialog(
              title: title,
              content: Text(message),
              actionLabel: action,
              progressLabel: progress,
              failureMessage:
                  'Could not ${action.toLowerCase()} the plan. Try again.',
              onPersist: persist,
              destructive: destructive,
              startImmediately: startImmediately,
            ),
      );
      if (saved == true && mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(success)));
      }
    } finally {
      _mutatingPlan = false;
    }
  }

  @override
  void didUpdateWidget(HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active ||
        widget.resetRequest != oldWidget.resetRequest ||
        (widget.tutorialActive && !oldWidget.tutorialActive)) {
      if (_managing) _manageReset++;
      _managing = false;
      _splitMenuBackGesture = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final bg = backgroundColor(context);
    // Capture the layer for this pop: closing the menu synchronously must not
    // let another callback from the same Back also leave Manage.
    final splitMenuInView = _splitMenuOpen;
    final splitId = context.watch<SplitProvider?>()?.activeSplitId;

    return PopScope(
      canPop: !widget.active || (!_managing && !_splitMenuBackGesture),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && widget.active && _splitMenuBackGesture) {
          setState(() => _splitMenuBackGesture = false);
          return;
        }
        if (!didPop && widget.active && _managing && !splitMenuInView) {
          setState(() => _managing = false);
        }
      },
      child: Listener(
        onPointerDown: (_) {
          if (_splitMenuBackGesture != _splitMenuOpen) {
            setState(() => _splitMenuBackGesture = _splitMenuOpen);
          }
        },
        onPointerUp: (_) {
          if (_splitMenuBackGesture) {
            setState(() => _splitMenuBackGesture = false);
          }
        },
        // Android cancels this pointer when it recognizes an edge Back. Keep
        // the menu's ownership until that Back arrives, even though MenuAnchor
        // already closed itself on the outside pointer-down.
        child: Scaffold(
          backgroundColor: bg,
          body: SafeArea(
            top: false,
            child: Column(
              children: [
                _buildHeader(context),
                Expanded(
                  child: Consumer<WorkoutPlanProvider>(
                    builder:
                        // Home's content fades in when it becomes a
                        // different thing: another split's plans, or plans
                        // where there were none (and none where there were
                        // some). Without it, changing split is a cut that
                        // reads like a glitch. The old content goes at once:
                        // crossing, it would hold the tour's keys and scroll
                        // controller a second time and show the last split's
                        // plans as if they could still be opened. It plays
                        // only while Home can be seen, and the split first
                        // loading (from null) simply lands.
                        (context, provider, child) => SurfaceFade(
                          identity:
                              splitId == null
                                  ? null
                                  : (splitId, provider.plans.isEmpty),
                          enabled: widget.active,
                          // Only the content holds still while Home cannot be
                          // seen; it catches up the moment it can.
                          child: TabGate(
                            active: widget.active,
                            revision: (provider.plans, splitId),
                            builder:
                                (context) =>
                                    provider.plans.isEmpty
                                        ? _buildEmptyState(context, provider)
                                        : _buildPlanSection(
                                          context,
                                          provider,
                                          splitId,
                                        ),
                          ),
                        ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final splitProvider = context.watch<SplitProvider?>();
    // Capped first and padded inside the cap, as the plan list is, so the
    // wordmark and the launcher share a left edge once the cap applies.
    return Padding(
      padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
      child: _CappedWidth(
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          child: LayoutBuilder(
            // The title reads as a path; only the split name yields to the
            // trailing Coach action. At large text on a phone the brand
            // shrinks to its share of the row rather than being cut mid-word.
            builder:
                (context, constraints) => Row(
                  children: [
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * 0.4,
                      ),
                      child: const FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: AppWordmark(
                          fontSize: AppFontSize.titleLarge,
                          maxLines: 1,
                        ),
                      ),
                    ),
                    if (splitProvider?.activeSplit != null) ...[
                      const SizedBox(width: AppSpacing.xs),
                      ExcludeSemantics(
                        child: Text(
                          '/',
                          style: Theme.of(
                            context,
                          ).textTheme.titleSmall?.copyWith(
                            color: textSecondaryColor(context),
                            fontSize: AppFontSize.headlineSmall,
                            fontWeight: FontWeight.w400,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: SplitSwitcher(
                            onMenuChanged: (open) {
                              if (mounted) {
                                setState(() => _splitMenuOpen = open);
                              }
                            },
                          ),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    const CoachButton(),
                  ],
                ),
          ),
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, WorkoutPlanProvider provider) {
    final textTheme = Theme.of(context).textTheme;

    return Center(
      child: SingleChildScrollView(
        controller: widget.tutorialScrollController,
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 72,
                height: 72,
                decoration: BoxDecoration(
                  color: accentMutedColor(context),
                  borderRadius: AppRadius.card,
                ),
                child: Icon(
                  LucideIcons.clipboardList,
                  size: 32,
                  color: accentColor(context),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              Text(
                'No plans yet',
                textAlign: TextAlign.center,
                style: textTheme.headlineSmall?.copyWith(
                  color: textPrimaryColor(context),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Build a plan of your own, or start from a preset and make '
                'it yours.',
                textAlign: TextAlign.center,
                style: textTheme.bodyMedium?.copyWith(
                  color: textSecondaryColor(context),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              // The tour spotlights both ways to start, since it names both.
              Column(
                key: widget.tutorialPlanKey,
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: AppButton.primary(
                      label: 'New plan',
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => const PlanEditorScreen.create(),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppButton.text(
                    label: 'Browse presets',
                    onPressed: () {
                      PresetBrowserDialog.show(context);
                    },
                  ),
                  const CoachAskButton(
                    label: 'Build one with the Coach',
                    prompt: 'Build me a plan',
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPlanSection(
    BuildContext context,
    WorkoutPlanProvider provider,
    String? splitId,
  ) {
    final plans = provider.plans;
    final sessions = context
        .select<WorkoutSessionProvider, List<WorkoutSession>>(
          (p) => p.sessions,
        );
    final stats = _planStats([
      plans,
      sessions,
    ], () => PlanStat.compute(plans, sessions));
    final statsByIndex = {for (final stat in stats) stat.planIndex: stat};
    final nextIndex = PlanStat.nextInRotation(stats, plans.length);
    final today = DateTime.now();
    final firstDayOfWeek = SettingsProvider.weekStartOf(context);
    final weekStart = startOfWeek(today, firstDay: firstDayOfWeek);
    final trainedDays = {
      for (final stat in stats)
        if (stat.lastTrained != null &&
            !stat.lastTrained!.isBefore(weekStart) &&
            calendarDaysBetween(stat.lastTrained!, today) >= 0)
          stat.planIndex,
    };
    void actions(int index) =>
        _showPlanOptions(context, plans[index], index, statsByIndex[index]);

    // Built once per change to what it shows and reused by the builder below
    // and by later builds, so a session write (a set logged mid-workout)
    // doesn't recount the week.
    final snapshot = _snapshot(
      [
        plans,
        sessions,
        splitId,
        firstDayOfWeek,
        DateUtils.dateOnly(today),
        widget.onOpenWeeklyTraining,
        widget.onOpenLastWorkout,
      ],
      () => TrainingSnapshot(
        // Another split's week is not this week changing, so its bars are
        // simply there instead of growing out of the last split's.
        key: ValueKey(splitId),
        plans: plans,
        sessions: sessions,
        onOpenWeeklyTraining: widget.onOpenWeeklyTraining,
        onOpenLastWorkout: widget.onOpenLastWorkout,
        firstDayOfWeek: firstDayOfWeek,
      ),
    );

    // Which workout is live comes from the live-session index, the one place
    // that follows every session write (finishing a workout, sync) without
    // rescanning them. The card and the plan list read it together: the plan
    // the card offers to resume is the one the list marks, and no other plan
    // claims to be next. It rebuilds when the live workout changes, not for
    // each set logged in it.
    final index = HiveService.liveSessionIndex();
    return ValueListenableBuilder<LiveRef?>(
      valueListenable: index.ref,
      builder: (context, _, _) {
        // `ref` only says when to rebuild; the workout is read here, against
        // the clock, so one past the pause window is not shown as live. One
        // with sets ticked and no timer is as much in progress as a timed one.
        final live = index.underway;
        final liveIndex =
            live?.planId == null
                ? -1
                : plans.indexWhere((plan) => plan.id == live!.planId);
        final inProgress = liveIndex >= 0;
        final upNext = inProgress ? liveIndex : nextIndex;
        // The live session itself, not the plan's current week: a paused
        // workout can sit in an earlier week than the one the plan would open
        // now. Resume and the row marked *In progress* both open it.
        void resume() => openWorkoutDestination(
          context,
          WorkoutDestination.session(live!.id!),
          requireIncomplete: true,
          heroTag: UpNextCard.heroTagFor(plans[liveIndex]),
        );

        HomePlanStatus statusOf(int index) {
          if (index == liveIndex) return HomePlanStatus.inProgress;
          return trainedDays.contains(index)
              ? HomePlanStatus.done
              : HomePlanStatus.none;
        }

        return _CappedWidth(
          child: ListView(
            controller: widget.tutorialScrollController,
            // The list runs a row's bleed past the content on both sides, so
            // the rows and the text buttons take taps out to their own edge
            // while what they show meets the launcher's.
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg - HomePlanRow.bleed,
              AppSpacing.sm,
              AppSpacing.lg - HomePlanRow.bleed,
              AppSpacing.xl,
            ),
            children: [
              // Manage folds the week's summary away so the plans rise to
              // the top, and unfolds it on Done.
              Collapsible(
                key: ValueKey('summary-$_manageReset'),
                open: !_managing,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: _contentEdges,
                      child: UpNextCard(
                        plan: plans[upNext],
                        day: upNext + 1,
                        workoutCount: plans.length,
                        inProgress: inProgress,
                        onStart:
                            inProgress
                                ? resume
                                : () => _openWorkout(
                                  context,
                                  plans[nextIndex],
                                  nextIndex,
                                  startTimer: true,
                                  heroTag: UpNextCard.heroTagFor(
                                    plans[nextIndex],
                                  ),
                                ),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    snapshot,
                    const SizedBox(height: AppSpacing.sm),
                  ],
                ),
              ),
              Row(
                children: [
                  const SizedBox(width: HomePlanRow.bleed),
                  Expanded(
                    child: _SectionHeading(
                      title: 'Your plans',
                      count: plans.length,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  TextButton(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: HomePlanRow.bleed,
                        vertical: AppSpacing.sm,
                      ),
                    ),
                    onPressed: () => setState(() => _managing = !_managing),
                    child: StateSwitcher(
                      key: ValueKey('manage-label-$_manageReset'),
                      animateSize: true,
                      alignment: Alignment.center,
                      child: Text(
                        _managing ? 'Done' : 'Manage',
                        key: ValueKey(_managing),
                      ),
                    ),
                  ),
                ],
              ),
              // The quiet rows and Manage's cards with their grips cross in
              // place, in step with the summary folding above them.
              StateSwitcher(
                key: ValueKey('plans-$_manageReset'),
                animateSize: true,
                child:
                    _managing
                        ? Column(
                          key: const ValueKey('plan-grid'),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: AppSpacing.sm),
                            // Manage is for arranging plans: a tap opens the
                            // plan's actions, never a workout, so a grab that
                            // misses the grip changes nothing.
                            Padding(
                              padding: _contentEdges,
                              child: PlanGrid(
                                plans: plans,
                                stats: statsByIndex,
                                onOpen: actions,
                                onShowActions: actions,
                                onMove:
                                    (fromId, toId) =>
                                        _movePlan(context, fromId, toId),
                              ),
                            ),
                          ],
                        )
                        : Column(
                          key: const ValueKey('plan-rows'),
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const _PlanRule(),
                            for (
                              var index = 0;
                              index < plans.length;
                              index++
                            ) ...[
                              if (index > 0) const _PlanRule(),
                              HomePlanRow(
                                key: ValueKey(plans[index].id),
                                plan: plans[index],
                                workoutNumber: index + 1,
                                workoutCount: plans.length,
                                status: statusOf(index),
                                onOpen:
                                    index == liveIndex
                                        ? resume
                                        : () => _openWorkout(
                                          context,
                                          plans[index],
                                          index,
                                        ),
                                onShowActions: () => actions(index),
                              ),
                            ],
                          ],
                        ),
              ),
              const SizedBox(height: AppSpacing.sm),
              // The plus meets the page's left edge, as the plan markers do.
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: widget.tutorialPlanKey,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      HomePlanRow.bleed,
                      AppSpacing.sm,
                      AppSpacing.lg,
                      AppSpacing.sm,
                    ),
                  ),
                  icon: const Icon(LucideIcons.plus, size: 18),
                  label: const Text('New plan'),
                  onPressed:
                      () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const PlanEditorScreen.create(),
                        ),
                      ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _movePlan(
    BuildContext context,
    String fromId,
    String toId,
  ) async {
    final provider = context.read<WorkoutPlanProvider>();
    final plans = provider.plans;
    final oldIndex = plans.indexWhere((plan) => plan.id == fromId);
    final newIndex = plans.indexWhere((plan) => plan.id == toId);
    if (oldIndex < 0 || newIndex < 0 || oldIndex == newIndex) return;
    try {
      await provider.reorderPlans(oldIndex, newIndex);
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save plan order')),
        );
      }
    }
  }

  void _movePlanOneStep(BuildContext context, String planId, int step) {
    final plans = context.read<WorkoutPlanProvider>().plans;
    final index = plans.indexWhere((plan) => plan.id == planId);
    final target = index + step;
    if (index < 0 || target < 0 || target >= plans.length) return;
    _movePlan(context, planId, plans[target].id!);
  }

  /// Opens [plan]'s workout. Only *Start workout* passes [startTimer]: a tap
  /// on a plan's row is a look at it.
  void _openWorkout(
    BuildContext context,
    WorkoutPlan plan,
    int index, {
    bool startTimer = false,
    String? heroTag,
  }) {
    openWorkoutDestination(
      context,
      WorkoutDestination.active(plan.id!),
      startTimer: startTimer,
      heroTag: heroTag,
    );
  }

  /// `4 exercises · last trained yesterday`, for the plan menu's header.
  String _planSummary(WorkoutPlan plan, PlanStat? stat) {
    final exercises = countOf(plan.exercises.length, 'exercise');
    final last = stat?.lastTrained;
    if (last == null) return '$exercises · not trained yet';
    return '$exercises · last trained ${formatDaysAgo(last).toLowerCase()}';
  }

  void _showPlanOptions(
    BuildContext context,
    WorkoutPlan plan,
    int index,
    PlanStat? stat,
  ) {
    if (_mutatingPlan) return;
    final planColor = planColorOf(plan.planColor, context);
    final planCount = context.read<WorkoutPlanProvider>().plans.length;
    final border = hairlineColor(context);
    final textPrimary = textPrimaryColor(context);
    final textSecondary = textSecondaryColor(context);

    // A sheet rather than a dialog: it rises from where the thumb already is,
    // and the theme gives it the surface colour and the sheet radius.
    showAppSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder:
          (ctx) => SingleChildScrollView(
            child: Padding(
              // Bottom inset only — the drag handle spaces the top, and the
              // header and rows carry their own horizontal padding, so the two
              // rules run full-bleed.
              padding: EdgeInsets.only(
                bottom: MediaQuery.paddingOf(ctx).bottom + AppSpacing.md,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // The header names what you long-pressed and echoes the card's
                  // colour bar, so there's no doubt which plan is about to change.
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      0,
                      AppSpacing.lg,
                      AppSpacing.md,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 3,
                          height: 28,
                          decoration: BoxDecoration(
                            color: planColor,
                            borderRadius: AppRadius.micro,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                titleCase(plan.name),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleSmall
                                    ?.copyWith(color: textPrimary),
                              ),
                              const SizedBox(height: AppSpacing.xxs),
                              Text(
                                _planSummary(plan, stat),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.bodySmall
                                    ?.copyWith(color: textSecondary),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, thickness: 1, color: border),
                  _PlanActionRow(
                    icon: LucideIcons.pencil,
                    label: 'Edit plan',
                    color: textPrimary,
                    onTap: () {
                      Navigator.pop(ctx);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => PlanEditorScreen.edit(plan),
                        ),
                      );
                    },
                  ),
                  _PlanActionRow(
                    icon: LucideIcons.copy,
                    label: 'Duplicate plan',
                    color: textPrimary,
                    onTap: () async {
                      if (_mutatingPlan) return;
                      Navigator.pop(ctx);
                      final splitId =
                          plan.splitId ??
                          context.read<SplitProvider?>()?.activeSplitId;
                      if (splitId == null) return;
                      final blockActions = TrainingBlockActions(
                        context: () => context,
                        splitId: splitId,
                        ownerId:
                            () =>
                                plan.userId ??
                                TrainingBlockActions.splitOwner(splitId),
                      );
                      final snapshot = blockActions.load();
                      final selected = await TrainingBlockDialogs.startingWeek(
                        context,
                        blocks: snapshot.blocks,
                        weeksByBlock: snapshot.weeksByBlock,
                        load: blockActions.load,
                        onCreateBlock: blockActions.create,
                        onEditBlock: blockActions.edit,
                        lifecycle: blockActions.lifecycle,
                      );
                      if (selected == null || !context.mounted) return;
                      final copyPlan = WorkoutPlan(
                        splitId: splitId,
                        name: '${plan.name} (Copy)',
                        exercises:
                            plan.exercises
                                .map(
                                  // A fresh copy of every field, guidance,
                                  // pairing and progression included.
                                  (e) => ExerciseTemplate.fromJson(e.toJson()),
                                )
                                .toList(),
                        planColor: plan.planColor,
                        // Its own copy of each block's program.
                        blockPrograms:
                            WorkoutPlan.fromJson(plan.toJson()).blockPrograms,
                      );
                      final provider = context.read<WorkoutPlanProvider>();
                      // The dialog reports a failed save itself.
                      unawaited(
                        _persistPlanAction(
                          title: 'Duplicate plan',
                          action: 'Duplicate',
                          progress: 'Duplicating plan',
                          message:
                              'Creating a copy of “${titleCase(plan.name)}”.',
                          success: 'Plan duplicated',
                          startImmediately: true,
                          persist:
                              () => provider.addPlan(
                                copyPlan,
                                startingWeekId: selected,
                              ),
                        ),
                      );
                    },
                  ),
                  _PlanActionRow(
                    icon: LucideIcons.paintbrush,
                    label: 'Change color',
                    color: textPrimary,
                    // Shows the current value without opening the picker.
                    trailing: Container(
                      width: 12,
                      height: 12,
                      decoration: BoxDecoration(
                        color: planColor,
                        borderRadius: AppRadius.badge,
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      _showColorPickerDialog(context, plan);
                    },
                  ),
                  if (index > 0)
                    _PlanActionRow(
                      icon: LucideIcons.arrowUp,
                      label: 'Move earlier',
                      color: textPrimary,
                      onTap: () {
                        Navigator.pop(ctx);
                        _movePlanOneStep(context, plan.id!, -1);
                      },
                    ),
                  if (index < planCount - 1)
                    _PlanActionRow(
                      icon: LucideIcons.arrowDown,
                      label: 'Move later',
                      color: textPrimary,
                      onTap: () {
                        Navigator.pop(ctx);
                        _movePlanOneStep(context, plan.id!, 1);
                      },
                    ),
                  // A rule and the error colour set the one irreversible action
                  // apart; deleting also asks first, which it never used to.
                  Divider(height: 1, thickness: 1, color: border),
                  _PlanActionRow(
                    icon: LucideIcons.trash2,
                    label: 'Delete plan',
                    color: errorColor(context),
                    onTap: () async {
                      if (_mutatingPlan) return;
                      Navigator.pop(ctx);
                      await _deletePlan(plan);
                    },
                  ),
                ],
              ),
            ),
          ),
    );
  }

  /// Deletes [plan], after settling a workout that is still open in it: with
  /// the plan gone there would be no workout screen to finish it in.
  Future<void> _deletePlan(WorkoutPlan plan) async {
    final plans = context.read<WorkoutPlanProvider>();
    final sessions = context.read<WorkoutSessionProvider>();
    final id = plan.id!;
    final name = titleCase(plan.name);
    final open = UnfinishedWorkouts.ofPlan(id);
    final done = [
      for (final session in open) WorkoutToday.finishCounts(session).performed,
    ].fold(0, (sum, count) => sum + count);
    var finish = false;
    if (done > 0) {
      final answer = await showDeletePlanDialog(
        context,
        planName: name,
        workouts: open.length,
        setsDone: done,
        untouched:
            open
                .where((s) => WorkoutToday.finishCounts(s).performed == 0)
                .length,
      );
      if (answer == null || !mounted) return;
      finish = answer == UnfinishedChoice.finish;
    }
    await _persistPlanAction(
      title: 'Delete plan?',
      action: 'Delete',
      progress: 'Deleting plan',
      message: [
        'Delete “$name”? Workout history will be kept.',
        if (open.isNotEmpty && done == 0)
          'Its unfinished workout has no sets marked done and will be '
              'discarded.',
      ].join('\n\n'),
      success: finish ? 'Workout logged and plan deleted' : 'Plan deleted',
      persist: () async {
        if (open.isNotEmpty) {
          try {
            await UnfinishedWorkouts.settle(id, open, finish: finish);
          } finally {
            sessions.loadSessions();
          }
        }
        await plans.deletePlan(id);
      },
      destructive: true,
      startImmediately: done > 0,
    );
  }

  /// The plan's colour, picked from the same palette as the plan editor.
  /// The dialog closes on save; the new colour on the plan's marker is the
  /// confirmation, so no snackbar repeats it.
  void _showColorPickerDialog(BuildContext context, WorkoutPlan plan) {
    if (_mutatingPlan) return;
    int? selectedColor = plan.planColor;
    bool saving = false;
    bool saved = false;
    String? saveError;

    showAppDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            Future<void> save() async {
              if (saving || saved || _mutatingPlan) return;
              _mutatingPlan = true;
              setDialogState(() {
                saving = true;
                saveError = null;
              });
              try {
                await context.read<WorkoutPlanProvider>().setPlanColor(
                  plan.id!,
                  selectedColor,
                );
                if (!ctx.mounted) return;
                setDialogState(() {
                  saving = false;
                  saved = true;
                });
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (ctx.mounted) Navigator.pop(ctx);
                });
              } catch (error) {
                debugPrint('Failed to save plan color: $error');
                if (ctx.mounted) {
                  setDialogState(() {
                    saving = false;
                    saveError =
                        'Could not save the color. Your selection is still '
                        'here. Try again.';
                  });
                }
              } finally {
                _mutatingPlan = false;
              }
            }

            // A plain Dialog rather than an AlertDialog: the palette lays its
            // swatches out to the width it is given, which an AlertDialog's
            // intrinsic sizing can't ask of it. The title takes the dialog
            // theme's style, so it reads like every other dialog's.
            return PopScope(
              canPop: !saving,
              child: Dialog(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 344),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.lg,
                      AppSpacing.xl,
                      AppSpacing.lg,
                      AppSpacing.lg,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '${titleCase(plan.name)} color',
                          style: DialogTheme.of(ctx).titleTextStyle,
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        PlanColorPicker(
                          selectedColor: selectedColor,
                          enabled: !saving && !saved,
                          onChanged:
                              (value) =>
                                  setDialogState(() => selectedColor = value),
                        ),
                        if (saveError != null) ...[
                          const SizedBox(height: AppSpacing.md),
                          Semantics(
                            liveRegion: true,
                            child: Text(
                              saveError!,
                              style: TextStyle(color: errorColor(ctx)),
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.xl),
                        Wrap(
                          alignment: WrapAlignment.end,
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.sm,
                          children: [
                            AppButton.text(
                              label: 'Cancel',
                              onPressed:
                                  saving || saved
                                      ? null
                                      : () => Navigator.pop(ctx),
                            ),
                            AppButton.primary(
                              label: 'Save',
                              onPressed: saving || saved ? null : save,
                              child:
                                  saving
                                      ? const ActionProgress('Saving color')
                                      : null,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

/// Centres its child and caps it at a phone-and-a-half measure.
///
/// Home is one column of a launcher, a week and a list. Capped only at the
/// desktop width, a tablet stretched the Start button the width of the screen
/// and set each plan's actions a hand-span from its name, so the column stops
/// where a list still reads as one. Header, up-next card, and plans all sit in
/// the same capped measure, so they share one left edge.
class _CappedWidth extends StatelessWidget {
  final Widget child;

  const _CappedWidth({required this.child});

  static const double _measure = 680;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _measure),
        child: child,
      ),
    );
  }
}

/// The hairline between two plans, from one edge of the page's content to
/// the other.
class _PlanRule extends StatelessWidget {
  const _PlanRule();

  @override
  Widget build(BuildContext context) => Divider(
    height: 1,
    indent: HomePlanRow.bleed,
    endIndent: HomePlanRow.bleed,
    color: hairlineColor(context),
  );
}

/// A list heading with its count set beside it as data: `Your plans  6`.
class _SectionHeading extends StatelessWidget {
  final String title;
  final int count;

  const _SectionHeading({required this.title, required this.count});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                color: textPrimaryColor(context),
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '$count',
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              color: textSecondaryColor(context),
            ),
          ),
        ],
      ),
    );
  }
}

/// One row of the long-press plan menu.
///
/// No ground and no outline: the header's colour bar is the only accent in the
/// dialog, so the rows stay quiet and the destructive one is set apart by colour
/// and a rule instead of competing with three identical outlined pills. The
/// splash stays square because the row is a full-bleed strip, not a rounded box.
class _PlanActionRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final Widget? trailing;
  final VoidCallback onTap;

  const _PlanActionRow({
    required this.icon,
    required this.label,
    required this.color,
    required this.onTap,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: AppSpacing.md,
            horizontal: AppSpacing.lg,
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(color: color),
                ),
              ),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}
