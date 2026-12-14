import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/training_block.dart';
import '../../services/block_program.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';
import '../../theme/semantic_colors.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../sheet_kit.dart';

/// The program editor's answer.
typedef ProgramEdit = ({BlockProgram program, bool allPlans});

/// Edits [block]'s week-by-week program: each week's focus, working sets,
/// load against the block's start and target RPE, with a one-tap build and
/// deload. A row of week tiles draws the block's shape and picks the week
/// being edited, [openWeek] first (Week 1 without one). Null when
/// dismissed.
Future<ProgramEdit?> showBlockProgramEditor(
  BuildContext context, {
  required TrainingBlock block,
  required int weekCount,
  required BlockProgram initial,
  required String planName,
  int? openWeek,
}) => showFormSheet<ProgramEdit>(
  context,
  (_) => _ProgramEditor(
    block: block,
    weekCount: weekCount,
    initial: initial,
    planName: planName,
    openWeek: openWeek,
  ),
);

/// `+5%`, `−2.5%`, or `±0%` for no change.
String _signedPercent(double value) {
  if (value == 0) return '±0%';
  final size = value.abs();
  final digits =
      size == size.roundToDouble()
          ? size.toStringAsFixed(0)
          : size.toStringAsFixed(1);
  return '${value > 0 ? '+' : '−'}$digits%';
}

/// A week's program on one line: `Build · +5% · 4 sets · RPE 8`, or
/// `As planned` when the week changes nothing.
String programSummary(WeekProgram week) {
  final focus = week.focus?.trim() ?? '';
  final parts = [
    if (focus.isNotEmpty) focus,
    if (week.loadPercent != 0) _signedPercent(week.loadPercent),
    if (week.sets case final sets?) '$sets ${sets == 1 ? 'set' : 'sets'}',
    if (week.rpe case final rpe?) 'RPE $rpe',
  ];
  return parts.isEmpty ? 'As planned' : parts.join(' · ');
}

class _ProgramEditor extends StatefulWidget {
  final TrainingBlock block;
  final int weekCount;
  final BlockProgram initial;
  final String planName;
  final int? openWeek;

  const _ProgramEditor({
    required this.block,
    required this.weekCount,
    required this.initial,
    required this.planName,
    this.openWeek,
  });

  @override
  State<_ProgramEditor> createState() => _ProgramEditorState();
}

/// A column of the program table.
enum _Column {
  focus('Focus'),
  load('Load'),
  sets('Sets'),
  rpe('RPE');

  final String label;
  const _Column(this.label);
}

/// The week a deload makes: two sets, ten percent lighter, easy.
const _deload = WeekProgram(focus: 'Deload', sets: 2, loadPercent: -10, rpe: 6);

class _ProgramEditorState extends State<_ProgramEditor> {
  late List<WeekProgram> _weeks = [
    for (var n = 1; n <= widget.weekCount; n++)
      widget.initial.week(n) ?? const WeekProgram(),
  ];
  bool _allPlans = true;

  /// The figure the dock is tuning; null while the dock is closed.
  ({int week, _Column column})? _cell;
  late final TextEditingController _focus = TextEditingController();
  int _nudges = 0;
  bool _nudgeUp = true;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// The week the workout is on, marked in the table.
  int? get _current => switch (widget.openWeek) {
    final n? when n >= 1 && n <= widget.weekCount => n - 1,
    _ => null,
  };

  void _fill() {
    final made = BlockProgram.buildAndDeload(widget.weekCount);
    setState(() {
      _weeks = [...made.weeks];
      if (_cell case final cell?) _focus.text = _weeks[cell.week].focus ?? '';
    });
  }

  void _choose(int week, _Column column) {
    final same = _cell?.week == week && _cell?.column == column;
    if (!same && column == _Column.focus) {
      _focus.text = _weeks[week].focus ?? '';
    }
    if (!same || column != _Column.focus) FocusScope.of(context).unfocus();
    setState(() {
      _cell = same ? null : (week: week, column: column);
      _nudges = 0;
    });
  }

  void _close() {
    FocusScope.of(context).unfocus();
    setState(() => _cell = null);
  }

  /// Changes the week being tuned; [up] says which way a step went.
  void _edit(WeekProgram Function(WeekProgram week) change, {bool? up}) {
    final cell = _cell;
    if (cell == null) return;
    setState(() {
      _weeks[cell.week] = change(_weeks[cell.week]);
      if (up != null) {
        _nudges++;
        _nudgeUp = up;
      }
    });
  }

