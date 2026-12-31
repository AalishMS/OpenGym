import 'dart:math' as math;

import '../models/exercise.dart';
import '../models/set.dart' as gym;
import '../models/statistics.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_session.dart';
import '../utils/format.dart' as format;
import 'exercise_catalog.dart';

class StatisticsAnalyticsService {
  const StatisticsAnalyticsService();

  /// Exercise volume across calendar weeks, including gaps through this week.
  /// Timed sets count toward a week being trained but add no volume.
  List<WeeklyTrainingValue> weeklyVolume(
    Iterable<WorkoutSession> sessions, {
    String? exerciseName,
    String? splitId,
    DateTime? now,
    int firstDayOfWeek = DateTime.monday,
  }) {
    final current = startOfWeek(
      now ?? DateTime.now(),
      firstDay: firstDayOfWeek,
    );
    final end = DateTime(current.year, current.month, current.day + 7);
    final totals = <DateTime, double>{};
    final wanted = exerciseName == null
        ? null
        : ExerciseCatalog.identity(exerciseName);
    for (final session in eligibleSessions(sessions, splitId: splitId)) {
      if (!session.date.isBefore(end)) continue;
      var performed = false;
      var volume = 0.0;
      for (final exercise in session.exercises) {
        if (wanted != null &&
            ExerciseCatalog.identity(exercise.name, exercise.exerciseId) !=
                wanted) {
          continue;
        }
        final totals = totalsOf([exercise]);
        performed = performed || totals.sets > 0;
        volume += totals.volume;
      }
      if (!performed) continue;
      totals.update(
        startOfWeek(session.date, firstDay: firstDayOfWeek),
        (value) => value + volume,
        ifAbsent: () => volume,
      );
    }
    // A workout dated in the wrong century gets no bar, and neither does every
    // week since.
    final earliest = DateTime(current.year - 100);
    final first = totals.keys
        .where((week) => week.isAfter(earliest))
        .fold(current, (a, b) => a.isBefore(b) ? a : b);
    return List.unmodifiable([
      for (
        var week = first;
        !week.isAfter(current);
        week = DateTime(week.year, week.month, week.day + 7)
      )
        WeeklyTrainingValue(weekStart: week, volumeLoad: totals[week] ?? 0),
    ]);
  }

  String? latestExercise(Iterable<WorkoutSession> sessions) {
    final latest = <String, DateTime>{};
    for (final session in eligibleSessions(sessions)) {
      for (final exercise in session.exercises) {
        if (exercise.sets.any((set) => set.reps > 0)) {
          latest.putIfAbsent(
            ExerciseCatalog.identity(exercise.name, exercise.exerciseId),
            () => session.date,
          );
        }
      }
    }
    final directory = exerciseDirectory(sessions);
    final ids = latest.keys.toList()
      ..sort((a, b) {
        final date = latest[b]!.compareTo(latest[a]!);
        if (date != 0) return date;
        final name = directory[a]!.compareTo(directory[b]!);
        return name == 0 ? a.compareTo(b) : name;
      });
    return ids.isEmpty ? null : directory[ids.first];
  }

  /// The most reps Epley is trusted for. Up to here the estimate is the plain
  /// Epley formula, exactly as it has always been.
  static const int kEpleyMaxReps = 12;

  /// The longest set that still gives a **trend** a strength estimate. Epley
  /// (and every formula like it) overestimates as reps climb, because a long
  /// set is limited by endurance as much as by strength. From 13 to this many
  /// reps a set is read as if it were [kEpleyMaxReps] reps: the estimate stops
  /// rising instead of inflating. Past it a trend counts the set for volume
  /// only. Records have no such limit ([recordOneRepMax]).
  static const int kEstimateMaxReps = 20;

  /// The estimated 1RM a set gives a **trend**: Epley for 1–12 reps, capped at
  /// the 12-rep estimate for 13–20 reps, and none for longer sets. Needs added
  /// load: bodyweight and assisted sets (weight 0 or below) have none.
  static double estimatedOneRepMax(gym.Set set) =>
      set.reps > kEstimateMaxReps ? 0 : recordOneRepMax(set);

  /// The estimated 1RM a set gives a **record**: Epley for 1–12 reps, and a
  /// longer set counts as its first 12 reps, at any length. Whoever lifted a
  /// weight 25 times also lifted it 12 times, so one more rep never loses a
  /// record. It counts the same for the set judged and for the bar it leaves,
  /// or a long set would be a record again every time it was repeated.
  static double recordOneRepMax(gym.Set set) =>
      set.weight <= 0 || set.reps < 1
          ? 0
          : set.weight * (1 + math.min(set.reps, kEpleyMaxReps) / 30);

  /// A performed set with no added load and no help. Decided by the data, for
  /// library and custom exercises alike.
  static bool isBodyweightSet(gym.Set set) => set.weight == 0 && set.reps > 0;

