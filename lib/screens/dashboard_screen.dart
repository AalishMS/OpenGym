import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/workout_plan.dart';
import '../models/workout_session.dart';
import '../navigation/open_workout.dart';
import '../navigation/workout_destination.dart';
import '../providers/settings_provider.dart';
import '../providers/split_provider.dart';
import '../providers/workout_plan_provider.dart';
import '../providers/workout_session_provider.dart';
import '../services/exercise_catalog.dart';
import '../services/hive_service.dart';
import '../theme/app_theme.dart';
import '../theme/breakpoints.dart';
import '../theme/spacing.dart';
import '../utils/format.dart';
import '../utils/memo.dart';
import '../utils/plan_stats.dart';
import '../widgets/app_button.dart';
import '../widgets/app_header.dart';
import '../widgets/dashboard/dashboard_panel.dart';
import '../widgets/dashboard/last_session_tile.dart';
import '../widgets/dashboard/plan_status_tile.dart';
import '../widgets/dashboard/progression_sparkline.dart';
import '../widgets/dashboard/recent_prs_tile.dart';
import '../widgets/dashboard/stat_tile.dart';
import '../widgets/splits/preset_browser_dialog.dart';
import '../widgets/statistics/workout_heatmap.dart';
import '../widgets/tab_gate.dart';
import 'plan_editor_screen.dart';

/// Desktop overview: everything the phone spreads across four tabs, on one
/// screen. Reachable from the sidebar only — the phone bottom bar has no room
/// for it, and [AppShell] clamps to Home below [Breakpoints.medium].
///
/// It is drawn as Stats and Home are: raised panels with sentence-case titles,
/// rows ruled by hairlines, figures in primary ink and Stats' own calendar.
///
/// All numbers are derived from data the app already computes; nothing here
/// introduces a new source of truth.
///
/// It is built only once it is first shown, and holds still while another tab
/// or a pushed screen is in front, so a phone, which never shows it, never
/// pays for it.
class DashboardScreen extends StatefulWidget {
  /// Whether the Dashboard is the screen on show.
  final bool active;

