import 'package:flutter/material.dart';

import '../services/load_mode.dart';
import '../services/load_progression.dart';
import '../theme/app_theme.dart';
import '../theme/spacing.dart';
import '../utils/weight_units.dart';
import 'segment_track.dart';
import 'sheet_kit.dart';

/// What the plan editor's exercise options decide.
class PlanExerciseOptions {
  final ProgressionRule rule;
  final LoadMode loadMode;

  /// Paired with the exercise after it as a superset.
  final bool pairedWithNext;

  const PlanExerciseOptions({
    required this.rule,
    required this.loadMode,
    required this.pairedWithNext,
  });
}

/// Opens the options for one plan exercise: how it progresses, its load
/// type and whether it is a superset with the next exercise. Null when
/// dismissed. [canPair] is false for the last exercise.
Future<PlanExerciseOptions?> showPlanExerciseOptions(
  BuildContext context, {
  required String exerciseName,
  required PlanExerciseOptions initial,
  required bool canPair,
  required bool timed,
  required String unit,
}) => showFormSheet<PlanExerciseOptions>(
  context,
  (sheet) => _OptionsSheet(
    exerciseName: exerciseName,
    initial: initial,
    canPair: canPair,
    timed: timed,
    unit: unit,
  ),
);

class _OptionsSheet extends StatefulWidget {
  final String exerciseName;
  final PlanExerciseOptions initial;
  final bool canPair;
  final bool timed;
  final String unit;

  const _OptionsSheet({
    required this.exerciseName,
    required this.initial,
    required this.canPair,
    required this.timed,
    required this.unit,
  });

  @override
  State<_OptionsSheet> createState() => _OptionsSheetState();
}

class _OptionsSheetState extends State<_OptionsSheet> {
  late ProgressionRule _rule = widget.initial.rule;
  late LoadMode _mode = widget.initial.loadMode;
  late bool _paired = widget.initial.pairedWithNext;

  /// The step in the lifter's unit, so pounds step in whole pounds.
  double get _shownIncrement => roundShownWeight(
    kilogramsToUnit(_rule.incrementKg, widget.unit),
    widget.unit,
  );

  double get _stepSize => isPounds(widget.unit) ? 2.5 : 1.25;

  void _step(int direction) {
    final next = (_shownIncrement + direction * _stepSize).clamp(
      _stepSize,
      50.0,
    );
    setState(
      () =>
          _rule = _rule.copyWith(
            incrementKg: unitToKilograms(next, widget.unit),
          ),
    );
  }

  Widget _adjust(
    String label,
    String noun,
    int value,
    int low,
    int high,
    ProgressionRule Function(int) change, {
    String? shown,
  }) => SettingStepper(
    label: label,
    noun: noun,
    value: shown ?? '$value',
    onMinus:
        value <= low ? null : () => setState(() => _rule = change(value - 1)),
    onPlus:
        value >= high ? null : () => setState(() => _rule = change(value + 1)),
  );

  /// The load step's name: assisted lifts take help away rather than add load.
  String get _stepLabel => _mode == LoadMode.assisted ? 'Less help' : 'Step';

  Widget _caption(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.xs,
      AppSpacing.sm,
      AppSpacing.xs,
      0,
    ),
    child: Text(
      text,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: textSecondaryColor(context)),
    ),
  );

  Widget _section(BuildContext context, String label, List<Widget> children) =>
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [SheetSectionLabel(label), ...children],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final increment =
        '${formatShownWeight(_shownIncrement, widget.unit)} '
        '${weightUnitLabel(widget.unit)}';
    final steppers = <Widget>[
      if (!widget.timed &&
          _rule.model == ProgressionModel.doubleProgression) ...[
        _adjust(
          'Min reps',
          'minimum reps',
          _rule.repsMin ?? 8,
          1,
          (_rule.repsMax ?? 12) - 1,
          (v) => _rule.copyWith(repsMin: v),
        ),
        _adjust(
          'Max reps',
          'maximum reps',
          _rule.repsMax ?? 12,
          (_rule.repsMin ?? 8) + 1,
          999,
          (v) => _rule.copyWith(repsMax: v),
        ),
      ],
      if (!widget.timed && _rule.model == ProgressionModel.totalReps)
        _adjust(
          'Total reps',
          'total reps',
          _rule.targetTotal ?? 24,
          1,
          999,
          (v) => _rule.copyWith(targetTotal: v),
        ),
      if (!widget.timed && _rule.model == ProgressionModel.topSet)
        _adjust(
          'Back-off',
          'back-off',
          _rule.backoffPercent,
          0,
          50,
          (v) => _rule.copyWith(backoffPercent: v),
          shown: '${_rule.backoffPercent}%',
        ),
      if (_rule.model != ProgressionModel.manual && !widget.timed)
        SettingStepper(
          label: _stepLabel,
          noun: 'step',
          value: increment,
          onMinus: () => _step(-1),
          onPlus: () => _step(1),
        ),
    ];
    final caption = switch (_mode) {
      LoadMode.weight => null,
      LoadMode.added => '0 is bodyweight',
      LoadMode.assisted => 'Enter the help',
    };
    return SheetFrame(
      header: SheetHeader(title: widget.exerciseName),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _section(context, 'Progression', [
            SettingGroup(
              children: [
                for (final model in ProgressionModel.values)
                  ChoiceRow(
                    title: model.label,
                    detail: model.description,
                    selected: _rule.model == model,
                    onTap:
                        () => setState(
                          () => _rule = _rule.copyWith(model: model),
                        ),
                  ),
              ],
            ),
            if (steppers.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.md),
              SettingGroup(children: steppers),
            ],
            if (_rule.model != ProgressionModel.manual && widget.timed)
              _caption(context, 'Adds 5 s a step'),
          ]),
          if (!widget.timed)
            _section(context, 'Load type', [
              SegmentTrack<LoadMode>(
                values: LoadMode.values,
                selected: _mode,
                labelFor: (mode) => mode.label,
                onSelected: (mode) => setState(() => _mode = mode),
                keyPrefix: 'load-type',
              ),
              if (caption != null) _caption(context, caption),
            ]),
          if (widget.canPair || _paired)
            _section(context, 'Superset', [
              SettingGroup(
                children: [
                  SettingSwitch(
                    label: 'Superset with next',
                    value: _paired,
                    onChanged: (value) => setState(() => _paired = value),
                  ),
                ],
              ),
            ]),
        ],
      ),
      actions: SheetActions(
        secondary: OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        primary: ElevatedButton(
          onPressed:
              () => Navigator.pop(
                context,
                PlanExerciseOptions(
                  rule: _rule,
                  loadMode: _mode,
                  pairedWithNext: _paired,
                ),
              ),
          child: const Text('Done'),
        ),
      ),
    );
  }
}
