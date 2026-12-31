import 'package:hive_ce/hive_ce.dart';

import '../utils/target_format.dart';
import 'set_template.dart';

part 'exercise_template.g.dart';

@HiveType(typeId: 2)
class ExerciseTemplate extends HiveObject {
  @HiveField(0)
  final String name;

  /// Number of sets. Stays the authoritative count even when [setTargets] is
  /// present, so every existing reader (`List.generate(template.sets, …)`)
  /// keeps working unchanged.
  @HiveField(1)
  final int sets;

  /// Prescribed reps/weight per set. Null on plans saved before targets
  /// existed, and may be shorter than [sets] — always read it through
  /// [targetAt].
  @HiveField(2)
  final List<SetTemplate>? setTargets;

  /// Optional guidance copied into a workout's exercise notes.
  @HiveField(3)
  final String? note;

  /// Stable catalog identity; nullable only for legacy data.
  @HiveField(4)
  final String? exerciseId;

  /// The program's prescription as written (`3 x 8-12`, `1 x 1 + 1 x 3 + 1 x
  /// 5`), kept from a preset or typed in the editor. Null when none was given.
  @HiveField(5)
  final String? prescription;

  /// Effort guidance as written: `RIR 2`, `RPE 8`.
  @HiveField(6)
  final String? effort;

  /// Rest between sets as written: `2-3 min`.
  @HiveField(7)
  final String? rest;

  /// Exercises next to each other with the same group are a superset: their
  /// sets alternate round by round. Null for an exercise done on its own.
  @HiveField(8)
  final String? supersetGroup;

  /// How the next workout's values are suggested (see `ProgressionRule`).
  /// Null is manual, which is what every plan before it did.
  @HiveField(9)
  final Map<String, dynamic>? progression;

  /// How the weight column reads (see `LoadMode`). Null is plain weight.
  @HiveField(10)
  final String? loadMode;

  ExerciseTemplate({
    required this.name,
    this.exerciseId,
    required this.sets,
    this.setTargets,
    this.note,
    this.prescription,
    this.effort,
    this.rest,
    this.supersetGroup,
    this.progression,
    this.loadMode,
  });

  /// Copies everything but what is given. [supersetGroup], [progression] and
  /// [loadMode] take [clear] to remove them.
  ExerciseTemplate copyWith({
    String? name,
    String? exerciseId,
    int? sets,
    Object? setTargets = _keep,
    Object? note = _keep,
    Object? prescription = _keep,
    Object? effort = _keep,
    Object? rest = _keep,
    Object? supersetGroup = _keep,
    Object? progression = _keep,
    Object? loadMode = _keep,
  }) => ExerciseTemplate(
    name: name ?? this.name,
    exerciseId: exerciseId ?? this.exerciseId,
    sets: sets ?? this.sets,
    setTargets:
        identical(setTargets, _keep)
            ? this.setTargets
            : setTargets as List<SetTemplate>?,
    note: identical(note, _keep) ? this.note : note as String?,
    prescription:
        identical(prescription, _keep)
            ? this.prescription
            : prescription as String?,
    effort: identical(effort, _keep) ? this.effort : effort as String?,
    rest: identical(rest, _keep) ? this.rest : rest as String?,
    supersetGroup:
        identical(supersetGroup, _keep)
            ? this.supersetGroup
            : supersetGroup as String?,
    progression:
        identical(progression, _keep)
            ? this.progression
            : progression as Map<String, dynamic>?,
    loadMode: identical(loadMode, _keep) ? this.loadMode : loadMode as String?,
  );

  /// Whether the plan gives any guidance beyond sets and reps.
  bool get hasGuidance =>
      (prescription?.trim().isNotEmpty ?? false) ||
      (effort?.trim().isNotEmpty ?? false) ||
      (rest?.trim().isNotEmpty ?? false);

  /// One line of guidance as it reads on screen:
  /// `3 × 8–12 · RPE 8 · Rest 2–3 min`.
  String? get guidanceLine {
    final parts = [
      if (prescription?.trim().isNotEmpty ?? false)
        formatWrittenTarget(prescription!.trim())
      else if (setTargets?.any((t) => t.hasRange) ?? false)
        '$sets × ${setTargets!.first.repsLabel}',
      if (effort?.trim().isNotEmpty ?? false)
        formatWrittenEffort(effort!.trim()),
      if (rest?.trim().isNotEmpty ?? false) formatWrittenRest(rest!.trim()),
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  /// The target for set [index], or null if this plan has none.
  SetTemplate? targetAt(int index) {
    final targets = setTargets;
    if (targets == null || index < 0 || index >= targets.length) return null;
    return targets[index];
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'exerciseId': exerciseId,
    'sets': sets,
    'setTargets': setTargets?.map((t) => t.toJson()).toList(),
    'note': note,
    if (prescription != null) 'prescription': prescription,
    if (effort != null) 'effort': effort,
    if (rest != null) 'rest': rest,
    if (supersetGroup != null) 'supersetGroup': supersetGroup,
    if (progression != null) 'progression': progression,
    if (loadMode != null) 'loadMode': loadMode,
  };

  factory ExerciseTemplate.fromJson(Map<String, dynamic> json) =>
      ExerciseTemplate(
        name: json['name'] as String,
        exerciseId: json['exerciseId'] as String?,
        sets: json['sets'] as int,
        setTargets:
            (json['setTargets'] as List<dynamic>?)
                ?.map((t) => SetTemplate.fromJson(t as Map<String, dynamic>))
                .toList(),
        note: json['note'] as String?,
        prescription: json['prescription'] as String?,
        effort: json['effort'] as String?,
        rest: json['rest'] as String?,
        supersetGroup: json['supersetGroup'] as String?,
        progression:
            json['progression'] == null
                ? null
                : Map<String, dynamic>.from(json['progression'] as Map),
        loadMode: json['loadMode'] as String?,
      );
}

const Object _keep = Object();
