import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../theme/spacing.dart';

/// What a screen, or a part of one, says while it has nothing to show: what
/// belongs here, how it gets here and, where there is something to do about
/// it, the way to do it.
///
/// This is a passage in a page that scrolls by itself. [EmptyState.screen]
/// puts the same one in the middle of the space it is given, scrolling when
/// large text outgrows it.
class EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? message;

  /// A button, or a column of them.
  final Widget? action;

  final bool _screen;
  final ScrollController? controller;

  const EmptyState({
    required this.icon,
    required this.title,
    this.message,
    this.action,
    super.key,
  }) : _screen = false,
       controller = null;

  const EmptyState.screen({
    required this.icon,
    required this.title,
    this.message,
    this.action,
    this.controller,
    super.key,
  }) : _screen = true;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final passage = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: secondary),
            const SizedBox(height: AppSpacing.lg),
            Semantics(
              header: true,
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: textTheme.headlineSmall,
              ),
            ),
            if (message != null) ...[
              const SizedBox(height: AppSpacing.sm),
              // Narrower than the buttons, so a second line is a line and not
              // the last word of the first.
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.textScalerOf(context).scale(280),
                ),
                child: Text(
                  message!,
                  textAlign: TextAlign.center,
                  style: textTheme.bodyMedium?.copyWith(color: secondary),
                ),
              ),
            ],
            if (action != null) ...[
              const SizedBox(height: AppSpacing.xl),
              action!,
            ],
          ],
        ),
      ),
    );
    if (!_screen) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: passage,
      );
    }
    return Center(
      child: SingleChildScrollView(
        controller: controller,
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: passage,
      ),
    );
  }
}
