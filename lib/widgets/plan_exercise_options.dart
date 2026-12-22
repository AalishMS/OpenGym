import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../services/load_mode.dart';
import '../services/load_progression.dart';
import '../theme/app_theme.dart';
import '../theme/app_typography.dart';
import '../theme/radii.dart';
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

/// A figure of a progression rule, tuned in the dock.
enum _Figure { repsMin, repsMax, total, backoff, step }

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

  /// The figure the dock is tuning; null while the dock is closed.
  _Figure? _figure;
  int _nudges = 0;
  bool _nudgeUp = true;

  /// The step in the lifter's unit, so pounds step in whole pounds.
  double get _shownIncrement => roundShownWeight(
    kilogramsToUnit(_rule.incrementKg, widget.unit),
    widget.unit,
  );

  double get _stepSize => isPounds(widget.unit) ? 2.5 : 1.25;

  static const double _maxStep = 50;

  int get _repsMin => _rule.repsMin ?? 8;
  int get _repsMax => _rule.repsMax ?? 12;
  int get _total => _rule.targetTotal ?? 24;

  /// The figures [model] is tuned by; none for a timed exercise, which adds
  /// time a step.
  List<_Figure> _figuresFor(ProgressionModel model) {
    if (widget.timed) return const [];
    return switch (model) {
      ProgressionModel.manual => const [],
      ProgressionModel.doubleProgression => const [
        _Figure.repsMin,
        _Figure.repsMax,
        _Figure.step,
      ],
      ProgressionModel.linear => const [_Figure.step],
      ProgressionModel.totalReps => const [_Figure.total, _Figure.step],
      ProgressionModel.topSet => const [_Figure.backoff, _Figure.step],
    };
  }

  /// A figure's name: assisted lifts take help away rather than add load.
  String _label(_Figure figure) => switch (figure) {
    _Figure.repsMin => 'Min reps',
    _Figure.repsMax => 'Max reps',
    _Figure.total => 'Total reps',
    _Figure.backoff => 'Back-off',
    _Figure.step => 'Step',
  };

  String _shown(_Figure figure) => switch (figure) {
    _Figure.repsMin => '$_repsMin',
    _Figure.repsMax => '$_repsMax',
    _Figure.total => '$_total',
    _Figure.backoff => '${_rule.backoffPercent}%',
    _Figure.step =>
      '${formatShownWeight(_shownIncrement, widget.unit)} '
          '${weightUnitLabel(widget.unit)}',
  };

  void _setModel(ProgressionModel model) {
    if (model == _rule.model) return;
    setState(() {
      _rule = _rule.copyWith(model: model);
      if (!_figuresFor(model).contains(_figure)) _figure = null;
    });
  }

  void _choose(_Figure figure) => setState(() {
    _figure = _figure == figure ? null : figure;
    _nudges = 0;
  });

  void _close() => setState(() => _figure = null);

  void _nudge(ProgressionRule next, {required bool up}) => setState(() {
    _rule = next;
    _nudges++;
    _nudgeUp = up;
  });

  void _step(int direction) {
    final next = (_shownIncrement + direction * _stepSize).clamp(
      _stepSize,
      _maxStep,
    );
    _nudge(
      _rule.copyWith(incrementKg: unitToKilograms(next, widget.unit)),
      up: direction > 0,
    );
  }

  /// A pair of keys stepping an integer figure by one within [low]..[high].
  List<DockKey> _intKeys({
    required int value,
    required int low,
    required int high,
    required String noun,
    required ProgressionRule Function(int value) change,
    String suffix = '',
  }) => [
    DockKey(
      '−1$suffix',
      semanticLabel: 'Less $noun',
      tone: DockKeyTone.step,
      onPressed:
          value <= low ? null : () => _nudge(change(value - 1), up: false),
    ),
    DockKey(
      '+1$suffix',
      semanticLabel: 'More $noun',
      tone: DockKeyTone.step,
      onPressed:
          value >= high ? null : () => _nudge(change(value + 1), up: true),
    ),
  ];

  Widget _dock(_Figure figure) {
    final step =
        '${formatShownWeight(_stepSize, widget.unit)} '
        '${weightUnitLabel(widget.unit)}';
    final keys = switch (figure) {
      _Figure.repsMin => _intKeys(
        value: _repsMin,
        low: 1,
        high: _repsMax - 1,
        noun: 'minimum reps',
        change: (v) => _rule.copyWith(repsMin: v),
      ),
      _Figure.repsMax => _intKeys(
        value: _repsMax,
        low: _repsMin + 1,
        high: 999,
        noun: 'maximum reps',
        change: (v) => _rule.copyWith(repsMax: v),
      ),
      _Figure.total => _intKeys(
        value: _total,
        low: 1,
        high: 999,
        noun: 'total reps',
        change: (v) => _rule.copyWith(targetTotal: v),
      ),
      _Figure.backoff => _intKeys(
        value: _rule.backoffPercent,
        low: 0,
        high: 50,
        noun: 'back-off',
        suffix: '%',
        change: (v) => _rule.copyWith(backoffPercent: v),
      ),
      _Figure.step => [
        DockKey(
          '−$step',
          semanticLabel: 'Smaller step',
          tone: DockKeyTone.step,
          onPressed: _shownIncrement <= _stepSize ? null : () => _step(-1),
        ),
        DockKey(
          '+$step',
          semanticLabel: 'Bigger step',
          tone: DockKeyTone.step,
          onPressed: _shownIncrement >= _maxStep ? null : () => _step(1),
        ),
      ],
    };
    return FigureDock(
      subject: _rule.model.label,
      field: _label(figure),
      value: _shown(figure),
      nudges: _nudges,
      nudgeUp: _nudgeUp,
      onDone: _close,
      keys: keys,
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final quiet = text.bodySmall!.copyWith(color: textSecondaryColor(context));
    final figures = _figuresFor(_rule.model);
    final caption = switch (_mode) {
      LoadMode.weight => null,
      LoadMode.added => '0 is bodyweight',
      LoadMode.assisted => 'Enter the assistance',
    };
    final showPair = widget.canPair || _paired;
    final rule = Divider(
      height: AppSpacing.xxl,
      thickness: 1,
      color: hairlineColor(context),
    );
    return PopScope(
      // Back closes the dock first, as it closes the workout's keypad.
      canPop: _figure == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: SheetFrame(
        header: SheetHeader(title: widget.exerciseName),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ModelRow(model: _rule.model, onSelected: _setModel),
            // The menu says what each model does; a timed exercise only
            // notes that it progresses in time.
            if (widget.timed && _rule.model != ProgressionModel.manual)
              Text('Adds 5 s instead of load', style: quiet),
            if (figures.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              _FigureTable(
                figures: [
                  for (final figure in figures)
                    (
                      key: ValueKey('exercise-option-${figure.name}'),
                      label: _label(figure),
                      value: _shown(figure),
                      selected: _figure == figure,
                      onTap: () => _choose(figure),
                    ),
                ],
              ),
            ],
            if (!widget.timed) ...[
              rule,
              Text(
                'Load type',
                style: text.bodyLarge?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: textPrimaryColor(context),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Semantics(
                label: 'Load type',
                child: SegmentTrack<LoadMode>(
                  values: LoadMode.values,
                  selected: _mode,
                  labelFor: (mode) => mode.label,
                  onSelected: (mode) => setState(() => _mode = mode),
                  keyPrefix: 'load-type',
                ),
              ),
              if (caption != null) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(caption, style: quiet),
              ],
            ],
            if (showPair) ...[
              rule,
              SettingSwitch(
                label: 'Superset with next',
                value: _paired,
                onChanged: (value) => setState(() => _paired = value),
              ),
            ],
          ],
        ),
        dock: _figure == null ? null : _dock(_figure!),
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
      ),
    );
  }
}

