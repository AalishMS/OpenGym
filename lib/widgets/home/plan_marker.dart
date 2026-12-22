import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/plan_colors.dart';
import '../../models/workout_plan.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';

/// A plan's place in the rotation, in its own colour.
///
/// Home's rows show the number alone. Manage and Dashboard put it on a
/// tile so it stands apart from the other figures. Screen readers hear
/// its place (`Workout 2 of 5`); the plan's name is read once, from the row.
///
/// [planColorOf] solves for contrast on both the page and the tile's
/// control fill, so the same number stays legible on either ground.
class PlanMarker extends StatelessWidget {
  final WorkoutPlan plan;

  /// One-based place in the split's rotation.
  final int number;

  /// How many plans the rotation holds, for the spoken `of N`.
  final int? count;

  final bool inline;

  const PlanMarker({
    required this.plan,
    required this.number,
    this.count,
    this.inline = false,
    super.key,
  });

  static const double _side = 40;

  @override
  Widget build(BuildContext context) {
    // Grows with the text inside it, but only so far: past 1.5x the marker
    // would crowd the name it sits beside.
    final side = math.min(
      MediaQuery.textScalerOf(context).scale(_side),
      _side * 1.5,
    );

    final color = planColorOf(plan.planColor, context);
    return Semantics(
      label: count == null ? 'Workout $number' : 'Workout $number of $count',
      child: ExcludeSemantics(
        child:
            inline
                ? ConstrainedBox(
                  constraints: BoxConstraints(minWidth: side / 2),
                  child: Text(
                    '$number',
                    textAlign: TextAlign.center,
                    style: AppTypography.figures(
                      fontSize: AppFontSize.titleSmall,
                      fontWeight: FontWeight.w600,
                      color: color,
                    ),
                  ),
                )
                : PlanNumberTile(
                  color: color,
                  number: number,
                  width: side,
                  height: side,
                ),
      ),
    );
  }
}

/// The painting of a [PlanMarker] for a plan that is not yet a
/// [WorkoutPlan], such as a preset's workout day: [number] in [color] on the
/// control fill.
///
/// [color] must come from [planColorOf], which solves it for contrast against
/// the control fill. Leave [width] null to fill the width given. It carries
/// no semantics of its own; the caller says what it stands for.
class PlanNumberTile extends StatelessWidget {
  final Color color;
  final int number;
  final double? width;
  final double height;

  const PlanNumberTile({
    required this.color,
    required this.number,
    this.width,
    this.height = 40,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: controlFillColor(context),
        borderRadius: AppRadius.button,
      ),
      child: Text(
        '$number',
        style: AppTypography.figures(
          fontSize: AppFontSize.titleMedium,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