  /// A performed set with help: assisted exercises (an assisted pull-up on a
  /// counterweight) store the assistance as a **negative weight in kg**, so
  /// -20 is 20 kg of assistance. Less assistance is progress.
  static bool isAssistedSet(gym.Set set) => set.weight < 0 && set.reps > 0;

  /// The kilograms of assistance in [set]: 20 for a weight of -20, else 0.
  static double assistanceOf(gym.Set set) => set.weight < 0 ? -set.weight : 0;

  /// The load a set adds to volume. Assistance is not load: it adds nothing,
  /// like bodyweight, instead of taking volume away.
  static double loadOf(gym.Set set) => set.weight > 0 ? set.weight : 0;

  List<WorkoutSession> eligibleSessions(
    Iterable<WorkoutSession> sessions, {
    String? splitId,
  }) {
    final result =
        sessions
            .where(
              (session) =>
                  session.isCompleted &&
                  session.deletedAt == null &&
                  (splitId == null || session.splitId == splitId),
            )
            .toList()
          ..sort((a, b) => b.date.compareTo(a.date));
    return List.unmodifiable(result);
  }

  /// What [exercises] add up to, for every total in the app.
  static ({int sets, int reps, double volume}) totalsOf(
    Iterable<Exercise> exercises,
  ) {
    var volume = 0.0;
    var reps = 0;
    var sets = 0;
    for (final exercise in exercises) {
      // A timed set's reps are seconds: it counts as a set, not as reps.
      final timed = ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId);
      for (final set in exercise.sets.where((set) => set.reps > 0)) {
        sets++;
        if (timed) continue;
        reps += set.reps;
        volume += loadOf(set) * set.reps;
      }
    }
    return (sets: sets, reps: reps, volume: volume);
  }

  SessionStatistics sessionStatistics(WorkoutSession session) {
    final totals = totalsOf(session.exercises);
    return SessionStatistics(
      session: session,
      volumeLoad: totals.volume,
      totalReps: totals.reps,
      totalSets: totals.sets,
    );
  }

  List<WorkoutSession> sessionsInPeriod(
    Iterable<WorkoutSession> sessions,
    StatisticsPeriod period, {
    DateTime? now,
    String? splitId,
    int firstDayOfWeek = DateTime.monday,
  }) {
    final eligible = eligibleSessions(sessions, splitId: splitId);
    final weeks = period.weekCount;
    if (weeks == null) return eligible;
    final currentWeek = startOfWeek(
      now ?? DateTime.now(),
      firstDay: firstDayOfWeek,
    );
    // Calendar days, not 24-hour steps: across a daylight-saving change a
    // fixed duration lands an hour off midnight and drops a workout logged
    // in that hour.
    final start = DateTime(
      currentWeek.year,
      currentWeek.month,
      currentWeek.day - (weeks - 1) * 7,
    );
    final end = DateTime(
      currentWeek.year,
      currentWeek.month,
      currentWeek.day + 7,
    );
    return List.unmodifiable(
      eligible.where(
        (session) =>
            !session.date.isBefore(start) && session.date.isBefore(end),
      ),
    );
  }

  /// Every record in [sessions], newest workout first. This is the app's one
  /// definition of a record: the marks in the log, the workout summary,
  /// History, Stats and the Dashboard all read it.
  ///
  /// - A record is a lift that beat an earlier best of its own in a workout:
  ///   one event, however many bests it beat. More weight × reps than before
  ///   is not a best by itself.
  /// - Only completed, live workouts count, oldest first, and only sets with
  ///   reps above zero.
  /// - Lifts are matched by canonical catalog identity (`ExerciseCatalog`),
  ///   so renamed and merged occurrences share one history.
  /// - The first workout with performed sets of a lift sets its baselines and
  ///   yields no records, not even between its own sets.
  /// - After that, each workout is compared with the workouts before it, never
  ///   with its own sets, so one workout breaks each record at most once.
  ///   Every record needs an earlier value of its own kind to beat:
  ///   - heaviest weight and estimated 1RM go to the workout's best weighted
  ///     set when it beats the previous best. The estimated 1RM needs an
  ///     earlier weighted set (weight above 0), so the first loaded set after
  ///     bodyweight-only workouts sets its baseline. A set of more than 12
  ///     reps counts as its first 12 ([recordOneRepMax]).
  ///     Heaviest weight also accepts earlier bodyweight sets as a baseline
  ///     of 0, so the first added load after them is a record;
  ///   - a weighted set of N reps at weight W is a rep best when W beats the
  ///     heaviest weight previously lifted for N or more reps, and no other
  ///     weighted set in the workout matched it with at least as many reps
  ///     and as much weight. With no earlier weighted set of N or more reps
  ///     there is nothing to beat, and most reps judges the set instead;
  ///   - most reps goes to the workout's best bodyweight set (weight 0) when
  ///     it beats the most reps in an earlier bodyweight set. Among weighted
  ///     sets it goes to the longest one with more reps than any earlier
  ///     weighted set, at no less than the heaviest weight lifted for that
  ///     earlier rep count, so an easy long set is not one;
  ///   - an assisted set (a negative weight, the assistance in kg) is a rep
  ///     best, valued as the signed weight, when it used less assistance than
  ///     any earlier assisted set of its reps or more. Bodyweight sets join
  ///     once the lift has assisted history, since no help is the least help.
  ///     Most reps goes to the longest of these sets with more reps than any
  ///     before it and no more help than that one had, unless the workout
  ///     already earned it at bodyweight. Assisted sets never earn heaviest
  ///     weight or estimated 1RM.
  /// - A timed lift (`ExerciseCatalog.isTimed`) stores seconds in `reps`. It
  ///   only earns *longest hold*, against its earlier longest hold, and never
  ///   a weight, rep or estimated-1RM record.
  List<RecordEvent> recordEvents(Iterable<WorkoutSession> sessions) {
    final ordered = eligibleSessions(sessions).toList()..sort(_chronological);
    final states = <String, _RecordState>{};
    // Judged oldest first and listed newest first. A workout's records stay
    // together, in the order its lifts were done, so Stats can group them.
    final byWorkout = [
      for (final session in ordered) _judge(states, session, absorb: true),
    ];
    return List.unmodifiable(byWorkout.reversed.expand((events) => events));
  }

  /// The bests [history] sets, to judge a workout logged after all of it by
  /// exactly the rules of [recordEvents] without re-reading the history. The
  /// workout screen uses this for its live record marks, so a mark agrees
  /// with Finish, History and Stats.
  RecordJudge recordJudge(Iterable<WorkoutSession> history) {
    final states = <String, _RecordState>{};
    final ordered = eligibleSessions(history).toList()..sort(_chronological);
    for (final session in ordered) {
      _judge(states, session, absorb: true);
    }
    return RecordJudge._(states);
  }

  /// The records [session] sets against [states], optionally adding its sets
  /// to them. A lift with no state yet is a baseline and earns nothing.
  static List<RecordEvent> _judge(
    Map<String, _RecordState> states,
    WorkoutSession session, {
    required bool absorb,
  }) {
    final lifts = <String, _PerformedLift>{};
    for (final (exerciseIndex, exercise) in session.exercises.indexed) {
      if (!exercise.sets.any((set) => set.reps > 0)) continue;
      final id = ExerciseCatalog.identity(exercise.name, exercise.exerciseId);
      final lift = lifts.putIfAbsent(
        id,
        () => _PerformedLift(
          ExerciseCatalog.displayName(id, exercise.name),
          timed: ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId),
        ),
      );
      for (final (setIndex, set) in exercise.sets.indexed) {
        if (set.reps <= 0) continue;
        lift.sets.add(_PerformedSet(exerciseIndex, setIndex, set));
      }
    }
    final events = <RecordEvent>[];
    for (final MapEntry(:key, value: lift) in lifts.entries) {
      final state = states[key];
      if (state == null) {
        if (absorb) states[key] = _RecordState()..absorb(lift);
        continue;
      }
      final achievements = state.achievements(lift);
      if (absorb) state.absorb(lift);
      if (achievements.isEmpty) continue;
      events.add(
        RecordEvent(
          exerciseName: lift.name,
          exerciseId: key,
          session: session,
          achievements: List.unmodifiable(achievements),
        ),
      );
    }
    return events;
  }

  /// The records [session] set, judged against the other workouts in
  /// [sessions] exactly as [recordEvents] judges them. [session] matches by
  /// id, or by identity when either id is missing.
  List<RecordEvent> sessionRecords(
    Iterable<WorkoutSession> sessions,
    WorkoutSession session,
  ) => List.unmodifiable(
    recordEvents(sessions)
        .where((event) => _sameSession(event.session, session)),
  );

  static bool _sameSession(WorkoutSession a, WorkoutSession b) =>
      a.id != null && b.id != null ? a.id == b.id : identical(a, b);

  /// Whether [a] comes before [b] in the order records are judged in, so
  /// [b] is judged against it. See [_chronological].
  static bool isLoggedBefore(WorkoutSession a, WorkoutSession b) =>
      _chronological(a, b) < 0;

  /// Oldest first, with a stable order for workouts logged at the same time.
  static int _chronological(WorkoutSession a, WorkoutSession b) {
    final date = a.date.compareTo(b.date);
    return date != 0 ? date : (a.id ?? '').compareTo(b.id ?? '');
  }

  /// Canonical exercise ID to display name, for every lift with performed sets.
  Map<String, String> exerciseDirectory(Iterable<WorkoutSession> sessions) {
    final names = <String, String>{};
    for (final session in eligibleSessions(sessions)) {
      for (final e in session.exercises) {
        if (e.sets.any((s) => s.reps > 0)) {
          final id = ExerciseCatalog.identity(e.name, e.exerciseId);
          names.putIfAbsent(
            id,
            () => ExerciseCatalog.displayName(id, e.name.trim()),
          );
        }
      }
    }
    return names;
  }

  List<String> exerciseNames(Iterable<WorkoutSession> sessions) =>
      List.unmodifiable(exerciseDirectory(sessions).values.toList()..sort());

  /// One lift's value per workout in [sessions], oldest first.
  ///
  /// A measure that can't describe the lift falls back, as
  /// [ExerciseProgress.fallback] says: a timed lift shows its longest hold
  /// under every measure but sets, and a lift whose sets in [sessions] are
  /// all at weight 0 shows its best reps in one set under the weight-based
  /// measures. Either way the lift stays listed and charted.
  ExerciseProgress exerciseProgress(
    Iterable<WorkoutSession> sessions,
    String exerciseName,
    ExerciseMetric metric,
  ) {
    // [exerciseName] may be a label or a canonical ID; both resolve the same.
    final key = ExerciseCatalog.identity(exerciseName);
    final performed = <_PerformedSession>[];
    for (final session in eligibleSessions(sessions).reversed) {
      final sets = session.exercises
          .where(
            (exercise) =>
                ExerciseCatalog.identity(exercise.name, exercise.exerciseId) ==
                key,
          )
          .expand((exercise) => exercise.sets)
          .where((set) => set.reps > 0)
          .toList();
      if (sets.isNotEmpty) performed.add((session, sets));
    }
    return _progressOf(key, performed, metric);
  }

  /// [exerciseProgress] of the lift [key], from the workouts it was
  /// [performed] in, oldest first.
  static ExerciseProgress _progressOf(
    String key,
    List<_PerformedSession> performed,
    ExerciseMetric metric,
  ) {
    final allSets = [for (final entry in performed) ...entry.$2];
    final hasAssisted = allSets.any(isAssistedSet);
    // Assisted history with nothing loaded over bodyweight reads as
    // assistance. Assisted sets mixed with loaded ones are different lifts
    // (a lighter counterweight and a weight belt can't share a line), so the
    // weight-based measures keep the loaded sets and leave the assisted ones
    // out; reps and sets still count every set.
    final assistedLift = hasAssisted && allSets.every((set) => set.weight <= 0);
    final dropAssisted = hasAssisted && !assistedLift;
    final fallback = progressFallback(
      metric,
      timed: ExerciseCatalog.isTimed(key, key),
      bodyweight: allSets.every((set) => set.weight <= 0),
      assisted: assistedLift,
    );
    final weightBased = _isWeightBased(metric);
    // The set a point stands for: the biggest by weight × reps, or the most
    // reps (seconds for a hold) when the lift falls back, or the least
    // assistance (then the most reps) for an assisted lift.
    double size(gym.Set set) => fallback == ProgressFallback.none
        ? set.weight * set.reps
        : set.reps.toDouble();
    bool beats(gym.Set a, gym.Set b) => fallback == ProgressFallback.assistance
        ? assistanceOf(a) < assistanceOf(b) ||
              (assistanceOf(a) == assistanceOf(b) && a.reps > b.reps)
        : size(a) > size(b);
    final points = <ExerciseProgressPoint>[];
    gym.Set? overallBest;
    for (final (session, performedSets) in performed) {
      final sets = dropAssisted && weightBased
          ? performedSets.where((set) => set.weight >= 0).toList()
          : performedSets;
      if (sets.isEmpty) continue;
      final bestSet = sets.reduce((a, b) => beats(b, a) ? b : a);
      final bestE1rm = sets
          .map(estimatedOneRepMax)
          .reduce((a, b) => a > b ? a : b);
      if (fallback == ProgressFallback.none &&
          metric == ExerciseMetric.estimatedOneRepMax &&
          bestE1rm == 0) {
        continue;
      }
      final value = switch (fallback) {
        ProgressFallback.bestReps ||
        ProgressFallback.bestTime => bestSet.reps.toDouble(),
        ProgressFallback.assistance => assistanceOf(bestSet),
        ProgressFallback.none => switch (metric) {
          ExerciseMetric.estimatedOneRepMax => bestE1rm,
          ExerciseMetric.bestWeight =>
            sets.map((set) => set.weight).reduce((a, b) => a > b ? a : b),
          ExerciseMetric.bestSetVolume => bestSet.weight * bestSet.reps,
          ExerciseMetric.sessionVolume => sets.fold<double>(
            0,
            (sum, set) => sum + loadOf(set) * set.reps,
          ),
          ExerciseMetric.totalReps =>
            sets.fold<int>(0, (sum, set) => sum + set.reps).toDouble(),
          ExerciseMetric.totalSets => sets.length.toDouble(),
        },
      };
      points.add(
        ExerciseProgressPoint(
          session: session,
          value: value,
          bestSetWeight: bestSet.weight,
          bestSetReps: bestSet.reps,
        ),
      );
      if (overallBest == null || beats(bestSet, overallBest)) {
        overallBest = bestSet;
      }
    }
    return ExerciseProgress(
      points: List.unmodifiable(points),
      currentValue: points.isEmpty ? null : points.last.value,
      change: points.length < 2 ? null : points.last.value - points.first.value,
      bestSetWeight: overallBest?.weight,
      bestSetReps: overallBest?.reps,
      sessionCount: points.length,
      fallback: points.isEmpty ? ProgressFallback.none : fallback,
    );
  }

  static bool _isWeightBased(ExerciseMetric metric) => switch (metric) {
    ExerciseMetric.estimatedOneRepMax ||
    ExerciseMetric.bestWeight ||
    ExerciseMetric.bestSetVolume ||
    ExerciseMetric.sessionVolume => true,
    ExerciseMetric.totalReps || ExerciseMetric.totalSets => false,
  };

  /// What a lift shows under [metric]: a [timed] lift its longest hold under
  /// every measure but sets, an [assisted] lift (assisted sets and nothing
  /// loaded) its least assistance in one workout under the weight-based
  /// measures, and a [bodyweight] lift (every set at weight 0) its best reps
  /// in one set under the weight-based measures.
  static ProgressFallback progressFallback(
    ExerciseMetric metric, {
    required bool timed,
    required bool bodyweight,
    bool assisted = false,
  }) {
    final weightBased = _isWeightBased(metric);
    if (metric == ExerciseMetric.totalSets) return ProgressFallback.none;
    if (timed) return ProgressFallback.bestTime;
    if (assisted && weightBased) return ProgressFallback.assistance;
    return bodyweight && weightBased
        ? ProgressFallback.bestReps
        : ProgressFallback.none;
  }

  /// One summary per block, in block order. Sessions find their block through
  /// their training week; ones whose week is gone stay out of every block.
  ///
  /// [records] are the [recordEvents] of [sessions] when the caller already
  /// has them, so they aren't worked out twice.
  List<BlockStatistics> blockStatistics(
    Iterable<WorkoutSession> sessions, {
    required List<TrainingBlock> blocks,
    required Map<String, List<TrainingWeek>> weeksByBlock,
    Iterable<RecordEvent>? records,
  }) {
    final eligible = eligibleSessions(sessions);
    final recordsBySession = Map<WorkoutSession, int>.identity();
    for (final event in records ?? recordEvents(eligible)) {
      recordsBySession.update(
        event.session,
        (count) => count + 1,
        ifAbsent: () => 1,
      );
    }
    final byWeek = <String, List<WorkoutSession>>{};
    for (final session in eligible.reversed) {
      final weekId = session.trainingWeekId;
      if (weekId != null) byWeek.putIfAbsent(weekId, () => []).add(session);
    }
    return List.unmodifiable([
      for (final block in blocks)
        _blockStatistics(
          block,
          weeksByBlock[block.id] ?? const [],
          byWeek,
          recordsBySession,
        ),
    ]);
  }

  BlockStatistics _blockStatistics(
    TrainingBlock block,
    List<TrainingWeek> weeks,
    Map<String, List<WorkoutSession>> byWeek,
    Map<WorkoutSession, int> recordsBySession,
  ) {
    final weekStats = <BlockWeekStatistics>[];
    final ordered = <WorkoutSession>[];
    for (final week in weeks) {
      final sessions = byWeek[week.id] ?? const <WorkoutSession>[];
      ordered.addAll(sessions);
      var sets = 0;
      var volume = 0.0;
      for (final session in sessions) {
        final stats = sessionStatistics(session);
        sets += stats.totalSets;
        volume += stats.volumeLoad;
      }
      weekStats.add(
        BlockWeekStatistics(
          weekId: week.id,
          number: week.number,
          workouts: sessions.length,
          sets: sets,
          volumeLoad: volume,
        ),
      );
    }
    final last = weeks.isEmpty ? 0 : weeks.last.number;
    for (var n = last + 1; n <= (block.plannedWeeks ?? 0); n++) {
      weekStats.add(BlockWeekStatistics(weekId: null, number: n));
    }
    ordered.sort((a, b) => a.date.compareTo(b.date));
    return BlockStatistics(
      block: block,
      weeks: List.unmodifiable(weekStats),
      workouts: ordered.length,
      sets: weekStats.fold(0, (sum, week) => sum + week.sets),
      volumeLoad: weekStats.fold(0, (sum, week) => sum + week.volumeLoad),
      records: ordered.fold(
        0,
        (sum, session) => sum + (recordsBySession[session] ?? 0),
      ),
      firstDate: ordered.firstOrNull?.date,
      lastDate: ordered.lastOrNull?.date,
      latestWeekId: ordered.lastOrNull?.trainingWeekId,
      gains: _gains(ordered),
    );
  }

  /// Lifts whose best estimated 1RM (the trend estimate, 1–20 reps) rose from their first to their latest
  /// workout in [ordered] (oldest first), biggest relative gain first. Timed
  /// lifts have no estimate.
  List<LiftGain> _gains(List<WorkoutSession> ordered) {
    final firsts = <String, (String, double)>{};
    final lasts = <String, double>{};
    for (final session in ordered) {
      // Occurrences of one movement in a workout combine by canonical ID.
      final bests = <String, double>{};
      final names = <String, String>{};
      for (final exercise in session.exercises) {
        if (ExerciseCatalog.isTimed(exercise.name, exercise.exerciseId)) {
          continue;
        }
        final key = ExerciseCatalog.identity(
          exercise.name,
          exercise.exerciseId,
        );
        names[key] = ExerciseCatalog.displayName(key, exercise.name.trim());
        for (final set in exercise.sets) {
          final value = estimatedOneRepMax(set);
          if (value > (bests[key] ?? 0)) bests[key] = value;
        }
      }
      for (final entry in bests.entries) {
        firsts.putIfAbsent(entry.key, () => (names[entry.key]!, entry.value));
        lasts[entry.key] = entry.value;
      }
    }
    final gains = [
      for (final MapEntry(:key, value: (name, start)) in firsts.entries)
        if (lasts[key]! > start)
          LiftGain(
            exerciseName: name,
            exerciseId: key,
            start: start,
            end: lasts[key]!,
          ),
    ]..sort((a, b) => b.percent.compareTo(a.percent));
    return List.unmodifiable(gains);
  }

  /// Every lift trained in [sessions], most recently trained first. Lifts last
  /// trained in the same workout keep the order they were done in, so the list
  /// opens on that workout's first lift: usually the main one, where the
  /// alphabet would open on a calf raise.
  List<LiftSummary> liftSummaries(
    Iterable<WorkoutSession> sessions,
    ExerciseMetric metric,
  ) {
    // Every lift's sets, gathered in one read of the workouts rather than one
    // read per lift.
    final performed = <String, List<_PerformedSession>>{};
    for (final session in eligibleSessions(sessions).reversed) {
      final lifts = <String, List<gym.Set>>{};
      for (final exercise in session.exercises) {
        final sets = exercise.sets.where((set) => set.reps > 0);
        if (sets.isEmpty) continue;
        final key = ExerciseCatalog.identity(
          exercise.name,
          exercise.exerciseId,
        );
        (lifts[key] ??= []).addAll(sets);
      }
      for (final MapEntry(:key, value: sets) in lifts.entries) {
        (performed[key] ??= []).add((session, sets));
      }
    }
    ExerciseProgress progressOf(String id) {
      final key = ExerciseCatalog.identity(id);
      return _progressOf(key, performed[key] ?? const [], metric);
    }

    // Where a lift comes in the workout it was last trained in.
    int place(LiftSummary lift) =>
        lift.progress.points.last.session.exercises.indexWhere(
          (exercise) =>
              ExerciseCatalog.identity(exercise.name, exercise.exerciseId) ==
              lift.exerciseId,
        );

    final summaries =
        [
            for (final entry in exerciseDirectory(sessions).entries)
              LiftSummary(
                exerciseName: entry.value,
                exerciseId: entry.key,
                progress: progressOf(entry.key),
              ),
          ].where((lift) => lift.progress.points.isNotEmpty).toList()
          ..sort((a, b) {
            final last = _chronological(
              b.progress.points.last.session,
              a.progress.points.last.session,
            );
            return last != 0 ? last : place(a).compareTo(place(b));
          });
    return List.unmodifiable(summaries);
  }

  /// Local midnight on the first day of [date]'s week, for weeks that start
  /// on [firstDay] (`DateTime.monday` … `DateTime.sunday`).
  static DateTime startOfWeek(
    DateTime date, {
    int firstDay = DateTime.monday,
  }) => format.startOfWeek(date.toLocal(), firstDay: firstDay);
}

