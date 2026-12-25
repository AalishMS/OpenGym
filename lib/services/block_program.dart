import 'dart:math' as math;

import '../models/exercise.dart';
import '../models/exercise_template.dart';
import '../models/set.dart' as gym;
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_session.dart';
import '../utils/weight_units.dart';
import 'exercise_catalog.dart';
import 'load_mode.dart';
import 'load_progression.dart';
import 'statistics_analytics_service.dart';

/// One week of a block's program. Every field is optional: what is left out
/// follows the plan and the previous week, as it always has.
class WeekProgram {
  /// `Build`, `Intensify`, `Deload`.
  final String? focus;

  /// Working sets for each exercise this week.
  final int? sets;

  /// Load against the block's starting load, in percent: `5` is 5% heavier,
  /// `-10` a deload.
  final double loadPercent;

  /// The effort to aim for, shown as guidance (never filled in as performed).
  final int? rpe;

  const WeekProgram({this.focus, this.sets, this.loadPercent = 0, this.rpe});

  bool get isDeload => focus?.toLowerCase() == 'deload';

  bool get isEmpty =>
      (focus?.trim().isEmpty ?? true) &&
      sets == null &&
      loadPercent == 0 &&
      rpe == null;

  factory WeekProgram.fromMap(Map<String, dynamic> map) => WeekProgram(
    focus: map['focus'] as String?,
    sets: (map['sets'] as num?)?.toInt(),
    loadPercent: (map['loadPercent'] as num?)?.toDouble() ?? 0,
    rpe: (map['rpe'] as num?)?.toInt(),
  );

  Map<String, dynamic> toMap() => {
    if (focus?.trim().isNotEmpty ?? false) 'focus': focus!.trim(),
    if (sets != null) 'sets': sets,
    if (loadPercent != 0) 'loadPercent': loadPercent,
    if (rpe != null) 'rpe': rpe,
  };

  WeekProgram copyWith({
    Object? focus = _keep,
    Object? sets = _keep,
    double? loadPercent,
    Object? rpe = _keep,
  }) => WeekProgram(
    focus: identical(focus, _keep) ? this.focus : focus as String?,
    sets: identical(sets, _keep) ? this.sets : sets as int?,
    loadPercent: loadPercent ?? this.loadPercent,
    rpe: identical(rpe, _keep) ? this.rpe : rpe as int?,
  );

  /// `Intensify · 4 working sets · +5% load · Target RPE 8`.
  String describe() => [
    if (focus?.trim().isNotEmpty ?? false) focus!.trim(),
    if (sets != null) '$sets working ${sets == 1 ? 'set' : 'sets'}',
    if (loadPercent != 0)
      '${loadPercent > 0 ? '+' : '−'}${_percent(loadPercent.abs())}% load',
    if (rpe != null) 'Target RPE $rpe',
  ].join(' · ');
}

String _percent(double value) => value == value.roundToDouble()
    ? value.toStringAsFixed(0)
    : value.toStringAsFixed(1);

const Object _keep = Object();

/// A block's week-by-week program for one plan, kept in
/// `WorkoutPlan.blockPrograms` under the block's ID.
class BlockProgram {
  /// By week number, from Week 1.
  final List<WeekProgram> weeks;

  /// The block's starting load against the block it repeats, in percent; 0
  /// for a block that repeats nothing.
  final double startLoadPercent;

  /// The block this one repeats, if it was made with Repeat block.
  final String? repeatOf;

  const BlockProgram({
    this.weeks = const [],
    this.startLoadPercent = 0,
    this.repeatOf,
  });

  static const empty = BlockProgram();

  bool get isEmpty =>
      weeks.every((w) => w.isEmpty) &&
      startLoadPercent == 0 &&
      repeatOf == null;

  WeekProgram? week(int number) =>
      number >= 1 && number <= weeks.length ? weeks[number - 1] : null;

