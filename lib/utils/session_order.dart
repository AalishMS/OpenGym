import '../models/workout_session.dart';

/// Newest first: by date, then by when the workout was started, then by id.
///
/// A total order, so sorting the whole history and slotting in one row at a
/// time agree even for workouts that share a date.
int compareNewestFirst(WorkoutSession a, WorkoutSession b) {
  final byDate = b.date.compareTo(a.date);
  if (byDate != 0) return byDate;
  final aStarted = a.startedAt;
  final bStarted = b.startedAt;
  if (aStarted != bStarted) {
    if (aStarted == null) return 1;
    if (bStarted == null) return -1;
    return bStarted.compareTo(aStarted);
  }
  return (b.id ?? '').compareTo(a.id ?? '');
}