/// One lift's performed sets in one workout.
typedef _PerformedSession = (WorkoutSession, List<gym.Set>);

/// Bests from a fixed history (see [StatisticsAnalyticsService.recordJudge]).
class RecordJudge {
  final Map<String, _RecordState> _states;

  RecordJudge._(this._states);

  /// The records [session] would set if logged after the judged history.
  /// Its sets are not added to the bests, so it can be judged again after
  /// every edit.
  List<RecordEvent> recordsFor(WorkoutSession session) => List.unmodifiable(
    StatisticsAnalyticsService._judge(_states, session, absorb: false),
  );
}

/// One lift's performed sets in one workout, gathered across every exercise
/// occurrence that shares its canonical exercise ID.
class _PerformedLift {
  final String name;

  /// A hold: its sets' reps are seconds.
  final bool timed;
  final List<_PerformedSet> sets = [];

  _PerformedLift(this.name, {required this.timed});

  /// Sets with added load (weight above 0).
  List<_PerformedSet> get weighted =>
      sets.where((set) => set.weight > 0).toList();

  /// Sets at weight 0.
  List<_PerformedSet> get bodyweight =>
      sets.where((set) => set.weight == 0).toList();

  /// Sets with assistance (weight below 0, the assistance in kg negated).
  List<_PerformedSet> get assisted =>
      sets.where((set) => set.weight < 0).toList();
}

