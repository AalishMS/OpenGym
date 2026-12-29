import '../../models/workout_session.dart';
import '../../utils/statistics_format.dart';
import '../../utils/weight_units.dart';
import '../exercise_catalog.dart';
import 'coach_context_builder.dart';
import 'coach_training_log.dart';

enum CoachInsightKind {
  comeback,
  lastWorkout,
  declining,
  stalled,
  missingMuscle,
  blockEnding,
  improving,
}

/// Something in the log worth asking the Coach about, found on the phone
/// before any request is made: a fact, and the question that follows from it.
class CoachInsight {
  final CoachInsightKind kind;
  final String title;
  final String detail;

  /// Sent as the user's message when they pick it.
  final String prompt;

  const CoachInsight({
    required this.kind,
    required this.title,
    required this.detail,
    required this.prompt,
  });
}

/// Finds what in the active split deserves a question. Pure and offline.
abstract final class CoachInsights {
  static const int maxInsights = 3;

  /// Days without a workout before the first one back needs a plan.
  static const int comebackDays = 10;

  /// Workouts in the last four weeks before an untrained muscle group is
  /// worth pointing out.
  static const int minWorkoutsForMuscles = 6;

  static const List<String> _bigGroups = ['Legs', 'Back', 'Chest', 'Shoulders'];

  static List<CoachInsight> of(CoachContext context) {
    final log = context.log;
    if (log == null || log.sessions.isEmpty) return const [];
    final last = log.sessions.first;
    final since = _daysBetween(last.date, log.today);
    if (since >= comebackDays) {
      // Everything else here describes training that has stopped.
      return [_comeback(since)];
    }

    final planned = {
      for (final plan in context.snapshot.plans)
        for (final exercise in plan.exercises)
          ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
    };
    // Only lifts still in a plan: the rest have been dropped on purpose.
    final lifts = [
      for (final summary in context.exercises)
        if (planned.contains(ExerciseCatalog.identity(summary.name))) summary,
    ];
    ExerciseSummary? lift(
      ExerciseTrend trend,
      Comparator<ExerciseSummary> order,
    ) =>
        (lifts.where((summary) => summary.trend == trend).toList()..sort(order))
            .firstOrNull;

    final declining = lift(ExerciseTrend.declining, _mostBehind);
    final stalled = lift(ExerciseTrend.stalled, _mostBehind);
    final improving = lift(ExerciseTrend.improving, _biggest);
    final missing = _missingMuscle(context);
    final ending = _endingBlock(context);
    return [
      if (since <= 1) _lastWorkout(last, since),
      if (declining != null) _declining(declining, log.unit),
      ?ending,
      if (stalled != null) _stalled(stalled, log.unit),
      ?missing,
      if (improving != null) _improving(improving, log.unit),
    ].take(maxInsights).toList();
  }

  /// The lift furthest behind where it was, so one that hasn't moved at all
  /// comes before one that crept up.
  static int _mostBehind(ExerciseSummary a, ExerciseSummary b) {
    double change(ExerciseSummary lift) =>
        (lift.bestRecent ?? 0) / (lift.bestEarlier ?? 1);
    final byChange = change(a).compareTo(change(b));
    return byChange != 0 ? byChange : _biggest(a, b);
  }

  /// The most-trained lift, then the heaviest: progress on a squat is better
  /// news than progress on a curl.
  static int _biggest(ExerciseSummary a, ExerciseSummary b) {
    final bySessions = b.sessionsInWindow.compareTo(a.sessionsInWindow);
    if (bySessions != 0) return bySessions;
    double weight(ExerciseSummary lift) =>
        lift.metric == 'e1rm' ? lift.bestRecent ?? 0 : 0;
    return weight(b).compareTo(weight(a));
  }

  static CoachInsight _comeback(int days) => CoachInsight(
    kind: CoachInsightKind.comeback,
    title: 'Ease back in',
    detail: '$days days since your last workout',
    prompt:
        "I haven't trained for $days days. How should I start again, and "
        'with what weights?',
  );

  static CoachInsight _lastWorkout(WorkoutSession session, int since) =>
      CoachInsight(
        kind: CoachInsightKind.lastWorkout,
        title: 'Look back at ${session.planName}',
        detail: since == 0 ? 'Finished today' : 'Finished yesterday',
        prompt:
            'How did my last ${session.planName} workout go compared with the '
            'one before, and what should I aim for next time?',
      );

