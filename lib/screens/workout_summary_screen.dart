import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/statistics.dart';
import '../models/workout_session.dart';
import '../navigation/app_navigation_observer.dart';
import '../providers/settings_provider.dart';
import '../services/exercise_catalog.dart';
import '../services/hive_service.dart';
import '../services/statistics_analytics_service.dart';
import '../services/summary_achievements.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/motion.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import '../utils/format.dart';
import '../utils/statistics_format.dart';
import '../utils/workout_context.dart';
import '../widgets/app_header.dart';
import '../widgets/app_wordmark.dart';
import '../widgets/coach/coach_button.dart';
import '../widgets/motion/press_give.dart';
import '../widgets/motion/state_switcher.dart';
import '../widgets/plan_theme.dart';
import '../widgets/sheet_kit.dart';

/// What a logged workout came to: the moment after Finish.
///
/// The summary leads with one lift, the workout's standout: its heaviest
/// record, or with no record its heaviest set. Every other lift follows with
/// its top set and how that moved since the plan last had it.
///
/// The open summary is exactly what Share sends. Figures show their final
/// values from the first frame, including when shared immediately. A
/// first-time exercise is marked as that, never as a record.
class WorkoutSummaryScreen extends StatefulWidget {
  final WorkoutSession session;

  /// What Finish found, by the rules History and Stats count records by.
  final List<RecordEvent> records;

  /// For tests; defaults to the account's completed sessions in this split.
  final List<WorkoutSession>? history;
  final DateTime? now;

  const WorkoutSummaryScreen({
    super.key,
    required this.session,
    required this.records,
    this.history,
    this.now,
  });

  /// [planColor] is the logged plan's stored colour: the summary wears it,
  /// as the workout did.
  static Route<void> route({
    required WorkoutSession session,
    required List<RecordEvent> records,
    int? planColor,
  }) => MaterialPageRoute<void>(
    fullscreenDialog: true,
    builder:
        (_) => PlanTheme(
          planColor: planColor,
          child: WorkoutSummaryScreen(session: session, records: records),
        ),
  );

  @override
  State<WorkoutSummaryScreen> createState() => _WorkoutSummaryScreenState();
}

