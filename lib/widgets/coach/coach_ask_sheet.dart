import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/spacing.dart';
import '../motion/app_modals.dart';
import '../sheet_kit.dart';
import 'coach_button.dart';
import 'coach_welcome.dart';

/// The questions someone has about one exercise with the bar in front of
/// them. Picking one opens the Coach with it.
Future<void> showCoachAskSheet(
  BuildContext context, {
  required String exercise,
}) async {
  final prompt = await showAppSheet<String>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) {
      Widget ask(IconData icon, String title, String detail, String prompt) =>
          CoachPromptRow(
            icon: icon,
            title: title,
            detail: detail,
            onTap: () => Navigator.of(sheet).pop(prompt),
          );
      return ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(
          kSheetGutter,
          0,
          kSheetGutter,
          AppSpacing.xl + MediaQuery.paddingOf(sheet).bottom,
        ),
        children: [
          SheetHeader(title: 'Ask the Coach', description: exercise),
          const SizedBox(height: AppSpacing.md),
          ask(
            LucideIcons.scale,
            'What should I aim for today?',
            'Weight and reps, from your last workouts',
            'What weight and reps should I aim for on $exercise today?',
          ),
          ask(
            LucideIcons.arrowLeftRight,
            'What can I do instead?',
            'If the equipment is taken or something hurts',
            'What can I do instead of $exercise today?',
          ),
          ask(
            LucideIcons.listChecks,
            'How do I do it well?',
            'Setup and a few cues',
            'How do I do $exercise well? Give me the setup and the main cues.',
          ),
          ask(
            LucideIcons.trendingUp,
            'How is it going?',
            'Its history and what to change',
            'How is my $exercise going over time, and what should I change?',
          ),
        ],
      );
    },
  );
  if (prompt == null || !context.mounted) return;
  await openCoach(context, prompt: prompt);
}
