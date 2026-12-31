import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';

import '../models/statistics.dart';
import '../models/workout_session.dart';
import '../providers/settings_provider.dart';
import '../providers/split_provider.dart';
import '../providers/training_block_provider.dart';
import '../providers/workout_session_provider.dart';
import '../services/exercise_catalog.dart';
import '../services/statistics_analytics_service.dart';
import '../theme/app_theme.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import '../utils/scroll_to_top.dart';
import '../utils/statistics_format.dart';
import '../widgets/app_header.dart';
import '../widgets/coach/coach_button.dart';
import '../widgets/motion/app_modals.dart';
import '../widgets/motion/entrance.dart';
import '../widgets/motion/page_switcher.dart';
import '../widgets/own_scroll_controller.dart';
import '../widgets/segment_track.dart';
import '../widgets/statistics/block_statistics.dart';
import '../widgets/statistics/lift_list.dart';
import '../widgets/statistics/statistics_widgets.dart';
import '../widgets/statistics/strength_trend.dart';
import '../widgets/statistics/training_overview.dart';
import '../widgets/tab_gate.dart';

enum _StatisticsView { overview, strength, blocks, records }

extension on _StatisticsView {
  String get label => switch (this) {
    _StatisticsView.overview => 'Overview',
    _StatisticsView.strength => 'Lifts',
    _StatisticsView.blocks => 'Blocks',
    _StatisticsView.records => 'Records',
  };

  /// The tab's widget key. It keeps the view's original name, so a renamed
  /// label (Strength became Lifts) doesn't move every finder that taps it.
  String get key => switch (this) {
    _StatisticsView.overview => 'Overview',
    _StatisticsView.strength => 'Strength',
    _StatisticsView.blocks => 'Blocks',
    _StatisticsView.records => 'Records',
  };
}

class StatsScreen extends StatefulWidget {
  final int weeklyTrainingRequest;
  final int visitRequest;

  /// Bumped when the Stats tab is tapped while showing.
  final int scrollToTopRequest;

  /// Whether Stats is the tab on show. While it is not, or while a pushed
  /// screen covers it, it keeps what it last built instead of rebuilding for
  /// each change, and catches up the moment it can be seen.
  final bool active;

  /// Works out every figure on the screen. Replaceable so tests can count
  /// how often it runs.
  final StatisticsAnalyticsService analytics;

  const StatsScreen({
    this.weeklyTrainingRequest = 0,
    this.visitRequest = 0,
    this.scrollToTopRequest = 0,
    this.active = true,
    this.analytics = const StatisticsAnalyticsService(),
    super.key,
  });

  @override
  State<StatsScreen> createState() => StatsScreenState();
}

class StatsScreenState extends State<StatsScreen> {
  StatisticsAnalyticsService get _analytics => widget.analytics;

  // The screen lives in the shell's IndexedStack and rebuilds on every
  // provider notification, even while hidden. Each derived value is kept
  // until one of its own inputs changes. Provider lists are replaced, never
  // mutated, on reload, so identity is a sound key; the workouts themselves
  // key the eligible list so an in-place addition still refreshes.
  final _eligible = _Memo<List<WorkoutSession>>();
  final _directory = _Memo<Map<String, String>>();
  final _records = _Memo<List<RecordEvent>>();
  final _weekly = _Memo<List<WeeklyTrainingValue>>();
  final _lifts = _Memo<List<LiftSummary>>();
  final _blocks = _Memo<List<BlockStatistics>>();

  /// Scrolls the page on screen. Each view arrives as a new page that owns
  /// its controller and starts at the top ([OwnScrollController]): while two
  /// pages trade places both are attached, the one leaving keeps its place,
  /// and no controller ever holds both.
  ScrollController? _pageScroll;
  _StatisticsView _view = _StatisticsView.overview;

  /// The page on screen. A new page for a view chosen here trades places with
  /// the last; [_cut] changes when a view is set from outside (entering the
  /// tab, the Home shortcut, a split switch), and the new page simply appears.
  int _page = 0;
  int _cut = 0;
  bool _pageForward = true;
  StatisticsPeriod _period = StatisticsPeriod.fourWeeks;
  ExerciseMetric _metric = ExerciseMetric.estimatedOneRepMax;
  String? _blockId;
  String? _weeklyExercise;
  String? _progressExercise;
  String? _lastSplit;
  int _recordLimit = 12;

