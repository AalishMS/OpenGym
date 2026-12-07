import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/spacing.dart';
import '../raised_card.dart';
import '../rolling_figure.dart';

/// One of the Dashboard's totals: a figure over its label, set like Stats'
/// figures (primary ink, tabular Manrope) on a raised card.
///
/// Read-only, so the figure has no ground of its own and the accent stays
/// with the actions. A screen reader hears the label, then the figure.
class StatTile extends StatelessWidget {
  final String label;
  final String value;

  const StatTile({required this.label, required this.value, super.key});

  @override
  Widget build(BuildContext context) {
    return RaisedCard(
      child: Semantics(
        container: true,
        label: label,
        value: value,
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              RollingFigure(
                value,
                style: AppTypography.headlineFigures(
                  fontSize: AppFontSize.headlineLarge,
                  fontWeight: FontWeight.w600,
                  color: textPrimaryColor(context),
                ),
              ),
              const SizedBox(height: AppSpacing.xxs),
              Text(
                label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: textSecondaryColor(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
