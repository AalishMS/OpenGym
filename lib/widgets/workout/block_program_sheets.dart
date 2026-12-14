import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/training_block.dart';
import '../../services/block_program.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../motion/state_switcher.dart';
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

class _ProgramEditorState extends State<_ProgramEditor> {
  late List<WeekProgram> _weeks = [
    for (var n = 1; n <= widget.weekCount; n++)
      widget.initial.week(n) ?? const WeekProgram(),
  ];
  late final List<TextEditingController> _focus = [
    for (final w in _weeks) TextEditingController(text: w.focus ?? ''),
  ];
  late final List<GlobalKey> _tileKeys = [for (final _ in _weeks) GlobalKey()];
  bool _allPlans = true;

  /// The week being edited, by index.
  late int _open = switch (widget.openWeek) {
    final n? when n >= 1 && n <= widget.weekCount => n - 1,
    _ => 0,
  };

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _reveal(animate: false),
    );
  }

  @override
  void dispose() {
    for (final c in _focus) {
      c.dispose();
    }
    super.dispose();
  }

  void _fill() {
    final made = BlockProgram.buildAndDeload(widget.weekCount);
    setState(() {
      _weeks = [...made.weeks];
      for (var i = 0; i < _weeks.length; i++) {
        _focus[i].text = _weeks[i].focus ?? '';
      }
    });
  }

  void _toggleDeload(int i) {
    final week = _weeks[i];
    setState(() {
      _weeks[i] =
          week.isDeload
              ? const WeekProgram()
              : const WeekProgram(
                focus: 'Deload',
                sets: 2,
                loadPercent: -10,
                rpe: 6,
              );
      _focus[i].text = _weeks[i].focus ?? '';
    });
  }

  void _select(int i) {
    if (i == _open) return;
    FocusScope.of(context).unfocus();
    setState(() => _open = i);
    _reveal(animate: true);
  }

  /// A long block scrolls its tiles; keep the chosen one in view.
  void _reveal({required bool animate}) {
    final tile = _tileKeys[_open].currentContext;
    if (tile == null || !mounted) return;
    Scrollable.ensureVisible(
      tile,
      alignment: .5,
      duration:
          animate ? AppMotion.of(context, AppMotion.standard) : Duration.zero,
      curve: AppMotion.curve,
    );
  }

  void _edit(WeekProgram Function(WeekProgram week) change) =>
      setState(() => _weeks[_open] = change(_weeks[_open]));

  Widget _picker() {
    final loads = [for (final w in _weeks) w.loadPercent];
    final low = loads.reduce((a, b) => a < b ? a : b);
    final high = loads.reduce((a, b) => a > b ? a : b);
    return LayoutBuilder(
      builder: (context, box) {
        // Equal tiles that fill the row, or a scrolling row once they would
        // fall under a comfortable tap width.
        final width = box.maxWidth / _weeks.length;
        final scrolls = width < _WeekTile.minWidth;
        final tiles = [
          for (var i = 0; i < _weeks.length; i++)
            SizedBox(
              width: scrolls ? _WeekTile.minWidth : width,
              child: _WeekTile(
                key: ValueKey('program-week-${i + 1}'),
                anchor: _tileKeys[i],
                number: i + 1,
                week: _weeks[i],
                share: high == low ? .5 : (loads[i] - low) / (high - low),
                selected: i == _open,
                onTap: () => _select(i),
              ),
            ),
        ];
        return scrolls
            ? SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(children: tiles),
            )
            : Row(children: tiles);
      },
    );
  }

  Widget _editor() {
    final week = _weeks[_open];
    final load = week.loadPercent;
    final sets = week.sets;
    final rpe = week.rpe;
    return Column(
      key: ValueKey('program-editor-${_open + 1}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _focus[_open],
          maxLength: 24,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(
            labelText: 'Focus',
            counterText: '',
          ),
          onChanged: (value) {
            final i = _open;
            setState(() => _weeks[i] = _weeks[i].copyWith(focus: value));
          },
        ),
        const SizedBox(height: AppSpacing.md),
        SettingGroup(
          children: [
            SettingSwitch(
              label: 'Deload week',
              value: week.isDeload,
              onChanged: (_) => _toggleDeload(_open),
            ),
            SettingStepper(
              label: 'Load',
              noun: 'load',
              value: load == 0 ? '0%' : _signedPercent(load),
              quiet: load == 0,
              onMinus:
                  load <= -50
                      ? null
                      : () => _edit((w) => w.copyWith(loadPercent: load - 2.5)),
              onPlus:
                  load >= 50
                      ? null
                      : () => _edit((w) => w.copyWith(loadPercent: load + 2.5)),
            ),
            SettingStepper(
              label: 'Sets',
              noun: 'sets',
              value: sets == null ? 'Plan' : '$sets',
              quiet: sets == null,
              onMinus:
                  sets == null
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(sets: sets <= 1 ? null : sets - 1),
                      ),
              onPlus:
                  (sets ?? 0) >= 10
                      ? null
                      : () => _edit((w) => w.copyWith(sets: (sets ?? 2) + 1)),
            ),
            SettingStepper(
              label: 'RPE',
              noun: 'RPE',
              value: rpe == null ? '—' : '$rpe',
              quiet: rpe == null,
              onMinus:
                  rpe == null
                      ? null
                      : () => _edit(
                        (w) => w.copyWith(rpe: rpe <= 5 ? null : rpe - 1),
                      ),
              onPlus:
                  (rpe ?? 0) >= 10
                      ? null
                      : () => _edit((w) => w.copyWith(rpe: (rpe ?? 6) + 1)),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return SheetFrame(
      header: SheetHeader(
        title: '${widget.block.name} program',
        trailing: TextButton.icon(
          onPressed: _fill,
          icon: const Icon(LucideIcons.wandSparkles, size: 16),
          label: const Text('Auto-fill'),
          style: TextButton.styleFrom(
            foregroundColor: accentColor(context),
            minimumSize: const Size(48, 48),
          ),
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _picker(),
          const SizedBox(height: AppSpacing.lg),
          StateSwitcher(animateSize: true, child: _editor()),
          const SizedBox(height: AppSpacing.lg),
          SettingGroup(
            children: [
              SettingSwitch(
                label: 'All plans in this split',
                value: _allPlans,
                onChanged: (value) => setState(() => _allPlans = value),
              ),
            ],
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
    );
  }
}

/// One week in the picker: a bar as tall as the week's load sits among the
/// block's, with its number beneath.
class _WeekTile extends StatelessWidget {
  static const double minWidth = 44;
  static const double _minBar = 12;
  static const double _maxBar = 44;

  final GlobalKey anchor;
  final int number;
  final WeekProgram week;

  /// 0 for the block's lightest week, 1 for its heaviest.
  final double share;
  final bool selected;
  final VoidCallback onTap;

  const _WeekTile({
    super.key,
    required this.anchor,
    required this.number,
    required this.week,
    required this.share,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // The deload reads from the bar's height; a second colour made it look
    // like the week to watch.
    final Color bar =
        selected ? accentFillColor(context) : accentMutedColor(context);
    return Semantics(
      button: true,
      selected: selected,
      label: _label(),
      child: ExcludeSemantics(
        child: InkWell(
          key: anchor,
          onTap: onTap,
          borderRadius: AppRadius.control,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: _maxBar,
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: AnimatedContainer(
                      duration: AppMotion.of(context, AppMotion.standard),
                      curve: AppMotion.curve,
                      width: 24,
                      height: _minBar + (_maxBar - _minBar) * share,
                      decoration: BoxDecoration(
                        color: bar,
                        borderRadius: AppRadius.micro,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '$number',
                  style: AppTypography.figures(
                    fontSize: AppFontSize.labelLarge,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    color:
                        selected
                            ? accentColor(context)
                            : textSecondaryColor(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// `Week 3, Build, +5% load, RPE 9`.
  String _label() {
    final focus = week.focus?.trim() ?? '';
    final sets = week.sets;
    return [
      'Week $number',
      if (focus.isNotEmpty) focus,
      if (week.loadPercent != 0) '${_signedPercent(week.loadPercent)} load',
      if (sets != null) '$sets ${sets == 1 ? 'set' : 'sets'}',
      if (week.rpe case final rpe?) 'RPE $rpe',
    ].join(', ');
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
