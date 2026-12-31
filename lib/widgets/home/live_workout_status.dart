import 'package:flutter/material.dart';

import '../../services/hive_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/spacing.dart';
import '../workout/session_clock.dart';

/// The state of the workout under way and its clock, over the plan's name on
/// Home's launcher.
///
/// It follows the live-session index itself, so a pause from the notification
/// shows here without Home rebuilding.
class LiveWorkoutStatus extends StatelessWidget {
  const LiveWorkoutStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final index = HiveService.liveSessionIndex();
    final labelStyle = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(color: textSecondaryColor(context));
    return ListenableBuilder(
      listenable: index,
      builder: (context, _) {
        // The timer is optional: a workout with sets ticked and no clock is
        // as much in progress as a timed one.
        final session = index.underway;
        final timed = session != null && session.hasStarted;
        return Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          children: [
            Text(
              timed && !session.isTimerRunning ? 'Paused' : 'In progress',
              style: labelStyle,
            ),
            if (timed)
              SessionTicker(
                session: session,
                builder:
                    (context, elapsed) => SessionClock(
                      elapsed: elapsed,
                      session: session,
                      style: AppTypography.figures(
                        fontSize: AppFontSize.bodyLarge,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
              ),
          ],
        );
      },
    );
  }
}