  /// How heavy week [number] is against the plan's base loads.
  double multiplier(int number) =>
      (1 + startLoadPercent / 100) *
      (1 + (week(number)?.loadPercent ?? 0) / 100);

  factory BlockProgram.fromMap(Object? raw) {
    if (raw is! Map) return empty;
    final map = Map<String, dynamic>.from(raw);
    return BlockProgram(
      weeks: [
        for (final w in (map['weeks'] as List? ?? const []))
          WeekProgram.fromMap(Map<String, dynamic>.from(w as Map)),
      ],
      startLoadPercent: (map['startLoadPercent'] as num?)?.toDouble() ?? 0,
      repeatOf: map['repeatOf'] as String?,
    );
  }

  Map<String, dynamic> toMap() => {
    'weeks': [for (final w in weeks) w.toMap()],
    if (startLoadPercent != 0) 'startLoadPercent': startLoadPercent,
    if (repeatOf != null) 'repeatOf': repeatOf,
  };

  /// A common shape: load climbs by [stepPercent] a week, then the last week
  /// deloads by [deloadPercent] with [deloadSets] working sets.
  factory BlockProgram.buildAndDeload(
    int weekCount, {
    double stepPercent = 2.5,
    double deloadPercent = -10,
    int? deloadSets = 2,
    int? targetRpe = 8,
  }) => BlockProgram(
    weeks: [
      for (var n = 1; n <= weekCount; n++)
        n == weekCount && weekCount > 1
            ? WeekProgram(
                focus: 'Deload',
                sets: deloadSets,
                loadPercent: deloadPercent,
                rpe: 6,
              )
            : WeekProgram(
                focus: n == 1
                    ? 'Build'
                    : (n == weekCount - 1 ? 'Peak' : 'Build'),
                loadPercent: stepPercent * (n - 1),
                rpe: targetRpe == null
                    ? null
                    : (targetRpe - 2 + n).clamp(6, 10),
              ),
    ],
  );

  /// The program of [blockId] in [plan].
  static BlockProgram of(WorkoutPlan plan, String? blockId) => blockId == null
      ? empty
      : BlockProgram.fromMap(plan.blockPrograms?[blockId]);

  /// [plan] with [program] stored for [blockId], or removed when empty.
  static WorkoutPlan store(
    WorkoutPlan plan,
    String blockId,
    BlockProgram program,
  ) {
    final all = Map<String, dynamic>.from(plan.blockPrograms ?? const {});
    if (program.isEmpty) {
      all.remove(blockId);
    } else {
      all[blockId] = program.toMap();
    }
    return plan.copyWith(blockPrograms: all.isEmpty ? null : all);
  }
}

/// Applies a block's program to a workout built for a new week.
abstract final class BlockProgramApplier {
  /// How much heavier [week] is than [source] under [plan]'s programs, or
  /// than the plan's own targets without a source: 1 when equally heavy.
  static double ratio({
    required WorkoutPlan plan,
    required TrainingWeek week,
    TrainingWeek? source,
  }) {
    final own = BlockProgram.of(plan, week.blockId).multiplier(week.number);
    if (source == null) return own;
    return own /
        BlockProgram.of(plan, source.blockId).multiplier(source.number);
  }

  /// [kg] at [ratio] times its load, to the nearest [step]. A step too coarse
  /// for the change leaves the load as it is: a heavier week is never lighter,
  /// a lighter one never heavier, and no load rounds away to nothing.
  static double scale(double kg, double ratio, double step) {
    if ((ratio - 1).abs() < 0.0001) return kg;
    final exact = kg * ratio;
    if (step <= 0) return exact;
    final rounded = (exact / step).round() * step;
    final wrongWay = ratio > 1 ? rounded < kg : rounded > kg;
    return rounded <= 0 || wrongWay ? kg : rounded;
  }

