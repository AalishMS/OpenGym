import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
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

  /// The next workout in the rotation.
  next,

  /// Its workout is under way; the Up next card offers to resume it.
  inProgress,
}

/// A plan on Home: a quiet row on the page, one of a ruled list.
///
/// The whole row opens the workout. Only the trailing menu is a separate
/// action, leaving the play icon for the launcher. A check marks a plan
/// trained this week and *In progress* a live workout; the next plan's row
/// says nothing extra, since the launcher above names it.
class HomePlanRow extends StatelessWidget {
  final WorkoutPlan plan;
  final int workoutNumber;
  final int workoutCount;
  final HomePlanStatus status;
  final VoidCallback onOpen;
  final VoidCallback onShowActions;

  /// How far the row's press and hover shape reaches past the page's
  /// content edges on either side, into the gutter.
  static const double _bleed = AppSpacing.md;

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
      // The marker meets the page's left edge, with the heading, the
      // launcher and the rules, and the … glyph's box ends where the Manage
      // label does. The press and hover shape keeps its room by reaching
      // into the page's gutter rather than by insetting the content.
      child: _GutterBleed(
        amount: _bleed,
        child: RaisedCard(
          raised: false,
          onTap: onOpen,
          onLongPress: onShowActions,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _bleed,
              vertical: AppSpacing.xs,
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
                      // The Up next card above already names the next plan,
                      // so its row doesn't repeat it.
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
      ),
    );
  }
}

/// Lays [child] out [amount] wider than the space given, on both sides, so
/// a row's ink can reach into the page's gutter while its content keeps the
/// page's edges. Only the space given takes taps.
class _GutterBleed extends StatelessWidget {
  final double amount;
  final Widget child;

  const _GutterBleed({required this.amount, required this.child});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth + amount * 2;
        return OverflowBox(
          fit: OverflowBoxFit.deferToChild,
          minWidth: width,
          maxWidth: width,
          child: child,
        );
      },
    );
  }
}
