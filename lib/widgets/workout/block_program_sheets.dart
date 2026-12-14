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
import '../app_button.dart';
import '../motion/app_modals.dart';
import '../motion/collapsible.dart';

/// The program editor's answer.
typedef ProgramEdit = ({BlockProgram program, bool allPlans});

/// Edits [block]'s week-by-week program: each week's focus, working sets,
/// load against the block's start and target RPE, with a one-tap build and
/// deload. One week is open at a time, [openWeek] first (Week 1 without
/// one). Null when dismissed.
Future<ProgramEdit?> showBlockProgramEditor(
  BuildContext context, {
  required TrainingBlock block,
  required int weekCount,
  required BlockProgram initial,
  required String planName,
  int? openWeek,
}) => showAppSheet<ProgramEdit>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _ProgramEditor(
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
  final digits = size == size.roundToDouble()
      ? size.toStringAsFixed(0)
      : size.toStringAsFixed(1);
  return '${value > 0 ? '+' : '−'}$digits%';
}

/// A week's program on one line, for its closed row: `Build · +5% · 4 sets ·
/// RPE 8`, or `As planned` when the week changes nothing.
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
  bool _allPlans = true;

  /// The week whose controls are on screen, by index; null when all are
  /// closed.
  late int? _open = switch (widget.openWeek) {
    final n? when n >= 1 && n <= widget.weekCount => n - 1,
    _ => widget.weekCount > 0 ? 0 : null,
  };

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
      _weeks[i] = week.isDeload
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

  void _toggleOpen(int i) {
    FocusScope.of(context).unfocus();
    setState(() => _open = _open == i ? null : i);
  }

  /// One setting of an open week: [label] on the left, its stepper on the
  /// right. Steppers share one width, so the three line up. [noun] names the
  /// buttons, `Less load` and `More load`.
  Widget _setting({
    required String label,
    required String noun,
    required String value,
    required VoidCallback? onMinus,
    required VoidCallback? onPlus,
  }) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: '$label $value',
      child: Row(
        children: [
          Expanded(
            child: ExcludeSemantics(child: Text(label, style: text.bodyLarge)),
          ),
          IconButton(
            tooltip: 'Less $noun',
            onPressed: onMinus,
            icon: const Icon(LucideIcons.minus, size: 16),
          ),
          ExcludeSemantics(
            child: Container(
              width: 64,
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: controlFillColor(context),
                borderRadius: AppRadius.control,
              ),
              child: Text(
                value,
                style: AppTypography.figures(
                  fontSize: AppFontSize.labelLarge,
                  fontWeight: FontWeight.w700,
                  color: textPrimaryColor(context),
                ),
              ),
            ),
          ),
          IconButton(
            tooltip: 'More $noun',
            onPressed: onPlus,
            icon: const Icon(LucideIcons.plus, size: 16),
          ),
        ],
      ),
    );
  }

  Widget _editor(int i) {
    final week = _weeks[i];
    final load = week.loadPercent;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _focus[i],
                  maxLength: 24,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    hintText: 'Focus',
                    counterText: '',
                    isDense: true,
                  ),
                  onChanged: (value) => setState(
                    () => _weeks[i] = _weeks[i].copyWith(focus: value),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              TextButton(
                onPressed: () => _toggleDeload(i),
                style: TextButton.styleFrom(
                  foregroundColor: accentColor(context),
                  minimumSize: const Size(48, 48),
                ),
                child: Text(week.isDeload ? 'Clear' : 'Deload'),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          _setting(
            label: 'Load',
            noun: 'load',
            value: _signedPercent(load),
            onMinus: load <= -50
                ? null
                : () => setState(
                    () => _weeks[i] = week.copyWith(loadPercent: load - 2.5),
                  ),
            onPlus: load >= 50
                ? null
                : () => setState(
                    () => _weeks[i] = week.copyWith(loadPercent: load + 2.5),
                  ),
          ),
          _setting(
            label: 'Working sets',
            noun: 'working sets',
            value: week.sets == null ? 'Plan' : '${week.sets}',
            onMinus: week.sets == null
                ? null
                : () => setState(
                    () => _weeks[i] = week.copyWith(
                      sets: week.sets! <= 1 ? null : week.sets! - 1,
                    ),
                  ),
            onPlus: (week.sets ?? 0) >= 10
                ? null
                : () => setState(
                    () => _weeks[i] = week.copyWith(sets: (week.sets ?? 2) + 1),
                  ),
          ),
          _setting(
            label: 'Target RPE',
            noun: 'target RPE',
            value: week.rpe == null ? '—' : '${week.rpe}',
            onMinus: week.rpe == null
                ? null
                : () => setState(
                    () => _weeks[i] = week.copyWith(
                      rpe: week.rpe! <= 5 ? null : week.rpe! - 1,
                    ),
                  ),
            onPlus: (week.rpe ?? 0) >= 10
                ? null
                : () => setState(
                    () => _weeks[i] = week.copyWith(rpe: (week.rpe ?? 6) + 1),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _week(int i) {
    final text = Theme.of(context).textTheme;
    final open = _open == i;
    return DecoratedBox(
      key: ValueKey('program-week-${i + 1}'),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: hairlineColor(context))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            button: true,
            expanded: open,
            child: InkWell(
              onTap: () => _toggleOpen(i),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: Row(
                  children: [
                    Text('Week ${i + 1}', style: text.titleMedium),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(
                        programSummary(_weeks[i]),
                        key: ValueKey('program-week-${i + 1}-summary'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.bodyMedium?.copyWith(
                          color: textSecondaryColor(context),
                        ),
                      ),
                    ),
                    AnimatedRotation(
                      turns: open ? 0.5 : 0,
                      duration: AppMotion.of(context, AppMotion.quick),
                      curve: AppMotion.curve,
                      child: Icon(
                        LucideIcons.chevronDown,
                        size: 18,
                        color: textSecondaryColor(context),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Collapsible(open: open, child: _editor(i)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.85,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Program ${widget.block.name}',
                        style: text.titleLarge,
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Each new week starts from the last one with these '
                        'changes. Load is against the block\'s first week; '
                        'logged sets are never changed.',
                        style: text.bodySmall,
                      ),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton.icon(
                          onPressed: _fill,
                          icon: const Icon(LucideIcons.wandSparkles, size: 16),
                          label: const Text('Build, then deload the last week'),
                          style: TextButton.styleFrom(
                            foregroundColor: accentColor(context),
                            minimumSize: const Size(48, 48),
                          ),
                        ),
                      ),
                      for (var i = 0; i < _weeks.length; i++) _week(i),
                    ],
                  ),
                ),
              ),
              // Pinned under the weeks, so saving stays in reach with the
              // keyboard open for a focus.
              DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(
                    top: BorderSide(color: hairlineColor(context)),
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.lg,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _allPlans,
                        onChanged: (value) => setState(() => _allPlans = value),
                        title: const Text('Use for every plan in this split'),
                        subtitle: Text(
                          _allPlans
                              ? 'Each plan still moves through the weeks on '
                                    'its own.'
                              : 'Only ${widget.planName}.',
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: AppSpacing.md),
                        child: AppButton.primary(
                          label: 'Save program',
                          onPressed: () => Navigator.pop(context, (
                            program: BlockProgram(
                              weeks: _weeks,
                              startLoadPercent: widget.initial.startLoadPercent,
                              repeatOf: widget.initial.repeatOf,
                            ),
                            allPlans: _allPlans,
                          )),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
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
}) {
  var name = '${block.name} 2';
  var load = 2.5;
  return showAppDialog<RepeatChoice>(
    context: context,
    builder: (dialog) => StatefulBuilder(
      builder: (dialog, setState) => AlertDialog(
        title: Text('Repeat ${block.name}?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'A new $weekCount-week block with the same program. '
                'Logged workouts stay where they are.',
              ),
              const SizedBox(height: AppSpacing.md),
              TextFormField(
                initialValue: name,
                onChanged: (value) => setState(() => name = value),
                maxLength: 40,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              Row(
                children: [
                  const Expanded(child: Text('Starting load')),
                  IconButton(
                    tooltip: 'Lighter start',
                    onPressed: load <= -20
                        ? null
                        : () => setState(() => load -= 2.5),
                    icon: const Icon(LucideIcons.minus),
                  ),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      '${load >= 0 ? '+' : '−'}${formatAnalyticsNumber(load.abs(), decimals: 1)}%',
                      style: Theme.of(dialog).textTheme.titleMedium,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Heavier start',
                    onPressed: load >= 20
                        ? null
                        : () => setState(() => load += 2.5),
                    icon: const Icon(LucideIcons.plus),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accentFillColor(dialog),
              foregroundColor: onAccentColor(dialog),
            ),
            onPressed: name.trim().isEmpty || name.trim().length > 40
                ? null
                : () => Navigator.pop(dialog, (
                    name: name.trim(),
                    loadPercent: load,
                  )),
            child: const Text('Repeat block'),
          ),
        ],
      ),
    ),
  );
}

