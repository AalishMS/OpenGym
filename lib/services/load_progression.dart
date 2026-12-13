import 'dart:math' as math;

import '../models/set.dart' as gym;
import '../models/set_template.dart';
import '../utils/weight_units.dart';
import 'load_mode.dart';

/// How a plan exercise's next values are worked out. Manual is what every
/// plan did before rules existed: the next workout repeats the last one.
enum ProgressionModel {
  manual('manual', 'Manual'),
  doubleProgression('double', 'Double progression'),
  linear('linear', 'Linear'),
  totalReps('total', 'Total reps'),
  topSet('topset', 'Top set + back-offs');

  final String key;
  final String label;
  const ProgressionModel(this.key, this.label);

  static ProgressionModel parse(Object? key) => ProgressionModel.values
      .firstWhere((m) => m.key == key, orElse: () => ProgressionModel.manual);

  String get description => switch (this) {
    ProgressionModel.manual =>
      'Repeat the last workout. You change the values.',
    ProgressionModel.doubleProgression =>
      'Add reps across the range, then add load and start again at the bottom.',
    ProgressionModel.linear => 'Add load each time every set reaches its reps.',
    ProgressionModel.totalReps =>
      'Add load once the sets add up to the target total.',
    ProgressionModel.topSet =>
      'Progress one heavy top set; back-off sets follow it.',
  };
}

/// A plan exercise's progression settings, stored as
/// `ExerciseTemplate.progression`.
class ProgressionRule {
  final ProgressionModel model;

  /// Load added per step, in kilograms. For an assisted lift a step takes
  /// this much help away.
  final double incrementKg;

  /// Double progression's range; null takes it from the plan's set targets.
  final int? repsMin;
  final int? repsMax;

  /// Total reps that earn the next step; null is sets × top of the range.
  final int? targetTotal;

  /// Back-off sets' load below the top set, in percent.
  final int backoffPercent;

  const ProgressionRule({
    this.model = ProgressionModel.manual,
    this.incrementKg = 2.5,
    this.repsMin,
    this.repsMax,
    this.targetTotal,
    this.backoffPercent = 10,
  });

  static const manual = ProgressionRule();

  /// A sensible step in the lifter's unit: 2.5 kg, or 5 lb.
  static double defaultIncrement(String unit) =>
      isPounds(unit) ? unitToKilograms(5, unit) : 2.5;

  factory ProgressionRule.fromMap(Map<String, dynamic>? map) {
    if (map == null) return manual;
    final increment = map['increment'];
    return ProgressionRule(
      model: ProgressionModel.parse(map['model']),
      incrementKg: increment is num && increment > 0
          ? increment.toDouble()
          : 2.5,
      repsMin: map['repsMin'] as int?,
      repsMax: map['repsMax'] as int?,
      targetTotal: map['targetTotal'] as int?,
      backoffPercent: (map['backoffPercent'] as int?)?.clamp(0, 50) ?? 10,
    );
  }

  /// Null for manual, so a manual plan stores nothing.
  Map<String, dynamic>? toMap() => model == ProgressionModel.manual
      ? null
      : {
          'model': model.key,
          'increment': incrementKg,
          if (repsMin != null) 'repsMin': repsMin,
          if (repsMax != null) 'repsMax': repsMax,
          if (targetTotal != null) 'targetTotal': targetTotal,
          'backoffPercent': backoffPercent,
        };

  ProgressionRule copyWith({
    ProgressionModel? model,
    double? incrementKg,
    int? backoffPercent,
    int? repsMin,
    int? repsMax,
    int? targetTotal,
  }) => ProgressionRule(
    model: model ?? this.model,
    incrementKg: incrementKg ?? this.incrementKg,
    repsMin: repsMin ?? this.repsMin,
    repsMax: repsMax ?? this.repsMax,
    targetTotal: targetTotal ?? this.targetTotal,
    backoffPercent: backoffPercent ?? this.backoffPercent,
  );
}

/// What the rule suggests for today, and why.
class ProgressionSuggestion {
  /// One row per set to do today.
  final List<gym.Set> targets;

