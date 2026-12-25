import 'package:flutter/material.dart';

import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../app_button.dart';
import '../motion/app_modals.dart';

enum UnfinishedChoice { finish, discard }

/// Asks what happens to the [workouts] still open in a plan about to be
/// deleted, which hold [setsDone] sets. [untouched] of them have none marked
/// done, so there is nothing to finish in those. Null keeps the plan.
Future<UnfinishedChoice?> showDeletePlanDialog(
  BuildContext context, {
  required String planName,
  required int workouts,
  required int setsDone,
  required int untouched,
}) => showAppDialog<UnfinishedChoice>(
  context: context,
  builder:
      (dialog) => AlertDialog(
        scrollable: true,
        title: const Text('Delete plan?'),
        content: Text(
          [
            workouts == 1
                ? '“$planName” has an unfinished workout with '
                    '${countOf(setsDone, 'set')} done. Finish it to keep it in '
                    'History, or discard it.'
                : '“$planName” has $workouts unfinished workouts with '
                    '${countOf(setsDone, 'set')} done. Finish them to keep them '
                    'in History, or discard them.',
            if (untouched > 0)
              '${untouched == 1 ? 'One has' : '$untouched have'} no sets marked '
                  'done and will be discarded either way.',
          ].join('\n\n'),
        ),
        actions: [
          SizedBox(
            width: double.infinity,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppButton.primary(
                  label: 'Finish and delete plan',
                  onPressed:
                      () => Navigator.pop(dialog, UnfinishedChoice.finish),
                ),
                const SizedBox(height: AppSpacing.sm),
                AppButton.destructive(
                  label: 'Discard and delete plan',
                  onPressed:
                      () => Navigator.pop(dialog, UnfinishedChoice.discard),
                ),
                const SizedBox(height: AppSpacing.xs),
                AppButton.text(
                  label: 'Cancel',
                  onPressed: () => Navigator.pop(dialog),
                ),
              ],
            ),
          ),
        ],
      ),
);
