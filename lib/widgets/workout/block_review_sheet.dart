import 'dart:math' as math;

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
import '../coach/coach_button.dart';
import '../motion/app_modals.dart';
import '../sheet_kit.dart';
import '../statistics/trend_line.dart' show niceAxisCeiling;

/// The block review: each week of the plan in [block], what was logged,
/// beside the equivalent week of [compared]. A chart of volume by week on top,
/// then one ledger row per week, the way History lists workouts.
Future<void> showBlockReview(
  BuildContext context, {
  required TrainingBlock block,
  required TrainingBlock? compared,
  required List<ReviewWeek> weeks,
  required String unit,
  required String planName,
}) {
  // A week after the last one logged has not come round yet; one before it
  // that has no log was skipped.
  final reached = weeks.fold(
    0,
    (last, week) => week.logged ? math.max(last, week.number) : last,
  );
  return showAppSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) {
      final indexWidth = _indexWidth(sheet, weeks);
      return ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(
          kSheetGutter,
          0,
          kSheetGutter,
          AppSpacing.xl + MediaQuery.paddingOf(sheet).bottom,
        ),
        children: [
          SheetHeader(
            title: '${block.name} review',
            description: compared == null
                ? planName
                : '$planName vs ${compared.name}',
          ),
          const SizedBox(height: AppSpacing.lg),
          _VolumeChart(
            weeks: weeks,
            blockName: block.name,
            comparedName: compared?.name,
            unit: unit,
          ),
          const SizedBox(height: AppSpacing.lg),
          for (final (i, week) in weeks.indexed)
            _ReviewWeekSection(
              key: ValueKey('review-week-${week.number}'),
              week: week,
              blockName: block.name,
              comparedName: compared?.name ?? 'Before',
              unit: unit,
              ruled: i > 0,
              upcoming: !week.logged && week.number > reached,
              indexWidth: indexWidth,
            ),
          if (coachAvailable(context)) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton.text(
              label: 'Ask the Coach what to change',
              icon: const Icon(LucideIcons.messageSquareText, size: 18),
              onPressed: () {
                Navigator.of(sheet).pop();
                openCoach(
                  context,
                  prompt:
                      'How did ${block.name} go for $planName, week by week, '
                      'and what should I change for the next block?',
                );
              },
            ),
          ],
        ],
      );
    },
  );
}

/// The ledger's index column, one width for every row so they line up: room
/// for `Week 1` and a short focus such as `Deload`, widened to fit a longer
/// focus up to a cap, past which the focus ends in an ellipsis.
double _indexWidth(BuildContext context, List<ReviewWeek> weeks) {
  final scaler = MediaQuery.textScalerOf(context);
  var widest = 0.0;
  void fit(String text, TextStyle style) {
    if (text.isEmpty) return;
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    widest = math.max(widest, painter.width + AppSpacing.lg);
    painter.dispose();
  }

  for (final week in weeks) {
    fit('Week ${week.number}', _weekStyle(context));
    fit(week.program?.focus?.trim() ?? '', _detailStyle(context));
  }
  return widest.clamp(scaler.scale(56), scaler.scale(96)).toDouble();
}

/// `Week 1`, a step smaller than the weight lifted beside it, which leads.
TextStyle _weekStyle(BuildContext context) => AppTypography.figures(
  fontSize: AppFontSize.labelLarge,
  fontWeight: FontWeight.w700,
  color: textPrimaryColor(context),
);

/// The small second-line text of a ledger row.
TextStyle _detailStyle(BuildContext context) => AppTypography.figures(
  fontSize: AppFontSize.bodySmall,
  fontWeight: FontWeight.w500,
  height: 1.45,
  color: textSecondaryColor(context),
);

String _sets(int sets) => '$sets ${sets == 1 ? 'set' : 'sets'}';

String _signed(double change) =>
    formatSignedChange(change, (v) => '${formatAnalyticsNumber(v)}%');

/// The compared block's bar, behind this block's: the quieter accent step.
Color _ghostColor(BuildContext context) => accentMutedColor(context);

/// Weight lifted by week on one scale, drawn the way Stats draws weekly
/// training: what it measures beside the round top guide's value, a baseline
/// and week numbers under it.
/// Each week of the compared block is a wide quiet bar, and this block's week
/// a narrower solid bar standing in it, so a shortfall reads as the gap.
class _VolumeChart extends StatelessWidget {
  final List<ReviewWeek> weeks;
  final String blockName;
  final String? comparedName;
  final String unit;

  const _VolumeChart({
    required this.weeks,
    required this.blockName,
    required this.comparedName,
    required this.unit,
  });

  static const String _title = 'Weight lifted each week';
  static const double _plotHeight = 128;

  /// The widest the compared block's bar and, with one, this block's inside
  /// it may grow; alone, this block's bar is as wide as Stats' weekly bars.
  /// On a long block each shrinks with its column instead.
  static const double _ghostWidth = 30;
  static const double _barWidth = 16;
  static const double _soloWidth = 26;