class _PerformedSet {
  final int exerciseIndex;
  final int setIndex;
  final gym.Set set;

  const _PerformedSet(this.exerciseIndex, this.setIndex, this.set);

  double get weight => set.weight;
  int get reps => set.reps;

  /// The record estimate, at any number of reps. See
  /// [StatisticsAnalyticsService.recordOneRepMax].
  double get estimatedOneRepMax =>
      StatisticsAnalyticsService.recordOneRepMax(set);

  RecordAchievement achievement(
    RecordType type,
    double value,
    double previous, {
    int? reps,
  }) => RecordAchievement(
    type: type,
    value: value,
    setWeight: weight,
    setReps: this.reps,
    reps: reps,
    previousValue: previous,
    exerciseIndex: exerciseIndex,
    setIndex: setIndex,
  );
}

/// One lift's bests from the workouts judged so far. Each stays null until a
/// set of its own kind gives it a value, and a record needs a value to beat.
class _RecordState {
  /// A weight converted from pounds or worked out by a progression can differ
  /// from the same weight typed by hand in its last decimals. Only a gain
  /// above this many kilograms is one.
  static const double _smallestGain = 0.001;

  static bool _beats(double value, double previous) =>
      value > previous + _smallestGain;

  /// From weighted sets only (weight above 0).
  double? heaviestWeight;