  /// [session], just built for [week], with this week's program applied to
  /// its pending rows: loads scaled from the week it was copied from to this
  /// one, and the working sets set. [source] is the week the rows came from;
  /// without one, rows at the plan's targets scale from those. Assisted,
  /// bodyweight (added load included) and timed rows keep their values;
  /// performed rows are never touched.
  ///
  /// Loads round to the exercise's progression step, else the default step
  /// for [unit] (see [scale]). So that rounding does not compound week after
  /// week, a row still at the load the program gave it is worked out again from
  /// [baseline], the block's first logged week ([baselineWeek]); a load the
  /// lifter changed is scaled from what they lifted.
  static WorkoutSession apply(
    WorkoutSession session, {
    required WorkoutPlan plan,
    required TrainingWeek week,
    TrainingWeek? source,
    WorkoutSession? baseline,
    TrainingWeek? baselineWeek,
    String unit = kWeightUnitKg,
  }) {
    final program = BlockProgram.of(plan, week.blockId);
    final from = source == null ? null : BlockProgram.of(plan, source.blockId);
    final ratio = BlockProgramApplier.ratio(
      plan: plan,
      week: week,
      source: source,
    );
    final sets = program.week(week.number)?.sets;
    // A week that set its own count hands the next week back to the plan's.
    final sourceSets = source == null ? null : from?.week(source.number)?.sets;
    if ((ratio - 1).abs() < 0.0001 && sets == null && sourceSets == null) {
      return session;
    }
    final templates = _byOccurrence(
      plan.exercises,
      (t) => (t.name, t.exerciseId),
    );
    final starts = baseline == null || baselineWeek == null || source == null
        ? const <String, Exercise>{}
        : _byOccurrence(baseline.exercises, (e) => (e.name, e.exerciseId));
    // The source week and this one against the block's first week.
    final startToSource = baselineWeek == null || source == null
        ? null
        : BlockProgramApplier.ratio(
            plan: plan,
            week: source,
            source: baselineWeek,
          );
    final fromStart = startToSource == null
        ? null
        : (week: startToSource * ratio, source: startToSource);
    final keys = _occurrenceKeys([
      for (final e in session.exercises) (e.name, e.exerciseId),
    ]);
    return session.copyWith(
      exercises: [
        for (final (i, e) in session.exercises.indexed)
          _apply(
            e,
            unit: unit,
            ratio:
                source != null || _atTargets(e, templates[keys[i]]) ? ratio : 1,
            template: templates[keys[i]],
            weekMultiplier: program.multiplier(week.number),
            start: starts[keys[i]],
            fromStart: fromStart,
            count:
                sets ?? (sourceSets != null ? templates[keys[i]]?.sets : null),
          ),
      ],
    );
  }

  /// Whether every row of [e] still holds [template]'s target load.
  static bool _atTargets(Exercise e, ExerciseTemplate? template) =>
      template != null &&
      e.sets.indexed.every(
        (row) => (template.targetAt(row.$1)?.weight ?? 0) == row.$2.weight,
      );