  /// A focus key: Deload sets the whole week; pressed again it clears it.
  void _setFocus(String focus) {
    final cell = _cell!;
    final week = _weeks[cell.week];
    final WeekProgram next;
    if (focus == 'Deload') {
      next = week.isDeload ? const WeekProgram() : _deload;
    } else {
      next = week.copyWith(focus: week.focus == focus ? null : focus);
    }
    setState(() => _weeks[cell.week] = next);
    _focus.text = next.focus ?? '';
  }

  String _load(double value) => value == 0 ? '0%' : _signedPercent(value);

  Widget _dock() {
    final cell = _cell!;
    final week = _weeks[cell.week];
    final subject = 'Week ${cell.week + 1}';
    switch (cell.column) {
      case _Column.focus:
        final focus = week.focus?.trim() ?? '';
        DockKey preset(String name) => DockKey(
          name,
          tone:
              focus.toLowerCase() == name.toLowerCase()
                  ? DockKeyTone.chosen
                  : DockKeyTone.plain,
          onPressed: () => _setFocus(name),
        );
        return FigureDock(
          subject: subject,
          field: 'Focus',
          onDone: _close,
          editor: TextField(
            key: const ValueKey('program-focus-field'),
            controller: _focus,
            maxLength: 24,
            textCapitalization: TextCapitalization.sentences,
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              fontSize: AppFontSize.displaySmall,
              fontWeight: FontWeight.w700,
              color: textPrimaryColor(context),
            ),
            decoration: const InputDecoration(
              hintText: 'Name this week',
              counterText: '',
              filled: false,
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: AppSpacing.xs),
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
            ),
            onChanged: (value) {
              final i = cell.week;
              setState(() => _weeks[i] = _weeks[i].copyWith(focus: value));
            },
          ),
          keys: [preset('Build'), preset('Peak'), preset('Deload')],
        );
      case _Column.load:
        final load = week.loadPercent;
        return FigureDock(
          subject: subject,
          field: 'Load',
          value: _load(load),
          nudges: _nudges,
          nudgeUp: _nudgeUp,
          onDone: _close,
          keys: [
            DockKey(
              '−2.5%',
              semanticLabel: 'Less load',
              tone: DockKeyTone.step,
              onPressed:
                  load <= -50
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(loadPercent: load - 2.5),
                        up: false,
                      ),
            ),
            DockKey(
              '+2.5%',
              semanticLabel: 'More load',
              tone: DockKeyTone.step,
              onPressed:
                  load >= 50
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(loadPercent: load + 2.5),
                        up: true,
                      ),
            ),
            DockKey(
              '0%',
              semanticLabel: 'No load change',
              onPressed:
                  load == 0
                      ? null
                      : () => _edit((w) => w.copyWith(loadPercent: 0)),
            ),
          ],
        );
      case _Column.sets:
        final sets = week.sets;
        return FigureDock(
          subject: subject,
          field: 'Working sets',
          value: sets == null ? 'As planned' : '$sets',
          nudges: _nudges,
          nudgeUp: _nudgeUp,
          onDone: _close,
          keys: [
            DockKey(
              '−1',
              semanticLabel: 'Fewer sets',
              tone: DockKeyTone.step,
              onPressed:
                  sets == null
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(sets: sets <= 1 ? null : sets - 1),
                        up: false,
                      ),
            ),
            DockKey(
              '+1',
              semanticLabel: 'More sets',
              tone: DockKeyTone.step,
              onPressed:
                  (sets ?? 0) >= 10
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(sets: (sets ?? 2) + 1),
                        up: true,
                      ),
            ),
            DockKey(
              'As planned',
              tone: sets == null ? DockKeyTone.chosen : DockKeyTone.plain,
              onPressed:
                  sets == null
                      ? null
                      : () => _edit((w) => w.copyWith(sets: null)),
            ),
          ],
        );
      case _Column.rpe:
        final rpe = week.rpe;
        return FigureDock(
          subject: subject,
          field: 'Target RPE',
          value: rpe == null ? 'None' : '@$rpe',
          nudges: _nudges,
          nudgeUp: _nudgeUp,
          onDone: _close,
          keys: [
            DockKey(
              '−1',
              semanticLabel: 'Easier',
              tone: DockKeyTone.step,
              onPressed:
                  rpe == null
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(rpe: rpe <= 5 ? null : rpe - 1),
                        up: false,
                      ),
            ),
            DockKey(
              '+1',
              semanticLabel: 'Harder',
              tone: DockKeyTone.step,
              onPressed:
                  (rpe ?? 0) >= 10
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(rpe: (rpe ?? 6) + 1),
                        up: true,
                      ),
            ),
            DockKey(
              'None',
              tone: rpe == null ? DockKeyTone.chosen : DockKeyTone.plain,
              onPressed:
                  rpe == null
                      ? null
                      : () => _edit((w) => w.copyWith(rpe: null)),
            ),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // Back closes the dock first, as it closes the workout's keypad.
      canPop: _cell == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: SheetFrame(
        header: SheetHeader(
          title: '${widget.block.name} program',
          trailing: TextButton(
            onPressed: _fill,
            style: TextButton.styleFrom(
              foregroundColor: accentColor(context),
              minimumSize: const Size(48, 48),
            ),
            child: const Text('Auto-fill'),
          ),
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ProgramTable(
              weeks: _weeks,
              current: _current,
              chosen: _cell,
              onChoose: _choose,
            ),
            const SizedBox(height: AppSpacing.lg),
            SettingSwitch(
              label: 'All plans in this split',
              value: _allPlans,
              onChanged: (value) => setState(() => _allPlans = value),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
        ),
        dock: _cell == null ? null : _dock(),
        actions: SheetActions(
          secondary: OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          primary: ElevatedButton(
            onPressed:
                () => Navigator.pop(context, (
                  program: BlockProgram(
                    weeks: _weeks,
                    startLoadPercent: widget.initial.startLoadPercent,
                    repeatOf: widget.initial.repeatOf,
                  ),
                  allPlans: _allPlans,
                )),
            child: const Text('Save'),
          ),
        ),
      ),
    );
  }
}

