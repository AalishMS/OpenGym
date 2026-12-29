import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';

/// A pill in the Coach: a suggested next question, or one choice of several
/// in its profile. The visible pill is compact; the tap target keeps 48px.
class CoachPill extends StatelessWidget {
  final String label;

  /// Null for an action rather than a choice.
  final bool? selected;
  final VoidCallback? onTap;

  const CoachPill({
    required this.label,
    required this.onTap,
    this.selected,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final settle = AppMotion.of(context, AppMotion.quick);
    final chosen = selected ?? false;
    return Semantics(
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: label,
      // Excluding the InkWell's own node drops its tap action too, so the
      // pill offers it here.
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: AppRadius.pill,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: AnimatedContainer(
              duration: settle,
              curve: AppMotion.curve,
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color:
                    chosen
                        ? accentFillColor(context)
                        : controlFillColor(context),
                borderRadius: AppRadius.pill,
              ),
              child: AnimatedDefaultTextStyle(
                duration: settle,
                curve: AppMotion.curve,
                style: (Theme.of(context).textTheme.labelLarge ??
                        const TextStyle())
                    .copyWith(
                      fontSize: AppFontSize.titleSmall,
                      fontWeight: FontWeight.w600,
                      color:
                          chosen
                              ? onAccentColor(context)
                              : onTap == null
                              ? textSecondaryColor(context)
                              : textPrimaryColor(context),
                    ),
                child: Text(label),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
