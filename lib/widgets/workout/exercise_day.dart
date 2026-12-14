import 'package:flutter/material.dart';

import '../../services/load_mode.dart';
import '../../services/load_progression.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../app_button.dart';
import '../raised_card.dart';

/// What an exercise in a live workout shows beyond its rows: the plan's
/// guidance, its superset round, today's progression suggestion and today's
/// changes. Null fields show nothing.
class ExerciseDay {
  /// `3 x 8-12 · RIR 2 · Rest 2-3 min`.
  final String? guidance;

  /// `Superset A · Round 2 of 3`.
  final String? supersetLabel;

  /// The superset's round just finished: rest before the next.
  final bool restAfterRound;

  /// The workout's next set, when it is in this exercise.
  final int? nextSet;

  final ProgressionSuggestion? suggestion;
  final LoadMode loadMode;

  /// Rows can be confirmed: a draft that can be logged now, not a log or a
  /// week that cannot start.
  final bool live;
  final bool skipped;
  final bool deferred;

  /// The exercise this one stands in for today.
  final String? swappedFrom;

  /// In a superset the plan made, broken for today.
  final bool unlinked;
  final bool inPlanSuperset;

  /// The rows the log Previous comes from left out, where they sat (see
  /// `WorkoutToday.alignPrevious`). Those rows have no Previous.
  final List<int> previousOmitted;

  const ExerciseDay({
    this.guidance,
    this.supersetLabel,
    this.restAfterRound = false,
    this.nextSet,
    this.suggestion,
    this.loadMode = LoadMode.weight,
    this.live = false,
    this.skipped = false,
    this.deferred = false,
    this.swappedFrom,
    this.unlinked = false,
    this.inPlanSuperset = false,
    this.previousOmitted = const [],
  });
}

/// The workout's handlers for [ExerciseDay], by exercise index.
class ExerciseDayActions {
  final void Function(int exercise, int set, bool done) onToggleDone;

  /// Marks every filled-in pending row of the exercise done.
  final void Function(int exercise) onConfirmExercise;
  final void Function(int exercise, bool skipped) onSkip;
  final void Function(int exercise) onDoLater;
  final void Function(int exercise) onSwapToday;
  final void Function(int exercise) onUndoSwap;
  final void Function(int exercise, bool unlinked) onUnlink;
  final void Function(int exercise) onChooseLoadMode;
  final void Function(int exercise) onApplySuggestion;
  final void Function(int exercise) onKeepSuggestion;

  const ExerciseDayActions({
    required this.onToggleDone,
    required this.onConfirmExercise,
    required this.onSkip,
    required this.onDoLater,
    required this.onSwapToday,
    required this.onUndoSwap,
    required this.onUnlink,
    required this.onChooseLoadMode,
    required this.onApplySuggestion,
    required this.onKeepSuggestion,
  });
}

/// A quiet line of text with a leading icon.
class DayNote extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool accent;

  const DayNote({
    super.key,
    required this.icon,
    required this.text,
    this.accent = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = accent ? accentColor(context) : textSecondaryColor(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              text,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}

/// A quiet status line with one action at its right: `Skipped today, not
/// logged · Undo`. It reads like [DayNote] and has no ground of its own.
class DayBanner extends StatelessWidget {
  final IconData icon;
  final String text;
  final String action;
  final VoidCallback onAction;

  const DayBanner({
    super.key,
    required this.icon,
    required this.text,
    required this.action,
    required this.onAction,
  });

  @override
  Widget build(BuildContext context) {
    final color = textSecondaryColor(context);
    return Row(
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            text,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
        TextButton(
          onPressed: onAction,
          style: TextButton.styleFrom(
            foregroundColor: accentColor(context),
            minimumSize: const Size(48, 48),
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          ),
          child: Text(action),
        ),
      ],
    );
  }
}

/// Today's progression suggestion, with an explicit Keep or Apply. It is
/// raised like the workout's other prompts with actions (the gestures hint,
/// the block notices), so the screen has one look for them.
class SuggestionPanel extends StatelessWidget {
  final ProgressionSuggestion suggestion;
  final VoidCallback onApply;
  final VoidCallback onKeep;

  const SuggestionPanel({
    super.key,
    required this.suggestion,
    required this.onApply,
    required this.onKeep,
  });

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      label: 'Suggested: ${suggestion.target}. ${suggestion.reason}',
      child: Container(
        key: const ValueKey('progression-suggestion'),
        margin: const EdgeInsets.only(bottom: AppSpacing.sm),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppSpacing.sm,
          AppSpacing.xs,
          AppSpacing.xs,
        ),
        decoration: raisedDecoration(context),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(
              child: Text(
                'Suggested: ${suggestion.target}',
                style: text.titleSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: AppSpacing.xxs),
            ExcludeSemantics(
              child: Text(
                suggestion.reason,
                style: text.bodySmall?.copyWith(
                  color: textSecondaryColor(context),
                ),
              ),
            ),
            Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.xs,
              children: [
                TextButton(
                  onPressed: onKeep,
                  style: TextButton.styleFrom(
                    foregroundColor: textPrimaryColor(context),
                    minimumSize: const Size(64, 48),
                  ),
                  child: const Text('Keep today'),
                ),
                AppButton.tonal(label: 'Apply', onPressed: onApply),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