/// The block as a table, read like the workout's sets: a row per week, its
/// figures bare under quiet column heads, RPE in its effort colour so the
/// climb and the deload show down the column. A figure tapped lifts into the
/// accent wash and the dock below tunes it.
class _ProgramTable extends StatelessWidget {
  final List<WeekProgram> weeks;
  final int? current;
  final ({int week, _Column column})? chosen;
  final void Function(int week, _Column column) onChoose;

  const _ProgramTable({
    required this.weeks,
    required this.current,
    required this.chosen,
    required this.onChoose,
  });

  static const _flex = {
    null: 2,
    _Column.focus: 5,
    _Column.load: 4,
    _Column.sets: 3,
    _Column.rpe: 3,
  };

  Widget _row(List<Widget> cells) => Row(
    children: [
      for (final (i, cell) in cells.indexed)
        Expanded(
          flex: _flex[i == 0 ? null : _Column.values[i - 1]]!,
          child: cell,
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final quiet = textSecondaryColor(context);
    final head = text.titleSmall!.copyWith(color: quiet);
    final figure = AppTypography.figures(
      fontSize: AppFontSize.headlineSmall,
      fontWeight: FontWeight.w700,
      color: textPrimaryColor(context),
    );
    final dash = figure.copyWith(fontWeight: FontWeight.w500, color: quiet);
    Widget fit(String value, TextStyle style) => FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(value, maxLines: 1, style: style),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.xs),
            child: _row([
              Text('Week', style: head),
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: FigureCell.inset,
                ),
                child: Text('Focus', style: head),
              ),
              for (final column in [_Column.load, _Column.sets, _Column.rpe])
                Text(column.label, textAlign: TextAlign.center, style: head),
            ]),
          ),
        ),
        for (final (i, week) in weeks.indexed)
          Padding(
            key: ValueKey('program-week-${i + 1}'),
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
            child: _row([
              Semantics(
                label: 'Week ${i + 1}${i == current ? ', this week' : ''}',
                child: ExcludeSemantics(
                  child: Text(
                    '${i + 1}',
                    style: AppTypography.figures(
                      fontSize: AppFontSize.headlineSmall,
                      // The week the workout is on reads like the next set.
                      fontWeight:
                          i == current ? FontWeight.w700 : FontWeight.w400,
                      color: i == current ? accentColor(context) : quiet,
                    ),
                  ),
                ),
              ),
              for (final column in _Column.values)
                _cell(context, i, week, column, figure, dash, fit),
            ]),
          ),
      ],
    );
  }

  Widget _cell(
    BuildContext context,
    int i,
    WeekProgram week,
    _Column column,
    TextStyle figure,
    TextStyle dash,
    Widget Function(String, TextStyle) fit,
  ) {
    final focus = week.focus?.trim() ?? '';
    final (String shown, Widget child) = switch (column) {
      _Column.focus => (
        focus.isEmpty ? 'none' : focus,
        Text(
          focus.isEmpty ? '—' : focus,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style:
              focus.isEmpty
                  ? dash
                  : Theme.of(context).textTheme.bodyLarge!.copyWith(
                    fontWeight: FontWeight.w600,
                    color: textPrimaryColor(context),
                  ),
        ),
      ),
      _Column.load => (
        week.loadPercent == 0 ? 'no change' : _signedPercent(week.loadPercent),
        fit(
          week.loadPercent == 0 ? '0%' : _signedPercent(week.loadPercent),
          week.loadPercent == 0 ? dash : figure,
        ),
      ),
      _Column.sets => (
        week.sets == null ? 'as planned' : '${week.sets}',
        fit(
          week.sets == null ? '—' : '${week.sets}',
          week.sets == null ? dash : figure,
        ),
      ),
      _Column.rpe => (
        week.rpe == null ? 'none' : '${week.rpe}',
        fit(
          week.rpe == null ? '—' : '@${week.rpe}',
          week.rpe == null
              ? dash
              : figure.copyWith(color: rpeColor(week.rpe!, context)),
        ),
      ),
    };
    return FigureCell(
      key: ValueKey('program-week-${i + 1}-${column.name}'),
      selected: chosen?.week == i && chosen?.column == column,
      alignment:
          column == _Column.focus
              ? AlignmentDirectional.centerStart
              : Alignment.center,
      semanticLabel: 'Week ${i + 1} ${column.label}, $shown',
      onTap: () => onChoose(i, column),
      child: child,
    );
  }
}

