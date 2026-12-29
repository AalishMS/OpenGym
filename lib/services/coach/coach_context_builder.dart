import '../../data/exercise_library.dart';
import '../../models/coach_profile.dart';
import '../../models/coach_proposal.dart';
import '../../models/exercise.dart';
import '../../models/exercise_template.dart';
import '../../models/set.dart' as gym;
import '../../models/split.dart';
import '../../models/workout_plan.dart';
import '../../models/workout_session.dart';
import '../../utils/weight_units.dart';
import '../exercise_catalog.dart';
import '../statistics_analytics_service.dart';
import 'coach_loads.dart';
import 'coach_training_log.dart';

export 'coach_training_log.dart' show coachDate;

enum ExerciseTrend {
  improving,

  /// About as strong as before, but on a set never done before, such as a
  /// heavier one for fewer reps. Not a stall, and nothing to deload from.
  steady,
  stalled,
  declining,
  newExercise,
  notEnoughData,
  notRecent,
}

extension ExerciseTrendWire on ExerciseTrend {
  String get wireName => switch (this) {
    ExerciseTrend.improving => 'improving',
    ExerciseTrend.steady => 'steady',
    ExerciseTrend.stalled => 'stalled',
    ExerciseTrend.declining => 'declining',
    ExerciseTrend.newExercise => 'new',
    ExerciseTrend.notEnoughData => 'not_enough_data',
    ExerciseTrend.notRecent => 'not_recent',
  };
}

/// How one exercise is going, in the few numbers a small model can use.
class ExerciseSummary {
  final String name;
  final DateTime lastDate;

  /// Heaviest set of the latest session, most reps breaking a tie.
  final CoachSet lastTopSet;

  /// Sessions in the trend window that included this exercise.
  final int sessionsInWindow;

  /// `e1rm`, or `reps` for work with no estimated 1RM. Null when the exercise
  /// wasn't trained in the window.
  final String? metric;
  final double? bestRecent;
  final double? bestEarlier;

  /// The set behind [bestEarlier] and the first day it was done, so the model
  /// can compare two real sets instead of two estimates.
  final CoachSet? earlierSet;
  final DateTime? earlierDate;
  final ExerciseTrend trend;

  const ExerciseSummary({
    required this.name,
    required this.lastDate,
    required this.lastTopSet,
    required this.sessionsInWindow,
    required this.metric,
    required this.bestRecent,
    required this.bestEarlier,
    this.earlierSet,
    this.earlierDate,
    required this.trend,
  });

  /// The weight to propose for this lift now, by name: one step up while it is
  /// going well, a deload once it isn't, and a lighter start after [daysAway]
  /// from training. Empty without a weight, or with nothing to go on.
  Map<String, dynamic> _load(String unit, int daysAway) {
    final weight = kilogramsToUnit(lastTopSet.kg, unit);
    if (weight <= 0) return const {};
    final comeback = CoachLoads.comeback(weight, daysAway, unit);
    if (comeback != null) return {'comeback': coachNumber(comeback)};
    return switch (trend) {
      ExerciseTrend.improving || ExerciseTrend.newExercise => {
        'next': coachNumber(CoachLoads.next(weight, unit)),
      },
      ExerciseTrend.stalled || ExerciseTrend.declining => {
        'deload': coachNumber(CoachLoads.deload(weight, unit)),
      },
      // A steady lift earns its next step by adding reps at this weight.
      ExerciseTrend.steady ||
      ExerciseTrend.notEnoughData ||
      ExerciseTrend.notRecent => const {},
    };
  }

  /// [unit] is the one the user lifts in; reps have none.
  Map<String, dynamic> toJson([String unit = kWeightUnitKg, int daysAway = 0]) {
    num? best(double? value) =>
        value == null
            ? null
            : metric == 'e1rm'
            ? coachWeight(value, unit)
            : coachNumber(value);
    return {
      'name': name,
      'lastDate': coachDate(lastDate),
      'lastTopSet': lastTopSet.toJson(unit),
      'sessions4w': sessionsInWindow,
      'metric': metric,
      'bestRecent': best(bestRecent),
      'bestEarlier': best(bestEarlier),
      if ((earlierSet, earlierDate) case (final set?, final date?))
        'earlierSet': {'date': coachDate(date), ...set.toJson(unit)},
      'trend': trend.wireName,
      ..._load(unit, daysAway),
    };
  }
}