  /// From weighted sets only, longer ones counted as 12 reps. See
  /// [StatisticsAnalyticsService.recordOneRepMax].
  double? estimatedOneRepMax;

  /// The heaviest weight lifted for exactly each rep count, from weighted
  /// sets only. Its highest count is the most reps a weighted set has to beat.
  final Map<int, double> repBests = {};

  /// The least assisted weight (a negative weight, or 0 for no help) lifted
  /// for exactly each rep count. Filled from assisted sets and, once the lift
  /// has assisted history, from every unassisted set it ever had, so going
  /// unassisted beats any assistance the first time only. Its highest count is
  /// the most reps an assisted set has to beat.
  final Map<int, double> assistedRepBests = {};

  /// The most reps in one bodyweight set (weight 0). The bests above hold the
  /// most reps of weighted and assisted sets.
  int? mostReps;

  /// The longest hold in seconds, for a timed lift.
  int? longestHold;

  /// The heaviest weight lifted for [reps] or more reps, if any.
  double? bestForAtLeast(int reps) {
    double? best;
    for (final MapEntry(key: count, value: weight) in repBests.entries) {
      if (count >= reps && (best == null || weight > best)) best = weight;
    }
    return best;
  }

  /// The least assisted weight for [reps] or more reps, if any.
  double? assistedBestForAtLeast(int reps) {
    double? best;
    for (final MapEntry(key: count, value: weight)
        in assistedRepBests.entries) {
      if (count >= reps && (best == null || weight > best)) best = weight;
    }
    return best;
  }

