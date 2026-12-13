import 'package:hive_ce/hive_ce.dart';

part 'set_template.g.dart';

/// A prescribed set on a plan, used to initialize the first workout week.
/// Later weeks copy the previous session rather than the prescription.
@HiveType(typeId: 5)
class SetTemplate extends HiveObject {
  @HiveField(0)
  final int reps;

  @HiveField(1)
  final double weight;

  /// Optional effort target. Null for older plans or unprescribed effort.
  @HiveField(2)
  final int? rpe;

  /// The prescribed rep range, when the plan gives one (`8–12`). [reps] stays
  /// the starting value inside it. Null on plans saved before ranges existed
  /// and on a fixed prescription.
  @HiveField(3)
  final int? repsMin;

  @HiveField(4)
  final int? repsMax;

  SetTemplate({
    required this.reps,
    required this.weight,
    this.rpe,
    this.repsMin,
    this.repsMax,
  });

  /// A range only when both ends are known and differ.
  bool get hasRange =>
      repsMin != null && repsMax != null && repsMax! > repsMin!;

  /// `8–12`, or the fixed reps.
  String get repsLabel => hasRange ? '$repsMin–$repsMax' : '$reps';

  SetTemplate copyWith({int? reps, double? weight, int? rpe}) => SetTemplate(
    reps: reps ?? this.reps,
    weight: weight ?? this.weight,
    rpe: rpe ?? this.rpe,
    repsMin: repsMin,
    repsMax: repsMax,
  );

  Map<String, dynamic> toJson() => {
    'reps': reps,
    'weight': weight,
    'rpe': rpe,
    if (repsMin != null) 'repsMin': repsMin,
    if (repsMax != null) 'repsMax': repsMax,
  };

  factory SetTemplate.fromJson(Map<String, dynamic> json) => SetTemplate(
    reps: json['reps'] as int,
    weight: (json['weight'] as num).toDouble(),
    rpe: json['rpe'] as int?,
    repsMin: json['repsMin'] as int?,
    repsMax: json['repsMax'] as int?,
  );
}
