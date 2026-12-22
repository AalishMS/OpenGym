import '../models/statistics.dart';
import '../models/workout_session.dart';
import 'hive_service.dart';
import 'statistics_analytics_service.dart';
import 'workout_today.dart';

/// Judges a workout's sets as they are entered, by the app's one record
/// definition, and says when a set has just become a record.
///
/// The judge is built once per workout shown and kept until [reset] or
/// [rejudge]: the history it reads only changes when another week, another
/// movement name or another date is in play.
class LiveRecordTracker {
  /// The split whose logged workouts the shown workout is judged against,
  /// read each time a judge is built.
  final String? Function() splitId;

  RecordJudge? _judge;

  /// Record sets already felt, so each new one buzzes once. Null until the
  /// workout is first shown, so records it opened with stay quiet.
  Set<String>? _celebrated;

  LiveRecordTracker({required this.splitId});

  /// Forgets the judge and the records already felt, for another workout
  /// or after a change to which history counts (a merged movement).
  void reset() {
    _judge = null;
    _celebrated = null;
  }

  /// Forgets the judge only, after the workout's own date changed: which
  /// logs count as earlier depends on it.
  void rejudge() => _judge = null;

  /// Bests from the workouts [session] is judged against, built when first
  /// needed: the split's other logs ordered before it, exactly the window
  /// Finish judges it in - by date, then by ID for logs at the same time. A
  /// logged workout being edited therefore never has a record hidden by a
  /// later session.
  RecordJudge _judgeFor(WorkoutSession session) {
    final cached = _judge;
    if (cached != null) return cached;
    final currentId = session.id;
    return _judge = const StatisticsAnalyticsService().recordJudge(
      HiveService.getCompletedSessions(splitId: splitId()).where(
        (logged) =>
            logged.deletedAt == null &&
            logged.id != currentId &&
            StatisticsAnalyticsService.isLoggedBefore(logged, session),
      ),
    );
  }

  /// Set indexes, by exercise index, that would be heaviest-weight records if
  /// [session] were logged as entered. Judged by the app's one record
  /// definition, so a live mark is exactly a record the summary, History and
  /// Stats will show: none on a lift's first workout, one per lift, and none
  /// for timed holds.
  Map<int, Set<int>> marksFor(WorkoutSession session) {
    final marks = <int, Set<int>>{};
    // Only performed rows can be records: a prefilled or suggested value
    // waiting to be confirmed is not work done yet.
    final performed = WorkoutToday.performedView(session);
    for (final event in _judgeFor(session).recordsFor(performed)) {
      for (final achievement in event.achievements) {
        if (achievement.type != RecordType.heaviestWeight) continue;
        final exercise = achievement.exerciseIndex;
        final set = achievement.setIndex;
        if (exercise == null || set == null) continue;
        marks.putIfAbsent(exercise, () => {}).add(set);
      }
    }
    return marks;
  }

  Set<String> _recordSetsIn(WorkoutSession session) {
    if (session.isCompleted) return {};
    return {
      for (final MapEntry(key: exercise, value: sets)
          in marksFor(session).entries)
        for (final set in sets) '$exercise#$set',
    };
  }

  /// Takes note of the records [session] is shown with, the first time it
  /// is shown, so they never count as new.
  void noteShown(WorkoutSession session) =>
      _celebrated ??= _recordSetsIn(session);

  /// Whether a set in [session] has become a record since this was last
  /// asked (or since [noteShown]). Runs when a value entry closes.
  bool celebrate(WorkoutSession session) {
    final current = _recordSetsIn(session);
    final before = _celebrated ?? current;
    _celebrated = current;
    return current.difference(before).isNotEmpty;
  }
}
