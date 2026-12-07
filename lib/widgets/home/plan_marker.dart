import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../data/plan_colors.dart';
import '../../models/workout_plan.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';

/// A plan's colour as a rounded square holding its place in the rotation.
///
/// Home's rows and Manage's cards draw the same mark, in the plan's own
/// resolved colour, so the colour picked for a plan is the colour seen for
/// it, and entering Manage doesn't repaint every badge. Screen readers hear
/// its place (`Workout 2 of 5`); the plan's name is read once, from the row.
///
/// The colour is in the number, on the control fill, in both modes: a solid
/// tile of plan colour is the loudest thing in the row, and a column of them
/// outweighs the workout names beside them. The plan colour is solved against
/// the control fill among its grounds ([planColorOf]), so the number still
/// reads at 4.5:1.
class PlanMarker extends StatelessWidget {
  final WorkoutPlan plan;

  /// One-based place in the split's rotation.
  final int number;

  /// How many plans the rotation holds, for the spoken `of N`.
  final int? count;

  const PlanMarker({
    required this.plan,
    required this.number,
    this.count,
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

    return Semantics(
      label: count == null ? 'Workout $number' : 'Workout $number of $count',
      child: ExcludeSemantics(
        child: PlanNumberTile(
          color: planColorOf(plan.planColor, context),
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