  /// The sets of [sets] that are a rep best against [bestFor]: a set beats the
  /// best weight for its reps or more, and no other set in the workout
  /// matched it with at least as many reps and at least as much weight.
  /// Weights compare as stored, so for assisted sets -10 beats -20.
  static List<_PerformedSet> _repBestSets(
    List<_PerformedSet> sets,
    double? Function(int reps) bestFor,
  ) {
    final result = <_PerformedSet>[];
    for (final (index, set) in sets.indexed) {
      final matched = sets.indexed.any(
        (other) =>
            other.$1 != index &&
            other.$2.reps >= set.reps &&
            other.$2.weight >= set.weight &&
            (other.$2.reps > set.reps ||
                other.$2.weight > set.weight ||
                other.$1 < index),
      );
      if (matched) continue;
      final previous = bestFor(set.reps);
      if (previous != null && _beats(set.weight, previous)) result.add(set);
    }
    result.sort((a, b) => a.reps.compareTo(b.reps));
    return result;
  }

  /// The set with the highest [measure]. On a tie the one with more reps did
  /// more, 70 kg × 13 beside 70 kg × 12 for one; then the first wins, so a
  /// repeated best set is reported once.
  static _PerformedSet _top(
    List<_PerformedSet> sets,
    num Function(_PerformedSet set) measure,
  ) => sets.reduce((a, b) {
    final gain = measure(b).compareTo(measure(a));
    return gain > 0 || (gain == 0 && b.reps > a.reps) ? b : a;
  });

