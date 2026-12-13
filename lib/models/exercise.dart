import 'package:hive_ce/hive_ce.dart';

import 'set.dart';

part 'exercise.g.dart';

@HiveType(typeId: 1)
class Exercise extends HiveObject {
  @HiveField(0)
  final String name;

  @HiveField(1)
  final List<Set> sets;

  @HiveField(2)
  final String? note;

  /// Null only on legacy entries awaiting catalog migration.
  @HiveField(3)
  final String? exerciseId;

  /// Rows a finished workout did not perform: left pending at Finish, or the
  /// whole exercise skipped today. They are never history, records or
  /// statistics (those read [sets]), but the next workout starts from them
  /// too, so a set left out today is still prescribed next time.
  @HiveField(4)
  final List<Set>? unperformed;

  /// Copied from the plan: neighbours with the same group are a superset.
  @HiveField(5)
  final String? supersetGroup;

  /// This workout's own changes that the next workout undoes (see
  /// `TodayAdjustments`): skipped, moved to later, swapped for today, superset
  /// broken for today, and the progression suggestion's answer.
  @HiveField(6)
  final Map<String, dynamic>? adjustments;

  /// How the weight column reads (see `LoadMode`). Null is plain weight.
  @HiveField(7)
  final String? loadMode;

  Exercise({
    required this.name,
    required this.sets,
    this.note,
    this.exerciseId,
    this.unperformed,
    this.supersetGroup,
    this.adjustments,
    this.loadMode,
  });

  Exercise copyWith({
    String? name,
    String? exerciseId,
    List<Set>? sets,
    String? note,
    Object? unperformed = _keep,
    Object? supersetGroup = _keep,
    Object? adjustments = _keep,
    Object? loadMode = _keep,
  }) => Exercise(
    name: name ?? this.name,
    exerciseId: exerciseId ?? this.exerciseId,
    sets: sets ?? this.sets,
    note: note ?? this.note,
    unperformed:
        identical(unperformed, _keep)
            ? this.unperformed
            : unperformed as List<Set>?,
    supersetGroup:
        identical(supersetGroup, _keep)
            ? this.supersetGroup
            : supersetGroup as String?,
    adjustments:
        identical(adjustments, _keep)
            ? this.adjustments
            : adjustments as Map<String, dynamic>?,
    loadMode: identical(loadMode, _keep) ? this.loadMode : loadMode as String?,
  );

  /// Sets with a known performed state: legacy sets count as performed.
  Iterable<Set> get performedSets => sets.where((s) => s.performed);

  Map<String, dynamic> toJson() => {
    'name': name,
    'exerciseId': exerciseId,
    'sets': sets.map((s) => s.toJson()).toList(),
    'note': note,
    if (unperformed != null)
      'unperformed': unperformed!.map((s) => s.toJson()).toList(),
    if (supersetGroup != null) 'supersetGroup': supersetGroup,
    if (adjustments != null) 'adjustments': adjustments,
    if (loadMode != null) 'loadMode': loadMode,
  };

  factory Exercise.fromJson(Map<String, dynamic> json) => Exercise(
    name: json['name'] as String,
    exerciseId: json['exerciseId'] as String?,
    sets:
        (json['sets'] as List)
            .map((s) => Set.fromJson(Map<String, dynamic>.from(s as Map)))
            .toList(),
    note: json['note'] as String?,
    unperformed:
        (json['unperformed'] as List?)
            ?.map((s) => Set.fromJson(Map<String, dynamic>.from(s as Map)))
            .toList(),
    supersetGroup: json['supersetGroup'] as String?,
    adjustments:
        json['adjustments'] == null
            ? null
            : Map<String, dynamic>.from(json['adjustments'] as Map),
    loadMode: json['loadMode'] as String?,
  );
}

const Object _keep = Object();
