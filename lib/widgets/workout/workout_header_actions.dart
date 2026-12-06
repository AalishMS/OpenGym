import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../menu_action_label.dart';

/// Start, pause or resume the session clock. A fresh log gets the one
/// labelled, filled action in the header, since Start is what it is waiting
/// for. Once the clock has run the control shrinks to a square: filled to
/// resume, outlined to pause, so Finish reads as the next move.
class WorkoutTimerButton extends StatelessWidget {
  final bool running;
  final bool compact;

  /// Whether the clock has run before. A fresh log's button starts the
  /// workout even when it shrinks to an icon; only a stopped clock resumes.
  final bool started;
  final VoidCallback? onPressed;

  const WorkoutTimerButton({
    super.key,
    required this.running,
    required this.compact,
    this.started = true,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final filled = !running;
    final style = TextButton.styleFrom(
      foregroundColor: filled ? onAccentColor(context) : accentColor(context),
      // The quiet header action is a neutral fill, not an outline.
      backgroundColor:
          filled ? accentFillColor(context) : controlFillColor(context),
      disabledForegroundColor: textSecondaryColor(context),
      disabledBackgroundColor: controlFillColor(context),
      side: BorderSide.none,
      minimumSize: compact ? const Size.square(40) : const Size(64, 36),
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      padding:
          compact
              ? EdgeInsets.zero
              : const EdgeInsets.only(
                left: AppSpacing.md - AppSpacing.xxs,
                right: AppSpacing.md + AppSpacing.xxs,
              ),
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.button),
    );
    final icon = Icon(
      running ? LucideIcons.pause : LucideIcons.play,
      size: compact ? 18 : 16,
    );
    final label =
        running
            ? 'Pause workout'
            : started
            ? 'Resume workout'
            : 'Start workout';
    if (compact) {
      return Tooltip(
        message: label,
        child: Semantics(
          button: true,
          label: label,
          enabled: onPressed != null,
          onTap: onPressed,
          excludeSemantics: true,
          child: TextButton(onPressed: onPressed, style: style, child: icon),
        ),
      );
    }
    return Semantics(
      button: true,
      label: label,
      enabled: onPressed != null,
      onTap: onPressed,
      // The visible word is just "Start"; the control is named in full once.
      excludeSemantics: true,
      child: TextButton.icon(
        onPressed: onPressed,
        style: style,
        icon: icon,
        label: const Text('Start'),
      ),
    );
  }
}

/// Logs the workout. Labelled, because a bare check in a header reads as
/// "save" as often as "finish".
class FinishWorkoutButton extends StatelessWidget {
  final bool compact;
  final VoidCallback? onPressed;

  const FinishWorkoutButton({
    super.key,
    required this.compact,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final style = TextButton.styleFrom(
      foregroundColor: accentColor(context),
      disabledForegroundColor: textSecondaryColor(context),
      minimumSize: const Size(48, 48),
      tapTargetSize: MaterialTapTargetSize.padded,
      padding: EdgeInsets.symmetric(horizontal: compact ? 0 : AppSpacing.md),
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.button),
    );
    const icon = Icon(LucideIcons.check, size: 18);
    return Tooltip(
      message: 'Finish workout',
      child: Semantics(
        button: true,
        label: 'Finish workout',
        enabled: onPressed != null,
        onTap: onPressed,
        excludeSemantics: true,
        child:
            compact
                ? TextButton(
                  key: const ValueKey('finish-workout'),
                  onPressed: onPressed,
                  style: style,
                  child: icon,
                )
                : TextButton.icon(
                  key: const ValueKey('finish-workout'),
                  onPressed: onPressed,
                  style: style,
                  icon: icon,
                  label: const Text('Finish'),
                ),
      ),
    );
  }
}

/// The header's overflow menu. A draft offers Discard; a logged workout
/// offers Edit date and duration, and Delete once it has been saved.
class WorkoutActionsMenu extends StatelessWidget {
  /// Whether the workout shown is a logged one rather than a draft.
  final bool logged;

  /// Whether the logged workout has been saved, and so can be deleted.
  final bool canDelete;
  final VoidCallback onDiscard;
  final VoidCallback onEditTime;
  final VoidCallback onDelete;

  const WorkoutActionsMenu({
    super.key,
    required this.logged,
    required this.canDelete,
    required this.onDiscard,
    required this.onEditTime,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    if (!logged) {
      return PopupMenuButton<String>(
        tooltip: 'Workout actions',
        icon: Icon(
          LucideIcons.ellipsisVertical,
          color: textSecondaryColor(context),
        ),
        onSelected: (value) {
          if (value == 'discard') onDiscard();
        },
        itemBuilder:
            (context) => [
              // The only row, so there is nothing to rule it off from.
              const PopupMenuItem(
                value: 'discard',
                height: 48,
                child: MenuActionLabel(
                  icon: LucideIcons.circleX,
                  label: 'Discard workout',
                  destructive: true,
                ),
              ),
            ],
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Workout actions',
      icon: Icon(
        LucideIcons.ellipsisVertical,
        color: textSecondaryColor(context),
      ),
      onSelected: (value) {
        if (value == 'time') onEditTime();
        if (value == 'delete') onDelete();
      },
      itemBuilder:
          (context) => [
            const PopupMenuItem(
              value: 'time',
              height: 48,
              child: MenuActionLabel(
                icon: LucideIcons.calendarClock,
                label: 'Edit date and duration',
              ),
            ),
            if (canDelete) ...[
              MenuActionLabel.divider,
              const PopupMenuItem(
                value: 'delete',
                height: 48,
                child: MenuActionLabel(
                  icon: LucideIcons.trash2,
                  label: 'Delete workout',
                  destructive: true,
                ),
              ),
            ],
          ],
    );
  }
}
