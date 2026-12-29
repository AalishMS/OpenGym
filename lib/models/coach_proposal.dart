import 'dart:math' as math;

import '../services/load_progression.dart';
import '../utils/weight_units.dart';
import 'exercise_template.dart';
import 'set_template.dart';
import 'workout_plan.dart';

/// Reps the plan editor shows for a set that has no stored target. The Coach
/// pads missing targets the same way, so a plan it echoes back unchanged
/// still matches what the user sees.
const int kCoachDefaultTargetReps = 8;

/// One prescribed set. Held in kilograms, as Hive stores it; [toJson] writes
/// it for the model in the unit the user lifts in, so the model never
/// converts and its replies name the figures the user sees.
class CoachSet {
  final int reps;
  final double kg;

  const CoachSet({required this.reps, required this.kg});

  Map<String, dynamic> toJson([String unit = kWeightUnitKg]) => {
    'reps': reps,
    'weight': coachWeight(kg, unit),
  };

  SetTemplate toTemplate() => SetTemplate(reps: reps, weight: kg);

  @override
  bool operator ==(Object other) =>
      other is CoachSet && other.reps == reps && other.kg == kg;

  @override
  int get hashCode => Object.hash(reps, kg);

  @override
  String toString() => '${reps}x${coachNumber(kg)}';
}

/// A whole number as an int, anything else rounded to two decimals, so the
/// JSON the model reads says `60`, not `60.0`.
num coachNumber(double value) {
  if (value == value.roundToDouble()) return value.toInt();
  return double.parse(value.toStringAsFixed(2));
}

/// Stored kilograms as the number the model reads: in [unit], at the
/// precision the app shows it.
num coachWeight(double kg, String unit) =>
    coachNumber(roundShownWeight(kilogramsToUnit(kg, unit), unit));

/// [template]'s sets as the plan editor displays them.
List<CoachSet> coachSetsOf(ExerciseTemplate template) => [
  for (var index = 0; index < template.sets; index++)
    CoachSet(
      reps: template.targetAt(index)?.reps ?? kCoachDefaultTargetReps,
      kg: template.targetAt(index)?.weight ?? 0,
    ),
];

