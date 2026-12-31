import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/statistics.dart';
import '../models/workout_session.dart';
import '../utils/statistics_format.dart';
import '../utils/weight_units.dart';
import 'exercise_catalog.dart';
import 'load_mode.dart';
import 'statistics_analytics_service.dart';

/// Something a logged workout earned, for its summary and share headline.
class SummaryAchievement {
  /// Stable within one summary, to remember the chosen headline.
  final String id;

  /// `New heaviest weight`, `First unassisted`, `+2 reps`.
  final String title;

  /// `Bench Press · 100 kg × 3`; null for the workout as a whole, whose title
  /// says it all.
  final String? detail;

  /// Higher leads.
  final int rank;

  /// The lift it is about, by catalog identity; null for the workout as a
  /// whole.
  final String? lift;

  /// More reps than the last comparable workout: the summary's lift
  /// comparison says the same when the lift's top set gained them.
  final bool repGain;

  const SummaryAchievement({
    required this.id,
    required this.title,
    required this.rank,
    this.detail,
    this.lift,
    this.repGain = false,
  });

  /// The headline as shared: `New heaviest weight: Bench Press · 100 kg × 3`.
  String get headline => detail == null ? title : '$title: $detail';
}

/// What [session] earned against [history], the split's completed workouts,
/// strongest first. Records come from the app's one record judge (every
/// record type, as History and Stats show them); on top of them: a first set
/// without assistance, more reps or less effort than the last comparable
/// workout at the same load, a round-number load crossed for the first time
/// and workout-count milestones. Empty when nothing stands out, which leaves
/// the summary as it always was.
List<SummaryAchievement> summaryAchievements(
  WorkoutSession session,
  Iterable<WorkoutSession> history, {
  required String unit,
}) {
  String identity(Exercise e) => ExerciseCatalog.identity(e.name, e.exerciseId);
  String label(Exercise e) => ExerciseCatalog.label(e.name, e.exerciseId);
  bool timed(Exercise e) => ExerciseCatalog.isTimed(e.name, e.exerciseId);
  Iterable<gym.Set> done(Exercise e) =>
      e.sets.where((s) => s.performed && s.reps > 0);
  String set(Exercise e, double weight, int reps) =>
      _together(formatSetSummary(weight, reps, unit, timed: timed(e)));

  final earlier = [
    for (final other in history)
      if (other.id != session.id &&
          other.deletedAt == null &&
          other.isCompleted &&
          other.splitId == session.splitId &&
          StatisticsAnalyticsService.isLoggedBefore(other, session))
        other,
  ]..sort((a, b) => b.date.compareTo(a.date));
  final found = <SummaryAchievement>[];
  final withRecord = <String>{};
  final withHeaviest = <String>{};

  // Records, by the shared judge.
  final judge = const StatisticsAnalyticsService().recordJudge(earlier);
  for (final event in judge.recordsFor(session)) {
    final name = ExerciseCatalog.label(event.exerciseName, event.exerciseId);
    final key = ExerciseCatalog.identity(event.exerciseName, event.exerciseId);
    withRecord.add(key);
    for (final a in event.achievements) {
      if (a.type == RecordType.heaviestWeight) withHeaviest.add(key);
      found.add(
        SummaryAchievement(
          // With the weight, since a lift can earn most reps both at
          // bodyweight and with weight.
          id: 'record:${event.exerciseId ?? event.exerciseName}:${a.type.name}:${a.reps}:${a.setWeight}',
          title: a.type.label(a.reps),
          detail:
              '$name · ${_together(formatSetSummary(a.setWeight, a.setReps, unit, timed: a.type == RecordType.longestHold))}',
          rank: switch (a.type) {
            RecordType.heaviestWeight => 90,
            RecordType.estimatedOneRepMax => 80,
            RecordType.mostReps when a.setWeight != 0 => 75,
            RecordType.repBest => 70,
            RecordType.mostReps || RecordType.longestHold => 65,
          },
          lift: key,
        ),
      );
    }
  }

  final pastSets = <String, List<gym.Set>>{};
  for (final other in earlier) {
    for (final e in other.exercises) {
      pastSets.putIfAbsent(identity(e), () => []).addAll(done(e));
    }
  }
  // The last workout of the same plan that had each lift, newest first.
  Exercise? lastComparable(String key) {
    for (final other in earlier) {
      if (other.planId == null || other.planId != session.planId) continue;
      for (final e in other.exercises) {
        if (identity(e) == key && done(e).isNotEmpty) return e;
      }
    }
    return null;
  }

  final milestones = isPounds(unit)
      ? const [95.0, 135.0, 185.0, 225.0, 275.0, 315.0, 365.0, 405.0, 495.0]
      : const [40.0, 60.0, 80.0, 100.0, 120.0, 140.0, 160.0, 180.0, 200.0];
  final seen = <String>{};
  for (final e in session.exercises) {
    final key = identity(e);
    if (!seen.add(key) || timed(e)) continue;
    final sets = done(e).toList();
    if (sets.isEmpty) continue;
    final before = pastSets[key] ?? const <gym.Set>[];

    // A first set without help, after only assisted ones.
    if (before.isNotEmpty &&
        before.every((s) => s.weight < 0) &&
        sets.any((s) => s.weight >= 0)) {
      final best = sets
          .where((s) => s.weight >= 0)
          .reduce(
            (a, b) =>
                b.weight > a.weight || (b.weight == a.weight && b.reps > a.reps)
                ? b
                : a,
          );
      found.add(
        SummaryAchievement(
          id: 'unassisted:$key',
          title: 'First unassisted',
          detail: '${label(e)} · ${set(e, best.weight, best.reps)}',
          rank: 95,
          lift: key,
        ),
      );
    }

    // A round-number load crossed for the first time.
    final top = sets.map((s) => s.weight).reduce((a, b) => a > b ? a : b);
    final pastTop = before.isEmpty
        ? null
        : before.map((s) => s.weight).reduce((a, b) => a > b ? a : b);
    if (pastTop != null) {
      final shownTop = kilogramsToUnit(top, unit);
      final shownPast = kilogramsToUnit(pastTop, unit);
      final crossed = milestones.lastWhere(
        (m) => shownTop >= m - 0.01 && shownPast < m - 0.01,
        orElse: () => -1,
      );
      if (crossed > 0) {
        // Added to bodyweight reads as added, as the load column does.
        final added =
            LoadMode.resolve(
              name: e.name,
              exerciseId: e.exerciseId,
              stored: e.loadMode,
              weights: [for (final s in e.sets) s.weight],
            ) ==
            LoadMode.added;
        found.add(
          SummaryAchievement(
            id: 'milestone:$key:$crossed',
            title:
                'First ${added ? '+' : ''}${formatEntryValue(crossed)}'
                '\u00A0${weightUnitLabel(unit)}',
            detail:
                '${label(e)} · ${set(e, top, sets.where((s) => s.weight == top).map((s) => s.reps).reduce((a, b) => a > b ? a : b))}',
            rank: 85,
            lift: key,
          ),
        );
      }
    }

    // A return to the same top load across five comparable workouts
    // followed by a new high is a breakthrough even without a record.
    // With one, the heaviest-weight record already says it.
    final recentTops = <double>[];
    for (final other in earlier) {
      if (session.planId == null || other.planId != session.planId) continue;
      final loads = [
        for (final row in other.exercises)
          if (identity(row) == key)
            for (final s in done(row))
              if (s.weight > 0) s.weight,
      ];
      if (loads.isEmpty) continue;
      recentTops.add(loads.reduce((a, b) => a > b ? a : b));
      if (recentTops.length == 5) break;
    }
    if (!withHeaviest.contains(key) &&
        recentTops.length == 5 &&
        top > recentTops.first + 0.001 &&
        recentTops.every((w) => (w - recentTops.first).abs() < 0.001)) {
      found.add(
        SummaryAchievement(
          id: 'breakthrough:$key',
          title: 'First increase in six workouts',
          detail:
              '${label(e)} · ${_together(formatWeightWithUnit(recentTops.first, unit))} → ${_together(formatWeightWithUnit(top, unit))}',
          rank: 88,
          lift: key,
        ),
      );
    }

    if (withRecord.contains(key)) continue;
    final last = lastComparable(key);
    if (last == null) continue;
    final previous = done(last).toList();
    // Compare like for like. Comparing the first set to the previous
    // workout's tired last set gives an achievement for identical workouts.
    if (sets.length != previous.length) continue;
    var gain = 0;
    var sameReps = true;
    var higherEffort = false;
    var rated = true;
    ({gym.Set now, gym.Set then})? easier;
    var comparable = true;
    for (final (i, now) in sets.indexed) {
      final then = previous[i];
      if ((now.weight - then.weight).abs() > 0.001) {
        comparable = false;
        break;
      }
      gain += now.reps - then.reps;
      if (now.reps != then.reps) sameReps = false;
      // Less effort is claimed only when every set was rated both times.
      if (now.rpe == null || then.rpe == null) {
        rated = false;
        continue;
      }
      if (now.rpe! > then.rpe!) higherEffort = true;
      if (now.rpe! < then.rpe!) easier ??= (now: now, then: then);
    }
    if (!comparable) continue;
    if (gain > 0) {
      found.add(
        SummaryAchievement(
          id: 'reps:$key',
          title: '+$gain ${gain == 1 ? 'rep' : 'reps'}',
          detail:
              '${label(e)} · ${sets.length == 1 ? set(e, sets.first.weight, sets.first.reps) : '${sets.length} sets, same loads'}',
          rank: 50,
          lift: key,
          repGain: true,
        ),
      );
    } else if (sameReps && rated && !higherEffort && easier != null) {
      found.add(
        SummaryAchievement(
          id: 'effort:$key',
          title: 'Same work, less effort',
          detail:
              '${label(e)} · ${set(e, easier.now.weight, easier.now.reps)} at RPE '
              '${easier.now.rpe} (was ${easier.then.rpe})',
          rank: 45,
          lift: key,
        ),
      );
    }
  }

  // Workout-count milestones in this split.
  final count = earlier.length + 1;
  const marks = [1, 10, 25, 50, 75, 100, 150, 200, 250, 300, 400, 500];
  if (marks.contains(count)) {
    found.add(
      SummaryAchievement(
        id: 'count:$count',
        title:
            '${count == 1 ? 'First' : _ordinal(count)} workout in this split',
        rank: count == 1 ? 30 : 40,
      ),
    );
  }

  found.sort((a, b) => b.rank.compareTo(a.rank));
  return found;
}

/// [text] with its spaces made non-breaking, so a set (`100 kg × 3`) never
/// wraps between its figures.
String _together(String text) => text.replaceAll(' ', '\u00A0');

String _ordinal(int n) {
  final tens = n % 100;
  final suffix = tens >= 11 && tens <= 13
      ? 'th'
      : switch (n % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$n$suffix';
}
