import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../providers/coach_provider.dart';
import '../../services/coach/coach_client.dart';
import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../motion/entrance.dart';
import '../motion/state_switcher.dart';
import '../raised_card.dart';
import 'coach_chart_view.dart';
import 'coach_pill.dart';
import 'coach_rich_text.dart';

/// One chat line. The conversation reads like a training log rather than a
/// messenger: each question is a line marked with the accent, and the Coach's
/// answer follows under its name, with its charts and proposal card.
class CoachChatEntry extends StatelessWidget {
  final CoachEntry entry;
  final VoidCallback? onReview;
  final VoidCallback? onAskAgain;
  final VoidCallback? onRetry;
  final VoidCallback? onChangeKey;

  /// Takes back what the answer added to the user's profile.
  final VoidCallback? onForget;

  /// Sends one of the answer's suggested next questions. Null once the chat
  /// has moved past it, which hides them.
  final ValueChanged<String>? onFollowUp;

  /// The answer has just taken its draft's place, so what the draft didn't
  /// have (a chart, a proposal, the next questions) arrives.
  final bool arriving;

  const CoachChatEntry({
    required this.entry,
    this.onReview,
    this.onAskAgain,
    this.onRetry,
    this.onChangeKey,
    this.onForget,
    this.onFollowUp,
    this.arriving = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    return switch (entry.role) {
      CoachEntryRole.user => _UserBubble(entry: entry),
      CoachEntryRole.coach => _CoachReply(
        entry: entry,
        onReview: onReview,
        onAskAgain: onAskAgain,
        onForget: onForget,
        onFollowUp: onFollowUp,
        arriving: arriving,
      ),
      CoachEntryRole.failure => _FailureNotice(
        entry: entry,
        onRetry: onRetry,
        onChangeKey: onChangeKey,
      ),
    };
  }
}

class _UserBubble extends StatelessWidget {
  final CoachEntry entry;

  const _UserBubble({required this.entry});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final count = entry.imageCount;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.only(
        left: AppSpacing.md,
        top: AppSpacing.xxs,
        bottom: AppSpacing.xxs,
      ),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: accentColor(context), width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            label: 'You said',
            child: Text(
              entry.text,
              style: textTheme.titleMedium?.copyWith(
                color: textPrimaryColor(context),
              ),
            ),
          ),
          if (entry.images.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final (index, image) in entry.images.indexed)
                  CoachPhoto(
                    image: image,
                    label: 'Photo ${index + 1} of $count',
                    size: 96,
                  ),
              ],
            ),
          ] else if (count > 0)
            Text(
              count == 1 ? 'With a photo' : 'With $count photos',
              style: textTheme.bodySmall?.copyWith(
                color: textSecondaryColor(context),
              ),
            ),
        ],
      ),
    );
  }
}

/// A photo sent, or about to be sent, to the Coach.
class CoachPhoto extends StatelessWidget {
  final CoachImage image;
  final String label;
  final double size;

  const CoachPhoto({
    required this.image,
    required this.label,
    required this.size,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipRRect(
      borderRadius: AppRadius.control,
      child: Image.memory(
        image.bytes,
        width: size,
        height: size,
        cacheWidth: pixels,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        semanticLabel: label,
        // A format Google reads and this phone can't draw.
        errorBuilder:
            (context, _, _) => Container(
              width: size,
              height: size,
              color: controlFillColor(context),
              alignment: Alignment.center,
              child: Icon(
                LucideIcons.image,
                size: 20,
                color: textSecondaryColor(context),
                semanticLabel: label,
              ),
            ),
      ),
    );
  }
}

/// "Coach", above each answer and the progress line.
class CoachSpeakerLabel extends StatelessWidget {
  const CoachSpeakerLabel({super.key});

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Text(
        'Coach',
        style: Theme.of(
          context,
        ).textTheme.labelMedium?.copyWith(color: accentColor(context)),
      ),
    );
  }
}

/// The answer while it is on its way: what the Coach is doing, and the reply
/// as far as it is written.
class CoachPendingReply extends StatelessWidget {
  final CoachProgress progress;

  const CoachPendingReply({required this.progress, super.key});

  /// What the Coach is doing, or null while the reply itself says enough.
  static String? statusOf(CoachProgress progress) => switch (progress.stage) {
    CoachStage.thinking => 'Reading your training',
    CoachStage.lookingUp => progress.lookingUp ?? 'Checking your workouts',
    CoachStage.replying => null,
    CoachStage.planning => 'Writing the plan',
  };