/// Where one plan stands in its training block.
class CoachBlockPlace {
  final String block;
  final int week;
  final int weeks;

  /// The block's week-by-week program in words, from Week 1. Empty without
  /// one.
  final List<String> program;

  const CoachBlockPlace({
    required this.block,
    required this.week,
    required this.weeks,
    this.program = const [],
  });

  bool get isLastWeek => week >= weeks;

  Map<String, dynamic> toJson() => {
    'name': block,
    'week': week,
    'weeks': weeks,
    if (program.any((week) => week.isNotEmpty)) 'program': program,
  };
}

/// The request context, the snapshot it was built from, and the log the
/// model's lookups and charts are answered from.
class CoachContext {
  final Map<String, dynamic> json;
  final CoachSnapshot snapshot;
  final CoachTrainingLog? log;

  /// What the insights on the Coach's first screen are read from.
  final List<ExerciseSummary> exercises;
  final Map<String, CoachBlockPlace> blocks;

  const CoachContext({
    required this.json,
    required this.snapshot,
    this.log,
    this.exercises = const [],
    this.blocks = const {},
  });
}

/// Builds what the Coach is told about the active split. See `docs/coach.md`.
///
/// Pure: callers pass in the split's plans and sessions, so this reads no
/// storage and is tested without Hive.
class CoachContextBuilder {
  static const int maxExercises = 25;
  static const int windowDays = 28;
  static const int minSessionsForTrend = 3;

  /// Workouts sent set by set with every request. The model asks for older
  /// ones.
  static const int recentWorkouts = 5;

  /// A change smaller than this either way is a stall, unless it is a new
  /// best (see [newBestThreshold]) or was made on a set never done before
  /// (see [ExerciseTrend.steady]).
  static const double trendThreshold = 0.025;

  /// The rise that counts as progress when the lift has never been better:
  /// 2.5 kg on a 200 kg leg press, which [trendThreshold] alone would call a
  /// stall. Under it, a trade of weight for reps can look like a gain.
  static const double newBestThreshold = 0.01;

  final StatisticsAnalyticsService analytics;

  const CoachContextBuilder({
    this.analytics = const StatisticsAnalyticsService(),
  });

  /// [plans] must be in display order (`HiveService.getPlans` order); plans
  /// from other splits and tombstones are dropped here regardless.
  CoachContext build({
    required Split split,
    required List<Split> splits,
    required List<WorkoutPlan> plans,
    required Iterable<WorkoutSession> sessions,
    int maxSplits = 5,
    DateTime? now,
    String weightUnit = kWeightUnitKg,
    CoachProfile profile = CoachProfile.empty,
    Map<String, CoachBlockPlace> blocks = const {},
    WorkoutSession? liveWorkout,
  }) {
    final today = now ?? DateTime.now();
    final unit = normalizeWeightUnit(weightUnit);
    final splitPlans = [
      for (final plan in plans)
        if (plan.deletedAt == null && plan.splitId == split.id) plan,
    ];
    final eligible = analytics.eligibleSessions(sessions, splitId: split.id);
    final snapshot = CoachSnapshot(
      splitId: split.id,
      splitName: split.name,
      plans: splitPlans,
      splitNames: [
        for (final other in splits)
          if (other.deletedAt == null) other.name,
      ],
      maxSplits: maxSplits,
      customExercises: customExercises(splitPlans, eligible),
      weightUnit: unit,
    );
    final log = CoachTrainingLog(
      sessions: eligible,
      today: today,
      unit: unit,
      analytics: analytics,
    );
    final lastDone = <String, DateTime>{};
    for (final session in eligible) {
      if (session.planId case final id?) {
        lastDone.putIfAbsent(id, () => session.date);
      }
    }
    final live =
        liveWorkout != null &&
                !liveWorkout.isCompleted &&
                liveWorkout.deletedAt == null &&
                liveWorkout.splitId == split.id
            ? liveWorkout
            : null;

    final windowStart = _windowStart(today);
    final inWindow =
        eligible
            .where((session) => !_day(session.date).isBefore(windowStart))
            .length;

    final summaries = summarizeExercises(eligible, now: today);
    final daysAway =
        eligible.isEmpty ? 0 : _daysBetween(eligible.first.date, today);
    return CoachContext(
      snapshot: snapshot,
      log: log,
      exercises: summaries,
      blocks: blocks,
      json: {
        'today': coachDate(today),
        'weightUnit': unit,
        if (!profile.isBlank) 'user': profile.toContext(),
        'split': {
          'name': split.name,
          'splitCount': snapshot.splitNames.length,
          'maxSplits': maxSplits,
        },
        'plans': [
          for (var index = 0; index < splitPlans.length; index++)
            _planJson(
              CoachSnapshot.refAt(index),
              splitPlans[index],
              unit: unit,
              lastDone: lastDone[splitPlans[index].id],
              block: blocks[splitPlans[index].id],
            ),
        ],
        if (live != null) 'workoutInProgress': _liveJson(live, unit, today),
        'training': {
          'sessionsLast4Weeks': inWindow,
          'sessionsPerWeek': coachNumber(
            double.parse((inWindow / (windowDays / 7)).toStringAsFixed(1)),
          ),
          'firstWorkout':
              eligible.isEmpty ? null : coachDate(eligible.last.date),
          'lastWorkout':
              eligible.isEmpty ? null : coachDate(eligible.first.date),
        },
        'recentWorkouts': log.recent(recentWorkouts),
        'muscles': log.muscles(),
        'exercises': [
          for (final summary in summaries) summary.toJson(unit, daysAway),
        ],
        'library': ExerciseLibrary.allExercises,
        'customExercises': snapshot.customExercises,
      },
    );
  }

