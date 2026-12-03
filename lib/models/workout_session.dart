import 'package:hive_ce/hive_ce.dart';

import 'completion_transition.dart';
import 'exercise.dart';

part 'workout_session.g.dart';

@HiveType(typeId: 4)
class WorkoutSession extends HiveObject {
  @HiveField(0)
  final DateTime date;

  @HiveField(1)
  final String planName;

  @HiveField(2)
  final List<Exercise> exercises;

  @HiveField(3)
  final int weekNumber;

  // --- Sync / identity metadata (nullable + non-final; see WorkoutPlan) ---
  @HiveField(4)
  String? id;

  @HiveField(5)
  String? userId;

  @HiveField(6)
  String? planId;

  @HiveField(7)
  DateTime? updatedAt;

  @HiveField(8)
  DateTime? deletedAt;

  @HiveField(9)
  bool? dirty;

  @HiveField(10)
  String? splitId;

  /// Missing values belong to sessions written before drafts existed.
  @HiveField(11, defaultValue: true)
  final bool isCompleted;

  @HiveField(12)
  final DateTime? startedAt;

  @HiveField(13)
  final DateTime? timerStartedAt;

  /// Null means that a legacy completed session has no recorded duration.
  @HiveField(14)
  final int? durationSeconds;

  @HiveField(15)
  final String? trainingWeekId;

  @HiveField(16)
  final Map<String, dynamic>? completionTransition;

  /// The plan's exercise identities, in plan order, when this workout was
  /// built. The next week starts from this workout, and compares the plan
  /// against this lineup to tell an edit made in the plan since (which it
  /// follows) from a change made in this workout (which it keeps). Null on
  /// workouts built before it existed or not built from a plan.
  @HiveField(17)
  final List<String>? planExerciseIds;

  WorkoutSession({
    required this.date,
    required this.planName,
    required this.exercises,
    this.weekNumber = 1,
    this.id,
    this.userId,
    this.planId,
    this.updatedAt,
    this.deletedAt,
    this.dirty,
    this.splitId,
    this.isCompleted = true,
    this.startedAt,
    this.timerStartedAt,
    this.durationSeconds,
    this.trainingWeekId,
    this.completionTransition,
    this.planExerciseIds,
  });

  bool get isTimerRunning => !isCompleted && timerStartedAt != null;

  bool get hasStarted => startedAt != null;

  int elapsedSeconds([DateTime? now]) {
    final accumulated = durationSeconds ?? 0;
    final runningSince = timerStartedAt;
    if (runningSince == null) return accumulated;
    final delta = (now ?? DateTime.now()).difference(runningSince).inSeconds;
    return accumulated + (delta < 0 ? 0 : delta);
  }

  Map<String, dynamic> toJson() => {
    'trainingSchemaVersion': 1,
    'trainingWeekId': trainingWeekId,
    'completionTransition': completionTransition,
    'id': id,
    'date': date.toIso8601String(),
    'planName': planName,
    'planId': planId,
    'weekNumber': weekNumber,
    'exercises': exercises.map((e) => e.toJson()).toList(),
    'updatedAt': updatedAt?.toIso8601String(),
    'deletedAt': deletedAt?.toIso8601String(),
    'splitId': splitId,
    'isCompleted': isCompleted,
    'startedAt': startedAt?.toIso8601String(),
    'timerStartedAt': timerStartedAt?.toIso8601String(),
    'durationSeconds': durationSeconds,
    // Always written, null included: the server keeps a field an upload
    // leaves out (an older app does not know it), so null is how it clears.
    'planExerciseIds': planExerciseIds,
  };

