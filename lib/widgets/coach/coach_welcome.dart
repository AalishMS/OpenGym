import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/coach_chat.dart';
import '../../services/coach/coach_insights.dart';
import '../../theme/app_theme.dart';
import '../../theme/spacing.dart';
import '../../utils/statistics_format.dart';

/// A starting question for an empty chat, with what kind of help it asks for.
class CoachSuggestion {
  final String prompt;
  final String hint;

  /// Opens the photo picker instead of sending [prompt].
  final bool photo;

  const CoachSuggestion(this.prompt, this.hint, {this.photo = false});
}

const CoachSuggestion _fromPhoto = CoachSuggestion(
  'Copy a program from a photo',
  'A screenshot or a page works too',
  photo: true,
);

/// For a split that has plans.
const List<CoachSuggestion> kCoachSuggestions = [
  CoachSuggestion('Which muscles am I neglecting?', 'Look at your weekly sets'),
  CoachSuggestion(
    'Make my workouts fit in 45 minutes',
    'Trim and pair up exercises',
  ),
  CoachSuggestion('Swap exercises for a sore shoulder', 'Adjust your plans'),
  _fromPhoto,
];

/// For a split with none yet.
const List<CoachSuggestion> kCoachFirstSuggestions = [
  CoachSuggestion('Build me a plan', 'Answer a question or two first'),
  CoachSuggestion('Build a 4-day upper/lower', 'Start with a common split'),
  _fromPhoto,
];

/// What the Coach shows before the first question: what it noticed in the
/// log, the chat to go on with, and a few ways to begin.
class CoachWelcome extends StatelessWidget {
  final String? splitName;
  final int? planCount;
  final List<CoachInsight> insights;
  final CoachChat? lastChat;

  /// Nothing about the user is saved yet, so the Coach offers to ask.
  final bool introduces;

  final ValueChanged<String>? onAsk;
  final VoidCallback? onPhoto;
  final ValueChanged<CoachChat> onContinue;
  final VoidCallback onAboutYou;

  const CoachWelcome({
    super.key,
    required this.splitName,
    required this.planCount,
    required this.insights,
    required this.lastChat,
    required this.introduces,
    required this.onAsk,
    required this.onPhoto,
    required this.onContinue,
    required this.onAboutYou,
  });

  /// What the Coach will read, in plain words.
  String get _scope {
    final plans = switch (planCount) {
      null || 0 => 'your plans',
      1 => 'your 1 plan',
      final count => 'your $count plans',
    };
    final where = splitName == null ? '' : ' in $splitName';
    return 'The Coach reads $plans$where and the workouts it needs, and '
        'sends them to Google with your own key. Nothing changes until you '
        'review and apply it.';
  }

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final last = lastChat;
    final suggestions =
        planCount == 0 ? kCoachFirstSuggestions : kCoachSuggestions;
    final onAsk = this.onAsk;

    List<Widget> section(String title, List<Widget> rows) => [
      const SizedBox(height: AppSpacing.xl),
      Semantics(
        header: true,
        child: Text(
          title,
          style: textTheme.labelMedium?.copyWith(color: secondary),
        ),
      ),
      const SizedBox(height: AppSpacing.xs),
      ...rows,
    ];

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'What should we work on?',
            style: textTheme.headlineMedium?.copyWith(
              color: textPrimaryColor(context),
            ),
          ),
          if (insights.isNotEmpty)
            ...section('From your log', [
              for (final insight in insights)
                CoachPromptRow(
                  key: ValueKey('coach-insight-${insight.kind.name}'),
                  icon: _iconOf(insight.kind),
                  title: insight.title,
                  detail: insight.detail,
                  onTap: onAsk == null ? null : () => onAsk(insight.prompt),
                ),
            ]),
          if (last != null)
            ...section('Last chat', [
              CoachPromptRow(
                key: const ValueKey('coach-continue'),
                icon: LucideIcons.history,
                title: last.title,
                detail: 'Continue from ${formatDayMonth(last.updatedAt)}',
                onTap: () => onContinue(last),
              ),
            ]),
          ...section('Try asking', [
            if (introduces)
              CoachPromptRow(
                key: const ValueKey('coach-introduce'),
                icon: LucideIcons.userRound,
                title: 'Tell the Coach about you',
                detail: 'Your goal, days, equipment and injuries',
                onTap: onAboutYou,
              ),
            for (final suggestion in suggestions)
              CoachPromptRow(
                icon:
                    suggestion.photo
                        ? LucideIcons.imagePlus
                        : LucideIcons.messageSquareText,
                title: suggestion.prompt,
                detail: suggestion.hint,
                onTap:
                    suggestion.photo
                        ? onPhoto
                        : onAsk == null
                        ? null
                        : () => onAsk(suggestion.prompt),
              ),
          ]),
          const SizedBox(height: AppSpacing.xl),
          Text(_scope, style: textTheme.bodySmall?.copyWith(color: secondary)),
        ],
      ),
    );
  }

  static IconData _iconOf(CoachInsightKind kind) => switch (kind) {
    CoachInsightKind.comeback => LucideIcons.calendarClock,
    CoachInsightKind.lastWorkout => LucideIcons.clipboardCheck,
    CoachInsightKind.declining => LucideIcons.trendingDown,
    CoachInsightKind.stalled => LucideIcons.moveRight,
    CoachInsightKind.missingMuscle => LucideIcons.circleDashed,
    CoachInsightKind.blockEnding => LucideIcons.flag,
    CoachInsightKind.improving => LucideIcons.trendingUp,
  };
}

/// Something to ask the Coach, as a plain row between hairlines.
class CoachPromptRow extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? detail;
  final VoidCallback? onTap;

  const CoachPromptRow({
    required this.icon,
    required this.title,
    required this.onTap,
    this.detail,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final enabled = onTap != null;
    final accent = accentColor(context);
    final secondary = textSecondaryColor(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: hairlineColor(context))),
      ),
      child: MergeSemantics(
        child: Semantics(
          button: true,
          enabled: enabled,
          child: InkWell(
            onTap: onTap,
            splashColor: accent.withAlpha(36),
            highlightColor: accent.withAlpha(18),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Row(
                children: [
                  ExcludeSemantics(
                    child: Icon(
                      icon,
                      size: 18,
                      color: enabled ? accent : secondary,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.titleMedium?.copyWith(
                            color:
                                enabled ? textPrimaryColor(context) : secondary,
                          ),
                        ),
                        if (detail != null)
                          Text(
                            detail!,
                            style: textTheme.bodySmall?.copyWith(
                              color: secondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