  /// Per-exercise summaries over completed [sessions], most recently trained
  /// first, capped at [maxExercises].
  List<ExerciseSummary> summarizeExercises(
    Iterable<WorkoutSession> sessions, {
    DateTime? now,
  }) {
    final today = now ?? DateTime.now();
    final windowStart = _windowStart(today);
    final recentStart = _daysBefore(today, windowDays ~/ 2 - 1);

    // Newest first, so each history list is newest first too and the display
    // name is the one used most recently.
    final ordered = analytics.eligibleSessions(sessions);
    final histories = <String, List<_SessionBest>>{};
    final names = <String, String>{};
    for (final session in ordered) {
      final performed = <String, List<gym.Set>>{};
      for (final exercise in session.exercises) {
        final sets = exercise.sets.where((set) => set.reps > 0);
        if (sets.isEmpty) continue;
        final key = ExerciseCatalog.identity(
          exercise.name,
          exercise.exerciseId,
        );
        names.putIfAbsent(
          key,
          () => ExerciseCatalog.displayName(key, exercise.name.trim()),
        );
        performed.putIfAbsent(key, () => []).addAll(sets);
      }
      for (final entry in performed.entries) {
        histories
            .putIfAbsent(entry.key, () => [])
            .add(_SessionBest.of(_day(session.date), entry.value));
      }
    }

    final summaries = [
      for (final entry in histories.entries)
        _summarize(names[entry.key]!, entry.value, windowStart, recentStart),
    ]..sort((a, b) {
      final byDate = b.lastDate.compareTo(a.lastDate);
      return byDate != 0
          ? byDate
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return List.unmodifiable(summaries.take(maxExercises));
  }

  /// Names used in [plans] or [sessions] that aren't library exercises, in
  /// their most recent casing, sorted.
  static List<String> customExercises(
    Iterable<WorkoutPlan> plans,
    Iterable<WorkoutSession> sessions,
  ) {
    final library = {
      for (final name in ExerciseLibrary.allExercises) _key(name),
    };
    final custom = <String, String>{};
    void add(String name) {
      final key = _key(name);
      if (key.isEmpty || library.contains(key)) return;
      custom.putIfAbsent(key, () => name.trim().replaceAll(_spaces, ' '));
    }

    // By the name each one goes by now, so a renamed exercise is listed once
    // and a renamed library exercise is offered under its new name.
    for (final plan in plans) {
      for (final exercise in plan.exercises) {
        add(ExerciseCatalog.label(exercise.name, exercise.exerciseId));
      }
    }
    for (final session in sessions) {
      for (final exercise in session.exercises) {
        add(ExerciseCatalog.label(exercise.name, exercise.exerciseId));
      }
    }
    return custom.values.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  ExerciseSummary _summarize(
    String name,
    List<_SessionBest> history,
    DateTime windowStart,
    DateTime recentStart,
  ) {
    final inWindow =
        history.where((entry) => !entry.day.isBefore(windowStart)).toList();
    final recent = inWindow.where((entry) => !entry.day.isBefore(recentStart));
    final earlier = inWindow.where((entry) => entry.day.isBefore(recentStart));
    final useE1rm = inWindow.any((entry) => entry.e1rm > 0);

    double? best(Iterable<_SessionBest> entries) {
      final values =
          useE1rm
              ? entries.map((entry) => entry.e1rm).where((value) => value > 0)
              : entries.map((entry) => entry.reps.toDouble());
      if (values.isEmpty) return null;
      final top = values.reduce((a, b) => a > b ? a : b);
      return double.parse(top.toStringAsFixed(1));
    }

    final bestRecent = inWindow.isEmpty ? null : best(recent);
    final bestEarlier = inWindow.isEmpty ? null : best(earlier);
    // The oldest session that reached it, so a lift that hasn't moved is
    // compared with when it got there.
    final earlierBest =
        bestEarlier == null
            ? null
            : earlier.lastWhere((entry) => best([entry]) == bestEarlier);
    final ExerciseTrend trend;
    if (inWindow.isEmpty) {
      trend = ExerciseTrend.notRecent;
    } else if (!history.last.day.isBefore(windowStart)) {
      trend = ExerciseTrend.newExercise;
    } else if (inWindow.length < minSessionsForTrend ||
        bestRecent == null ||
        bestEarlier == null ||
        bestEarlier <= 0) {
      trend = ExerciseTrend.notEnoughData;
    } else {
      final change = (bestRecent - bestEarlier) / bestEarlier;
      // A steady step on a heavy lift is a small share of it. It still counts
      // when it is more than the exercise has ever done before.
      final bestBefore =
          best(history.where((entry) => entry.day.isBefore(recentStart))) ?? 0;
      trend =
          change > trendThreshold ||
                  (change >= newBestThreshold && bestRecent > bestBefore)
              ? ExerciseTrend.improving
              : change < -trendThreshold
              ? ExerciseTrend.declining
              : useE1rm && _brokeNewGround(history, recentStart, bestEarlier)
              ? ExerciseTrend.steady
              : ExerciseTrend.stalled;
    }

    return ExerciseSummary(
      name: name,
      lastDate: history.first.day,
      lastTopSet: history.first.top,
      sessionsInWindow: inWindow.length,
      metric: inWindow.isEmpty ? null : (useE1rm ? 'e1rm' : 'reps'),
      bestRecent: bestRecent,
      bestEarlier: bestEarlier,
      earlierSet: useE1rm ? earlierBest?.strongest : earlierBest?.longest,
      earlierDate: earlierBest?.day,
      trend: trend,
    );
  }

  /// Whether a set since [recentStart] was one the lift had never had, as
  /// heavy for as many reps, and about as strong as [bestEarlier]. An easy set
  /// at an odd weight doesn't count.
  static bool _brokeNewGround(
    List<_SessionBest> history,
    DateTime recentStart,
    double bestEarlier,
  ) {
    final before = [
      for (final entry in history)
        if (entry.day.isBefore(recentStart)) ...entry.sets,
    ];
    return history
        .where((entry) => !entry.day.isBefore(recentStart))
        .expand((entry) => entry.sets)
        .any(
          (set) =>
              StatisticsAnalyticsService.estimatedOneRepMax(set) >=
                  bestEarlier * (1 - trendThreshold) &&
              !before.any(
                (old) => old.weight >= set.weight && old.reps >= set.reps,
              ),
        );
  }

  Map<String, dynamic> _planJson(
    String ref,
    WorkoutPlan plan, {
    required String unit,
    DateTime? lastDone,
    CoachBlockPlace? block,
  }) => {
    'ref': ref,
    'name': plan.name,
    if (lastDone != null) 'lastDone': coachDate(lastDone),
    if (block != null) 'block': block.toJson(),
    'exercises': [
      for (final exercise in plan.exercises) _exerciseJson(exercise, unit),
    ],
  };

  Map<String, dynamic> _exerciseJson(ExerciseTemplate exercise, String unit) {
    final guidance = CoachGuidance.of(exercise);
    return {
      // The same name its history goes by, whatever the plan stored.
      'name': ExerciseCatalog.label(exercise.name, exercise.exerciseId),
      if (ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId))
        'timed': true,
      'sets': [for (final set in coachSetsOf(exercise)) set.toJson(unit)],
      ...guidance.toJson(),
      // A mixed prescription (`1 x 1 + 1 x 3`) and effort written as RIR have
      // no field of their own.
      if (guidance.repsMin == null && coachNote(exercise.prescription) != null)
        'prescription': coachNote(exercise.prescription),
      if (guidance.rpe == null && coachNote(exercise.effort) != null)
        'effort': coachNote(exercise.effort),
      if (coachNote(exercise.note) != null) 'note': coachNote(exercise.note),
    };
  }

  /// The workout the user is in the middle of: what is done, and what is
  /// still planned for today.
  Map<String, dynamic> _liveJson(
    WorkoutSession session,
    String unit,
    DateTime now,
  ) {
    String line(Exercise exercise, Iterable<gym.Set> sets) =>
        CoachTrainingLog.setsLine(
          sets.where((set) => set.reps > 0),
          unit,
          timed: ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId),
        );
    return {
      'plan': session.planName,
      'minutesSoFar': (session.elapsedSeconds(now) / 60).round(),
      'exercises': [
        for (final exercise in session.exercises)
          {
            'name': ExerciseCatalog.label(exercise.name, exercise.exerciseId),
            'done': line(exercise, exercise.performedSets),
            'stillToDo': line(
              exercise,
              exercise.sets.where((set) => !set.performed),
            ),
          },
      ],
    };
  }

  static DateTime _windowStart(DateTime now) =>
      _daysBefore(now, windowDays - 1);

  static DateTime _daysBefore(DateTime date, int days) {
    final day = _day(date);
    return DateTime(day.year, day.month, day.day - days);
  }

  static DateTime _day(DateTime date) {
    final local = date.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  /// Whole days, counted in UTC so a clock change doesn't cost one.
  static int _daysBetween(DateTime from, DateTime to) {
    final a = from.toLocal();
    final b = to.toLocal();
    return DateTime.utc(
      b.year,
      b.month,
      b.day,
    ).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
  }

  static final RegExp _spaces = RegExp(r'\s+');

  static String _key(String name) =>
      name.trim().replaceAll(_spaces, ' ').toLowerCase();
}

class _SessionBest {
  final DateTime day;
  final List<gym.Set> sets;
  final CoachSet top;

  /// The set with the best estimated 1RM, and that estimate. Null and 0 when
  /// no set has one.
  final CoachSet? strongest;
  final double e1rm;

  /// The set with the most reps, and how many.
  final CoachSet longest;
  final int reps;

  const _SessionBest({
    required this.day,
    required this.sets,
    required this.top,
    required this.strongest,
    required this.e1rm,
    required this.longest,
    required this.reps,
  });

  factory _SessionBest.of(DateTime day, List<gym.Set> sets) {
    // An assisted set keeps its negative weight: less help is harder.
    CoachSet kept(gym.Set set) => CoachSet(reps: set.reps, kg: set.weight);
    var top = sets.first;
    gym.Set? strongest;
    var e1rm = 0.0;
    var longest = sets.first;
    for (final set in sets) {
      if (set.weight > top.weight ||
          (set.weight == top.weight && set.reps > top.reps)) {
        top = set;
      }
      final estimate = StatisticsAnalyticsService.estimatedOneRepMax(set);
      if (estimate > e1rm) {
        e1rm = estimate;
        strongest = set;
      }
      if (set.reps > longest.reps) longest = set;
    }
    return _SessionBest(
      day: day,
      sets: sets,
      top: kept(top),
      strongest: strongest == null ? null : kept(strongest),
      e1rm: e1rm,
      longest: kept(longest),
      reps: longest.reps,
    );
  }
}