  factory WorkoutSession.fromJson(Map<String, dynamic> json) {
    final version = json['trainingSchemaVersion'];
    if (version != null && version != 1) {
      throw const FormatException('Unsupported training schema version.');
    }
    final transition = json['completionTransition'];
    if (transition != null) {
      CompletionTransition.fromJson(
        Map<String, dynamic>.from(transition as Map),
      );
    }
    return WorkoutSession(
      trainingWeekId: json['trainingWeekId'] as String?,
      completionTransition:
          transition == null
              ? null
              : Map<String, dynamic>.from(transition as Map),
      id: json['id'] as String?,
      date: DateTime.parse(json['date'] as String),
      planName: json['planName'] as String,
      planId: json['planId'] as String?,
      weekNumber: json['weekNumber'] as int? ?? 1,
      exercises:
          (json['exercises'] as List)
              .map((e) => Exercise.fromJson(e as Map<String, dynamic>))
              .toList(),
      updatedAt:
          json['updatedAt'] != null
              ? DateTime.parse(json['updatedAt'] as String)
              : null,
      deletedAt:
          json['deletedAt'] != null
              ? DateTime.parse(json['deletedAt'] as String)
              : null,
      splitId: json['splitId'] as String?,
      isCompleted: json['isCompleted'] as bool? ?? true,
      startedAt:
          json['startedAt'] == null
              ? null
              : DateTime.parse(json['startedAt'] as String),
      timerStartedAt:
          json['timerStartedAt'] == null
              ? null
              : DateTime.parse(json['timerStartedAt'] as String),
      durationSeconds: json['durationSeconds'] as int?,
      planExerciseIds: switch (json['planExerciseIds']) {
        null => null,
        final List<dynamic> ids when ids.every((id) => id is String) =>
          List<String>.unmodifiable(ids),
        _ => throw const FormatException('Invalid plan exercise IDs.'),
      },
    );
  }

  WorkoutSession copyWith({
    DateTime? date,
    String? planName,
    List<Exercise>? exercises,
    int? weekNumber,
    Object? id = _notProvided,
    Object? userId = _notProvided,
    Object? planId = _notProvided,
    Object? updatedAt = _notProvided,
    Object? deletedAt = _notProvided,
    Object? dirty = _notProvided,
    Object? splitId = _notProvided,
    bool? isCompleted,
    Object? trainingWeekId = _notProvided,
    Object? completionTransition = _notProvided,
    Object? startedAt = _notProvided,
    Object? timerStartedAt = _notProvided,
    Object? durationSeconds = _notProvided,
    Object? planExerciseIds = _notProvided,
  }) {
    return WorkoutSession(
      trainingWeekId:
          identical(trainingWeekId, _notProvided)
              ? this.trainingWeekId
              : trainingWeekId as String?,
      completionTransition:
          identical(completionTransition, _notProvided)
              ? this.completionTransition
              : completionTransition as Map<String, dynamic>?,
      date: date ?? this.date,
      planName: planName ?? this.planName,
      exercises: exercises ?? this.exercises,
      weekNumber: weekNumber ?? this.weekNumber,
      id: identical(id, _notProvided) ? this.id : id as String?,
      userId: identical(userId, _notProvided) ? this.userId : userId as String?,
      planId: identical(planId, _notProvided) ? this.planId : planId as String?,
      updatedAt:
          identical(updatedAt, _notProvided)
              ? this.updatedAt
              : updatedAt as DateTime?,
      deletedAt:
          identical(deletedAt, _notProvided)
              ? this.deletedAt
              : deletedAt as DateTime?,
      dirty: identical(dirty, _notProvided) ? this.dirty : dirty as bool?,
      splitId:
          identical(splitId, _notProvided) ? this.splitId : splitId as String?,
      isCompleted: isCompleted ?? this.isCompleted,
      startedAt:
          identical(startedAt, _notProvided)
              ? this.startedAt
              : startedAt as DateTime?,
      timerStartedAt:
          identical(timerStartedAt, _notProvided)
              ? this.timerStartedAt
              : timerStartedAt as DateTime?,
      durationSeconds:
          identical(durationSeconds, _notProvided)
              ? this.durationSeconds
              : durationSeconds as int?,
      planExerciseIds:
          identical(planExerciseIds, _notProvided)
              ? this.planExerciseIds
              : planExerciseIds as List<String>?,
    );
  }
}

const Object _notProvided = Object();