  /// The *most reps* record among [sets] against [bests], the best weight for
  /// each rep count: the longest set with more reps than any in [bests] at no
  /// less than the weight of the longest there. Shorter sets that qualify
  /// count, so a longer, lighter set can't hide one. On equal reps the heavier
  /// set wins, then the first. Weights compare as stored, as in [_repBestSets].
  static RecordAchievement? _mostReps(
    List<_PerformedSet> sets,
    Map<int, double> bests,
  ) {
    if (bests.isEmpty) return null;
    final longest = bests.keys.reduce(math.max);
    final longer = sets.where(
      (set) => set.reps > longest && !_beats(bests[longest]!, set.weight),
    );
    if (longer.isEmpty) return null;
    final most = longer.reduce(
      (a, b) =>
          b.reps > a.reps || (b.reps == a.reps && b.weight > a.weight) ? b : a,
    );
    return most.achievement(
      RecordType.mostReps,
      most.reps.toDouble(),
      longest.toDouble(),
    );
  }

  /// What [lift] beat, against the bests before it, in the order
  /// [RecordEvent.achievements] promises. Does not update them.
  List<RecordAchievement> achievements(_PerformedLift lift) {
    if (lift.timed) {
      final held = _top(lift.sets, (set) => set.reps);
      final previous = longestHold;
      if (previous == null || held.reps <= previous) return const [];
      return [
        held.achievement(
          RecordType.longestHold,
          held.reps.toDouble(),
          previous.toDouble(),
        ),
      ];
    }
    final result = <RecordAchievement>[];
    final sets = lift.weighted;
    if (sets.isNotEmpty) {
      final heaviest = _top(sets, (set) => set.weight);
      final previousWeight = heaviestWeight;
      if (previousWeight != null && _beats(heaviest.weight, previousWeight)) {
        result.add(
          heaviest.achievement(
            RecordType.heaviestWeight,
            heaviest.weight,
            previousWeight,
          ),
        );
      }
    }

    final bodyweight = lift.bodyweight;
    RecordAchievement? mostAtBodyweight;
    if (bodyweight.isNotEmpty) {
      final most = _top(bodyweight, (set) => set.reps);
      final previous = mostReps;
      if (previous != null && most.reps > previous) {
        mostAtBodyweight = most.achievement(
          RecordType.mostReps,
          most.reps.toDouble(),
          previous.toDouble(),
        );
        result.add(mostAtBodyweight);
      }
    }

    if (sets.isNotEmpty) {
      final strongest = _top(sets, (set) => set.estimatedOneRepMax);
      final previousE1rm = estimatedOneRepMax;
      if (previousE1rm != null &&
          _beats(strongest.estimatedOneRepMax, previousE1rm)) {
        result.add(
          strongest.achievement(
            RecordType.estimatedOneRepMax,
            strongest.estimatedOneRepMax,
            previousE1rm,
          ),
        );
      }
    }

    // No help is the least help, so bodyweight sets join the assisted ones
    // once there is assisted history to beat.
    final assistedSets = [
      ...lift.assisted,
      if (assistedRepBests.isNotEmpty) ...bodyweight,
    ];
    result.addAll([
      ?_mostReps(sets, repBests),
      if (mostAtBodyweight == null) ?_mostReps(assistedSets, assistedRepBests),
    ]);

    for (final set in _repBestSets(sets, bestForAtLeast)) {
      result.add(
        set.achievement(
          RecordType.repBest,
          set.weight,
          bestForAtLeast(set.reps)!,
          reps: set.reps,
        ),
      );
    }
    // Less help for the same reps is a rep best, valued as the signed weight
    // (-10 beats -20, and no help at all beats both).
    for (final set in _repBestSets(assistedSets, assistedBestForAtLeast)) {
      result.add(
        set.achievement(
          RecordType.repBest,
          set.weight,
          assistedBestForAtLeast(set.reps)!,
          reps: set.reps,
        ),
      );
    }
    return result;
  }