/// `Progression` and the chosen model as an accent dropdown, the way Stats
/// picks its measure: the menu lists every model, the chosen one checked.
class _ModelRow extends StatelessWidget {
  final ProgressionModel model;
  final ValueChanged<ProgressionModel> onSelected;

  const _ModelRow({required this.model, required this.onSelected});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final accent = accentColor(context);
    return Row(
      children: [
        // The dropdown says it, as `Progression, Double progression`.
        ExcludeSemantics(
          child: Text(
            'Progression',
            style: text.bodyLarge?.copyWith(
              fontWeight: FontWeight.w600,
              color: textPrimaryColor(context),
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Align(
            alignment: AlignmentDirectional.centerEnd,
            child: MergeSemantics(
              child: Semantics(
                label: 'Progression',
                button: true,
                child: PopupMenuButton<ProgressionModel>(
                  key: const ValueKey('progression-model'),
                  tooltip: '',
                  // Under the dropdown, and the chosen model marked by its
                  // check rather than a highlight.
                  position: PopupMenuPosition.under,
                  onSelected: onSelected,
                  borderRadius: AppRadius.button,
                  itemBuilder:
                      (context) => [
                        for (final option in ProgressionModel.values)
                          PopupMenuItem(
                            value: option,
                            child: _ModelMenuItem(
                              model: option,
                              selected: option == model,
                            ),
                          ),
                      ],
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(
                        start: AppSpacing.sm,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              model.label,
                              // Large text wraps the name rather than cut it.
                              maxLines: 2,
                              textAlign: TextAlign.end,
                              style: text.bodyLarge?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: accent,
                              ),
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Icon(
                            LucideIcons.chevronDown,
                            size: 16,
                            color: accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A model in the menu: its name, what it does, and a check when chosen.
class _ModelMenuItem extends StatelessWidget {
  final ProgressionModel model;
  final bool selected;

  const _ModelMenuItem({required this.model, required this.selected});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      selected: selected,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    model.label,
                    style: text.bodyLarge?.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                      color: textPrimaryColor(context),
                    ),
                  ),
                  Text(
                    model.description,
                    style: text.bodySmall?.copyWith(
                      color: textSecondaryColor(context),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            SizedBox.square(
              dimension: 20,
              child:
                  selected
                      ? Icon(
                        LucideIcons.check,
                        size: 20,
                        color: accentColor(context),
                      )
                      : null,
            ),
          ],
        ),
      ),
    );
  }
}

typedef _FigureEntry =
    ({Key key, String label, String value, bool selected, VoidCallback onTap});

/// The rule's figures as a short table, read like the block program: quiet
/// heads over bare figures, three to a row so a column keeps its place when
/// the model changes. A figure tapped lifts into the accent wash and the dock
/// tunes it.
class _FigureTable extends StatelessWidget {
  final List<_FigureEntry> figures;

  const _FigureTable({required this.figures});

  static const int _slots = 3;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final head = text.titleSmall!.copyWith(color: textSecondaryColor(context));
    final figure = AppTypography.figures(
      fontSize: AppFontSize.headlineSmall,
      fontWeight: FontWeight.w700,
      color: textPrimaryColor(context),
    );
    Widget row(Widget Function(_FigureEntry entry) cell) => Row(
      children: [
        for (var i = 0; i < _slots; i++)
          Expanded(
            child: i < figures.length ? cell(figures[i]) : const SizedBox(),
          ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: row(
              (entry) => Text(
                entry.label,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: head,
              ),
            ),
          ),
        ),
        row(
          (entry) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xxs),
            child: FigureCell(
              key: entry.key,
              selected: entry.selected,
              semanticLabel: '${entry.label}, ${entry.value}',
              onTap: entry.onTap,
              // Shrinks rather than wraps when large text outgrows a column.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  entry.value,
                  maxLines: 1,
                  // The chosen figure turns accent on its wash, as the set
                  // table's does.
                  style:
                      entry.selected
                          ? figure.copyWith(color: accentOnMutedColor(context))
                          : figure,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
