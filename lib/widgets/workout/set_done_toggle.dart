import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';

/// A set's number or, once the set is done, a check in its place. The
/// workout's next set has its number in accent ink. Nothing is drawn round
/// it, so a row of sets stays a row of bare figures.
class SetDoneMark extends StatelessWidget {
  final int index;
  final bool done;

  /// The next set to do in the workout.
  final bool next;

  /// On the check, for tests that look at it.
  final Key? checkKey;

  const SetDoneMark({
    super.key,
    required this.index,
    required this.done,
    this.next = false,
    this.checkKey,
  });

  @override
  Widget build(BuildContext context) {
    final accent = accentColor(context);
    return Stack(
      alignment: Alignment.center,
      children: [
        AnimatedOpacity(
          opacity: done ? 0 : 1,
          duration: AppMotion.of(context, AppMotion.quick),
          child: Text(
            '${index + 1}',
            style: Theme.of(context).textTheme.titleMedium!.copyWith(
              // Weight as well as colour says which set is next.
              fontWeight: next ? FontWeight.w700 : FontWeight.w400,
              color: next ? accent : textSecondaryColor(context),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
        AnimatedScale(
          // The check lands with a slight overshoot: the lifter has just
          // done the set.
          scale: done ? 1 : 0,
          duration: AppMotion.of(context, AppMotion.standard),
          curve: done ? AppMotion.spring : AppMotion.exit,
          child: Icon(
            LucideIcons.check,
            key: checkKey,
            size: MediaQuery.textScalerOf(context).scale(20),
            color: accent,
          ),
        ),
      ],
    );
  }
}

/// A set's number as the control that marks the set done: tapping it turns
/// the number into a check, and tapping the check brings the number back.
class SetDoneToggle extends StatelessWidget {
  final int index;
  final bool done;

  /// The next set to do in the workout.
  final bool next;
  final VoidCallback? onTap;

  /// Sits under the number: the record mark.
  final Widget? badge;

  const SetDoneToggle({
    super.key,
    required this.index,
    required this.done,
    required this.onTap,
    this.next = false,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    final label =
        done
            ? 'Set ${index + 1} done'
            : next
            ? 'Set ${index + 1}, next. Mark done'
            : 'Set ${index + 1}. Mark done';
    final mark = SetDoneMark(
      index: index,
      done: done,
      next: next,
      checkKey: ValueKey('set-tick-$index'),
    );
    return Semantics(
      label: label,
      // Its own node: otherwise it merges into the row's summary and the
      // whole row reads, and activates, as this button.
      container: true,
      button: true,
      checked: done,
      excludeSemantics: true,
      onTap: onTap,
      child: Tooltip(
        message:
            done
                ? 'Mark set ${index + 1} not done'
                : 'Mark set ${index + 1} done',
        child: Material(
          type: MaterialType.transparency,
          borderRadius: AppRadius.control,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('set-done-$index'),
            borderRadius: AppRadius.control,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              // Sized to the mark, not to the column it sits in.
              child: Align(
                widthFactor: 1,
                heightFactor: 1,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    mark,
                    if (badge != null) ...[
                      const SizedBox(height: AppSpacing.xxs),
                      badge!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
