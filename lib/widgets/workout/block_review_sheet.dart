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
import '../motion/app_modals.dart';
import '../sheet_kit.dart';
import 'block_program_sheets.dart' show programSummary;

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
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (sheet) {
    var scale = 0.0;
    for (final week in weeks) {
      scale = [
        scale,
        week.volume,
        week.equivalent?.volume ?? 0,
      ].reduce((a, b) => a > b ? a : b);
    }
    final comparable = [
      for (final week in weeks)
        if (week.logged && (week.equivalent?.logged ?? false)) week,
    ];
    final now = comparable.fold<double>(0, (sum, w) => sum + w.volume);
    final then = comparable.fold<double>(
      0,
      (sum, w) => sum + w.equivalent!.volume,
    );
    final change = compared != null && then > 0
        ? (now - then) / then * 100
        : null;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(
        kSheetGutter,
        0,
        kSheetGutter,
        AppSpacing.xl,
      ),
      children: [
        SheetHeader(
          title: '${block.name} review',
          description: compared == null
              ? planName
              : '$planName · vs ${compared.name}',
        ),
        if (compared != null) ...[
          const SizedBox(height: AppSpacing.md),
          _Legend(blockName: block.name, comparedName: compared.name),
        ],
        const SizedBox(height: AppSpacing.lg),
        _Summary(
          logged: weeks.where((w) => w.logged).length,
          total: weeks.length,
          change: change,
        ),
        const SizedBox(height: AppSpacing.md),
        for (final week in weeks)
          _ReviewWeekSection(
            key: ValueKey('review-week-${week.number}'),
            week: week,
            blockName: block.name,
            comparedName: compared?.name ?? 'Before',
            unit: unit,
            scale: scale,
          ),
      ],
    );
  },
);

String _signed(double change) =>
    '${change >= 0 ? '+' : '\u2212'}${formatAnalyticsNumber(change.abs())}%';

/// Which colour is which block, said once for every week below.
class _Legend extends StatelessWidget {
  final String blockName;
  final String comparedName;

  const _Legend({required this.blockName, required this.comparedName});

  Widget _entry(BuildContext context, Color color, String name) {
    return Flexible(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 16,
            height: 6,
            decoration: BoxDecoration(
              color: color,
              borderRadius: AppRadius.pill,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: textSecondaryColor(context)),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Row(
    children: [
      _entry(context, accentFillColor(context), blockName),
      const SizedBox(width: AppSpacing.lg),
      _entry(context, accentMutedColor(context), comparedName),
    ],
  );
}

/// The two readouts above the weeks: how many are logged and how the logged
/// ones compare, volume summed over the weeks both blocks logged.
class _Summary extends StatelessWidget {
  final int logged;
  final int total;
  final double? change;

  const _Summary({
    required this.logged,
    required this.total,
    required this.change,
  });

  Widget _figure(BuildContext context, String value, String label) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.headlineFigures(
              fontSize: AppFontSize.headlineMedium,
              fontWeight: FontWeight.w800,
              color: textPrimaryColor(context),
            ),
          ),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: textSecondaryColor(context)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      excludeSemantics: true,
      label:
          '$logged of $total weeks logged'
          '${change == null ? '' : ', ${formatAnalyticsNumber(change!.abs())}% '
                    '${change! >= 0 ? 'more' : 'less'} volume'}',
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _figure(context, '$logged of $total', 'weeks logged'),
          if (change case final change?)
            _figure(context, _signed(change), 'volume change'),
        ],
      ),
    );
  }
}

/// One week of the review: its program, this block's volume against the
/// compared block's as two bars on one scale, and the lifts that did not
/// improve. Read aloud as one sentence.
class _ReviewWeekSection extends StatelessWidget {
  final ReviewWeek week;
  final String blockName;
  final String comparedName;
  final String unit;

  /// The largest volume in any week of either block: the full bar.
  final double scale;

  const _ReviewWeekSection({
    super.key,
    required this.week,
    required this.blockName,
    required this.comparedName,
    required this.unit,
    required this.scale,
  });

  /// Widths of the volume column (`12.3 t`, `12,345 lb`) and the sets column
  /// (`100 sets`), the same in every week so the figures line up.
  static const double _volumeWidth = 64;
  static const double _setsWidth = 52;
  static const double _barHeight = 8;

  String _sets(int sets) => '$sets ${sets == 1 ? 'set' : 'sets'}';

  /// The program without its focus, for the spoken sentence.
  String? get _program {
    final program = week.program;
    if (program == null || program.isEmpty) return null;
    final line = program.copyWith(focus: null).describe();
    return line.isEmpty ? null : line;
  }

  /// `Bench Press · Lower` lines from [ReviewWeek.changes], without the lifts
  /// that improved: the summary line already counts those.
  List<(String, String)> get _notImproved => [
    for (final line in week.changes)
      if (line.lastIndexOf(' \u00b7 ') case final at when at > 0)
        if (line.substring(at + 3) != 'Improved')
          (line.substring(0, at), line.substring(at + 3)),
  ];

