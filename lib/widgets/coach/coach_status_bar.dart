import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/breakpoints.dart';
import '../../theme/spacing.dart';
import '../motion/state_switcher.dart';

/// The model the Coach is on, on the app bar's ground under the Coach's
/// title. Google names the model that answered, so it is unknown until the
/// first message, and shows the fallback if one answered.
class CoachStatusBar extends StatelessWidget {
  final String? model;

  const CoachStatusBar({required this.model, super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final model = this.model;

    final Widget content =
        model == null
            ? Text(
              key: const ValueKey('coach-status-waiting'),
              'Using your own Google AI Studio key.',
              style: textTheme.bodySmall?.copyWith(color: secondary),
            )
            : _ModelLabel(
              key: const ValueKey('coach-status-known'),
              model: model,
            );

    return Container(
      key: const ValueKey('coach-status'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: surfaceColor(context),
        border: Border(bottom: BorderSide(color: hairlineColor(context))),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Breakpoints.expanded),
          // The first answer names the model: the line crosses to it.
          child: Align(
            alignment: Alignment.centerLeft,
            child: StateSwitcher(animateSize: true, child: content),
          ),
        ),
      ),
    );
  }
}

class _ModelLabel extends StatelessWidget {
  final String model;

  const _ModelLabel({required this.model, super.key});

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryColor(context);
    final style = Theme.of(context).textTheme.bodySmall;
    return Semantics(
      label: 'Currently on $model',
      child: ExcludeSemantics(
        child: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: 'Currently on ',
                style: style?.copyWith(color: secondary),
              ),
              TextSpan(
                text: model,
                style: AppTypography.trainingData(
                  fontSize: AppFontSize.labelMedium,
                  fontWeight: FontWeight.w600,
                  color: textPrimaryColor(context),
                ),
              ),
            ],
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