/// Repeat block's answer.
typedef RepeatChoice = ({String name, double loadPercent});

/// Asks how to repeat [block]: the new block's name and how much heavier it
/// starts.
Future<RepeatChoice?> showRepeatBlockDialog(
  BuildContext context, {
  required TrainingBlock block,
  required int weekCount,
}) => showFormSheet<RepeatChoice>(
  context,
  (_) => _RepeatSheet(block: block, weekCount: weekCount),
);

class _RepeatSheet extends StatefulWidget {
  final TrainingBlock block;
  final int weekCount;

  const _RepeatSheet({required this.block, required this.weekCount});

  @override
  State<_RepeatSheet> createState() => _RepeatSheetState();
}

class _RepeatSheetState extends State<_RepeatSheet> {
  late final TextEditingController _name = TextEditingController(
    text: '${widget.block.name} 2',
  );
  double _load = 2.5;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  bool get _valid {
    final name = _name.text.trim();
    return name.isNotEmpty && name.length <= 40;
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final stepStyle = stepperKeyStyle(context);
    final weeks = widget.weekCount;
    return SheetFrame(
      header: SheetHeader(
        title: 'Repeat ${widget.block.name}',
        description: '$weeks ${weeks == 1 ? 'week' : 'weeks'}, same program.',
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextFormField(
            controller: _name,
            onChanged: (_) => setState(() {}),
            maxLength: 40,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Block name',
              counterText: '',
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          DecoratedBox(
            decoration: BoxDecoration(
              color: controlFillColor(context),
              borderRadius: AppRadius.card,
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Row(
                children: [
                  IconButton(
                    tooltip: 'Lighter start',
                    style: stepStyle,
                    onPressed:
                        _load <= -20
                            ? null
                            : () => setState(() => _load -= 2.5),
                    icon: const Icon(LucideIcons.minus, size: 20),
                  ),
                  Expanded(
                    child: Semantics(
                      liveRegion: true,
                      label: 'Starting load ${_percent()}',
                      child: ExcludeSemantics(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Starting load',
                              style: textTheme.labelMedium?.copyWith(
                                color: textSecondaryColor(context),
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              _percent(),
                              maxLines: 1,
                              style: AppTypography.headlineFigures(
                                fontSize: AppFontSize.displayLarge,
                                fontWeight: FontWeight.w800,
                                letterSpacing: -0.5,
                                color: textPrimaryColor(context),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Heavier start',
                    style: stepStyle,
                    onPressed:
                        _load >= 20 ? null : () => setState(() => _load += 2.5),
                    icon: const Icon(LucideIcons.plus, size: 20),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
      actions: SheetActions(
        secondary: OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        primary: ElevatedButton(
          onPressed:
              _valid
                  ? () => Navigator.pop(context, (
                    name: _name.text.trim(),
                    loadPercent: _load,
                  ))
                  : null,
          child: const Text('Repeat'),
        ),
      ),
    );
  }

  String _percent() =>
      '${_load >= 0 ? '+' : '−'}${formatAnalyticsNumber(_load.abs(), decimals: 1)}%';
}