  const DashboardScreen({this.active = true, super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  /// Each figure is worked out once per change to the sessions, not on every
  /// build. Several of them read the history.
  final _prEntries = Memo<List<PrEntry>>();
  final _planStats = Memo<List<PlanStat>>();
  final _thisWeek = Memo<int>();
  final _prsTracked = Memo<int>();
  final _progression = Memo<Widget>();

  @override
  Widget build(BuildContext context) =>
      TabGate(active: widget.active, lazy: true, builder: _buildDashboard);

  Widget _buildDashboard(BuildContext context) {
    final sessions = context
        .select<WorkoutSessionProvider, List<WorkoutSession>>(
          (p) => p.sessions,
        );
    final plans = context.watch<WorkoutPlanProvider>().plans;
    final splitId =
        context.watch<SplitProvider?>()?.activeSplitId ??
        (sessions.isEmpty ? null : sessions.first.splitId);

    return Scaffold(
      backgroundColor: backgroundColor(context),
      appBar: const AppHeader(
        automaticallyImplyLeading: false,
        title: Text('Dashboard'),
      ),
      body:
          plans.isEmpty && sessions.isEmpty
              ? const _EmptyState()
              : _buildBody(context, sessions, plans, splitId),
    );
  }

  Widget _buildBody(
    BuildContext context,
    List<WorkoutSession> sessions,
    List<WorkoutPlan> plans,
    String? splitId,
  ) {
    final prEntries = _prEntries([
      sessions,
    ], () => PrEntry.fromSessions(sessions));
    final planStats = _planStats([
      plans,
      sessions,
    ], () => PlanStat.compute(plans, sessions));
    final firstDayOfWeek = SettingsProvider.weekStartOf(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        // Two-up panels need room for both columns to stay readable; below that
        // (a narrowed desktop window mid-resize) everything stacks.
        final wide = constraints.maxWidth >= Breakpoints.medium - 180;

        return SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Breakpoints.expanded),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _kpiRow(
                    context,
                    wide: wide,
                    totalWorkouts: sessions.length,
                    thisWeek: _thisWeek(
                      [
                        sessions,
                        splitId,
                        firstDayOfWeek,
                        DateUtils.dateOnly(DateTime.now()),
                      ],
                      () => HiveService.getWorkoutsThisWeek(
                        splitId,
                        firstDayOfWeek: firstDayOfWeek,
                      ),
                    ),
                    prsTracked: _prsTracked([
                      sessions,
                      splitId,
                    ], () => HiveService.getAllExercisePRs(splitId).length),
                    totalPlans: plans.length,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  if (sessions.isNotEmpty)
                    _lastSessionPanel(context, sessions.first, plans),
                  if (sessions.isNotEmpty)
                    const SizedBox(height: AppSpacing.lg),
                  _twoUp(
                    wide: wide,
                    // Stats' calendar as it stands: the same week start, the
                    // same trained-or-not days, summary and legend.
                    left: DashboardPanel(
                      title: 'Activity',
                      child: WorkoutHeatmap(
                        sessions: sessions,
                        firstDayOfWeek: firstDayOfWeek,
                      ),
                    ),
                    right: DashboardPanel(
                      title: 'Recent records',
                      caption: countOf(prEntries.length, 'lift'),
                      child:
                          prEntries.isEmpty
                              ? const DashboardEmptyLine('No records yet')
                              : RecentPrsTile(entries: prEntries),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  _twoUp(
                    wide: wide,
                    left: DashboardPanel(
                      title: 'Your plans',
                      caption: countOf(plans.length, 'plan'),
                      child:
                          planStats.isEmpty
                              ? const DashboardEmptyLine('No plans yet')
                              : PlanStatusTile(
                                stats: planStats,
                                planCount: plans.length,
                                onOpen:
                                    (stat) => _openPlan(
                                      context,
                                      stat.planIndex,
                                      stat.plan,
                                    ),
                              ),
                    ),
                    right: _progression([
                      sessions,
                      splitId,
                    ], () => _progressionPanel(context, sessions, splitId)),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _kpiRow(
    BuildContext context, {
    required bool wide,
    required int totalWorkouts,
    required int thisWeek,
    required int prsTracked,
    required int totalPlans,
  }) {
    final tiles = [
      StatTile(label: 'Total workouts', value: '$totalWorkouts'),
      StatTile(label: 'Workouts this week', value: '$thisWeek'),
      StatTile(label: 'Personal records', value: '$prsTracked'),
      StatTile(label: 'Plans', value: '$totalPlans'),
    ];

    // Equal heights, so a label that wraps at large text doesn't leave its
    // neighbours short.
    Widget row(List<Widget> items) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.sm),
            Expanded(child: items[i]),
          ],
        ],
      ),
    );

    if (wide) return row(tiles);

    // 2 × 2 when there's no room for four across.
    return Column(
      children: [
        row(tiles.sublist(0, 2)),
        const SizedBox(height: AppSpacing.sm),
        row(tiles.sublist(2)),
      ],
    );
  }

  Widget _lastSessionPanel(
    BuildContext context,
    WorkoutSession last,
    List<WorkoutPlan> plans,
  ) {
    return DashboardPanel(
      title: 'Last workout',
      action: AppButton.secondary(
        label: last.isCompleted ? 'View workout' : 'Resume',
        onPressed: () {
          openWorkoutDestination(context, WorkoutDestination.session(last.id!));
        },
      ),
      child: LastSessionTile(session: last),
    );
  }

  Widget _progressionPanel(
    BuildContext context,
    List<WorkoutSession> sessions,
    String? splitId,
  ) {
    // Plot whichever exercise has the most logged sessions — the one with the
    // most signal. Counted from the sessions already in memory so this costs a
    // single progression read.
    final counts = <String, int>{};
    final display = <String, String>{};
    for (final session in sessions) {
      for (final exercise in session.exercises) {
        final key = ExerciseCatalog.identity(
          exercise.name,
          exercise.exerciseId,
        );
        display.putIfAbsent(
          key,
          () => ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        );
        counts[key] = (counts[key] ?? 0) + 1;
      }
    }

    if (counts.isEmpty) {
      return const DashboardPanel(
        title: 'Progression',
        child: DashboardEmptyLine('No exercise data yet'),
      );
    }

    final topKey =
        counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    final name = display[topKey]!;
    final progression = HiveService.getExerciseProgression(topKey, splitId);
    final values = progression.map((p) => p['maxWeight'] as double).toList();

    return DashboardPanel(
      title: 'Progression',
      caption: countOf(values.length, 'workout'),
      child: ProgressionSparkline(exercise: name, values: values),
    );
  }

  Widget _twoUp({
    required bool wide,
    required Widget left,
    required Widget right,
  }) {
    if (!wide) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [left, const SizedBox(height: AppSpacing.lg), right],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 3, child: left),
        const SizedBox(width: AppSpacing.lg),
        Expanded(flex: 2, child: right),
      ],
    );
  }

  void _openPlan(BuildContext context, int index, WorkoutPlan plan) {
    openWorkoutDestination(context, WorkoutDestination.active(plan.id!));
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final textSecondary = textSecondaryColor(context);

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('No data yet', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Create a plan and log a workout to fill this in',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: textSecondary),
            ),
            const SizedBox(height: AppSpacing.xxl),
            // Same as the plans empty state: the copy asks for a plan, so the
            // button makes one. Seeding demo data filled the dashboard without
            // ever getting the reader closer to their own numbers.
            AppButton.secondary(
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
            const SizedBox(height: AppSpacing.md),
            AppButton.text(
              label: 'Browse presets',
              onPressed: () {
                PresetBrowserDialog.show(context);
              },
            ),
          ],
        ),
      ),
    );
  }
}
