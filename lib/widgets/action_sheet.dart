import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/spacing.dart';
import 'motion/app_modals.dart';

/// Shows a menu that rises from the foot of the screen, where the thumb
/// already is: a plan's, a week's, or an exercise's.
Future<void> showActionSheet(
  BuildContext context,
  ActionSheet Function(BuildContext sheet) builder,
) => showAppSheet<void>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  showDragHandle: true,
  builder: builder,
);

/// What a menu is about, then its [actions] under a hairline rule. A second
/// rule sets the [destructive] one apart at the foot.
class ActionSheet extends StatelessWidget {
  final String title;

  /// A quiet second line, such as the block a week belongs to.
  final String? detail;

  /// Stands before the title: a plan's colour bar.
  final Widget? marker;
  final List<ActionSheetRow> actions;
  final ActionSheetRow? destructive;

  const ActionSheet({
    super.key,
    required this.title,
    required this.actions,
    this.detail,
    this.marker,
    this.destructive,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final rule = Divider(
      height: 1,
      thickness: 1,
      color: hairlineColor(context),
    );
    return SingleChildScrollView(
      // The drag handle spaces the top, and the header and the rows carry
      // their own side padding, so the rules run full-bleed.
      padding: EdgeInsets.only(
        bottom: MediaQuery.paddingOf(context).bottom + AppSpacing.md,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              0,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Row(
              children: [
                if (marker != null) ...[
                  marker!,
                  const SizedBox(width: AppSpacing.md),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleSmall?.copyWith(
                            color: textPrimaryColor(context),
                          ),
                        ),
                      ),
                      if (detail != null) ...[
                        const SizedBox(height: AppSpacing.xxs),
                        Text(
                          detail!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: textSecondaryColor(context),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          rule,
          ...actions,
          if (destructive != null) ...[
            if (actions.isNotEmpty) rule,
            destructive!,
          ],
        ],
      ),
    );
  }
}

/// One action of an [ActionSheet]. A tap closes the sheet, then does it.
///
/// A strip rather than a filled button or a pill with an outline: the rows stay
/// quiet under the header, and the destructive one is set apart by its colour
/// and a rule. The splash stays square because the row is a full-bleed strip,
/// not a rounded box.
class ActionSheetRow extends StatelessWidget {
  final IconData icon;
  final String label;

  /// What it is set to now, at the end of the row, so reading it takes no
  /// tap.
  final Widget? trailing;
  final bool destructive;
  final VoidCallback onTap;

  const ActionSheetRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.trailing,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = destructive ? errorColor(context) : textPrimaryColor(context);
    return InkWell(
      onTap: () {
        Navigator.pop(context);
        onTap();
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: AppSpacing.md,
            horizontal: AppSpacing.lg,
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: color),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  label,
                  style: Theme.of(
                    context,
                  ).textTheme.bodyMedium?.copyWith(color: color),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: AppSpacing.md),
                trailing!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
