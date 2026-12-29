import '../../data/exercise_library.dart';
import '../../models/coach_proposal.dart';
import '../../models/exercise.dart';
import '../../models/set.dart' as gym;
import '../../models/statistics.dart';
import '../../models/workout_session.dart';
import '../../utils/weight_units.dart';
import '../exercise_catalog.dart';
import '../statistics_analytics_service.dart';
import 'proposal_validator.dart';

/// The active split's finished workouts, as the Coach reads them: compact
/// lines instead of rows, with the arithmetic already done. The first request
/// of a turn carries a little of it, and [answer] gives the model the rest
/// when it asks.
///
/// Pure: callers pass the sessions in. Notes are never read, so none can be
/// sent.
class CoachTrainingLog {
  static const int maxHistorySessions = 30;
  static const int maxWorkouts = 15;
  static const int maxRecords = 40;
  static const int defaultVolumeWeeks = 12;
  static const int maxVolumeWeeks = 26;

  /// Finished, live workouts, newest first.
  final List<WorkoutSession> sessions;
  final String unit;
  final DateTime today;
  final StatisticsAnalyticsService analytics;

  CoachTrainingLog({
    required Iterable<WorkoutSession> sessions,
    required this.today,
    String unit = kWeightUnitKg,
    this.analytics = const StatisticsAnalyticsService(),
  }) : sessions = analytics.eligibleSessions(sessions),
       unit = normalizeWeightUnit(unit);

  /// The last [count] workouts, set by set.
  List<Map<String, dynamic>> recent(int count) => [
    for (final session in sessions.take(count)) workoutJson(session, unit),
  ];

  /// Working sets a week for each muscle group over the last four weeks and
  /// the four before them, most-trained first.
  Map<String, dynamic> muscles() {
    final now = _setsByMuscle(_daysAgo(27), today);
    final before = _setsByMuscle(_daysAgo(55), _daysAgo(28));
    final names =
        {...now.keys, ...before.keys}.toList()
          ..sort((a, b) => (now[b] ?? 0).compareTo(now[a] ?? 0));
    num weekly(int? sets) =>
        coachNumber(double.parse(((sets ?? 0) / 4).toStringAsFixed(1)));
    return {
      for (final name in names)
        name: {
          'setsPerWeek': weekly(now[name]),
          'previous4Weeks': weekly(before[name]),
        },
    };
  }

  /// What the model asked to see. Always an answer: an exercise that was never
  /// logged says so, with the closest names that were.
  Map<String, dynamic> answer(CoachLookup lookup) => switch (lookup.kind) {
    CoachLookupKind.exerciseHistory => _history(lookup),
    CoachLookupKind.workouts => _workouts(lookup),
    CoachLookupKind.records => _records(),
    CoachLookupKind.volume => _volume(lookup),
  };

  /// The points of a chart, or null when the lift has too few to plot.
  ExerciseProgress? progress(CoachChartRef chart) {
    final name = trainedName(chart.exercise);
    if (name == null) return null;
    final result = analytics.exerciseProgress(
      sessions,
      name,
      metricOf(chart.metric),
    );
    return result.points.length < 2 ? null : result;
  }

  static ExerciseMetric metricOf(CoachChartMetric metric) => switch (metric) {
    CoachChartMetric.strength => ExerciseMetric.estimatedOneRepMax,
    CoachChartMetric.weight => ExerciseMetric.bestWeight,
    CoachChartMetric.volume => ExerciseMetric.sessionVolume,
    CoachChartMetric.reps => ExerciseMetric.totalReps,
  };

  late final Map<String, String> _directory = analytics.exerciseDirectory(
    sessions,
  );

  /// The logged exercise [name] means: the same movement, or null.
  String? trainedName(String name) =>
      _directory[ExerciseCatalog.identity(name)];

