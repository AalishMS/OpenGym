import 'package:flutter/material.dart';

import '../../models/statistics.dart';
import '../../models/workout_session.dart';
import '../../services/exercise_catalog.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart' show countOf, titleCase;
import '../../utils/statistics_format.dart';
import '../motion/collapsible.dart';

class StatisticsSectionHeader extends StatelessWidget {
  final String title;

  const StatisticsSectionHeader({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      header: true,
      child: Text(title, style: Theme.of(context).textTheme.titleLarge),
    );
  }
}

/// The workout a run of records was set in, named once above them as History
/// names a month: the plan, then the date.
class RecordWorkoutHeader extends StatelessWidget {
  final WorkoutSession session;

  const RecordWorkoutHeader({super.key, required this.session});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      MergeSemantics(
        child: Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.xxs,
          crossAxisAlignment: WrapCrossAlignment.end,
          alignment: WrapAlignment.spaceBetween,
          children: [
            StatisticsSectionHeader(title: titleCase(session.planName)),
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xxs),
              child: Text(
                formatStatisticsDate(session.date),
                style: AppTypography.figures(
                  fontSize: AppFontSize.labelMedium,
                  fontWeight: FontWeight.w600,
                  color: textSecondaryColor(context),
                ),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: AppSpacing.sm),
      Divider(height: 1, thickness: 1, color: textPrimaryColor(context)),
    ],
  );
}

/// One lift's records in one workout: the set behind the leading record, then
/// what it beat. Tapping the row folds the others open.
class RecordEventRow extends StatefulWidget {
  final RecordEvent event;
  final String weightUnit;

  /// Whether a hairline separates this row from the one below.
  final bool ruled;

  const RecordEventRow({
    super.key,
    required this.event,
    required this.weightUnit,
    this.ruled = true,
  });

  @override
  State<RecordEventRow> createState() => _RecordEventRowState();
}

class _RecordEventRowState extends State<RecordEventRow> {
  bool _expanded = false;

  void _toggle() => setState(() => _expanded = !_expanded);

  @override
  Widget build(BuildContext context) {
    final event = widget.event;
    final weightUnit = widget.weightUnit;
    final labels = [
      for (final achievement in event.achievements)
        formatRecord(achievement, weightUnit),
    ];
    final more = labels.length - 1;
    final leading = event.leading;
    final summary = formatRecordGain(leading, weightUnit);
    final performed = formatSetSummary(
      leading.setWeight,
      leading.setReps,
      weightUnit,
      timed: ExerciseCatalog.isTimed(event.exerciseName, event.exerciseId),
    );

    final text = Theme.of(context).textTheme;
    final tagStyle = text.bodySmall?.copyWith(
      color: textSecondaryColor(context),
    );
    final name = Text(event.exerciseName, style: text.titleMedium);
    final set = Text(
      performed,
      style: AppTypography.figures(
        fontSize: AppFontSize.labelLarge,
        fontWeight: FontWeight.w700,
        color: textPrimaryColor(context),
      ),
    );
    // Large text has no room for a trailing set, so it goes under the name.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final content = Container(
      constraints: const BoxConstraints(minHeight: 64),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (stacked) ...[
            name,
            const SizedBox(height: AppSpacing.xxs),
            set,
          ] else
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Expanded(child: name),
                const SizedBox(width: AppSpacing.md),
                set,
              ],
            ),
          const SizedBox(height: AppSpacing.xs),
          // The other records fold open above the last line, so the rows
          // below move down rather than jump.
          if (more > 0)
            Collapsible(
              open: _expanded,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final label in labels.take(more))
                    Text(label, style: tagStyle),
                ],
              ),
            ),
          Text.rich(
            TextSpan(
              text: _expanded ? labels.last : summary,
              style: tagStyle,
              children: [
                if (more > 0)
                  TextSpan(
                    text:
                        _expanded ? '   Show\u00A0less' : '   +$more\u00A0more',
                    style: TextStyle(
                      color: accentColor(context),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    return Container(
      decoration:
          widget.ruled
              ? BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: hairlineColor(context)),
                ),
              )
              : null,
      child: Semantics(
        container: true,
        button: more > 0,
        expanded: more > 0 ? _expanded : null,
        label: [
          event.exerciseName,
          performed,
          if (_expanded)
            ...labels
          else ...[
            summary,
            if (more > 0) countOf(more, 'more best'),
          ],
        ].join(', '),
        onTap: more > 0 ? _toggle : null,
        excludeSemantics: true,
        child:
            more > 0
                ? InkWell(
                  onTap: _toggle,
                  borderRadius: AppRadius.control,
                  child: content,
                )
                : content,
      ),
    );
  }
}