  String get _spoken {
    final focus = week.program?.focus?.trim() ?? '';
    final before = week.equivalent;
    final lifts = week.liftsBetter;
    final parts = <String>[
      [
        'Week ${week.number}',
        if (focus.isNotEmpty) focus,
        ?_program?.replaceAll(' · ', ', '),
      ].join(', '),
      if (!week.logged)
        'Not logged yet'
      else
        '$blockName: ${_sets(week.sets)}, '
            '${formatVolumeLoad(week.volume, unit)}'
            '${switch (week.volumeChange) {
              final change? => ', ${formatAnalyticsNumber(change.abs())}% '
                  '${change >= 0 ? 'more' : 'less'} volume than $comparedName',
              null => '',
            }}',
      if (before != null && before.logged)
        '$comparedName: ${_sets(before.sets)}, '
            '${formatVolumeLoad(before.volume, unit)}',
      if (lifts.compared > 0)
        '${lifts.better} of ${lifts.compared} lifts stronger',
      for (final (name, status) in _notImproved)
        '$name ${status.toLowerCase()}',
    ];
    return '${parts.join('. ')}.';
  }

  Widget _bar(
    BuildContext context, {
    required ReviewWeek? of,
    required bool primary,
  }) {
    final textScaler = MediaQuery.textScalerOf(context);
    final shown = of != null && of.logged;
    final fill = primary ? accentFillColor(context) : accentMutedColor(context);
    final fraction = shown && scale > 0
        ? (of.volume / scale).clamp(0.0, 1.0)
        : 0.0;
    final figure = AppTypography.figures(
      fontSize: AppFontSize.bodyMedium,
      fontWeight: primary ? FontWeight.w700 : FontWeight.w500,
      color: primary ? textPrimaryColor(context) : textSecondaryColor(context),
    );
    return Row(
      children: [
        Expanded(
          child: TweenAnimationBuilder<double>(
            tween: Tween(begin: 0, end: fraction),
            duration: AppMotion.of(context, AppMotion.long),
            curve: AppMotion.curve,
            builder: (context, value, _) => Container(
              height: _barHeight,
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: controlFillColor(context),
                borderRadius: AppRadius.pill,
              ),
              child: FractionallySizedBox(
                widthFactor: value,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: fill,
                    borderRadius: AppRadius.pill,
                  ),
                  child: const SizedBox(height: _barHeight),
                ),
              ),
            ),
          ),
        ),
        SizedBox(
          width: textScaler.scale(_volumeWidth),
          child: Text(
            shown ? formatVolumeLoad(of.volume, unit) : '\u2014',
            maxLines: 1,
            textAlign: TextAlign.end,
            style: figure,
          ),
        ),
        SizedBox(
          width: textScaler.scale(_setsWidth),
          child: Text(
            shown ? _sets(of.sets) : '',
            maxLines: 1,
            textAlign: TextAlign.end,
            style: AppTypography.figures(
              fontSize: AppFontSize.bodySmall,
              fontWeight: FontWeight.w500,
              color: textSecondaryColor(context),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final quiet = text.bodySmall?.copyWith(color: textSecondaryColor(context));
    final before = week.equivalent;
    final lifts = week.liftsBetter;
    final notImproved = _notImproved;
    final program = week.program;
    final change = week.volumeChange;
    final hasBars = week.logged || (before?.logged ?? false);
    return Semantics(
      container: true,
      label: _spoken,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: hairlineColor(context))),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: 'Week ${week.number}',
                          style: text.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (program != null && !program.isEmpty)
                          TextSpan(
                            text: '   ${programSummary(program)}',
                            style: quiet,
                          ),
                      ],
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (change != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                      vertical: AppSpacing.xxs,
                    ),
                    decoration: BoxDecoration(
                      color: controlFillColor(context),
                      borderRadius: AppRadius.pill,
                    ),
                    child: Text(
                      _signed(change),
                      style: AppTypography.figures(
                        fontSize: AppFontSize.labelMedium,
                        fontWeight: FontWeight.w700,
                        color: textPrimaryColor(context),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (hasBars) ...[
              _bar(context, of: week, primary: true),
              if (before != null && before.logged) ...[
                const SizedBox(height: AppSpacing.xs),
                _bar(context, of: before, primary: false),
              ],
            ] else
              Text('Not logged', style: quiet),
            if (lifts.compared > 0) ...[
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Icon(
                    LucideIcons.trendingUp,
                    size: 14,
                    color: textSecondaryColor(context),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      '${lifts.better} of ${lifts.compared} lifts stronger',
                      style: quiet,
                    ),
                  ),
                ],
              ),
            ],
            if (notImproved.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xxs),
              Text(
                [
                  for (final (name, status) in notImproved)
                    '$name ${status.toLowerCase()}',
                ].join(' \u00b7 '),
                style: quiet,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