  /// The share of a week's column its widest bar takes, so neighbouring
  /// weeks keep a gap between them however many there are.
  static const double _barShare = 0.65;

  /// Every how many weeks a number goes under the chart: the smallest step
  /// that keeps [needed] between labels in columns [column] wide.
  static int _labelStep(double column, double needed) {
    for (final step in const [1, 2, 4, 8]) {
      if (column * step >= needed) return step;
    }
    return 13;
  }

  /// Whether week [index] of [count] is labelled under the chart: the first
  /// and last always, and every [step]th between, skipping one that would
  /// crowd the last.
  static bool _labelled(int index, int count, int step) {
    final last = count - 1;
    if (index == 0 || index == last) return true;
    return index % step == 0 && last - index >= step;
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final quiet = textSecondaryColor(context);
    final compare = comparedName != null;
    var peak = 0.0;
    for (final week in weeks) {
      if (week.logged) peak = math.max(peak, week.volume);
      if (week.equivalent case final before? when before.logged && compare) {
        peak = math.max(peak, before.volume);
      }
    }
    // The top guide is a round figure in the unit it is read in, as in Stats.
    final ratio = displayWeight(1, unit);
    final maximum = niceAxisCeiling(math.max(1.0, peak * 1.05) * ratio) / ratio;
    final labelHeight = scaler.scale(32);
    double height(double volume) => math.max(3, volume / maximum * _plotHeight);
    Widget bar(double width, double height, Color color) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(color: color, borderRadius: AppRadius.barCap),
    );
    final label = AppTypography.figures(
      fontSize: AppFontSize.labelSmall,
      color: quiet,
    );
    return Semantics(
      container: true,
      excludeSemantics: true,
      label: compare
          ? '$_title, $blockName against $comparedName'
          : _title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Text(formatVolumeLoad(maximum, unit), style: label),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Stack(
            children: [
              Positioned.fill(
                bottom: labelHeight,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (var i = 0; i < 3; i++)
                      Container(height: 1, color: hairlineColor(context)),
                  ],
                ),
              ),
              // Every bar grows in once, together, as the sheet arrives.
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: 1),
                duration: AppMotion.of(context, AppMotion.long),
                curve: AppMotion.curve,
                builder: (context, grown, _) => LayoutBuilder(
                  builder: (context, constraints) {
                    final column = constraints.maxWidth / weeks.length;
                    final ghost = math.min(_ghostWidth, column * _barShare);
                    final inner = compare
                        ? math.min(_barWidth, ghost / 2)
                        : math.min(_soloWidth, column * _barShare);
                    // Two digits and a gap either side.
                    final step = _labelStep(
                      column,
                      scaler.scale(AppFontSize.labelSmall) * 1.3 +
                          AppSpacing.sm,
                    );
                    return Row(
                      children: [
                        for (final (i, week) in weeks.indexed)
                          Expanded(
                            child: Column(
                              children: [
                                SizedBox(
                                  height: _plotHeight,
                                  child: Stack(
                                    alignment: Alignment.bottomCenter,
                                    children: [
                                      if (week.equivalent case final before?
                                          when compare && before.logged)
                                        bar(
                                          ghost,
                                          height(before.volume) * grown,
                                          _ghostColor(context),
                                        ),
                                      if (week.logged)
                                        bar(
                                          inner,
                                          height(week.volume) * grown,
                                          accentFillColor(context),
                                        ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  height: labelHeight,
                                  child: _labelled(i, weeks.length, step)
                                      // A label may be wider than its
                                      // column; the thinning keeps the
                                      // room beside it clear.
                                      ? OverflowBox(
                                          // Loose, so the label sits centred
                                          // in its band, not at its top.
                                          minWidth: 0,
                                          minHeight: 0,
                                          maxWidth: double.infinity,
                                          child: Text(
                                            '${week.number}',
                                            maxLines: 1,
                                            softWrap: false,
                                            style: label.copyWith(
                                              fontWeight: week.logged
                                                  ? FontWeight.w700
                                                  : FontWeight.w400,
                                              color: week.logged
                                                  ? textPrimaryColor(context)
                                                  : quiet,
                                            ),
                                          ),
                                        )
                                      : null,
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
          if (compare) ...[
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.sm,
              children: [
                _legendItem(context, accentFillColor(context), blockName),
                _legendItem(context, _ghostColor(context), comparedName!),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// A key in the Stats heatmap's manner: a small square and its name.
  Widget _legendItem(BuildContext context, Color color, String name) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(color: color, borderRadius: AppRadius.micro),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: textSecondaryColor(context)),
        ),
      ),
    ],
  );
}

/// One week of the review as a History-style ledger row: `Week 1` and its
/// focus in the index column, this block's volume against the compared
/// block's same week, and how many lifts got stronger at the right. Read
/// aloud as one sentence.
class _ReviewWeekSection extends StatelessWidget {
  final ReviewWeek week;
  final String blockName;
  final String comparedName;
  final String unit;

  /// Whether a hairline separates this row from the one above.
  final bool ruled;

  /// Whether this block has not reached the week yet: it lies after the
  /// last week logged, so its empty row is to come rather than missed.
  final bool upcoming;

  /// The index column's width, shared by every row of the ledger.
  final double indexWidth;

  const _ReviewWeekSection({
    super.key,
    required this.week,
    required this.blockName,
    required this.comparedName,
    required this.unit,
    required this.ruled,
    required this.upcoming,
    required this.indexWidth,
  });

  /// What an unlogged week's row says in place of its volume.
  String get _unlogged => upcoming ? 'To come' : 'Not logged';

  /// The program without its focus, for the spoken sentence.
  String? get _program {
    final program = week.program;
    if (program == null || program.isEmpty) return null;
    final line = program.copyWith(focus: null).describe();
    return line.isEmpty ? null : line;
  }

  /// `Bench Press · Lower` lines from [ReviewWeek.changes], without the lifts
  /// that improved: the count at the right already says how many did.
  List<(String, String)> get _notImproved => [
    for (final line in week.changes)
      if (line.lastIndexOf(' · ') case final at when at > 0)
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
        _unlogged
      else
        '$blockName: ${_sets(week.sets)}, '
            '${formatVolumeLoad(week.volume, unit)}'
            '${switch (week.volumeChange) {
              final change? => ', ${formatAnalyticsNumber(change.abs())}% '
                  '${change >= 0 ? 'more' : 'less'} than $comparedName',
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

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final primary = textPrimaryColor(context);
    final quiet = textSecondaryColor(context);
    final details = _detailStyle(context);
    final before = week.equivalent;
    final was = before != null && before.logged
        ? 'was ${formatVolumeLoad(before.volume, unit)}'
        : null;
    final change = week.volumeChange;
    final lifts = week.liftsBetter;
    final notImproved = _notImproved;
    final focus = week.program?.focus?.trim() ?? '';

    Widget line(Widget? index, Widget body) => Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        SizedBox(width: indexWidth, child: index),
        Expanded(child: body),
      ],
    );

    final headline = week.logged
        ? Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: formatVolumeLoad(week.volume, unit),
                  style: AppTypography.figures(
                    fontSize: AppFontSize.titleMedium,
                    fontWeight: FontWeight.w700,
                    color: primary,
                  ),
                ),
                if (change != null)
                  TextSpan(
                    text: '  ${_signed(change)}',
                    style: AppTypography.figures(
                      fontSize: AppFontSize.titleMedium,
                      fontWeight: FontWeight.w600,
                      color: quiet,
                    ),
                  ),
              ],
            ),
          )
        : Text(
            _unlogged,
            style: text.titleMedium?.copyWith(
              fontWeight: FontWeight.w500,
              color: quiet,
            ),
          );
    final detail = week.logged ? [_sets(week.sets), ?was].join(' · ') : was;

    return Semantics(
      container: true,
      label: _spoken,
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        decoration: ruled
            ? BoxDecoration(
                border: Border(top: BorderSide(color: hairlineColor(context))),
              )
            : null,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  line(
                    Text('Week ${week.number}', style: _weekStyle(context)),
                    headline,
                  ),
                  if (focus.isNotEmpty || detail != null) ...[
                    const SizedBox(height: AppSpacing.xxs),
                    line(
                      focus.isEmpty
                          ? null
                          : Text(
                              focus,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: details,
                            ),
                      Text(detail ?? '', style: details),
                    ),
                  ],
                  if (notImproved.isNotEmpty)
                    line(
                      null,
                      Text(
                        [
                          for (final (name, status) in notImproved)
                            '$name ${status.toLowerCase()}',
                        ].join(' · '),
                        style: details,
                      ),
                    ),
                ],
              ),
            ),
            if (lifts.compared > 0) ...[
              const SizedBox(width: AppSpacing.md),
              _LiftsMark(better: lifts.better, compared: lifts.compared),
            ],
          ],
        ),
      ),
    );
  }
}

/// How many lifts got stronger than in the compared week, as accent ink on
/// no ground, the way History marks a workout's records. When none did, the
/// count is quiet ink with no trend mark, so it does not read as a win.
class _LiftsMark extends StatelessWidget {
  final int better;
  final int compared;

  const _LiftsMark({required this.better, required this.compared});

  @override
  Widget build(BuildContext context) {
    final won = better > 0;
    final color = won ? accentColor(context) : textSecondaryColor(context);
    // Mirrors the week column on the left: the figure, then what it counts.
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (won) ...[
              Icon(LucideIcons.trendingUp, size: 16, color: color),
              const SizedBox(width: AppSpacing.xs),
            ],
            Text(
              '$better of $compared',
              style: AppTypography.figures(
                fontSize: AppFontSize.labelLarge,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xxs),
        Text(
          'stronger',
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: textSecondaryColor(context)),
        ),
      ],
    );
  }
}
