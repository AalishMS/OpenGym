import 'package:flutter/material.dart';

import '../../models/workout_session.dart';
import '../../theme/app_theme.dart';
import '../../utils/format.dart';
import '../../utils/workout_context.dart';
import '../motion/app_modals.dart';

/// The workout screen's yes-or-no questions. Each returns true only when the
/// user chose to go ahead; dismissing a dialog is the same as Cancel.
abstract final class WorkoutConfirmDialogs {
  /// Start asks first when [conflict], another workout, still has a running
  /// timer saved: starting this one pauses it.
  static Future<bool> pauseOtherAndStart(
    BuildContext context,
    WorkoutSession conflict,
  ) async =>
      await showAppDialog<bool>(
        context: context,
        builder:
            (dialogContext) => AlertDialog(
              title: const Text('Start this workout?'),
              content: Text(
                '${titleCase(conflict.planName)}, ${workoutContext(conflict)} still has a saved '
                'running timer. Pause it and start this workout? '
                'Its sets will be kept.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Pause and start'),
                ),
              ],
            ),
      ) ==
      true;

  /// Finish: records the draft with its elapsed [duration], formatted.
  static Future<bool> logWorkout(
    BuildContext context, {
    required String duration,
  }) async {
    return await showAppDialog<bool>(
          context: context,
          builder:
              (dialogContext) => AlertDialog(
                title: const Text('Log workout?'),
                content: Text(
                  'Record this workout with a duration of $duration?',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: const Text('Log workout'),
                  ),
                ],
              ),
        ) ==
        true;
  }

  /// Discard workout: removes [draft]'s sets and elapsed time.
  static Future<bool> discard(
    BuildContext context,
    WorkoutSession draft,
  ) async {
    final duration = formatDuration(draft.elapsedSeconds());
    return await showAppDialog<bool>(
          context: context,
          builder:
              (dialogContext) => AlertDialog(
                title: const Text('Discard workout?'),
                content: Text(
                  'Entered sets and $duration of elapsed time will be removed. '
                  'This workout will not affect history or personal records.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('Cancel'),
                  ),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      backgroundColor: errorColor(context),
                      foregroundColor: onColor(errorColor(context)),
                    ),
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: const Text('Discard'),
                  ),
                ],
              ),
        ) ??
        false;
  }

  /// Continue on a logged workout's notice: keeps the log and moves on to
  /// choosing the next week.
  static Future<bool> continueCompleted(BuildContext context) async =>
      await showAppDialog<bool>(
        context: context,
        builder:
            (dialog) => AlertDialog(
              title: const Text('Continue from this workout?'),
              content: const Text(
                'Keep this completed log and choose the next supplied week.',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialog, true),
                  child: const Text('Continue'),
                ),
              ],
            ),
      ) ==
      true;
}
