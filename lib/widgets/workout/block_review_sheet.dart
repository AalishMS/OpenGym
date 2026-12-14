import 'package:flutter/material.dart';

import '../../models/training_block.dart';
import '../../services/block_program.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';
import '../motion/app_modals.dart';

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
              _ReviewWeekSection(
                key: ValueKey('review-week-${week.number}'),
                week: week,
                blockName: block.name,
                comparedName: compared?.name ?? 'Before',
                unit: unit,
              ),
          ],
        ),
      ),
    );
  },
);

/// One week of the review ledger: its program, this block's sets and volume
/// over the compared block's in aligned columns, and the lifts that did not
/// improve. Read aloud as one sentence.
class _ReviewWeekSection extends StatelessWidget {
  final ReviewWeek week;
  final String blockName;
  final String comparedName;
  final String unit;

  const _ReviewWeekSection({
    super.key,
    required this.week,
    required this.blockName,
    required this.comparedName,
    required this.unit,
  });

  /// Width of the sets column (`100 sets`) and the volume column (`12.3 t`,
  /// `12,345 lb`), the same in every week so the figures line up.
  static const double _setsWidth = 72;
  static const double _volumeWidth = 88;

  String _sets(int sets) => '$sets ${sets == 1 ? 'set' : 'sets'}';

  /// The program without its focus, which the heading already carries.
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
      if (line.lastIndexOf(' · ') case final at when at > 0)
        if (line.substring(at + 3) != 'Improved')
          (line.substring(0, at), line.substring(at + 3)),
  ];

  String? get _change => switch (week.volumeChange) {
    final change? =>
      '${change >= 0 ? '+' : '−'}${formatAnalyticsNumber(change.abs())}%',
    null => null,
  };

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

  Widget _figuresRow(
    BuildContext context, {
    required String name,
    required int sets,
    required double volume,
    String? change,
    bool primary = true,
  }) {
    final text = Theme.of(context).textTheme;
    final ink = primary
        ? textPrimaryColor(context)
        : textSecondaryColor(context);
    final figure = AppTypography.figures(
      fontSize: AppFontSize.bodyMedium,
      fontWeight: primary ? FontWeight.w700 : FontWeight.w500,
      color: ink,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.bodyMedium?.copyWith(color: ink),
                ),
                if (change != null)
                  Text(
                    '$change vs $comparedName',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.figures(
                      fontSize: AppFontSize.labelSmall,
                      fontWeight: FontWeight.w600,
                      color: textSecondaryColor(context),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            width: _setsWidth,
            child: Text(_sets(sets), textAlign: TextAlign.end, style: figure),
          ),
          SizedBox(
            width: _volumeWidth,
            child: Text(
              formatVolumeLoad(volume, unit),
              textAlign: TextAlign.end,
              style: figure,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final quiet = text.bodySmall?.copyWith(color: textSecondaryColor(context));
    final focus = week.program?.focus?.trim() ?? '';
    final before = week.equivalent;
    final lifts = week.liftsBetter;
    final notImproved = _notImproved;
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
            Text(
              ['Week ${week.number}', if (focus.isNotEmpty) focus].join(' · '),
              style: text.titleMedium,
            ),
            if (_program case final program?) Text(program, style: quiet),
            const SizedBox(height: AppSpacing.xs),
            if (week.logged)
              _figuresRow(
                context,
                name: blockName,
                sets: week.sets,
                volume: week.volume,
                change: _change,
              )
            else
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxs),
                child: Text('Not logged yet', style: quiet),
              ),
            if (before != null && before.logged)
              _figuresRow(
                context,
                name: comparedName,
                sets: before.sets,
                volume: before.volume,
                primary: false,
              ),
            if (lifts.compared > 0 || notImproved.isNotEmpty)
              const SizedBox(height: AppSpacing.xs),
            if (lifts.compared > 0)
              Text(
                '${lifts.better} of ${lifts.compared} lifts stronger',
                style: text.bodyMedium,
              ),
            for (final (name, status) in notImproved)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xxs),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: quiet,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Text(status, style: quiet),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
