import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/load_mode.dart';
import '../services/load_progression.dart';
import '../theme/app_theme.dart';
import '../theme/radii.dart';
import '../theme/spacing.dart';
import '../utils/weight_units.dart';
import 'app_button.dart';
import 'motion/app_modals.dart';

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
}) => showAppSheet<PlanExerciseOptions>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (sheet) => _OptionsSheet(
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

  void _step(int direction) {
    final step = isPounds(widget.unit) ? 2.5 : 1.25;
    final next = (_shownIncrement + direction * step).clamp(step, 50.0);
    setState(
      () => _rule = _rule.copyWith(
        incrementKg: unitToKilograms(next, widget.unit),
      ),
    );
  }

  Widget _adjust(
    String label,
    int value,
    int low,
    int high,
    ProgressionRule Function(int) change,
  ) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        IconButton(
          tooltip: 'Decrease $label',
          onPressed: value <= low
              ? null
              : () => setState(() => _rule = change(value - 1)),
          icon: const Icon(LucideIcons.minus),
        ),
        Text('$value', style: Theme.of(context).textTheme.titleMedium),
        IconButton(
          tooltip: 'Increase $label',
          onPressed: value >= high
              ? null
              : () => setState(() => _rule = change(value + 1)),
          icon: const Icon(LucideIcons.plus),
        ),
      ],
    ),
  );

  Widget _heading(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.lg,
      AppSpacing.md,
      AppSpacing.lg,
      AppSpacing.xs,
    ),
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleSmall
          ?.copyWith(color: textSecondaryColor(context)),
    ),
  );

  Widget _choice({
    required bool selected,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) => Semantics(
    selected: selected,
    inMutuallyExclusiveGroup: true,
    child: ListTile(
      minTileHeight: 56,
      onTap: onTap,
      leading: Icon(
        selected ? LucideIcons.circleCheck : LucideIcons.circle,
        color: selected ? accentColor(context) : textSecondaryColor(context),
      ),
      title: Text(
        title,
        style: TextStyle(fontWeight: selected ? FontWeight.w700 : null),
      ),
      subtitle: subtitle == null ? null : Text(subtitle),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final increment =
        '${formatShownWeight(_shownIncrement, widget.unit)} ${weightUnitLabel(widget.unit)}';
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: Text(widget.exerciseName, style: text.titleLarge),
            ),
            _heading(context, 'Progression'),
            for (final model in ProgressionModel.values)
              _choice(
                selected: _rule.model == model,
                title: model.label,
                subtitle: model.description,
                onTap: () =>
                    setState(() => _rule = _rule.copyWith(model: model)),
              ),
            if (!widget.timed &&
                _rule.model == ProgressionModel.doubleProgression) ...[
              _adjust(
                'Minimum reps',
                _rule.repsMin ?? 8,
                1,
                (_rule.repsMax ?? 12) - 1,
                (v) => _rule.copyWith(repsMin: v),
              ),
              _adjust(
                'Maximum reps',
                _rule.repsMax ?? 12,
                (_rule.repsMin ?? 8) + 1,
                999,
                (v) => _rule.copyWith(repsMax: v),
              ),
            ],
            if (!widget.timed && _rule.model == ProgressionModel.totalReps)
              _adjust(
                'Target total reps',
                _rule.targetTotal ?? 24,
                1,
                999,
                (v) => _rule.copyWith(targetTotal: v),
              ),
            if (!widget.timed && _rule.model == ProgressionModel.topSet)
              _adjust(
                'Back-off (%)',
                _rule.backoffPercent,
                0,
                50,
                (v) => _rule.copyWith(backoffPercent: v),
              ),
            if (_rule.model != ProgressionModel.manual && !widget.timed)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _mode == LoadMode.assisted
                            ? 'Less help per step'
                            : 'Load per step',
                        style: text.bodyLarge,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Smaller step',
                      onPressed: () => _step(-1),
                      icon: const Icon(LucideIcons.minus),
                    ),
                    Semantics(
                      liveRegion: true,
                      label: 'Step $increment',
                      excludeSemantics: true,
                      child: Container(
                        constraints: const BoxConstraints(minWidth: 88),
                        padding: const EdgeInsets.symmetric(
                          vertical: AppSpacing.sm,
                        ),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: controlFillColor(context),
                          borderRadius: AppRadius.control,
                        ),
                        child: Text(increment, style: text.titleMedium),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Bigger step',
                      onPressed: () => _step(1),
                      icon: const Icon(LucideIcons.plus),
                    ),
                  ],
                ),
              ),
            if (_rule.model != ProgressionModel.manual && widget.timed)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: Text(
                  'Holds progress by 5 seconds a step.',
                  style: text.bodySmall,
                ),
              ),
            if (!widget.timed) ...[
              _heading(context, 'Load type'),
              for (final mode in LoadMode.values)
                _choice(
                  selected: _mode == mode,
                  title: mode.label,
                  subtitle: switch (mode) {
                    LoadMode.weight => 'Enter the load you lift.',
                    LoadMode.added => 'Enter only added load; 0 is bodyweight.',
                    LoadMode.assisted =>
                      'Enter how much the machine or band helps.',
                  },
                  onTap: () => setState(() => _mode = mode),
                ),
            ],
            if (widget.canPair || _paired) ...[
              _heading(context, 'Superset'),
              SwitchListTile(
                value: _paired,
                onChanged: (value) => setState(() => _paired = value),
                title: const Text('Superset with the next exercise'),
                subtitle: const Text(
                  'Alternate their sets round by round, resting after each '
                  'round.',
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: AppButton.primary(
                label: 'Done',
                onPressed: () => Navigator.pop(
                  context,
                  PlanExerciseOptions(
                    rule: _rule,
                    loadMode: _mode,
                    pairedWithNext: _paired,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
