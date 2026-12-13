import 'package:hive_ce/hive_ce.dart';

part 'set.g.dart';

@HiveType(typeId: 0)
class Set extends HiveObject {
  @HiveField(0)
  final int reps;

  @HiveField(1)
  final double weight;

  @HiveField(2)
  final int? rpe;

  @HiveField(3)
  final String? note;

  /// Whether the set was performed. Null on sets written before sets could be
  /// pending, which were all performed. A workout's prefilled rows start
  /// `false` (pending) and the lifter confirms each one; only performed sets
  /// reach a log, so history, records and statistics never count a pending
  /// row (see `WorkoutSessionEdits.finalize`).
  @HiveField(4)
  final bool? done;

  Set({
    required this.reps,
    required this.weight,
    this.rpe,
    this.note,
    this.done,
  });

  /// Performed, or written before pending rows existed.
  bool get performed => done != false;

  /// Pending and still empty: nothing to confirm.
  bool get isEmptyRow => weight == 0 && reps == 0;

  Set copyWith({
    int? reps,
    double? weight,
    Object? rpe = _keep,
    Object? note = _keep,
    Object? done = _keep,
  }) => Set(
    reps: reps ?? this.reps,
    weight: weight ?? this.weight,
    rpe: identical(rpe, _keep) ? this.rpe : rpe as int?,
    note: identical(note, _keep) ? this.note : note as String?,
    done: identical(done, _keep) ? this.done : done as bool?,
  );

  Map<String, dynamic> toJson() => {
    'reps': reps,
    'weight': weight,
    'rpe': rpe,
    'note': note,
    // Left out when null, so a legacy set's JSON is unchanged.
    if (done != null) 'done': done,
  };

  factory Set.fromJson(Map<String, dynamic> json) => Set(
    reps: json['reps'] as int,
    weight: (json['weight'] as num).toDouble(),
    rpe: json['rpe'] as int?,
    note: json['note'] as String?,
    done: json['done'] as bool?,
  );
}

const Object _keep = Object();
