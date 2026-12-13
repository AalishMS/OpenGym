import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/training_block.dart';
import '../../services/block_program.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../app_button.dart';
import '../motion/app_modals.dart';

/// The program editor's answer.
typedef ProgramEdit = ({BlockProgram program, bool allPlans});

/// Edits [block]'s week-by-week program: each week's focus, working sets,
/// load against the block's start and target RPE, with a one-tap build and
/// deload. Null when dismissed.
Future<ProgramEdit?> showBlockProgramEditor(
  BuildContext context, {
  required TrainingBlock block,
  required int weekCount,
  required BlockProgram initial,
  required String planName,
}) => showAppSheet<ProgramEdit>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder:
      (_) => _ProgramEditor(
        block: block,
        weekCount: weekCount,
        initial: initial,
        planName: planName,
      ),
);

class _ProgramEditor extends StatefulWidget {
  final TrainingBlock block;
  final int weekCount;
  final BlockProgram initial;
  final String planName;

  const _ProgramEditor({
    required this.block,
    required this.weekCount,
    required this.initial,
    required this.planName,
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

  Widget _stepper({
    required String label,
    required String value,
    required VoidCallback? onMinus,
    required VoidCallback? onPlus,
  }) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: '$label $value',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Less $label',
            onPressed: onMinus,
            icon: const Icon(LucideIcons.minus, size: 16),
          ),
          ExcludeSemantics(
            child: Container(
              constraints: const BoxConstraints(minWidth: 56),
              padding: const EdgeInsets.symmetric(
                vertical: AppSpacing.xs,
                horizontal: AppSpacing.xs,
              ),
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
            tooltip: 'More $label',
            onPressed: onPlus,
            icon: const Icon(LucideIcons.plus, size: 16),
          ),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              label,
              style: text.bodySmall?.copyWith(
                color: textSecondaryColor(context),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _week(int i) {
    final week = _weeks[i];
    final text = Theme.of(context).textTheme;
    final load = week.loadPercent;
    return Container(
      key: ValueKey('program-week-${i + 1}'),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      decoration: BoxDecoration(
        border:
            i == 0
                ? null
                : Border(top: BorderSide(color: hairlineColor(context))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Week ${i + 1}', style: text.titleMedium),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: TextField(
                  controller: _focus[i],
                  maxLength: 24,
                  decoration: const InputDecoration(
                    hintText: 'Focus',
                    counterText: '',
                    isDense: true,
                  ),
                  onChanged:
                      (value) => _weeks[i] = _weeks[i].copyWith(focus: value),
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
          Wrap(
            spacing: AppSpacing.sm,
            children: [
              _stepper(
                label: 'load',
                value:
                    load == 0
                        ? '±0%'
                        : '${load > 0 ? '+' : '−'}${formatAnalyticsNumber(load.abs(), decimals: 1)}%',
                onMinus:
                    load <= -50
                        ? null
                        : () => setState(
                          () =>
                              _weeks[i] = week.copyWith(
                                loadPercent: load - 2.5,
                              ),
                        ),
                onPlus:
                    load >= 50
                        ? null
                        : () => setState(
                          () =>
                              _weeks[i] = week.copyWith(
                                loadPercent: load + 2.5,
                              ),
                        ),
              ),
              _stepper(
                label: 'working sets',
                value: week.sets == null ? 'Plan' : '${week.sets}',
                onMinus:
                    week.sets == null
                        ? null
                        : () => setState(
                          () =>
                              _weeks[i] = week.copyWith(
                                sets: week.sets! <= 1 ? null : week.sets! - 1,
                              ),
                        ),
                onPlus:
                    (week.sets ?? 0) >= 10
                        ? null
                        : () => setState(
                          () =>
                              _weeks[i] = week.copyWith(
                                sets: (week.sets ?? 2) + 1,
                              ),
                        ),
              ),
              _stepper(
                label: 'target RPE',
                value: week.rpe == null ? '—' : '${week.rpe}',
                onMinus:
                    week.rpe == null
                        ? null
                        : () => setState(
                          () =>
                              _weeks[i] = week.copyWith(
                                rpe: week.rpe! <= 5 ? null : week.rpe! - 1,
                              ),
                        ),
                onPlus:
                    (week.rpe ?? 0) >= 10
                        ? null
                        : () => setState(
                          () =>
                              _weeks[i] = week.copyWith(
                                rpe: (week.rpe ?? 6) + 1,
                              ),
                        ),
              ),
            ],
          ),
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
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Program ${widget.block.name}', style: text.titleLarge),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Each new week starts from the last one with these changes. '
                  'Load is against the block\'s first week; logged sets are '
                  'never changed.',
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
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _allPlans,
                  onChanged: (value) => setState(() => _allPlans = value),
                  title: const Text('Use for every plan in this split'),
                  subtitle: Text(
                    _allPlans
                        ? 'Each plan still moves through the weeks on its own.'
                        : 'Only ${widget.planName}.',
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
                  child: AppButton.primary(
                    label: 'Save program',
                    onPressed:
                        () => Navigator.pop(context, (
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
  final name = TextEditingController(text: '${block.name} 2');
  var load = 2.5;
  return showAppDialog<RepeatChoice>(
    context: context,
    builder:
        (dialog) => StatefulBuilder(
          builder:
              (dialog, setState) => AlertDialog(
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
                      TextField(
                        controller: name,
                        maxLength: 40,
                        decoration: const InputDecoration(labelText: 'Name'),
                      ),
                      Row(
                        children: [
                          const Expanded(child: Text('Starting load')),
                          IconButton(
                            tooltip: 'Lighter start',
                            onPressed:
                                load <= -20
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
                            onPressed:
                                load >= 20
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
                    onPressed: () {
                      final trimmed = name.text.trim();
                      if (trimmed.isEmpty) return;
                      Navigator.pop(dialog, (name: trimmed, loadPercent: load));
                    },
                    child: const Text('Repeat block'),
                  ),
                ],
              ),
        ),
  ).whenComplete(name.dispose);
}

/// The block review: each week of the plan in [block], its program and what
/// was logged, beside the equivalent week of [compared].
Future<void> showBlockReview(
  BuildContext context, {
  required TrainingBlock block,
  required TrainingBlock? compared,
  required List<ReviewWeek> weeks,
  required String unit,
  required String planName,
}) => showAppSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (sheet) {
    final text = Theme.of(sheet).textTheme;
    final quiet = text.bodySmall?.copyWith(color: textSecondaryColor(sheet));
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(sheet).height * 0.85,
        ),
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            0,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          children: [
            Text('${block.name} review', style: text.titleLarge),
            Text(
              compared == null
                  ? planName
                  : '$planName · compared week by week with ${compared.name}',
              style: quiet,
            ),
            const SizedBox(height: AppSpacing.sm),
            for (final week in weeks)
              Container(
                key: ValueKey('review-week-${week.number}'),
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: hairlineColor(sheet))),
                ),
                child: MergeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        [
                          'Week ${week.number}',
                          if (week.program?.focus?.isNotEmpty ?? false)
                            week.program!.focus!,
                        ].join(' · '),
                        style: text.titleMedium,
                      ),
                      if (week.program != null && !week.program!.isEmpty)
                        Text(week.program!.describe(), style: quiet),
                      Text(
                        week.logged
                            ? '${week.sets} sets · ${formatVolumeLoad(week.volume, unit)}'
                            : 'Not logged yet',
                        style: text.bodyMedium,
                      ),
                      if (week.equivalent case final before?)
                        Text(
                          !before.logged
                              ? '${compared?.name ?? 'Before'}: not logged'
                              : [
                                '${compared?.name ?? 'Before'}: ${before.sets} sets · ${formatVolumeLoad(before.volume, unit)}',
                                if (week.volumeChange case final change?)
                                  '${change >= 0 ? '+' : '−'}${formatAnalyticsNumber(change.abs())}% volume',
                                if (week.liftsBetter.compared > 0)
                                  '${week.liftsBetter.better} of ${week.liftsBetter.compared} lifts stronger',
                              ].join(' · '),
                          style: quiet,
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  },
);