  static Exercise _apply(
    Exercise e, {
    required double ratio,
    required String unit,
    required double weekMultiplier,
    ExerciseTemplate? template,
    Exercise? start,
    ({double week, double source})? fromStart,
    int? count,
  }) {
    final mode = LoadMode.resolve(
      name: e.name,
      exerciseId: e.exerciseId,
      stored: e.loadMode,
      weights: [for (final s in e.sets) s.weight],
    );
    // Only plain loads scale: bodyweight with added load, assistance and
    // holds stay as they are.
    final scales =
        mode == LoadMode.weight &&
        !ExerciseCatalog.isTimed(e.name, e.exerciseId);
    final step = template?.progression != null
        ? ProgressionRule.fromMap(template!.progression).incrementKg
        : ProgressionRule.defaultIncrement(unit);
    double load(double kg, double by) => scale(kg, by, step);
    // How versions up to 1.0.31 rounded, which a row logged then still holds.
    double nearest(double kg) => step <= 0 ? kg : (kg / step).round() * step;
    bool same(double a, double b) => (a - b).abs() < 0.001;
    double scaled(int index, gym.Set s) {
      // The block's first week, when this row still holds what the program
      // made of it: scaling that again would compound the rounding.
      final first = start == null || index >= start.sets.length
          ? null
          : start.sets[index];
      if (fromStart != null &&
          first != null &&
          first.performed &&
          first.weight > 0 &&
          (same(load(first.weight, fromStart.source), s.weight) ||
              same(nearest(first.weight * fromStart.source), s.weight))) {
        return load(first.weight, fromStart.week);
      }
      return load(s.weight, ratio);
    }

    var rows = [
      for (final (i, s) in e.sets.indexed)
        s.performed || !scales || s.weight <= 0 || (ratio - 1).abs() < 0.0001
            ? s
            : s.copyWith(weight: scaled(i, s)),
    ];
    if (count != null && count > 0 && rows.isNotEmpty) {
      if (rows.length > count) {
        rows = rows.take(count).toList();
      } else {
        while (rows.length < count) {
          // A set a short week left out comes back as the plan has it, at
          // this week's load.
          final target = template?.targetAt(rows.length);
          rows.add(
            target == null || (scales && target.weight <= 0)
                ? rows.last.copyWith(done: false, note: null)
                : gym.Set(
                    reps: target.reps,
                    weight: scales
                        ? load(target.weight, weekMultiplier)
                        : target.weight,
                    rpe: target.rpe,
                    done: false,
                  ),
          );
        }
      }
    }
    return e.copyWith(sets: rows);
  }

  /// Keys each repeat of an identity apart (`id#0`, `id#1`, …), as the
  /// session initializer does, so a lift listed twice keeps each listing's
  /// targets.
  static List<String> _occurrenceKeys(List<(String, String?)> names) {
    final seen = <String, int>{};
    return [
      for (final (name, id) in names)
        switch (ExerciseCatalog.identity(name, id)) {
          final key => '$key#${seen[key] = (seen[key] ?? -1) + 1}',
        },
    ];
  }

  static Map<String, T> _byOccurrence<T>(
    List<T> items,
    (String, String?) Function(T) name,
  ) {
    final keys = _occurrenceKeys([for (final item in items) name(item)]);
    return {for (final (i, item) in items.indexed) keys[i]: item};
  }
}

/// One week of a plan in a block, for the block review.
class ReviewWeek {
  final int number;
  final WeekProgram? program;

  /// The plan's logged workout in that week, if any.
  final WorkoutSession? session;
  final int sets;
  final double volume;

  /// Best estimated one-rep max per lift that week, by identity.
  final Map<String, double> bests;

  /// The same week number in the block before, for comparison.
  final ReviewWeek? equivalent;

  const ReviewWeek({
    required this.number,
    this.program,
    this.session,
    this.sets = 0,
    this.volume = 0,
    this.bests = const {},
    this.equivalent,
  });

  bool get logged => session != null;

  /// Volume against the equivalent week, in percent; null without one.
  double? get volumeChange {
    final before = equivalent;
    if (before == null || !before.logged || before.volume == 0 || !logged) {
      return null;
    }
    return (volume - before.volume) / before.volume * 100;
  }

  /// Compare only estimates for loaded sets, never missing estimates.
  List<String> get changes {
    final previous = equivalent;
    final lines = <String>[];
    if (session == null) return lines;
    for (final e in session!.exercises) {
      final name = ExerciseCatalog.label(e.name, e.exerciseId);
      if (!e.sets.any((s) => s.reps > 0)) {
        lines.add('$name · Skipped');
        continue;
      }
      final id = ExerciseCatalog.identity(e.name, e.exerciseId);
      final current = bests[id];
      final before = previous?.bests[id];
      if (current == null || before == null) continue;
      final difference = current - before;
      final label = difference.abs() < 0.001
          ? 'Unchanged'
          : difference > 0
          ? 'Improved'
          : 'Lower';
      lines.add('$name · $label');
    }
    return lines.toSet().toList();
  }