/// A note as the Coach compares it: trimmed, with blank meaning none.
String? coachNote(String? note) {
  final trimmed = note?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

/// How an exercise is done beyond its sets: the rep range, target effort,
/// rest, superset and progression a plan can hold. In a proposal a null field
/// means "leave it as it is"; in a stored exercise it means there is none.
class CoachGuidance {
  /// The word that clears a stored rest, range or superset.
  static const String clear = 'none';

  final int? repsMin;
  final int? repsMax;
  final int? rpe;
  final String? rest;
  final String? superset;
  final ProgressionModel? progression;

  /// The proposal removes the stored rep range.
  final bool clearsRange;

  const CoachGuidance({
    this.repsMin,
    this.repsMax,
    this.rpe,
    this.rest,
    this.superset,
    this.progression,
    this.clearsRange = false,
  });

  static const CoachGuidance unset = CoachGuidance();

  /// What [template] holds. A range or effort counts only when every set
  /// shares it: a mixed prescription is described by the plan's own text.
  factory CoachGuidance.of(ExerciseTemplate template) {
    final targets = template.setTargets ?? const <SetTemplate>[];
    T? shared<T>(T? Function(SetTemplate) read) {
      if (targets.isEmpty || targets.length < template.sets) return null;
      final values = {for (final target in targets) read(target)};
      return values.length == 1 ? values.single : null;
    }

    final range = shared((t) => t.hasRange ? (t.repsMin!, t.repsMax!) : null);
    final model = ProgressionRule.fromMap(template.progression).model;
    return CoachGuidance(
      repsMin: range?.$1,
      repsMax: range?.$2,
      rpe: shared((t) => t.rpe),
      rest: coachNote(template.rest),
      superset: coachNote(template.supersetGroup),
      progression: model == ProgressionModel.manual ? null : model,
    );
  }

  /// This proposal over what is stored: every field it leaves out keeps its
  /// stored value, and [clear] removes one.
  CoachGuidance over(CoachGuidance stored) {
    String? text(String? proposed, String? kept) =>
        proposed == null
            ? kept
            : proposed == clear
            ? null
            : proposed;
    final ranged = repsMin != null && repsMax != null;
    return CoachGuidance(
      repsMin:
          clearsRange
              ? null
              : ranged
              ? repsMin
              : stored.repsMin,
      repsMax:
          clearsRange
              ? null
              : ranged
              ? repsMax
              : stored.repsMax,
      rpe: rpe ?? stored.rpe,
      rest: text(rest, stored.rest),
      superset: text(superset, stored.superset),
      progression:
          progression == null
              ? stored.progression
              : progression == ProgressionModel.manual
              ? null
              : progression,
    );
  }

  /// These fields with no superset of their own.
  CoachGuidance withoutSuperset() => CoachGuidance(
    repsMin: repsMin,
    repsMax: repsMax,
    rpe: rpe,
    rest: rest,
    progression: progression,
    clearsRange: clearsRange,
  );

  /// These fields with no rep range of their own.
  CoachGuidance withoutRange() => CoachGuidance(
    rpe: rpe,
    rest: rest,
    superset: superset,
    progression: progression,
  );

  /// `8–12 reps · RPE 8 · Rest 2 min · Superset A · Double progression`. The
  /// range of a [timed] exercise is in seconds.
  String? label({bool timed = false}) {
    final parts = [
      if (repsMin != null && repsMax != null)
        '$repsMin–$repsMax ${timed ? 's' : 'reps'}',
      if (rpe != null) 'RPE $rpe',
      if (rest != null && rest != clear) 'Rest $rest',
      if (superset != null && superset != clear) 'Superset $superset',
      if (progression != null && progression != ProgressionModel.manual)
        progression!.label,
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  Map<String, dynamic> toJson() => {
    if (repsMin != null && repsMax != null) 'repRange': '$repsMin-$repsMax',
    if (rpe != null) 'rpe': rpe,
    if (rest != null) 'rest': rest,
    if (superset != null) 'superset': superset,
    if (progression != null) 'progression': progression!.key,
  };

  @override
  bool operator ==(Object other) =>
      other is CoachGuidance &&
      other.repsMin == repsMin &&
      other.repsMax == repsMax &&
      other.rpe == rpe &&
      other.rest == rest &&
      other.superset == superset &&
      other.progression == progression &&
      other.clearsRange == clearsRange;

  @override
  int get hashCode => Object.hash(
    repsMin,
    repsMax,
    rpe,
    rest,
    superset,
    progression,
    clearsRange,
  );
}

/// A superset is two or more exercises next to each other under one letter.
/// An edit can take one partner away, so a letter left on its own is dropped.
List<ExerciseTemplate> withWholeSupersets(List<ExerciseTemplate> exercises) => [
  for (final (index, exercise) in exercises.indexed)
    if (exercise.supersetGroup != null &&
        (index == 0 ||
            exercises[index - 1].supersetGroup != exercise.supersetGroup) &&
        (index == exercises.length - 1 ||
            exercises[index + 1].supersetGroup != exercise.supersetGroup))
      exercise.copyWith(supersetGroup: null)
    else
      exercise,
];

/// What the Coach saw when it was asked: the active split's plans behind the
/// `p1…pN` refs, and the version of each, so a proposal can be validated
/// against the same plans and refused if they changed before it is applied.
class CoachSnapshot {
  final String splitId;
  final String splitName;

  /// The split's live plans in position order; `plans[i]` is ref `p{i+1}`.
  final List<WorkoutPlan> plans;

  /// Each plan's `updatedAt` when the snapshot was taken, keyed by plan ID.
  final Map<String, DateTime?> planVersions;

  /// Names of every live split, this one included.
  final List<String> splitNames;
  final int maxSplits;

  /// Exercise names used in this split that aren't in the library.
  final List<String> customExercises;

  /// The unit the model reads and writes weights in: the user's own.
  final String weightUnit;

  CoachSnapshot({
    required this.splitId,
    required this.splitName,
    required List<WorkoutPlan> plans,
    required List<String> splitNames,
    required this.maxSplits,
    required List<String> customExercises,
    this.weightUnit = kWeightUnitKg,
  }) : plans = List.unmodifiable(plans),
       planVersions = Map.unmodifiable({
         for (final plan in plans)
           if (plan.id != null) plan.id!: plan.updatedAt,
       }),
       splitNames = List.unmodifiable(splitNames),
       customExercises = List.unmodifiable(customExercises);

  /// The same plans, for an answer whose weights are in [unit].
  CoachSnapshot readIn(String unit) => CoachSnapshot(
    splitId: splitId,
    splitName: splitName,
    plans: plans,
    splitNames: splitNames,
    maxSplits: maxSplits,
    customExercises: customExercises,
    weightUnit: unit,
  );

  static String refAt(int index) => 'p${index + 1}';

  WorkoutPlan? planForRef(String ref) {
    final match = RegExp(r'^p(\d+)$').firstMatch(ref.trim().toLowerCase());
    if (match == null) return null;
    final index = int.parse(match.group(1)!) - 1;
    return index >= 0 && index < plans.length ? plans[index] : null;
  }
}

class CoachExercise {
  /// Library casing for library exercises; otherwise the name as given.
  final String name;
  final List<CoachSet> sets;
  final String? note;

  /// Not in the exercise library. The review screen labels these.
  final bool custom;

  /// Rep range, effort, rest, superset and progression, where the Coach set
  /// one. What it leaves out stays as the user has it.
  final CoachGuidance guidance;

  /// Set when the user kept a stored exercise as it was, by declining a
  /// change or because nothing changed. [toTemplate] then copies it
  /// unchanged, so missing targets aren't padded and the note isn't trimmed.
  final ExerciseTemplate? stored;

  CoachExercise({
    required this.name,
    required List<CoachSet> sets,
    this.note,
    this.custom = false,
    this.guidance = CoachGuidance.unset,
  }) : sets = List.unmodifiable(sets),
       stored = null;

  /// This exercise with other [guidance].
  CoachExercise withGuidance(CoachGuidance guidance) => CoachExercise(
    name: name,
    sets: sets,
    note: note,
    custom: custom,
    guidance: guidance,
  );

  /// [template] as it is stored.
  CoachExercise.stored(ExerciseTemplate template)
    : name = template.name,
      sets = List.unmodifiable(coachSetsOf(template)),
      note = coachNote(template.note),
      custom = false,
      guidance = CoachGuidance.unset,
      stored = template;

  /// The plan exercise this becomes. What the Coach left out (a rep range,
  /// effort, rest, pairing, progression, load type) stays as [effortSource]
  /// has it, as long as it still describes the sets.
  ExerciseTemplate toTemplate({
    ExerciseTemplate? effortSource,
    String unit = kWeightUnitKg,
  }) {
    final stored = this.stored;
    if (stored != null) {
      // Unchanged by the Coach: a fresh copy of every field it had.
      return ExerciseTemplate.fromJson(stored.toJson());
    }
    final source = effortSource;
    final proposedRange =
        guidance.repsMin != null && guidance.repsMax != null
            ? (guidance.repsMin!, guidance.repsMax!)
            : null;
    // A set's range is the Coach's, else the one it had, while its reps sit
    // inside it; a set the Coach added takes the last one's.
    (int, int)? range(int index) {
      final reps = sets[index].reps;
      if (guidance.clearsRange) return null;
      if (proposedRange != null) {
        return reps >= proposedRange.$1 && reps <= proposedRange.$2
            ? proposedRange
            : null;
      }
      final targets = source?.setTargets ?? const <SetTemplate>[];
      if (targets.isEmpty) return null;
      final target = targets[math.min(index, targets.length - 1)];
      return target.hasRange &&
              reps >= target.repsMin! &&
              reps <= target.repsMax!
          ? (target.repsMin!, target.repsMax!)
          : null;
    }

    // The written prescription (`3 x 8-12`) stays only while every set still
    // matches it; a changed count, range or reps outside it would make it
    // false, and the guidance line is rebuilt from the ranges instead.
    final prescriptionHolds =
        source != null &&
        proposedRange == null &&
        !guidance.clearsRange &&
        source.sets == sets.length &&
        [
          for (var i = 0; i < sets.length; i++)
            range(i) != null ||
                (source.targetAt(i)?.hasRange == false &&
                    source.targetAt(i)!.reps == sets[i].reps),
        ].every((holds) => holds);
    final applied = guidance.over(
      source == null ? CoachGuidance.unset : CoachGuidance.of(source),
    );
    return ExerciseTemplate(
      name: name,
      exerciseId: source?.exerciseId,
      sets: sets.length,
      setTargets: [
        for (var index = 0; index < sets.length; index++)
          SetTemplate(
            reps: sets[index].reps,
            weight: sets[index].kg,
            rpe: guidance.rpe ?? source?.targetAt(index)?.rpe,
            repsMin: range(index)?.$1,
            repsMax: range(index)?.$2,
          ),
      ],
      note: note,
      prescription: prescriptionHolds ? source.prescription : null,
      // Effort as written (`RIR 2`) would contradict a new RPE target.
      effort: guidance.rpe == null ? source?.effort : null,
      rest: applied.rest,
      supersetGroup: applied.superset,
      progression: _progression(source, unit),
      loadMode: source?.loadMode,
    );
  }

  /// The stored rule, or a new one when the Coach chose another model.
  Map<String, dynamic>? _progression(ExerciseTemplate? source, String unit) {
    final model = guidance.progression;
    if (model == null) return source?.progression;
    final stored = ProgressionRule.fromMap(source?.progression);
    if (stored.model == model) return source?.progression;
    return ProgressionRule(
      model: model,
      incrementKg:
          source?.progression == null
              ? ProgressionRule.defaultIncrement(unit)
              : stored.incrementKg,
    ).toMap();
  }
}

class CoachPlan {
  /// The plan this replaces, or null for a new plan.
  final WorkoutPlan? existing;
  final String name;
  final List<CoachExercise> exercises;

  CoachPlan({
    required this.existing,
    required this.name,
    required List<CoachExercise> exercises,
  }) : exercises = List.unmodifiable(exercises);

  bool get isNew => existing == null;
}

enum CoachTarget { activeSplit, newSplit }

/// A proposal that passed `ProposalValidator`. Nothing in it is written yet.
class ValidatedProposal {
  final CoachTarget target;

  /// Set only for [CoachTarget.newSplit].
  final String? newSplitName;
  final List<CoachPlan> plans;
  final List<WorkoutPlan> removedPlans;
  final CoachSnapshot snapshot;

  ValidatedProposal({
    required this.target,
    required this.newSplitName,
    required List<CoachPlan> plans,
    required List<WorkoutPlan> removedPlans,
    required this.snapshot,
  }) : plans = List.unmodifiable(plans),
       removedPlans = List.unmodifiable(removedPlans);
}

/// Something the model asked the app to look up in the training log before it
/// answers. Answered on the phone by `CoachTrainingLog`.
class CoachLookup {
  final CoachLookupKind kind;

  /// For [CoachLookupKind.exerciseHistory]: the exercise, as the model named
  /// it.
  final String? exercise;
  final DateTime? from;
  final DateTime? to;

  const CoachLookup(this.kind, {this.exercise, this.from, this.to});
}

enum CoachLookupKind {
  exerciseHistory('exercise_history'),
  workouts('workouts'),
  records('records'),
  volume('volume');

  final String wireName;
  const CoachLookupKind(this.wireName);

  static CoachLookupKind? parse(Object? name) =>
      values.where((kind) => kind.wireName == name).firstOrNull;
}

/// What a chart in an answer plots for one lift.
enum CoachChartMetric {
  strength('strength'),
  weight('weight'),
  volume('volume'),
  reps('reps');

  final String wireName;
  const CoachChartMetric(this.wireName);

  static CoachChartMetric parse(Object? name) => values.firstWhere(
    (metric) => metric.wireName == name,
    orElse: () => strength,
  );
}

/// A chart the model wants beside its answer. It names a lift and a measure
/// only: the app draws it from the log, so no figure comes from the model.
class CoachChartRef {
  final String exercise;
  final CoachChartMetric metric;

  const CoachChartRef(this.exercise, this.metric);

  Map<String, dynamic> toJson() => {
    'exercise': exercise,
    'metric': metric.wireName,
  };
}

/// One validated model answer: chat text, plus a proposal when the Coach
/// suggests a change.
class CoachReply {
  final String reply;
  final ValidatedProposal? proposal;

  /// Not an answer yet: what the model needs from the log first. When this
  /// isn't empty, everything else is.
  final List<CoachLookup> lookups;
  final List<CoachChartRef> charts;

  /// Lasting facts about the user, to keep in their Coach profile.
  final List<String> remember;

  /// Short questions the user might ask next.
  final List<String> followUps;

  const CoachReply({
    required this.reply,
    this.proposal,
    this.lookups = const [],
    this.charts = const [],
    this.remember = const [],
    this.followUps = const [],
  });
}