  /// The most stagger steps the rows revealed by *Show earlier records* wait:
  /// three steps and an arrival fill [AppMotion.long].
  static final int _recordStaggerSteps =
      (AppMotion.long - AppMotion.enter).inMicroseconds ~/
      AppMotion.stagger.inMicroseconds;

  /// The first record row revealed by the last *Show earlier records*, for
  /// the one frame those rows are built; they arrive, the rest were there.
  int? _recordsArrivingFrom;
  bool _hasSections = false;

  /// Home's weekly shortcut asks for the week in progress; any other entry
  /// into Stats returns the Overview to the last complete week.
  bool _showCurrentWeek = false;

  @override
  void didUpdateWidget(covariant StatsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.scrollToTopRequest != oldWidget.scrollToTopRequest) {
      scrollToTop(context, _pageScroll);
    }
    final weekly =
        widget.weeklyTrainingRequest != oldWidget.weeklyTrainingRequest;
    if (!weekly && widget.visitRequest == oldWidget.visitRequest) return;
    if (weekly) {
      _turnTo(_StatisticsView.overview, animate: false);
      _weeklyExercise = null;
    }
    _showCurrentWeek = weekly;
    _resetScroll();
  }

  void _resetScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scroll = _pageScroll;
      if (mounted && scroll != null && scroll.hasClients) scroll.jumpTo(0);
    });
  }

  /// Shows [view] on a page of its own. With [animate] the page trades
  /// places with the last along the order of the views; otherwise it simply
  /// appears, as when the tab is entered and the tab's own fade carries it.
  void _turnTo(_StatisticsView view, {required bool animate}) {
    if (view == _view) return;
    _pageForward = view.index > _view.index;
    _view = view;
    _page++;
    if (!animate) _cut++;
  }

  void _selectView(_StatisticsView view, {bool animate = true}) {
    if (view == _view) {
      _resetScroll();
      return;
    }
    setState(() => _turnTo(view, animate: animate));
  }

  /// Handles a shell swipe before it moves to an adjacent main tab.
  /// Entry from History starts at Overview; entry from Settings at Records.
  /// Returns false at a boundary or when the empty screen has no sections.
  bool handleSectionSwipe({required bool forward, bool entering = false}) {
    if (!_hasSections) return false;
    const views = _StatisticsView.values;
    final next =
        entering
            ? (forward ? 0 : views.length - 1)
            : _view.index + (forward ? 1 : -1);
    if (next < 0 || next >= views.length) return false;
    // Entering arrives with the tab's own fade; within the tab the views
    // trade places in the direction of the swipe.
    _selectView(views[next], animate: !entering);
    return true;
  }

  @override
  void initState() {
    super.initState();
    ExerciseCatalog.changes.addListener(_catalogChanged);
  }

  void _catalogChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    ExerciseCatalog.changes.removeListener(_catalogChanged);
    super.dispose();
  }

  Future<void> _choose<T>({
    required String title,
    required List<T> values,
    required T selected,
    required String Function(T) labelFor,
    required ValueChanged<T> onSelected,
  }) async {
    final value = await showAppSheet<T>(
      context: context,
      isScrollControlled: true,
      builder:
          (context) => SafeArea(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.8,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppHeader(
                    leading: AppBackButton(
                      onPressed: () => Navigator.pop(context),
                    ),
                    title: Text(title),
                  ),
                  Flexible(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: values.length,
                      itemBuilder: (context, index) {
                        final value = values[index];
                        return ListTile(
                          title: Text(labelFor(value)),
                          selected: value == selected,
                          trailing:
                              value == selected
                                  ? const Icon(LucideIcons.check, size: 18)
                                  : null,
                          onTap: () => Navigator.pop(context, value),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
    );
    if (mounted && value != null) onSelected(value);
  }

  Future<void> _chooseLift(
    List<LiftSummary> lifts,
    String selected,
    String unit,
  ) async {
    final value = await showAppSheet<String>(
      context: context,
      isScrollControlled: true,
      builder:
          (context) => SafeArea(
            child: SizedBox(
              height: MediaQuery.sizeOf(context).height * 0.75,
              child: Column(
                children: [
                  AppHeader(
                    leading: AppBackButton(
                      onPressed: () => Navigator.pop(context),
                    ),
                    title: const Text('Choose exercise'),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      child: LiftList(
                        lifts: lifts,
                        selected: selected,
                        metric: _metric,
                        weightUnit: unit,
                        onSelect: (name) => Navigator.pop(context, name),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
    );
    if (mounted && value != null) setState(() => _progressExercise = value);
  }

  /// How many of [records] are on show: up to the limit, then on to the end of
  /// that workout, so its records are never cut in two.
  int _recordsShown(List<RecordEvent> records) {
    if (records.length <= _recordLimit) return records.length;
    var shown = _recordLimit;
    while (shown < records.length &&
        identical(records[shown].session, records[shown - 1].session)) {
      shown++;
    }
    return shown;
  }

  void _showEarlierRecords(int shown) {
    setState(() {
      _recordsArrivingFrom = shown;
      _recordLimit = shown + 12;
    });
    // Entrance reads whether to arrive once, on its first build.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _recordsArrivingFrom = null,
    );
  }

  @override
  Widget build(BuildContext context) =>
      TabGate(active: widget.active, lazy: true, builder: _buildStats);

  Widget _buildStats(BuildContext context) {
    final splitId = context.watch<SplitProvider?>()?.activeSplitId;
    final unit = context.watch<SettingsProvider?>()?.weightUnit ?? 'kg';
    final training = context.watch<TrainingBlockProvider?>();
    final analytics = _analytics;
    final all = context.select<WorkoutSessionProvider, List<WorkoutSession>>(
      (p) => p.sessions,
    );
    final sessions = _eligible([
      analytics,
      splitId,
      ...all,
    ], () => analytics.eligibleSessions(all, splitId: splitId));
    // Periods and weekly charts end with the current week, which starts on
    // the user's chosen day.
    final firstDayOfWeek = SettingsProvider.weekStartOf(context);
    final thisWeek = StatisticsAnalyticsService.startOfWeek(
      DateTime.now(),
      firstDay: firstDayOfWeek,
    );
    _hasSections = sessions.isNotEmpty;
    if (_lastSplit != splitId) {
      _lastSplit = splitId;
      _turnTo(_StatisticsView.overview, animate: false);
      _blockId = null;
      _weeklyExercise = null;
      _progressExercise = null;
      _recordLimit = 12;
      _resetScroll();
    }
    // Renames and merges change what a logged lift resolves to without
    // touching the workouts, so everything named or grouped by lift also
    // keys on the catalog.
    final catalog = ExerciseCatalog.revision;
    final directory = _directory([
      analytics,
      sessions,
      catalog,
    ], () => analytics.exerciseDirectory(sessions));
    // Every record, newest first: Records lists them and blocks count them,
    // so they are worked out once per change to the split's workouts.
    final records = _records([
      analytics,
      sessions,
      catalog,
    ], () => analytics.recordEvents(sessions));
    final names = directory.keys.toList();
    final weeklyExercise =
        names.contains(_weeklyExercise) ? _weeklyExercise : null;
    final lifts = _lifts(
      [analytics, sessions, catalog, _period, _metric, thisWeek],
      () => analytics.liftSummaries(
        analytics.sessionsInPeriod(
          sessions,
          _period,
          firstDayOfWeek: firstDayOfWeek,
        ),
        _metric,
      ),
    );
    final lift =
        lifts
            .where(
              (lift) =>
                  (lift.exerciseId ?? lift.exerciseName) == _progressExercise,
            )
            .firstOrNull ??
        lifts.firstOrNull;
    final blocks =
        training == null
            ? const <BlockStatistics>[]
            : _blocks(
              [
                analytics,
                sessions,
                records,
                training.blocks,
                training.weeksByBlock,
              ],
              () =>
                  analytics
                      .blockStatistics(
                        sessions,
                        blocks: training.blocks,
                        weeksByBlock: training.weeksByBlock,
                        records: records,
                      )
                      .where((block) => block.workouts > 0)
                      .toList(),
            );
    final latestWeekId = sessions.firstOrNull?.trainingWeekId;
    final currentBlockId =
        latestWeekId == null ? null : training?.weekById[latestWeekId]?.blockId;
    final selectedBlock =
        blocks.where((b) => b.block.id == _blockId).firstOrNull ??
        blocks.where((b) => b.block.id == currentBlockId).firstOrNull ??
        blocks.lastOrNull;
    void selectBlock(String id) => setState(() => _blockId = id);

    final Widget content;
    switch (_view) {
      case _StatisticsView.overview:
        content = TrainingOverview(
          // The exercise is not part of the key: choosing another keeps the
          // chart, so its bars ease to the new values.
          key: ValueKey(
            'overview-$splitId-'
            '${widget.weeklyTrainingRequest}-$_showCurrentWeek',
          ),
          sessions: sessions,
          showCurrentWeek: _showCurrentWeek,
          weeks: _weekly(
            [analytics, sessions, catalog, weeklyExercise, thisWeek],
            () => analytics.weeklyVolume(
              sessions,
              exerciseName: weeklyExercise,
              firstDayOfWeek: firstDayOfWeek,
            ),
          ),
          exercise: weeklyExercise,
          exerciseLabel: directory[weeklyExercise],
          weightUnit: unit,
          onChooseExercise:
              () => _choose<String>(
                title: 'Weekly training',
                values: ['', ...names],
                selected: weeklyExercise ?? '',
                labelFor:
                    (name) => name.isEmpty ? 'All exercises' : directory[name]!,
                onSelected:
                    (name) => setState(
                      () => _weeklyExercise = name.isEmpty ? null : name,
                    ),
              ),
        );
      case _StatisticsView.strength:
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              container: true,
              label: 'Time range',
              child: SegmentTrack<StatisticsPeriod>(
                keyPrefix: 'progress-period',
                values: StatisticsPeriod.values,
                selected: _period,
                labelFor: (period) => period.shortLabel,
                semanticLabelFor: (period) => period.label,
                onSelected: (value) => setState(() => _period = value),
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            if (lift != null) ...[
              Semantics(
                button: true,
                label: 'Change exercise, ${lift.exerciseName}',
                excludeSemantics: true,
                child: InkWell(
                  key: const ValueKey('progress-exercise-picker'),
                  borderRadius: AppRadius.control,
                  onTap:
                      () => _chooseLift(
                        lifts,
                        lift.exerciseId ?? lift.exerciseName,
                        unit,
                      ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            lift.exerciseName,
                            key: const ValueKey('progress-exercise'),
                            style: Theme.of(context).textTheme.displaySmall,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Icon(
                          LucideIcons.chevronDown,
                          size: 20,
                          color: accentColor(context),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ] else
              const StatisticsSectionHeader(title: 'Exercise progress'),
            Row(
              children: [
                Flexible(
                  child: TextButton.icon(
                    key: const ValueKey('progress-metric-picker'),
                    // Flush with the exercise name above, like a form label.
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.only(right: AppSpacing.sm),
                      alignment: Alignment.centerLeft,
                    ),
                    onPressed:
                        () => _choose<ExerciseMetric>(
                          title: 'Measure',
                          values: ExerciseMetric.values,
                          selected: _metric,
                          labelFor: (metric) => metric.label,
                          onSelected:
                              (value) => setState(() => _metric = value),
                        ),
                    icon: const Icon(LucideIcons.chevronDown, size: 14),
                    iconAlignment: IconAlignment.end,
                    // A timed or bodyweight-only lift falls back to the
                    // measure it can show, and says so.
                    label: Text(
                      lift == null
                          ? _metric.label
                          : progressMeasureLabel(
                            _metric,
                            lift.progress.fallback,
                          ),
                    ),
                  ),
                ),
                IconButton(
                  key: const ValueKey('progress-metric-info'),
                  tooltip: 'About ${_metric.label}',
                  icon: Icon(
                    LucideIcons.info,
                    size: 16,
                    color: textSecondaryColor(context),
                  ),
                  onPressed:
                      () => showAppDialog<void>(
                        context: context,
                        builder:
                            (context) => AlertDialog(
                              title: Text(_metric.label),
                              content: Text(_metric.description),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(context),
                                  child: const Text('Close'),
                                ),
                              ],
                            ),
                      ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            if (lift == null)
              const _ViewEmpty(
                title: 'No lifts in this period',
                message:
                    'Try a longer time range or another measure. Estimated 1RM uses weighted sets of 1–20 reps.',
                icon: LucideIcons.chartNoAxesCombined,
              )
            else ...[
              StrengthTrend(
                key: ValueKey('strength-$splitId'),
                dataset:
                    '${lift.exerciseId ?? lift.exerciseName}-$_period-$_metric',
                progress: lift.progress,
                metric: _metric,
                weightUnit: unit,
              ),
              CoachAskButton(
                prompt:
                    'How is my ${lift.exerciseName} going over time, and what '
                    'should I change?',
              ),
            ],
          ],
        );
      case _StatisticsView.blocks:
        content =
            selectedBlock == null
                ? const _ViewEmpty(
                  title: 'No training blocks logged',
                  message:
                      'Log a workout in a training block to see its weekly workload and strength gains here.',
                  icon: LucideIcons.layers,
                )
                : BlockOverview(
                  key: ValueKey('blocks-$splitId'),
                  blocks: blocks,
                  selected: selectedBlock,
                  currentBlockId: currentBlockId,
                  onSelect: selectBlock,
                  weightUnit: unit,
                );
      case _StatisticsView.records:
        final shown = _recordsShown(records);
        bool sameWorkout(int a, int b) =>
            identical(records[a].session, records[b].session);
        content = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Personal bests',
              style: Theme.of(context).textTheme.displaySmall,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Your best sets, newest first.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: AppSpacing.xl),
            if (records.isEmpty)
              const _ViewEmpty(
                title: 'No records yet',
                message: 'Beat an earlier best and it shows up here.',
                icon: LucideIcons.trophy,
              )
            else ...[
              for (final (index, event) in records.take(shown).indexed)
                // Rows revealed by Show earlier records are new to the
                // screen and arrive; the rest were already there.
                Entrance(
                  key: ValueKey(
                    'record-arrival-${event.session.id}-${event.exerciseId ?? event.exerciseName}',
                  ),
                  animate:
                      _recordsArrivingFrom != null &&
                      index >= _recordsArrivingFrom!,
                  // Capped so the whole batch has landed within
                  // AppMotion.long; rows past the cap arrive with the last.
                  index: math.min(
                    index - (_recordsArrivingFrom ?? 0),
                    _recordStaggerSteps,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (index == 0 || !sameWorkout(index, index - 1)) ...[
                        if (index > 0) const SizedBox(height: AppSpacing.xl),
                        RecordWorkoutHeader(session: event.session),
                      ],
                      RecordEventRow(
                        key: ValueKey(
                          'record-${event.session.id}-${event.exerciseId ?? event.exerciseName}',
                        ),
                        event: event,
                        weightUnit: unit,
                        ruled:
                            index + 1 < shown && sameWorkout(index, index + 1),
                      ),
                    ],
                  ),
                ),
              if (records.length > shown)
                TextButton(
                  onPressed: () => _showEarlierRecords(shown),
                  child: const Text('Show earlier records'),
                ),
            ],
          ],
        );
    }

    return Scaffold(
      backgroundColor: backgroundColor(context),
      appBar: const AppHeader(
        automaticallyImplyLeading: false,
        title: Text('Statistics'),
      ),
      body:
          sessions.isEmpty
              ? const _EmptyStatistics()
              : Column(
                children: [
                  _StatisticsNavigation(
                    selected: _view,
                    onSelected: _selectView,
                  ),
                  Expanded(
                    child: KeyedSubtree(
                      key: ValueKey('statistics-cut-$_cut'),
                      child: PageSwitcher(
                        forward: _pageForward,
                        child: OwnScrollController(
                          key: ValueKey('statistics-page-$_page'),
                          keepScrollOffset: false,
                          onAttach: (scroll) => _pageScroll = scroll,
                          onDetach: (scroll) {
                            if (identical(_pageScroll, scroll)) {
                              _pageScroll = null;
                            }
                          },
                          builder:
                              (context, scroll) => SingleChildScrollView(
                                key: const ValueKey('statistics-scroll'),
                                controller: scroll,
                                padding: const EdgeInsets.fromLTRB(
                                  AppSpacing.xl,
                                  AppSpacing.lg,
                                  AppSpacing.xl,
                                  AppSpacing.xl,
                                ),
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 832,
                                    ),
                                    child: SizedBox(
                                      width: double.infinity,
                                      child: content,
                                    ),
                                  ),
                                ),
                              ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
    );
  }
}

class _StatisticsNavigation extends StatelessWidget {
  final _StatisticsView selected;
  final ValueChanged<_StatisticsView> onSelected;

  const _StatisticsNavigation({
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: hairlineColor(context))),
    ),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 880),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final label = DefaultTextStyle.of(
              context,
            ).style.merge(Theme.of(context).textTheme.labelLarge);
            final chosen = label.copyWith(fontWeight: FontWeight.w700);
            // Four equal tabs while every label fits its quarter on one line,
            // measured in the chosen tab's bold, its widest. Otherwise the row
            // scrolls and each tab is as wide as its label.
            final scrolls =
                _StatisticsView.values
                        .map((view) => _labelWidth(context, view.label, chosen))
                        .reduce(math.max) +
                    2 * AppSpacing.xs >
                constraints.maxWidth / _StatisticsView.values.length;
            Widget tab(_StatisticsView view) => Semantics(
              button: true,
              selected: view == selected,
              label: view.label,
              excludeSemantics: true,
              child: InkWell(
                key: ValueKey('statistics-tab-${view.key}'),
                onTap: () => onSelected(view),
                child: Container(
                  constraints: const BoxConstraints(minHeight: 52),
                  alignment: Alignment.center,
                  padding: EdgeInsets.symmetric(
                    horizontal: scrolls ? AppSpacing.md : AppSpacing.xs,
                    vertical: AppSpacing.md,
                  ),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color:
                            view == selected
                                ? accentColor(context)
                                : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Text(
                    view.label,
                    style:
                        view == selected
                            ? chosen.copyWith(color: textPrimaryColor(context))
                            : label.copyWith(
                              color: textSecondaryColor(context),
                              fontWeight: FontWeight.w500,
                            ),
                  ),
                ),
              ),
            );
            if (scrolls) {
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final view in _StatisticsView.values) tab(view),
                  ],
                ),
              );
            }
            return Row(
              children: [
                for (final view in _StatisticsView.values)
                  Expanded(child: tab(view)),
              ],
            );
          },
        ),
      ),
    ),
  );
}

double _labelWidth(BuildContext context, String label, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: label, style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

class _ViewEmpty extends StatelessWidget {
  final String title;
  final String message;
  final IconData icon;

  const _ViewEmpty({
    required this.title,
    required this.message,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 32, color: textSecondaryColor(context)),
        const SizedBox(height: AppSpacing.xl),
        Text(title, style: Theme.of(context).textTheme.headlineLarge),
        const SizedBox(height: AppSpacing.sm),
        Text(
          message,
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: textSecondaryColor(context)),
        ),
      ],
    ),
  );
}

class _EmptyStatistics extends StatelessWidget {
  const _EmptyStatistics();

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder:
        (context, constraints) => SingleChildScrollView(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: const Padding(
              padding: EdgeInsets.all(AppSpacing.xxl),
              child: Center(
                child: _ViewEmpty(
                  title: 'No completed workouts',
                  message:
                      'Statistics appear after you finish and log a workout.',
                  icon: LucideIcons.chartNoAxesCombined,
                ),
              ),
            ),
          ),
        ),
  );
}

/// One derived value, kept until its inputs change. Inputs compare with
/// `==`, which for lists and maps is identity.
class _Memo<T> {
  List<Object?>? _inputs;
  late T _value;

  T call(List<Object?> inputs, T Function() compute) {
    final previous = _inputs;
    if (previous != null && listEquals(previous, inputs)) return _value;
    _value = compute();
    _inputs = inputs;
    return _value;
  }
}