class _WorkoutSummaryScreenState extends State<WorkoutSummaryScreen>
    with SingleTickerProviderStateMixin {
  final _summaryKey = GlobalKey();
  final _shareKey = GlobalKey();
  bool _sharing = false;

  /// What the workout earned, worked out once.
  List<SummaryAchievement>? _achievements;

  /// The achievement the shared image leads with: null is the strongest,
  /// an empty string none.
  String? _headlineId;

  SummaryAchievement? get _headline {
    final all = _achievements ?? const [];
    if (_headlineId == '') return null;
    return all.where((a) => a.id == _headlineId).firstOrNull ?? all.firstOrNull;
  }

  /// Home, where the week has just gained a day. The header's back arrow is
  /// the way to the log.
  void _done() {
    final navigation = AppNavigationObserver.maybeOf(context);
    navigation == null ? Navigator.pop(context) : navigation.goHome();
  }

  /// Asks which achievement the shared image leads with, then shares. A
  /// workout that earned nothing has no choice to make and shares at once.
  Future<void> _shareWorkout() async {
    final all = _achievements ?? const <SummaryAchievement>[];
    if (all.isEmpty) return _share();
    final chosen = await showFormSheet<String>(
      context,
      (sheet) => _ShareSheet(achievements: all, initial: _headline?.id ?? ''),
    );
    if (chosen == null || !mounted) return;
    setState(() => _headlineId = chosen);
    // The summary rebuilds with its headline before it is captured.
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) await _share();
  }

  /// The summary's one arrival: the workout's block settles in, its figures
  /// count up and the lifts follow. It plays once, when the summary opens.
  late final AnimationController _arrival = AnimationController(
    vsync: this,
    duration: _arrivalLength,
  );
  bool _arrived = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_arrived) return;
    _arrived = true;
    if (MediaQuery.disableAnimationsOf(context)) {
      _arrival.value = 1;
    } else {
      _arrival.forward();
    }
  }

  @override
  void dispose() {
    _arrival.dispose();
    super.dispose();
  }

  List<WorkoutSession> get _history =>
      widget.history ??
      HiveService.getCompletedSessions(splitId: widget.session.splitId);

  Future<void> _share() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      // The shared image is the finished summary: land the arrival first,
      // so no figure is caught counting and nothing is caught half faded,
      // then finish any pending layout and paint before reading the boundary.
      _arrival.value = 1;
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final boundary =
          _summaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final shareBox =
          _shareKey.currentContext!.findRenderObject()! as RenderBox;
      final origin = shareBox.localToGlobal(Offset.zero) & shareBox.size;
      final image = await boundary.toImage(pixelRatio: 3);
      final png = await _encodePng(image);
      if (!mounted) return;
      if (png == null) throw StateError('No image data');
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              png.buffer.asUint8List(),
              mimeType: 'image/png',
              name: 'opengym-workout.png',
            ),
          ],
          fileNameOverrides: const ['opengym-workout.png'],
          sharePositionOrigin: origin,
        ),
      );
    } catch (error) {
      debugPrint('Could not share workout summary: $error');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Could not share this workout. Try again.',
            style: TextStyle(color: onColor(errorColor(context))),
          ),
          backgroundColor: errorColor(context),
        ),
      );
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<ByteData?> _encodePng(ui.Image image) async {
    try {
      return await image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      image.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final unit = context.watch<SettingsProvider?>()?.weightUnit ?? 'kg';
    final session = widget.session;
    final history = _history;
    final stats = const StatisticsAnalyticsService().sessionStatistics(session);
    final weekStart = startOfWeek(
      session.date,
      firstDay: SettingsProvider.weekStartOf(context),
    );
    // A calendar week later, which a fixed 168 hours is not across a
    // daylight-saving change.
    final weekEnd = DateTime(
      weekStart.year,
      weekStart.month,
      weekStart.day + 7,
    );
    final thisWeek =
        history
            .where(
              (other) =>
                  other.id != session.id &&
                  other.deletedAt == null &&
                  other.isCompleted &&
                  !other.date.isBefore(weekStart) &&
                  other.date.isBefore(weekEnd),
            )
            .length +
        1;
    final lifts = _liftsOf(session, history, widget.records);
    final standout = _standoutOf(lifts);
    final achievements =
        _achievements ??= summaryAchievements(session, history, unit: unit);

    return Scaffold(
      backgroundColor: backgroundColor(context),
      appBar: AppHeader(
        leading: AppBackButton(onPressed: () => Navigator.pop(context)),
        title: const Text('Workout logged'),
        actions: [
          IconButton(
            key: _shareKey,
            tooltip: 'Share workout',
            onPressed: _sharing ? null : _shareWorkout,
            // Share crosses to its progress and back in place. It sits in the
            // header, outside the captured summary, so no part of the cross
            // can reach the shared image.
            icon: StateSwitcher(
              alignment: Alignment.center,
              child:
                  _sharing
                      ? SizedBox.square(
                        key: const ValueKey('summary-sharing'),
                        dimension: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accentColor(context),
                        ),
                      )
                      : const Icon(
                        LucideIcons.share2,
                        key: ValueKey('summary-share'),
                        size: 20,
                      ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              child: RepaintBoundary(
                key: _summaryKey,
                child: ColoredBox(
                  // The same opaque page ground travels with the PNG.
                  color: backgroundColor(context),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpacing.xl,
                      AppSpacing.lg,
                      AppSpacing.xl,
                      AppSpacing.lg,
                    ),
                    child: _SummaryContent(
                      arrival: _arrival,
                      session: session,
                      totalSets: stats.totalSets,
                      totalReps: stats.totalReps,
                      workoutOfWeek: thisWeek,
                      standout: standout,
                      others: [
                        for (final lift in lifts)
                          if (!identical(lift, standout)) lift,
                      ],
                      unit: unit,
                      headline: _headline,
                      achievements: _unsaidBy(achievements, lifts, unit),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.xl,
                AppSpacing.md,
                AppSpacing.xl,
                AppSpacing.lg,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CoachAskButton(
                    label: 'Ask the Coach how it went',
                    prompt:
                        'I just finished ${session.planName}. How did it go '
                        'compared with last time, and what should I aim for '
                        'next time?',
                  ),
                  SizedBox(
                    width: double.infinity,
                    child: PressGive(
                      child: FilledButton(
                        key: const ValueKey('summary-done'),
                        onPressed: _done,
                        style: FilledButton.styleFrom(
                          backgroundColor: accentFillColor(context),
                          foregroundColor: onAccentColor(context),
                          minimumSize: const Size.fromHeight(52),
                          shape: const RoundedRectangleBorder(
                            borderRadius: AppRadius.button,
                          ),
                        ),
                        child: const Text('Done'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One exercise of the logged workout, as the summary shows it. An exercise
/// logged twice in the workout is one lift.
class _Lift {
  final String name;

  /// The exercise's catalog identity, which achievements name it by.
  final String identity;
  final bool timed;

  /// The lift's top set: the longest hold of a timed exercise, otherwise the
  /// heaviest set (the least assisted), then the one with the most reps.
  final gym.Set top;

  /// The record this workout set on the lift. Its set need not be [top]: a
  /// lighter set can be a best for its reps.
  final RecordAchievement? record;

  /// Never performed in this split before this workout.
  final bool firstTime;

  /// The top set of the most recent earlier workout of the same plan that had
  /// this lift.
  final gym.Set? previous;

  const _Lift({
    required this.name,
    required this.identity,
    required this.timed,
    required this.top,
    required this.record,
    required this.firstTime,
    required this.previous,
  });

  /// The set the lift is known by when it leads the summary: the one that set
  /// its record, or with no record its top set.
  gym.Set get lead =>
      record == null
          ? top
          : gym.Set(weight: record!.setWeight, reps: record!.setReps);

  /// Whether [top] holds the record too, so its figure can say so.
  bool get topIsRecord =>
      record != null && (timed || record!.setWeight == top.weight);

  /// [set] in the log's notation: `80 kg × 5`, `12 reps`, `45 s`.
  String figure(gym.Set set, String unit) =>
      formatSetSummary(set.weight, set.reps, unit, timed: timed);

  /// [figure] for a screen reader, which reads `×` as a symbol.
  String spoken(gym.Set set, String unit) {
    if (timed) {
      final hold = formatHoldTimeSpoken(set.reps);
      return set.weight > 0
          ? '${formatLiftedWeight(set.weight, unit)}, $hold'
          : hold;
    }
    return set.weight > 0
        ? '${formatLiftedWeight(set.weight, unit)} for '
            '${formatRepCount(set.reps)}'
        : figure(set, unit);
  }

  /// What [record] beat, for the line under its set and for a screen reader.
  String? gain(String unit) =>
      record == null ? null : formatRecordGain(record!, unit);

  /// How the top set moved since [previous], or null when there is nothing
  /// to compare or nothing changed. Weight decides before reps do.
  ({String text, bool up})? change(String unit) {
    final before = previous;
    if (before == null) return null;
    final gym.Set(:weight, :reps) = top;
    if (timed) {
      final seconds = reps - before.reps;
      if (seconds == 0) return null;
      return (
        text: formatSignedChange(seconds, (v) => formatHoldTime(v.round())),
        up: seconds > 0,
      );
    }
    final moved = weight - before.weight;
    if (moved != 0) {
      // Neither set was loaded, so the change is in the assistance.
      if (weight <= 0 && before.weight <= 0) {
        return (
          text:
              '${formatLiftedWeight(moved.abs(), unit)} '
              '${moved > 0 ? 'less' : 'more'} assist',
          up: moved > 0,
        );
      }
      final text = formatSignedChange(
        moved,
        (v) => formatLiftedWeight(v, unit),
      );
      // A difference too small to show (a pound rounded on entry) is the
      // same weight: the reps decide.
      if (text.startsWith('+') || text.startsWith('−')) {
        return (text: text, up: moved > 0);
      }
    }
    final more = reps - before.reps;
    if (more == 0) return null;
    return (
      text: formatSignedChange(more, (v) => formatRepCount(v.round())),
      up: more > 0,
    );
  }

  /// What the top set is the workout's best at, when it leads the summary
  /// without a record.
  String get standoutLabel =>
      timed
          ? 'Longest hold'
          : top.weight > 0
          ? 'Heaviest set'
          : top.weight == 0
          ? 'Most reps'
          : 'Least assistance';

  /// Records lead, a heaviest weight before the others. Within each, loaded
  /// sets come before bodyweight, assisted ones and holds.
  int get _rank {
    final record = switch (this.record?.type) {
      null => 0,
      RecordType.heaviestWeight => 8,
      _ => 4,
    };
    final kind =
        timed
            ? 0
            : lead.weight > 0
            ? 3
            : lead.weight == 0
            ? 2
            : 1;
    return record + kind;
  }
}

/// Whether [set] outdoes [other]: a longer hold for a timed exercise,
/// otherwise more weight (less assistance), then more reps.
bool _outdoes(gym.Set set, gym.Set other, {required bool timed}) =>
    timed
        ? set.reps > other.reps ||
            (set.reps == other.reps && set.weight > other.weight)
        : set.weight > other.weight ||
            (set.weight == other.weight && set.reps > other.reps);

gym.Set _topSet(Iterable<gym.Set> sets, {required bool timed}) =>
    sets.reduce((best, set) => _outdoes(set, best, timed: timed) ? set : best);

/// The lifts [session] performed, in the order it logged them.
///
/// [history] is the split's completed workouts. Zero added weight can be a
/// performed bodyweight exercise, so a first log depends on exercise identity
/// and performed sets, not on a positive weight.
List<_Lift> _liftsOf(
  WorkoutSession session,
  List<WorkoutSession> history,
  List<RecordEvent> records,
) {
  String identityOf(Exercise exercise) =>
      ExerciseCatalog.identity(exercise.name, exercise.exerciseId);
  Iterable<gym.Set> performedIn(Exercise exercise) =>
      exercise.sets.where((set) => set.reps > 0);

  final earlier = [
    for (final other in history)
      if (other.id != session.id &&
          other.deletedAt == null &&
          other.isCompleted &&
          other.splitId == session.splitId)
        other,
  ];
  final known = {
    for (final other in earlier)
      for (final exercise in other.exercises)
        if (performedIn(exercise).isNotEmpty) identityOf(exercise),
  };
  // Newest first: the comparison is with the last time this plan had the lift.
  final samePlan = [
    for (final other in earlier)
      if (other.planId != null &&
          other.planId == session.planId &&
          other.date.isBefore(session.date))
        other,
  ]..sort((a, b) => b.date.compareTo(a.date));
  final recordOf = {
    for (final record in records)
      ExerciseCatalog.identity(record.exerciseName, record.exerciseId):
          record.leading,
  };

  final performed = <String, (Exercise, List<gym.Set>)>{};
  for (final exercise in session.exercises) {
    final sets = performedIn(exercise);
    if (sets.isEmpty) continue;
    performed
        .putIfAbsent(identityOf(exercise), () => (exercise, []))
        .$2
        .addAll(sets);
  }

  final lifts = <_Lift>[];
  for (final MapEntry(key: identity, value: (exercise, sets))
      in performed.entries) {
    final timed = ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId);
    gym.Set? previous;
    for (final other in samePlan) {
      final sets = [
        for (final exercise in other.exercises)
          if (identityOf(exercise) == identity) ...performedIn(exercise),
      ];
      if (sets.isEmpty) continue;
      previous = _topSet(sets, timed: timed);
      break;
    }
    lifts.add(
      _Lift(
        name: exercise.name,
        identity: identity,
        timed: timed,
        top: _topSet(sets, timed: timed),
        record: recordOf[identity],
        firstTime: !known.contains(identity),
        previous: previous,
      ),
    );
  }
  return lifts;
}

/// [achievements] less a gain in reps that the lift comparison already
/// shows: the lift's top set gained on last time, which the standout or Other
/// lifts reads as `+2 reps vs last time`.
List<SummaryAchievement> _unsaidBy(
  List<SummaryAchievement> achievements,
  List<_Lift> lifts,
  String unit,
) {
  final compared = {
    for (final lift in lifts)
      if (lift.change(unit)?.up ?? false) lift.identity,
  };
  return [
    for (final a in achievements)
      if (!a.repGain || !compared.contains(a.lift)) a,
  ];
}

/// One row of Achievements: achievements about the same set, strongest
/// first. [told] when the block's headline already says that set: the row
/// then carries only the titles the headline left out.
typedef _AchievementRow = ({List<SummaryAchievement> group, bool told});

/// [achievements] as Achievements shows them, less what [headline] already
/// says. Empty when the page has said it all.
List<_AchievementRow> _achievementRows(
  List<SummaryAchievement> achievements,
  SummaryAchievement? headline,
) {
  final byDetail = <String?, List<SummaryAchievement>>{};
  for (final a in achievements) {
    (byDetail[a.detail] ??= []).add(a);
  }
  final rows = <_AchievementRow>[];
  for (final group in byDetail.values) {
    if (headline == null || group.first.detail != headline.detail) {
      rows.add((group: group, told: false));
      continue;
    }
    final rest = [
      for (final a in group)
        if (a.id != headline.id) a,
    ];
    if (rest.isNotEmpty) rows.add((group: rest, told: true));
  }
  return rows;
}

/// The lift the summary leads with: the heaviest record, or with no record
/// the heaviest set, then the most reps, then the longest hold. The first
/// logged wins a tie.
_Lift? _standoutOf(List<_Lift> lifts) {
  _Lift? best;
  for (final lift in lifts) {
    if (best == null ||
        lift._rank > best._rank ||
        (lift._rank == best._rank &&
            _outdoes(lift.lead, best.lead, timed: lift.timed))) {
      best = lift;
    }
  }
  return best;
}

final RegExp _number = RegExp(r'\d[\d.,:]*');

/// [text] with its numbers in [figure] and the units, words and signs between
/// them in [unit]: `125 kg × 10` reads as two figures joined by notation.
List<InlineSpan> _figureSpans(
  String text, {
  required TextStyle figure,
  required TextStyle unit,
}) {
  final spans = <InlineSpan>[];
  var at = 0;
  for (final match in _number.allMatches(text)) {
    if (match.start > at) {
      spans.add(TextSpan(text: text.substring(at, match.start), style: unit));
    }
    spans.add(TextSpan(text: match[0], style: figure));
    at = match.end;
  }
  if (at < text.length) {
    spans.add(TextSpan(text: text.substring(at), style: unit));
  }
  return spans;
}

/// How long the summary's arrival runs, start to finish.
const Duration _arrivalLength = Duration(milliseconds: 900);

/// One part of the summary's arrival: [child] fades and lifts into place
/// over the share of [arrival] from [from] to [to]. Every part hangs off the
/// one controller, so landing it lands them all, which is what Share does
/// before it captures the image.
class _Arrive extends StatelessWidget {
  final Animation<double> arrival;
  final double from;
  final double to;

  /// Settles from slightly small on [AppMotion.spring] instead of lifting:
  /// the workout's block, the one thing here that lands.
  final bool land;
  final Widget child;

  const _Arrive({
    required this.arrival,
    required this.from,
    required this.to,
    this.land = false,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final fade = CurveTween(
      curve: Interval(from, to, curve: AppMotion.curve),
    ).animate(arrival);
    final move = CurveTween(
      curve: Interval(
        from,
        to,
        curve: land ? AppMotion.spring : AppMotion.curve,
      ),
    ).animate(arrival);
    return FadeTransition(
      opacity: fade,
      alwaysIncludeSemantics: true,
      child: AnimatedBuilder(
        animation: move,
        builder:
            (context, child) =>
                land
                    ? Transform.scale(
                      scale:
                          AppMotion.scale + (1 - AppMotion.scale) * move.value,
                      child: child,
                    )
                    : Transform.translate(
                      offset: Offset(0, AppMotion.lift * 2 * (1 - move.value)),
                      child: child,
                    ),
        child: child,
      ),
    );
  }
}

/// A training result: the workout and what it took on a block of the plan's
/// colour, then the standout lift carrying the emphasis, and every other
/// lift open and readable below it.
///
/// It arrives once, along [arrival]: the block lands, its figures count up
/// to what the workout took, and the lifts follow. With [arrival] complete
/// every figure is final and nothing moves.
class _SummaryContent extends StatelessWidget {
  final Animation<double> arrival;
  final WorkoutSession session;
  final int totalSets;
  final int totalReps;
  final int workoutOfWeek;
  final _Lift? standout;
  final List<_Lift> others;
  final String unit;

  /// Leads the block and the shared image; null leaves the block as it was.
  final SummaryAchievement? headline;

  /// What the workout earned that the lifts don't already show. Whatever
  /// [headline] says is left out of the list as well.
  final List<SummaryAchievement> achievements;

  const _SummaryContent({
    this.arrival = kAlwaysCompleteAnimation,
    required this.session,
    required this.totalSets,
    required this.totalReps,
    required this.workoutOfWeek,
    required this.standout,
    required this.others,
    required this.unit,
    this.headline,
    this.achievements = const [],
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final duration = knownDurationSeconds(session.durationSeconds);
    final headline = this.headline;
    final standout = this.standout;
    final achieved = _achievementRows(achievements, headline);
    // The block is the plan's colour, as the launcher that started the
    // workout was; everything on it is ink solved against that colour.
    final ink = onAccentColor(context);
    final soft = onAccentSoftColor(context);
    // The figures count while the block settles and are done before the
    // lifts have arrived.
    final counting = CurveTween(
      curve: const Interval(0.1, 0.75, curve: AppMotion.curve),
    ).animate(arrival);
    return Column(
      key: const ValueKey('workout-summary-content'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _Arrive(
          arrival: arrival,
          from: 0,
          to: 0.5,
          land: true,
          child: Container(
            key: const ValueKey('workout-summary-block'),
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              color: accentFillColor(context),
              borderRadius: AppRadius.card,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: AppSpacing.lg,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      formatStatisticsDate(session.date),
                      style: textTheme.bodySmall?.copyWith(
                        color: soft,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      'Workout $workoutOfWeek this week',
                      style: textTheme.bodySmall?.copyWith(
                        color: ink,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                if (headline != null) ...[
                  Row(
                    key: const ValueKey('summary-headline-text'),
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Icon(LucideIcons.trophy, size: 18, color: ink),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                      Expanded(
                        child: Text(
                          headline.headline,
                          style: textTheme.titleMedium?.copyWith(
                            color: ink,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                Semantics(
                  header: true,
                  child: Text(
                    titleCase(session.planName),
                    style: textTheme.displayLarge?.copyWith(
                      color: ink,
                      height: 1.05,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -1,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  workoutContext(session),
                  style: textTheme.bodyMedium?.copyWith(
                    color: soft,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                // What the workout took, on one line. It spreads to both
                // edges and wraps when large text needs it to.
                SizedBox(
                  width: double.infinity,
                  child: AnimatedBuilder(
                    animation: counting,
                    builder: (context, _) {
                      int counted(int total) =>
                          (total * counting.value).round();
                      return Wrap(
                        alignment: WrapAlignment.spaceBetween,
                        spacing: AppSpacing.xl,
                        runSpacing: AppSpacing.sm,
                        children: [
                          if (duration != null)
                            _SummaryFact(
                              label: 'Duration',
                              value: formatStatisticsDuration(duration),
                              shown: formatStatisticsDuration(
                                // Never under a minute: the format has no
                                // seconds, and a count from `0m` to `1m`
                                // would read as nothing happening.
                                math.max(60, counted(duration)),
                              ),
                              figureColor: ink,
                              unitColor: soft,
                            ),
                          _SummaryFact(
                            label: 'Sets',
                            value: '$totalSets',
                            shown: '${counted(totalSets)}',
                            unit: totalSets == 1 ? 'set' : 'sets',
                            figureColor: ink,
                            unitColor: soft,
                          ),
                          _SummaryFact(
                            label: 'Reps',
                            value: '$totalReps',
                            shown: '${counted(totalReps)}',
                            unit: totalReps == 1 ? 'rep' : 'reps',
                            figureColor: ink,
                            unitColor: soft,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
        if (standout != null) ...[
          const SizedBox(height: AppSpacing.xl),
          _Arrive(
            arrival: arrival,
            from: 0.3,
            to: 0.8,
            child: _StandoutLift(lift: standout, unit: unit),
          ),
        ],
        if (achieved.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xl),
          _Arrive(
            arrival: arrival,
            from: 0.4,
            to: 0.9,
            child: _Achievements(rows: achieved),
          ),
        ],
        if (others.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xl),
          _Arrive(
            arrival: arrival,
            from: 0.45,
            to: 0.95,
            child: _OtherLifts(lifts: others, unit: unit),
          ),
        ],
        const SizedBox(height: AppSpacing.xl),
        _Arrive(
          arrival: arrival,
          from: 0.55,
          to: 1,
          child: const AppWordmark(fontSize: AppFontSize.labelLarge),
        ),
      ],
    );
  }
}

/// One fact about the workout: `2h 23m`, `19 sets`. The unit follows the
/// figure, so the line needs no labels; [label] names it for a screen reader.
class _SummaryFact extends StatelessWidget {
  final String label;

  /// The final figure, which a screen reader hears from the first frame.
  final String value;

  /// The figure on screen right now, while it counts up to [value].
  final String shown;

  /// The noun after a bare count. A duration carries its own units.
  final String? unit;
  final Color figureColor;
  final Color unitColor;

  const _SummaryFact({
    required this.label,
    required this.value,
    required this.shown,
    this.unit,
    required this.figureColor,
    required this.unitColor,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label: $value',
    excludeSemantics: true,
    child: Text.rich(
      TextSpan(
        children: _figureSpans(
          unit == null ? shown : '$shown $unit',
          figure: AppTypography.headlineFigures(
            fontSize: AppFontSize.headlineLarge,
            fontWeight: FontWeight.w800,
            color: figureColor,
          ),
          unit: AppTypography.headlineFigures(
            fontSize: AppFontSize.bodyMedium,
            fontWeight: FontWeight.w600,
            color: unitColor,
          ),
        ),
      ),
    ),
  );
}

/// The lift the summary leads with, its record's set (or with no record its
/// top set) at readout size.
class _StandoutLift extends StatelessWidget {
  final _Lift lift;
  final String unit;

  const _StandoutLift({required this.lift, required this.unit});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final gain = lift.gain(unit);
    final change = lift.change(unit);
    final spoken = [
      '${lift.name}: ${lift.spoken(lift.lead, unit)}',
      if (gain != null) ...[
        'new record',
        gain,
      ] else ...[
        lift.standoutLabel.toLowerCase(),
        if (change != null)
          '${change.text} vs last time'
        else if (lift.firstTime)
          'first time',
      ],
    ].join(', ');
    return Semantics(
      label: spoken,
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(lift.name, style: textTheme.titleMedium),
          const SizedBox(height: AppSpacing.xs),
          Text.rich(
            TextSpan(
              children: _figureSpans(
                lift.figure(lift.lead, unit),
                figure: AppTypography.headlineFigures(
                  fontSize: AppFontSize.readoutLarge,
                  height: 1.05,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -2,
                  // The accent is the record's alone.
                  color:
                      gain != null
                          ? accentColor(context)
                          : textPrimaryColor(context),
                ),
                unit: AppTypography.headlineFigures(
                  fontSize: AppFontSize.displaySmall,
                  fontWeight: FontWeight.w500,
                  color: secondary,
                ),
              ),
            ),
            style: AppTypography.headlineFigures(
              fontSize: AppFontSize.readoutLarge,
              height: 1.05,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (gain != null) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.trophy,
                      size: 18,
                      color: accentColor(context),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Flexible(
                      child: Text('New record', style: textTheme.titleSmall),
                    ),
                  ],
                ),
                Text(gain, style: textTheme.bodySmall),
              ] else ...[
                Text(
                  lift.standoutLabel,
                  style: textTheme.bodyMedium?.copyWith(color: secondary),
                ),
                if (change != null)
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: change.text,
                          style: AppTypography.figures(
                            fontSize: AppFontSize.labelLarge,
                            fontWeight: FontWeight.w700,
                            color:
                                change.up
                                    ? accentColor(context)
                                    : textPrimaryColor(context),
                          ),
                        ),
                        const TextSpan(text: ' vs last time'),
                      ],
                    ),
                    style: textTheme.bodySmall,
                  )
                else if (lift.firstTime)
                  Text('First time', style: textTheme.bodySmall),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Every lift but the standout, as a ledger: the lift, how its top set moved
/// since the plan last had it, and the top set.
///
/// The two right-hand columns take the width of their widest entry, measured
/// from the actual type, so figures line up on the right edge and the name
/// keeps the rest. When that leaves a name too little room (large text, a
/// narrow phone) each lift stacks instead.
class _OtherLifts extends StatelessWidget {
  final List<_Lift> lifts;
  final String unit;

  const _OtherLifts({required this.lifts, required this.unit});

  static const String _since = 'vs last time';

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final scaler = MediaQuery.textScalerOf(context);
    final header = textTheme.bodySmall!;
    final nameStyle = textTheme.bodyMedium!;
    TextStyle figureStyle(_Lift lift) => AppTypography.figures(
      fontSize: AppFontSize.bodyMedium,
      fontWeight: FontWeight.w600,
      color:
          lift.topIsRecord ? accentColor(context) : textPrimaryColor(context),
    );
    TextStyle noteStyle({required bool up}) => AppTypography.figures(
      fontSize: AppFontSize.bodySmall,
      fontWeight: FontWeight.w600,
      color: up ? accentColor(context) : textSecondaryColor(context),
    );
    // What a Text paints with: its own style over the inherited one, whose
    // letter spacing would otherwise be missing from the measurement.
    final inherited = DefaultTextStyle.of(context).style;
    double widest(Iterable<String> texts, TextStyle style) {
      var width = 0.0;
      for (final text in texts) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: inherited.merge(style)),
          textDirection: Directionality.of(context),
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        if (painter.width > width) width = painter.width;
        painter.dispose();
      }
      // A whole pixel of slack, so a measured entry never wraps in its cell.
      return width.ceilToDouble() + 1;
    }

    final changes = [for (final lift in lifts) lift.change(unit)];
    final notes = [
      for (final (index, lift) in lifts.indexed)
        changes[index]?.text ?? (lift.firstTime ? 'First time' : null),
    ];
    final hasNotes = notes.any((note) => note != null);

    Widget name(_Lift lift) => Text.rich(
      TextSpan(
        text: lift.name,
        children: [
          if (lift.record != null)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(left: AppSpacing.sm),
                child: Icon(
                  LucideIcons.trophy,
                  size: 16,
                  color: accentColor(context),
                ),
              ),
            ),
        ],
      ),
      style: nameStyle,
    );

    String spoken(int index) {
      final lift = lifts[index];
      return [
        '${lift.name}: ${lift.spoken(lift.top, unit)}',
        if (lift.gain(unit) case final gain?) ...[
          'new record',
          if (!lift.topIsRecord) lift.spoken(lift.lead, unit),
          gain,
        ],
        if (changes[index] != null)
          '${changes[index]!.text} $_since'
        else if (lift.firstTime)
          'first time',
      ].join(', ');
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final figureWidth = widest([
          'Top set',
          for (final lift in lifts) lift.figure(lift.top, unit),
        ], figureStyle(lifts.first));
        final noteWidth =
            hasNotes
                ? math.max(
                  widest([_since], header),
                  widest(notes.nonNulls, noteStyle(up: true)),
                )
                : 0.0;
        final nameWidth =
            constraints.maxWidth -
            figureWidth -
            AppSpacing.md -
            (hasNotes ? noteWidth + AppSpacing.md : 0);
        final columns = nameWidth >= scaler.scale(AppFontSize.bodyMedium) * 7;

        if (!columns) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Other lifts', style: header),
              const SizedBox(height: AppSpacing.xs),
              for (final (index, lift) in lifts.indexed)
                Semantics(
                  label: spoken(index),
                  excludeSemantics: true,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        name(lift),
                        const SizedBox(height: AppSpacing.xxs),
                        Wrap(
                          spacing: AppSpacing.md,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              lift.figure(lift.top, unit),
                              style: figureStyle(lift),
                            ),
                            if (notes[index] != null)
                              Text(
                                changes[index] == null
                                    ? notes[index]!
                                    : '${notes[index]} $_since',
                                style: noteStyle(
                                  up: changes[index]?.up ?? false,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        }

        Widget row({
          required Widget lead,
          required Widget? note,
          required Widget figure,
        }) => Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Expanded(child: lead),
            if (hasNotes) ...[
              const SizedBox(width: AppSpacing.md),
              SizedBox(width: noteWidth, child: note),
            ],
            const SizedBox(width: AppSpacing.md),
            SizedBox(width: figureWidth, child: figure),
          ],
        );

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // The column heads say what the rows leave unsaid; a screen
            // reader hears it in each row instead.
            ExcludeSemantics(
              child: row(
                lead: Text('Other lifts', style: header),
                note: Text(_since, textAlign: TextAlign.end, style: header),
                figure: Text(
                  'Top set',
                  textAlign: TextAlign.end,
                  style: header,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.xs),
            for (final (index, lift) in lifts.indexed)
              Semantics(
                label: spoken(index),
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: row(
                    lead: name(lift),
                    note:
                        notes[index] == null
                            ? null
                            : Text(
                              notes[index]!,
                              textAlign: TextAlign.end,
                              style: noteStyle(up: changes[index]?.up ?? false),
                            ),
                    figure: Text(
                      lift.figure(lift.top, unit),
                      textAlign: TextAlign.end,
                      style: figureStyle(lift),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// The share sheet: which achievement the image leads with, or none.
class _ShareSheet extends StatefulWidget {
  final List<SummaryAchievement> achievements;

  /// The achievement now leading, or an empty string for none.
  final String initial;

  const _ShareSheet({required this.achievements, required this.initial});

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  late String _chosen = widget.initial;

  @override
  Widget build(BuildContext context) {
    return SheetFrame(
      header: const SheetHeader(title: 'Share workout'),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A form label, as the exercise options name their load type.
          Semantics(
            header: true,
            child: Text(
              'Headline',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: textPrimaryColor(context),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          SettingGroup(
            children: [
              ChoiceRow(
                title: 'None',
                selected: _chosen.isEmpty,
                onTap: () => setState(() => _chosen = ''),
              ),
              for (final a in widget.achievements)
                ChoiceRow(
                  title: a.title,
                  detail: a.detail,
                  selected: _chosen == a.id,
                  onTap: () => setState(() => _chosen = a.id),
                ),
            ],
          ),
        ],
      ),
      actions: SheetActions(
        secondary: OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        primary: ElevatedButton(
          onPressed: () => Navigator.pop(context, _chosen),
          child: const Text('Share'),
        ),
      ),
    );
  }
}

/// What the workout earned, as a ledger: each row a small accent badge, its
/// title in ink and its detail beneath, a hairline between rows.
///
/// Achievements about the same set share one row: the strongest leads and
/// the rest follow in accent ink, so `Bench Press · 100 kg × 3` is said once.
/// The set the block's headline names is not said again: its row is only the
/// titles the headline left out.
class _Achievements extends StatelessWidget {
  final List<_AchievementRow> rows;

  const _Achievements({required this.rows});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Column(
      key: const ValueKey('summary-achievements'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            'Achievements',
            style: text.titleSmall?.copyWith(
              color: textSecondaryColor(context),
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        for (final (i, (:group, :told)) in rows.indexed)
          Container(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
            decoration: BoxDecoration(
              border:
                  i == 0
                      ? null
                      : Border(top: BorderSide(color: hairlineColor(context))),
            ),
            child: MergeSemantics(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // No ground of its own: the workout's block is the summary's
                  // one ground.
                  Padding(
                    padding: const EdgeInsets.only(top: AppSpacing.xxs),
                    child: Icon(
                      group.first.rank >= 60
                          ? LucideIcons.trophy
                          : LucideIcons.trendingUp,
                      size: 20,
                      color: accentColor(context),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          told
                              ? [for (final a in group) a.title].join(' · ')
                              : group.first.title,
                          style: text.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: textPrimaryColor(context),
                          ),
                        ),
                        if (!told && group.first.detail != null) ...[
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            group.first.detail!,
                            style: text.bodySmall?.copyWith(
                              color: textSecondaryColor(context),
                            ),
                          ),
                        ],
                        if (!told && group.length > 1) ...[
                          const SizedBox(height: AppSpacing.xxs),
                          Text(
                            [
                              for (final also in group.skip(1)) also.title,
                            ].join(' · '),
                            style: text.bodySmall?.copyWith(
                              color: accentColor(context),
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