  Map<String, dynamic> _history(CoachLookup lookup) {
    final asked = lookup.exercise?.trim() ?? '';
    final name = trainedName(asked);
    if (name == null) {
      return {
        'lookup': 'exercise_history',
        'exercise': asked,
        'error': 'Never logged in this split.',
        'closest': ProposalValidator.closestExercises(
          asked,
          candidates: _directory.values,
          limit: 5,
        ),
      };
    }
    final id = ExerciseCatalog.identity(asked);
    final entries = <(WorkoutSession, List<gym.Set>)>[
      for (final session in sessions)
        if (_setsOf(session, id) case final sets when sets.isNotEmpty)
          (session, sets),
    ];
    final timed = ExerciseCatalog.isTimed(name, id);
    final inRange = [
      for (final entry in entries)
        if (_within(entry.$1.date, lookup.from, lookup.to)) entry,
    ];
    return {
      'lookup': 'exercise_history',
      'exercise': name,
      'timesTrained': entries.length,
      'firstTrained': coachDate(entries.last.$1.date),
      'best': _bestOf(entries, timed: timed),
      'workouts': [
        for (final (session, sets) in inRange.take(maxHistorySessions))
          {
            'date': coachDate(session.date),
            'plan': session.planName,
            'sets': setsLine(sets, unit, timed: timed),
            if (!timed && _bestEstimate(sets) > 0)
              'est1rm': coachWeight(_bestEstimate(sets), unit),
          },
      ],
      if (inRange.length > maxHistorySessions)
        'olderWorkoutsLeftOut': inRange.length - maxHistorySessions,
    };
  }

  Map<String, dynamic> _workouts(CoachLookup lookup) {
    final found = [
      for (final session in sessions)
        if (_within(session.date, lookup.from, lookup.to)) session,
    ];
    return {
      'lookup': 'workouts',
      if (lookup.from != null) 'from': coachDate(lookup.from!),
      if (lookup.to != null) 'to': coachDate(lookup.to!),
      'count': found.length,
      'workouts': [
        for (final session in found.take(maxWorkouts))
          workoutJson(session, unit),
      ],
      if (found.length > maxWorkouts)
        'olderWorkoutsLeftOut': found.length - maxWorkouts,
    };
  }

  Map<String, dynamic> _records() {
    final byLift = <String, List<(WorkoutSession, List<gym.Set>)>>{};
    for (final session in sessions) {
      final sets = <String, List<gym.Set>>{};
      for (final exercise in session.exercises) {
        final performed = _performed(exercise);
        if (performed.isEmpty) continue;
        sets
            .putIfAbsent(
              ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
              () => [],
            )
            .addAll(performed);
      }
      for (final entry in sets.entries) {
        byLift.putIfAbsent(entry.key, () => []).add((session, entry.value));
      }
    }
    final ordered =
        byLift.entries.toList()
          ..sort((a, b) => b.value.length.compareTo(a.value.length));
    return {
      'lookup': 'records',
      'lifts': [
        for (final entry in ordered.take(maxRecords))
          {
            'exercise': _directory[entry.key],
            'timesTrained': entry.value.length,
            ..._bestOf(
              entry.value,
              timed: ExerciseCatalog.isTimed(
                _directory[entry.key] ?? '',
                entry.key,
              ),
            ),
          },
      ],
    };
  }

  Map<String, dynamic> _volume(CoachLookup lookup) {
    final to = _day(lookup.to ?? today);
    final earliest = DateTime(
      to.year,
      to.month,
      to.day - maxVolumeWeeks * 7 + 1,
    );
    var from = _day(
      lookup.from ??
          DateTime(to.year, to.month, to.day - defaultVolumeWeeks * 7 + 1),
    );
    if (from.isBefore(earliest)) from = earliest;
    final weeks = <Map<String, dynamic>>[];
    // Whole weeks back from the last day, so the newest is a full one.
    var end = to;
    while (!end.isBefore(from)) {
      final start = DateTime(end.year, end.month, end.day - 6);
      final inWeek = [
        for (final session in sessions)
          if (_within(session.date, start, end)) session,
      ];
      final totals = StatisticsAnalyticsService.totalsOf([
        for (final session in inWeek) ...session.exercises,
      ]);
      weeks.add({
        'from': coachDate(start),
        'to': coachDate(end),
        'workouts': inWeek.length,
        'sets': totals.sets,
        'volume': kilogramsToUnit(totals.volume, unit).round(),
        if (inWeek.isNotEmpty) 'setsByMuscle': _setsByMuscle(start, end),
      });
      end = DateTime(end.year, end.month, end.day - 7);
    }
    return {'lookup': 'volume', 'weeks': weeks};
  }

