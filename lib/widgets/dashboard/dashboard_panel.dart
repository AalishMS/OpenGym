import 'package:flutter/material.dart';

import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../raised_card.dart';

/// The raised card every dashboard panel sits in: a sentence-case title (set
/// like Home's *Your plans*) over a hairline, an optional caption and action
/// beside it, then the panel's content.
///
/// It is a [RaisedCard], so rows inside it that take a tap draw their ink on
/// the card rather than under it.
class DashboardPanel extends StatelessWidget {
  final String title;
  final Widget child;

  /// A short note beside the title, such as a count, in secondary ink.
  final String? caption;

  /// The panel's one action, after [caption].
  final Widget? action;

  const DashboardPanel({
    required this.title,
    required this.child,
    this.caption,
    this.action,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: textTheme.titleMedium?.copyWith(
          color: textPrimaryColor(context),
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final note =
        caption == null
            ? null
            : Text(
              caption!,
              style: textTheme.bodySmall?.copyWith(
                color: textSecondaryColor(context),
              ),
            );
    // Past 120% text the title takes the whole width and the caption and
    // action wrap under it, so neither squeezes the other into clipping.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.2;

    return RaisedCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            constraints: const BoxConstraints(minHeight: 56),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.xs,
            ),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: hairlineColor(context))),
            ),
            alignment: Alignment.centerLeft,
            child:
                stacked
                    ? Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.xs,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          heading,
                          if (note != null || action != null) ...[
                            const SizedBox(height: AppSpacing.xs),
                            Wrap(
                              spacing: AppSpacing.sm,
                              runSpacing: AppSpacing.xs,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [?note, ?action],
                            ),
                          ],
                        ],
                      ),
                    )
                    : Row(
                      children: [
                        Expanded(child: heading),
                        if (note != null) ...[
                          const SizedBox(width: AppSpacing.sm),
                          note,
                        ],
                        if (action != null) ...[
                          const SizedBox(width: AppSpacing.sm),
                          action!,
                        ],
                      ],
                    ),
          ),
          Padding(padding: const EdgeInsets.all(AppSpacing.md), child: child),
        ],
      ),
    );
  }
}

/// Placeholder line for a panel with nothing to show yet.
class DashboardEmptyLine extends StatelessWidget {
  final String message;

  const DashboardEmptyLine(this.message, {super.key});

  @override
  Widget build(BuildContext context) {
    return Text(
      message,
      style: Theme.of(
        context,
      ).textTheme.bodyMedium?.copyWith(color: textSecondaryColor(context)),
    );
  }
}

/// The rows of a panel, ruled by square hairlines between them rather than
/// set on grounds of their own.
class DashboardRows extends StatelessWidget {
  final List<Widget> children;

  const DashboardRows({required this.children, super.key});

  @override
  Widget build(BuildContext context) {
    final rule = BorderSide(color: hairlineColor(context));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++)
          DecoratedBox(
            decoration: BoxDecoration(
              border: i == 0 ? null : Border(top: rule),
            ),
            child: children[i],
          ),
      ],
    );
  }
}

/// Phrases joined the way a screen reader should hear them: the visible
/// words, with a comma where the line shows a dot.
String spokenPhrases(Iterable<String> phrases) => phrases.join(', ');
