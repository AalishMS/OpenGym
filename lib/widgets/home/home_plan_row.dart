import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/workout_plan.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../app_button.dart';
import '../phrase_line.dart';
import '../raised_card.dart';
import 'plan_marker.dart';

/// Where a plan stands this week, shown beside its name and counts.
enum HomePlanStatus {
  none,

  /// Trained since the start of this week.
  done,

  /// Its workout is under way; the Up next card offers to resume it.
  inProgress,
}

/// A plan on Home: a quiet row on the page, one of a ruled list.
///
/// The whole row opens the workout. Only the trailing menu is a separate
/// action, leaving the play icon for the launcher. A check marks a plan
/// trained this week, the next one included, and *In progress* a live
/// workout. Being next is not marked, since the launcher above names that
/// plan.
class HomePlanRow extends StatelessWidget {
  final WorkoutPlan plan;
  final int workoutNumber;
  final int workoutCount;
  final HomePlanStatus status;
  final VoidCallback onOpen;
  final VoidCallback onShowActions;

  /// How far the row reaches past the page's content edges on either side,
  /// into the gutter: the room its press and hover shape needs. Lay it out
  /// that much wider than the content and its marker, its counts and the …
  /// glyph's box keep the page's edges.
  static const double bleed = AppSpacing.md;

  const HomePlanRow({
    required this.plan,
    required this.workoutNumber,
    required this.workoutCount,
    required this.onOpen,
    required this.onShowActions,
    this.status = HomePlanStatus.none,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final name = titleCase(plan.name);
    final secondary = textSecondaryColor(context);
    final detailStyle = textTheme.bodySmall?.copyWith(color: secondary);
    final exercises = plan.exercises.length;
    final sets = plan.exercises.fold<int>(
      0,
      (sum, exercise) => sum + exercise.sets,
    );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: RaisedCard(
        raised: false,
        onTap: onOpen,
        onLongPress: onShowActions,
        child: Padding(
          // None at the end, where the … button's target already leaves
          // [bleed] round its glyph.
          padding: const EdgeInsetsDirectional.only(
            start: bleed,
            top: AppSpacing.xs,
            bottom: AppSpacing.xs,
          ),
          child: Row(
            children: [
              PlanMarker(
                plan: plan,
                number: workoutNumber,
                count: workoutCount,
                inline: true,
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                // Keep the counts aligned across plans. When space is
                // tight, the status moves below them instead of squeezing
                // the plan name or breaking a count from its unit.
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  children: [
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, style: textTheme.titleMedium),
                        const SizedBox(height: AppSpacing.xxs),
                        PhraseLine.text([
                          countOf(exercises, 'exercise'),
                          countOf(sets, 'set'),
                        ], style: detailStyle),
                      ],
                    ),
                    if (status == HomePlanStatus.done)
                      Icon(
                        LucideIcons.check,
                        size: 16,
                        color: secondary,
                        semanticLabel: 'Done this week',
                      )
                    else if (status == HomePlanStatus.inProgress)
                      Text('In progress', style: textTheme.labelMedium),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              AppIconButton(
                label: 'Actions for $name',
                icon: LucideIcons.ellipsis,
                color: secondary,
                onPressed: onShowActions,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