  Map<String, dynamic> _bestOf(
    List<(WorkoutSession, List<gym.Set>)> entries, {
    required bool timed,
  }) {
    (gym.Set, DateTime)? heaviest;
    (gym.Set, DateTime)? most;
    (double, DateTime)? estimate;
    for (final (session, sets) in entries) {
      for (final set in sets) {
        final top = heaviest?.$1;
        if (top == null ||
            set.weight > top.weight ||
            (set.weight == top.weight && set.reps > top.reps)) {
          heaviest = (set, session.date);
        }
        if (most == null || set.reps > most.$1.reps) most = (set, session.date);
      }
      final best = _bestEstimate(sets);
      if (best > (estimate?.$1 ?? 0)) estimate = (best, session.date);
    }
    return {
      if (timed && most != null)
        'longestHold': '${most.$1.reps}s on ${coachDate(most.$2)}',
      if (!timed && heaviest != null && heaviest.$1.weight != 0)
        'heaviest':
            '${setLine(heaviest.$1, unit)} on ${coachDate(heaviest.$2)}',
      if (!timed && most != null)
        'mostReps': '${setLine(most.$1, unit)} on ${coachDate(most.$2)}',
      if (!timed && estimate != null)
        'est1rm':
            '${coachWeight(estimate.$1, unit)} on ${coachDate(estimate.$2)}',
    };
  }

  Map<String, int> _setsByMuscle(DateTime from, DateTime to) {
    final sets = <String, int>{};
    for (final session in sessions) {
      if (!_within(session.date, from, to)) continue;
      for (final exercise in session.exercises) {
        final count = _performed(exercise).length;
        final muscle = muscleOf(exercise.name, exercise.exerciseId);
        if (count == 0 || muscle == null) continue;
        sets.update(muscle, (n) => n + count, ifAbsent: () => count);
      }
    }
    return sets;
  }

  /// The library group an exercise trains, or null for a custom one.
  static String? muscleOf(String name, [String? exerciseId]) {
    final category =
        ExerciseCatalog.getById(
          ExerciseCatalog.identity(name, exerciseId),
        )?.category;
    return ExerciseLibrary.exercisesByCategory.containsKey(category)
        ? category
        : null;
  }

  static List<gym.Set> _performed(Exercise exercise) => [
    for (final set in exercise.performedSets)
      if (set.reps > 0) set,
  ];

  static List<gym.Set> _setsOf(WorkoutSession session, String id) => [
    for (final exercise in session.exercises)
      if (ExerciseCatalog.identity(exercise.name, exercise.exerciseId) == id)
        ..._performed(exercise),
  ];

  /// To a tenth of a kilogram: it is an estimate, and the model repeats every
  /// digit it is given.
  static double _bestEstimate(List<gym.Set> sets) {
    final best = sets
        .map(StatisticsAnalyticsService.estimatedOneRepMax)
        .fold(0.0, (best, value) => value > best ? value : best);
    return (best * 10).round() / 10;
  }

  /// One workout as the model reads it.
  static Map<String, dynamic> workoutJson(WorkoutSession session, String unit) {
    final seconds = session.durationSeconds ?? 0;
    // One line per exercise, even when a workout holds it twice.
    final exercises = <String, String>{};
    for (final exercise in session.exercises) {
      final sets = _performed(exercise);
      if (sets.isEmpty) continue;
      final line = setsLine(
        sets,
        unit,
        timed: ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId),
      );
      exercises.update(
        ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        (earlier) => '$earlier, $line',
        ifAbsent: () => line,
      );
    }
    return {
      'date': coachDate(session.date),
      'plan': session.planName,
      if (seconds >= 60) 'minutes': (seconds / 60).round(),
      'exercises': exercises,
    };
  }

  /// `60x8@8, 60x8, 65x6`.
  static String setsLine(
    Iterable<gym.Set> sets,
    String unit, {
    bool timed = false,
  }) => [for (final set in sets) setLine(set, unit, timed: timed)].join(', ');

  /// Weight × reps, with the effort when it was logged: `60x8@8`. `BWx10` is
  /// bodyweight, `-20x8` has 20 of assistance, and `45s` is a hold.
  static String setLine(gym.Set set, String unit, {bool timed = false}) {
    final effort = set.rpe == null ? '' : '@${set.rpe}';
    if (timed) {
      final load = set.weight == 0 ? '' : '${coachWeight(set.weight, unit)}x';
      return '$load${set.reps}s$effort';
    }
    final load = set.weight == 0 ? 'BW' : '${coachWeight(set.weight, unit)}';
    return '${load}x${set.reps}$effort';
  }

  DateTime _daysAgo(int days) =>
      DateTime(today.year, today.month, today.day - days);

  static DateTime _day(DateTime date) {
    final local = date.toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  /// Whole days, both ends included. A null end is open.
  static bool _within(DateTime date, DateTime? from, DateTime? to) {
    final day = _day(date);
    return (from == null || !day.isBefore(_day(from))) &&
        (to == null || !day.isAfter(_day(to)));
  }
}

String coachDate(DateTime date) {
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}