  void absorb(_PerformedLift lift) {
    if (lift.timed) {
      for (final set in lift.sets) {
        if (set.reps > (longestHold ?? 0)) longestHold = set.reps;
      }
      return;
    }
    for (final set in lift.weighted) {
      if (set.weight > (heaviestWeight ?? 0)) heaviestWeight = set.weight;
      final e1rm = set.estimatedOneRepMax;
      if (e1rm > 0 && e1rm > (estimatedOneRepMax ?? 0)) {
        estimatedOneRepMax = e1rm;
      }
      if (set.weight > (repBests[set.reps] ?? double.negativeInfinity)) {
        repBests[set.reps] = set.weight;
      }
    }
    for (final set in lift.assisted) {
      if (set.weight >
          (assistedRepBests[set.reps] ?? double.negativeInfinity)) {
        assistedRepBests[set.reps] = set.weight;
      }
      heaviestWeight ??= 0;
    }
    for (final set in lift.bodyweight) {
      if (set.reps > (mostReps ?? 0)) mostReps = set.reps;
      // Performed bodyweight sets are a heaviest-weight baseline of zero, so
      // the first added load after them is a record (weighted dips after
      // bodyweight dips). 1RM and rep bests still need a loaded set.
      heaviestWeight ??= 0;
    }
    if (assistedRepBests.isNotEmpty) {
      // No help at all for this many reps, whenever it was: any best for
      // fewer reps follows from it.
      final unassisted = [?mostReps, ...repBests.keys];
      if (unassisted.isNotEmpty) {
        assistedRepBests[unassisted.reduce(math.max)] = 0;
      }
    }
  }
}
