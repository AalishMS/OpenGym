import 'package:flutter/material.dart';

import '../../theme/spacing.dart';
import '../action_progress.dart';
import '../motion/collapsible.dart';
import '../motion/patient_progress.dart';

/// The log's progress line, for work in flight: saving, starting or pausing
/// the clock, logging, changing blocks. It opens only for work still going
/// after a beat, so a save done within a frame or two never shoves the log.
/// It belongs to its plan's page, so it slides with the log when another
/// plan is swiped in while a save is still running.
class WorkoutProgressLine extends StatelessWidget {
  /// What is in flight, or null when nothing is.
  final String? label;

  const WorkoutProgressLine({super.key, required this.label});

  @override
  Widget build(BuildContext context) {
    final label = this.label;
    return PatientProgress(
      fold: true,
      child:
          label != null
              ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  child: ActionProgress(label),
                ),
              )
              : null,
    );
  }
}

/// The save error under the progress line, with Retry. It folds open and
/// closed rather than shoving the log, and keeps the last [message] while
/// it folds away after a retry.
class WorkoutSaveErrorLine extends StatelessWidget {
  final bool open;
  final String message;

  /// Null while a save is running.
  final VoidCallback? onRetry;

  const WorkoutSaveErrorLine({
    super.key,
    required this.open,
    required this.message,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Collapsible(
      open: open,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
        child: Row(
          children: [
            Expanded(child: Semantics(liveRegion: true, child: Text(message))),
            TextButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}