  @override
  Widget build(BuildContext context) {
    final status = statusOf(progress);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const CoachSpeakerLabel(),
        const SizedBox(height: AppSpacing.xs),
        if (progress.draft.isNotEmpty)
          // Read out once it is whole, not again at every word.
          ExcludeSemantics(child: CoachRichText(progress.draft)),
        if (status != null) ...[
          if (progress.draft.isNotEmpty) const SizedBox(height: AppSpacing.md),
          Semantics(
            liveRegion: true,
            label: 'The Coach is working: $status',
            child: ExcludeSemantics(
              child: Row(
                children: [
                  SizedBox.square(
                    dimension: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accentColor(context),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: StateSwitcher(
                      child: Text(
                        status,
                        key: ValueKey(status),
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: textSecondaryColor(context),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _CoachReply extends StatelessWidget {
  final CoachEntry entry;
  final VoidCallback? onReview;
  final VoidCallback? onAskAgain;
  final VoidCallback? onForget;
  final ValueChanged<String>? onFollowUp;
  final bool arriving;

  const _CoachReply({
    required this.entry,
    required this.arriving,
    this.onReview,
    this.onAskAgain,
    this.onForget,
    this.onFollowUp,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final proposal = entry.proposal;
    final onFollowUp = this.onFollowUp;
    final extras = <Widget>[
      for (final chart in entry.charts) CoachChartView(chart),
      if (proposal != null)
        CoachProposalCard(
          item: proposal,
          onReview: onReview,
          onAskAgain: onAskAgain,
        ),
      if (entry.remembered.isNotEmpty)
        _Remembered(
          facts: entry.remembered,
          forgotten: entry.forgotten,
          onForget: onForget,
        ),
      if (onFollowUp != null && entry.followUps.isNotEmpty)
        Wrap(
          key: const ValueKey('coach-follow-ups'),
          spacing: AppSpacing.sm,
          children: [
            for (final question in entry.followUps)
              CoachPill(label: question, onTap: () => onFollowUp(question)),
          ],
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const CoachSpeakerLabel(),
        const SizedBox(height: AppSpacing.xs),
        if (entry.text.isNotEmpty)
          Semantics(
            label: 'Coach said',
            // Copying a line of advice, or a plan written out in words.
            child: SelectionArea(child: CoachRichText(entry.text)),
          ),
        if (entry.planUnusable) ...[
          if (entry.text.isNotEmpty) const SizedBox(height: AppSpacing.sm),
          Text(
            "The Coach suggested a plan that couldn't be used. Try asking "
            'again, maybe more simply.',
            style: textTheme.bodyMedium?.copyWith(
              color: textSecondaryColor(context),
            ),
          ),
        ],
        for (final (index, extra) in extras.indexed) ...[
          const SizedBox(height: AppSpacing.md),
          Entrance(animate: arriving, index: index, child: extra),
        ],
      ],
    );
  }
}

/// What an answer added to the user's profile, with a way to take it back.
class _Remembered extends StatelessWidget {
  final List<String> facts;
  final bool forgotten;
  final VoidCallback? onForget;

  const _Remembered({
    required this.facts,
    required this.forgotten,
    required this.onForget,
  });

  @override
  Widget build(BuildContext context) {
    final secondary = textSecondaryColor(context);
    return Row(
      children: [
        ExcludeSemantics(
          child: Icon(
            forgotten ? LucideIcons.bookmarkX : LucideIcons.bookmarkCheck,
            size: 16,
            color: secondary,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            forgotten
                ? 'Not kept in About you'
                : 'Saved to About you: ${facts.join(' ')}',
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: secondary),
          ),
        ),
        if (!forgotten && onForget != null)
          TextButton(onPressed: onForget, child: const Text('Undo')),
      ],
    );
  }
}

/// "Push Pull Legs · 2 plans changed, 1 added" with `Review`, or the stale
/// prompt with `Ask again`.
class CoachProposalCard extends StatelessWidget {
  final CoachProposalItem item;
  final VoidCallback? onReview;
  final VoidCallback? onAskAgain;

  const CoachProposalCard({
    required this.item,
    this.onReview,
    this.onAskAgain,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final (status, action) = switch (item.status) {
      // The answer above can read as if the change were made.
      CoachProposalStatus.pending => (
        'Not saved yet',
        TextButton(onPressed: onReview, child: const Text('Review')),
      ),
      CoachProposalStatus.applied => (
        item.appliedPartly ? 'Applied some changes' : 'Applied',
        null,
      ),
      CoachProposalStatus.discarded => ('Discarded', null),
      CoachProposalStatus.stale => (
        'Plans changed. Ask again with the latest?',
        TextButton(onPressed: onAskAgain, child: const Text('Ask again')),
      ),
    };

    return Container(
      decoration: raisedDecoration(context),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          Icon(
            LucideIcons.clipboardList,
            size: 20,
            color: accentColor(context),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.splitName} · ${item.summary}',
                  style: textTheme.bodyMedium?.copyWith(
                    color: textPrimaryColor(context),
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  status,
                  style: textTheme.bodySmall?.copyWith(color: secondary),
                ),
              ],
            ),
          ),
          if (action != null) ...[const SizedBox(width: AppSpacing.sm), action],
        ],
      ),
    );
  }
}

class _FailureNotice extends StatelessWidget {
  final CoachEntry entry;
  final VoidCallback? onRetry;
  final VoidCallback? onChangeKey;

  const _FailureNotice({required this.entry, this.onRetry, this.onChangeKey});

  @override
  Widget build(BuildContext context) {
    final kind = entry.failure;
    final retryable = switch (kind) {
      CoachFailureKind.noConnection ||
      CoachFailureKind.unavailable ||
      CoachFailureKind.upstream => true,
      _ => false,
    };
    final error = errorColor(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.sm,
        AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: error),
        borderRadius: AppRadius.card,
      ),
      child: Row(
        children: [
          Icon(LucideIcons.circleAlert, size: 18, color: error),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                entry.text,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: textPrimaryColor(context),
                ),
              ),
            ),
          ),
          if ((kind?.needsKey ?? false) && onChangeKey != null)
            TextButton(onPressed: onChangeKey, child: const Text('Change key'))
          else if (retryable && onRetry != null)
            TextButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      ),
    );
  }
}