  /// Whether the step makes the lift harder than last time.
  final bool progresses;

  /// Today's target in words: `42.5 kg × 8`.
  final String target;

  /// Why, from the earlier workout it compares against.
  final String reason;

  const ProgressionSuggestion({
    required this.targets,
    required this.progresses,
    required this.target,
    required this.reason,
  });
}

/// Works out a [ProgressionRule]'s suggestion from the lift's last
/// comparable performance. Pure and offline.
abstract final class LoadProgression {
  static const int _holdStepSeconds = 5;

  /// The suggestion for today, or null when the rule is manual or there is
  /// nothing earlier to compare with. [last] is the lift's performed sets in
  /// its latest earlier workout of this plan; [rowCount] how many rows today
  /// has; [plan] the plan's set targets, if any.
  static ProgressionSuggestion? suggest({
    required ProgressionRule rule,
    required List<gym.Set> last,
    required int rowCount,
    required LoadMode mode,
    required String unit,
    bool timed = false,
    List<SetTemplate>? plan,
  }) {
    if (rule.model == ProgressionModel.manual || rowCount == 0) return null;
    final working = [
      for (final s in last)
        if (s.performed && s.reps > 0) s,
    ];
    if (working.isEmpty) return null;
    gym.Set at(int i) => working[math.min(i, working.length - 1)];
    String weight(double kg) => mode.describe(kg, unit);
    String unitWord(int n) => timed ? '$n s' : '$n';

    if (timed) {
      final targets = [
        for (var i = 0; i < rowCount; i++)
          gym.Set(reps: at(i).reps + _holdStepSeconds, weight: at(i).weight),
      ];
      return ProgressionSuggestion(
        targets: targets,
        progresses: true,
        target: '${targets.first.reps} s holds',
        reason:
            'Holds progress by time: $_holdStepSeconds s more than last '
            'time (${working.map((s) => '${s.reps} s').join(', ')}).',
      );
    }

    // Never carry help over as added load or prescribe positive assistance.
    if (working.any(
      (s) => mode == LoadMode.assisted ? s.weight > 0 : s.weight < 0,
    )) {
      return null;
    }
    if (mode == LoadMode.assisted && working.every((s) => s.weight == 0)) {
      return null;
    }
    if (working.length < rowCount && rule.model != ProgressionModel.topSet) {
      return null;
    }
    final stepAction = mode == LoadMode.assisted
        ? 'Reduce assistance'
        : 'Add load';
    double harder(double kg) {
      if (mode == LoadMode.assisted) {
        return math.min(0, kg + rule.incrementKg);
      }
      return kg + rule.incrementKg;
    }

    final rangeMin =
        rule.repsMin ??
        plan?.where((t) => t.hasRange).firstOrNull?.repsMin ??
        8;
    final rangeMax =
        rule.repsMax ??
        plan?.where((t) => t.hasRange).firstOrNull?.repsMax ??
        12;
    int targetReps(int i) => plan != null && i < plan.length && plan[i].reps > 0
        ? plan[i].reps
        : at(i).reps;
    String preview(List<gym.Set> targets) {
      if (targets.every((s) => s.weight == targets.first.weight)) {
        return '${weight(targets.first.weight)} × ${targets.map((s) => s.reps).join(', ')}';
      }
      return targets.map((s) => '${weight(s.weight)} × ${s.reps}').join(' · ');
    }
    final lastLine = working
        .map((s) => '${weight(s.weight)} × ${unitWord(s.reps)}')
        .join(', ');

    switch (rule.model) {
      case ProgressionModel.manual:
        return null;
      case ProgressionModel.doubleProgression:
        final topped = working.every((s) => s.reps >= rangeMax);
        final targets = [
          for (var i = 0; i < rowCount; i++)
            topped
                ? gym.Set(reps: rangeMin, weight: harder(at(i).weight))
                : gym.Set(
                    reps: math.min(rangeMax, at(i).reps + 1),
                    weight: at(i).weight,
                  ),
        ];
        return ProgressionSuggestion(
          targets: targets,
          progresses: true,
          target: preview(targets),
          reason: topped
              ? 'Every set reached $rangeMax reps last time ($lastLine). '
                    '$stepAction and start again at $rangeMin.'
              : 'Last time: $lastLine. Add a rep toward $rangeMax before '
                    'adding load.',
        );
      case ProgressionModel.linear:
        final hit = [
          for (var i = 0; i < working.length; i++)
            working[i].reps >= targetReps(i),
        ].every((h) => h);
        final targets = [
          for (var i = 0; i < rowCount; i++)
            gym.Set(
              reps: targetReps(i),
              weight: hit ? harder(at(i).weight) : at(i).weight,
            ),
        ];
        return ProgressionSuggestion(
          targets: targets,
          progresses: hit,
          target: preview(targets),
          reason: hit
              ? 'Every set reached its reps last time ($lastLine). $stepAction by '
                    '${formatWeightWithUnit(rule.incrementKg, unit)}.'
              : 'Not every set reached its reps last time ($lastLine). '
                    'Repeat the load.',
        );
      case ProgressionModel.totalReps:
        final goal = rule.targetTotal ?? rowCount * rangeMax;
        final total = working.fold<int>(0, (sum, s) => sum + s.reps);
        final hit = total >= goal;
        final easiest = working
            .take(rowCount)
            .map((s) => s.reps)
            .reduce(math.min);
        final addAt = working.indexWhere((s) => s.reps == easiest);
        final targets = [
          for (var i = 0; i < rowCount; i++)
            gym.Set(
              reps: hit ? rangeMin : at(i).reps + (i == addAt ? 1 : 0),
              weight: hit ? harder(at(i).weight) : at(i).weight,
            ),
        ];
        return ProgressionSuggestion(
          targets: targets,
          progresses: hit,
          target:
              '${targets.fold<int>(0, (n, s) => n + s.reps)} total reps at ${weight(targets.first.weight)}',
          reason: hit
              ? '$total of $goal total reps last time. $stepAction.'
              : '$total of $goal total reps last time. Beat $total at '
                    'the same load.',
        );
      case ProgressionModel.topSet:
        final top = working.first;
        final goalReps = targetReps(0);
        final easyEnough = top.rpe == null || top.rpe! <= 9;
        final hit = top.reps >= goalReps && easyEnough;
        final topWeight = hit ? harder(top.weight) : top.weight;
        double backoff(double kg) {
          if (mode == LoadMode.assisted || kg <= 0) return kg;
          final raw = kg * (1 - rule.backoffPercent / 100);
          // Rounded to the step, so a back-off is a load that can be set.
          final step = rule.incrementKg <= 0 ? 0.5 : rule.incrementKg;
          return (raw / step).round() * step;
        }

        final targets = [
          for (var i = 0; i < rowCount; i++)
            i == 0
                ? gym.Set(reps: goalReps, weight: topWeight)
                : gym.Set(reps: targetReps(i), weight: backoff(topWeight)),
        ];
        return ProgressionSuggestion(
          targets: targets,
          progresses: hit,
          target: 'Top set and back-offs · ${preview(targets)}',
          reason: hit
              ? 'Top set reached $goalReps reps last time '
                    '(${weight(top.weight)} × ${top.reps}'
                    '${top.rpe == null ? '' : ' @${top.rpe}'}). $stepAction. '
                    'back-offs ${rule.backoffPercent}% lighter.'
              : 'Top set fell short last time (${weight(top.weight)} × '
                    '${top.reps}${top.rpe == null ? '' : ' @${top.rpe}'}). '
                    'Repeat it.',
        );
    }
  }

  /// Whether [suggestion] would change any of [rows]' pending values.
  static bool changes(ProgressionSuggestion suggestion, List<gym.Set> rows) {
    for (var i = 0; i < rows.length && i < suggestion.targets.length; i++) {
      if (rows[i].performed) continue;
      final t = suggestion.targets[i];
      if ((t.weight - rows[i].weight).abs() > 0.001 || t.reps != rows[i].reps) {
        return true;
      }
    }
    return false;
  }
}