  static CoachInsight _declining(ExerciseSummary lift, String unit) =>
      CoachInsight(
        kind: CoachInsightKind.declining,
        title: '${lift.name} is going down',
        detail: _change(lift, unit),
        prompt:
            "My ${lift.name} is going down. What's happening, and what should "
            'I change?',
      );

  static CoachInsight _stalled(ExerciseSummary lift, String unit) =>
      CoachInsight(
        kind: CoachInsightKind.stalled,
        title: '${lift.name} has stalled',
        detail: _change(lift, unit),
        prompt: 'My ${lift.name} has stalled. How do I get it moving again?',
      );

  static CoachInsight _improving(ExerciseSummary lift, String unit) =>
      CoachInsight(
        kind: CoachInsightKind.improving,
        title: '${lift.name} is going up',
        detail: _change(lift, unit),
        prompt:
            'My ${lift.name} is going up. Show me how it has gone, and how to '
            'keep it going.',
      );

  /// `Estimated max 92.5 kg, from 97.5 kg two weeks before`, or `the same as
  /// two weeks before` when the two read alike.
  static String _change(ExerciseSummary lift, String unit) {
    final recent = lift.bestRecent ?? 0;
    final earlier = lift.bestEarlier ?? 0;
    final reps = lift.metric == 'reps';
    String figure(double value) =>
        reps
            ? formatRepCount(value.round())
            : formatWeightWithUnit(value, unit);
    final now = figure(recent);
    final before = figure(earlier);
    final from = switch (reps) {
      _ when now == before => 'the same as',
      true => 'from ${earlier.round()}',
      false => 'from $before',
    };
    return '${reps ? 'Best' : 'Estimated max'} $now, $from two weeks before';
  }

  static CoachInsight? _missingMuscle(CoachContext context) {
    final log = context.log!;
    final windowStart = DateTime(
      log.today.year,
      log.today.month,
      log.today.day - CoachContextBuilder.windowDays + 1,
    );
    final recent =
        log.sessions.where((s) => !s.date.isBefore(windowStart)).length;
    if (recent < minWorkoutsForMuscles) return null;
    // A custom exercise has no muscle group, so it may be the missing work.
    if (log.sessions
        .take(recent)
        .expand((session) => session.exercises)
        .any((e) => CoachTrainingLog.muscleOf(e.name, e.exerciseId) == null)) {
      return null;
    }
    final muscles = log.muscles();
    for (final group in _bigGroups) {
      final sets = (muscles[group] as Map?)?['setsPerWeek'] as num? ?? 0;
      if (sets > 0) continue;
      final name = group.toLowerCase();
      return CoachInsight(
        kind: CoachInsightKind.missingMuscle,
        title: 'No $name in four weeks',
        detail: '$recent workouts, none with ${_indefinite(name)} exercise',
        prompt:
            "I haven't trained $name in four weeks. How do I fit some into my "
            'plans?',
      );
    }
    return null;
  }

  static String _indefinite(String name) => switch (name) {
    'legs' => 'a leg',
    'shoulders' => 'a shoulder',
    _ => 'a $name',
  };

  static CoachInsight? _endingBlock(CoachContext context) {
    final places = [
      for (final plan in context.snapshot.plans)
        ?context.blocks[plan.id],
    ];
    // Plans move through a block on their own, so wait for all of them.
    if (places.isEmpty ||
        places.any((place) => !place.isLastWeek || place.weeks < 2)) {
      return null;
    }
    final name = places.first.block;
    if (places.any((place) => place.block != name)) return null;
    return CoachInsight(
      kind: CoachInsightKind.blockEnding,
      title: '$name is in its last week',
      detail: 'Week ${places.first.week} of ${places.first.weeks}',
      prompt:
          '$name is in its last week. How did it go, and what should I change '
          'for the next block?',
    );
  }

  static int _daysBetween(DateTime from, DateTime to) {
    final a = from.toLocal();
    final b = to.toLocal();
    // UTC days, so a clock change doesn't cost one.
    return DateTime.utc(
      b.year,
      b.month,
      b.day,
    ).difference(DateTime.utc(a.year, a.month, a.day)).inDays;
  }
}
