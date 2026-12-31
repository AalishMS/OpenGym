import 'package:flutter/widgets.dart';

import '../../models/workout_session.dart';
import '../../utils/format.dart';
import '../../utils/workout_context.dart';
import '../confirm_dialog.dart';

/// The workout screen's yes-or-no questions. Each returns true only when the
/// user chose to go ahead; dismissing a dialog is the same as Cancel.
abstract final class WorkoutConfirmDialogs {
  /// Start asks first when [conflict], another workout, still has a running
  /// timer saved: starting this one pauses it.
  static Future<bool> pauseOtherAndStart(
    BuildContext context,
    WorkoutSession conflict,
  ) => showConfirmDialog(
    context,
    title: 'Start this workout?',
    message:
        'The timer for ${titleCase(conflict.planName)} '
        '(${workoutContext(conflict)}) is still running. It will be '
        'paused, and the sets logged there are kept.',
    action: 'Pause and start',
  );

  /// Discard workout: removes [draft]'s sets and elapsed time.
  static Future<bool> discard(BuildContext context, WorkoutSession draft) {
    final elapsed = draft.elapsedSeconds();
    return showConfirmDialog(
      context,
      title: 'Discard workout?',
      message:
          'The sets you entered'
          '${elapsed > 0 ? ' and ${formatDuration(elapsed)} on the clock' : ''} '
          'will be removed. History and records won\'t change.',
      action: 'Discard',
      destructive: true,
    );
  }

  /// Continue on a logged workout's notice: keeps the log and moves the plan
  /// on to its next week.
  static Future<bool> continueCompleted(BuildContext context) =>
      showConfirmDialog(
        context,
        title: 'Continue to the next week?',
        message: 'This workout stays in History, and the plan moves on.',
        action: 'Continue',
      );
}
