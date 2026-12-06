import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/spacing.dart';

/// A popup menu row's content: a leading Lucide icon and its label, drawn the
/// way the block menu and the plan action sheet draw theirs, so every menu in
/// the app reads as one family. A [destructive] row takes the error colour for
/// icon and label; put [MenuActionLabel.divider] before it to set it apart.
class MenuActionLabel extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool destructive;

  const MenuActionLabel({
    super.key,
    required this.icon,
    required this.label,
    this.destructive = false,
  });

  /// The hairline rule that sets a destructive row apart from the rest.
  static const PopupMenuDivider divider = PopupMenuDivider(
    height: AppSpacing.sm + 1,
  );

  @override
  Widget build(BuildContext context) {
    final error = errorColor(context);
    return Row(
      children: [
        Icon(icon, size: 18, color: destructive ? error : accentColor(context)),
        const SizedBox(width: AppSpacing.md),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w500,
              color: destructive ? error : textPrimaryColor(context),
            ),
          ),
        ),
      ],
    );
  }
}