  /// Lifts whose best set beat the equivalent week's, and how many were
  /// compared.
  ({int better, int compared}) get liftsBetter {
    final before = equivalent;
    if (before == null) return (better: 0, compared: 0);
    var better = 0, compared = 0;
    for (final entry in bests.entries) {
      final then = before.bests[entry.key];
      if (then == null) continue;
      compared++;
      if (entry.value > then + 0.001) better++;
    }
    return (better: better, compared: compared);
  }
}

/// A block's weeks for one plan, side by side with the block before.
abstract final class BlockReview {
  static List<ReviewWeek> build({
    required WorkoutPlan plan,
    required TrainingBlock block,
    required List<TrainingBlock> blocks,
    required Map<String, List<TrainingWeek>> weeksByBlock,
    required Iterable<WorkoutSession> sessions,
    required int weekCount,
  }) {
    final ordered = [...blocks]
      ..sort((a, b) => a.position.compareTo(b.position));
    final index = ordered.indexWhere((b) => b.id == block.id);
    // The block this one repeats is the natural comparison; else the one
    // before it.
    final repeatOf = BlockProgram.of(plan, block.id).repeatOf;
    final previous =
        ordered.where((b) => b.id == repeatOf).firstOrNull ??
        (index > 0 ? ordered[index - 1] : null);
    final logs = [
      for (final s in sessions)
        if (s.isCompleted &&
            s.deletedAt == null &&
            s.planId == plan.id &&
            s.splitId == plan.splitId)
          s,
    ];
    ReviewWeek weekOf(TrainingBlock b, int number, {ReviewWeek? equivalent}) {
      final weekIds = {
        for (final w in weeksByBlock[b.id] ?? const <TrainingWeek>[])
          if (w.number == number) w.id,
      };
      final session =
          logs.where((s) => weekIds.contains(s.trainingWeekId)).toList()
            ..sort((a, b) => b.date.compareTo(a.date));
      final log = session.firstOrNull;
      var sets = 0;
      var volume = 0.0;
      final bests = <String, double>{};
      for (final e in log?.exercises ?? const <Exercise>[]) {
        for (final s in e.sets.where((s) => s.reps > 0)) {
          sets++;
          if (ExerciseCatalog.isTimed(e.name, e.exerciseId)) continue;
          volume += s.weight > 0 ? s.weight * s.reps : 0;
          final key = ExerciseCatalog.identity(e.name, e.exerciseId);
          final e1rm = StatisticsAnalyticsService.estimatedOneRepMax(s);
          if (e1rm <= 0) continue;
          bests[key] = math.max(bests[key] ?? e1rm, e1rm);
        }
      }
      return ReviewWeek(
        number: number,
        program: BlockProgram.of(plan, b.id).week(number),
        session: log,
        sets: sets,
        volume: volume,
        bests: bests,
        equivalent: equivalent,
      );
    }

    return [
      for (var n = 1; n <= weekCount; n++)
        weekOf(
          block,
          n,
          equivalent: previous == null ? null : weekOf(previous, n),
        ),
    ];
  }

  /// The block a review compares with, for its label.
  static TrainingBlock? comparedWith(
    WorkoutPlan plan,
    TrainingBlock block,
    List<TrainingBlock> blocks,
  ) {
    final ordered = [...blocks]
      ..sort((a, b) => a.position.compareTo(b.position));
    final repeatOf = BlockProgram.of(plan, block.id).repeatOf;
    final index = ordered.indexWhere((b) => b.id == block.id);
    return ordered.where((b) => b.id == repeatOf).firstOrNull ??
        (index > 0 ? ordered[index - 1] : null);
  }
}
