import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/workout_plan.dart';
import '../../models/workout_session.dart';
import '../../theme/app_theme.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../plan_title_hero.dart';
import '../underline_tab_strip.dart';

/// The plan's marker and name, the first line of the workout header.
class WorkoutPlanTitle extends StatelessWidget {
  /// The plan's name as shown, title-cased.
  final String name;

  /// The active plan's resolved identity-marker colour.
  final Color color;
  final String? heroTag;

  /// Whether this is the title a switch left ([WorkoutPlanTitle.left]).
  final bool _left;

  WorkoutPlanTitle({
    super.key,
    required WorkoutPlan plan,
    required this.color,
    this.heroTag,
  }) : name = titleCase(plan.name),
       _left = false;

  /// The title a plan switch left, as the arriving page's header crosses
  /// from it: the same look, without the hero.
  const WorkoutPlanTitle.left({
    super.key,
    required this.name,
    required this.color,
  }) : heroTag = null,
       _left = true;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.headlineSmall!.copyWith(color: textPrimaryColor(context));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // A colour mark beside the name it repeats: nothing to say.
        ExcludeSemantics(
          child: Container(
            key: const ValueKey('workout-plan-marker'),
            width: 3,
            height: 20,
            decoration: BoxDecoration(
              color: color,
              borderRadius: AppRadius.micro,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Flexible(
          child:
              _left
                  ? Text(
                    name,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: style,
                  )
                  : PlanTitleHero(
                    tag: heroTag,
                    text: name,
                    overflow: TextOverflow.ellipsis,
                    maxLines: 1,
                    style: style,
                  ),
        ),
      ],
    );
  }
}

/// The header's second line: where this log sits in the training block, then
/// the session clock. Before Start there is nothing to time, so the clock is
/// left out rather than reading 00:00 next to an untouched log.
class WorkoutSessionMeta extends StatelessWidget {
  final String label;
  final WorkoutSession session;
  final ValueListenable<DateTime> now;
  final TextStyle timerStyle;

  const WorkoutSessionMeta({
    super.key,
    required this.label,
    required this.session,
    required this.now,
    required this.timerStyle,
  });

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    final where = Semantics(
      // "Block 1 · Week 2" is read with its dot otherwise.
      label: label.replaceAll(' · ', ', '),
      excludeSemantics: true,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      ),
    );
    final hasTime = session.hasStarted || (session.durationSeconds ?? 0) > 0;
    if (!hasTime) return where;
    const gap = AppSpacing.sm;
    return LayoutBuilder(
      builder: (context, constraints) {
        // The block and week come first: on a narrow phone the clock scales
        // down a touch rather than cutting the week number off.
        final painter = TextPainter(
          text: TextSpan(text: label, style: style),
          textScaler: MediaQuery.textScalerOf(context),
          textDirection: Directionality.of(context),
          maxLines: 1,
        )..layout();
        final labelWidth = painter.width;
        painter.dispose();
        final clockWidth = (constraints.maxWidth - labelWidth - gap).clamp(
          constraints.maxWidth * .25,
          constraints.maxWidth,
        );
        return Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          children: [
            Flexible(child: where),
            const SizedBox(width: gap),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: clockWidth),
              child: ValueListenableBuilder<DateTime>(
                valueListenable: now,
                builder:
                    (context, now, _) => _SessionClock(
                      elapsed: formatDuration(session.elapsedSeconds(now)),
                      session: session,
                      style: timerStyle,
                    ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The session clock, set inline after the block and week. It is read-only, so
/// it gets no ground: a running clock leads with an accent dot in primary ink,
/// a paused one with the pause glyph and a finished log with a timer, both in
/// secondary ink.
class _SessionClock extends StatelessWidget {
  final String elapsed;
  final WorkoutSession session;
  final TextStyle style;

  const _SessionClock({
    required this.elapsed,
    required this.session,
    required this.style,
  });

  @override
  Widget build(BuildContext context) {
    final running = session.isTimerRunning;
    final accent = accentColor(context);
    final ink =
        running ? textPrimaryColor(context) : textSecondaryColor(context);
    final glyphSize = MediaQuery.textScalerOf(context).scale(12);
    final Widget glyph =
        running
            ? Container(
              width: glyphSize / 2,
              height: glyphSize / 2,
              decoration: BoxDecoration(color: accent, shape: BoxShape.circle),
            )
            : Icon(
              session.isCompleted ? LucideIcons.timer : LucideIcons.pause,
              size: glyphSize,
              color: ink,
            );
    return Semantics(
      label:
          session.isCompleted
              ? 'Recorded duration $elapsed'
              : running
              ? 'Elapsed time $elapsed'
              : 'Paused at $elapsed',
      // One text run, so the time sits on the subtitle's baseline.
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text.rich(
          TextSpan(
            children: [
              WidgetSpan(alignment: PlaceholderAlignment.middle, child: glyph),
              const WidgetSpan(
                child: SizedBox(width: AppSpacing.xs + AppSpacing.xxs),
              ),
              TextSpan(text: elapsed),
            ],
          ),
          key: const ValueKey('workout_elapsed_time'),
          maxLines: 1,
          style: style.copyWith(color: ink),
        ),
      ),
    );
  }
}

/// The plan switcher under the app bar.
///
/// Every tab used to carry a 2px bottom border, which made the "active"
/// indicator indistinguishable from a baseline rule that stopped mid-screen.
/// Now the bar owns one continuous hairline, and the only mark is a 2px
/// underline sized to the active tab's label.
///
/// The mark is the global accent, not the plan's own colour. A plan's colour
/// identifies it in a *set* — the home grid, the dashboard's plan list — where
/// several plans are on screen at once and hue is what tells them apart. In
/// here you are inside one plan, so that job is already done by the title, and
/// colouring every tab its own hue only fights the accent everywhere else on
/// the screen.
class WorkoutPlanTabs extends StatelessWidget implements PreferredSizeWidget {
  static const double _barHeight = 48;

  final Color accent;
  final List<WorkoutPlan> plans;
  final int selectedIndex;
  final ScrollController? controller;

  /// The plan tab a switch left, while this page arrives by it.
  final int? previousIndex;

  /// The accent the switch left, which the underline turns from.
  final Color? previousAccent;

  /// Chooses the plan at an index other than [selectedIndex].
  final void Function(WorkoutPlan plan, int index) onSelect;

  const WorkoutPlanTabs({
    super.key,
    required this.accent,
    required this.plans,
    required this.selectedIndex,
    required this.controller,
    required this.previousIndex,
    this.previousAccent,
    required this.onSelect,
  });

  @override
  Size get preferredSize => const Size.fromHeight(_barHeight);

  @override
  Widget build(BuildContext context) {
    return UnderlineTabStrip(
      rule: StripRule.bottom,
      height: _barHeight,
      color: accent,
      selectedIndex: selectedIndex,
      controller: controller,
      // Arriving by a switch, the underline slides over from the plan
      // switched away from, where the replaced strip had it.
      previousIndex: previousIndex,
      previousColor: previousAccent,
      tabs: [
        for (var index = 0; index < plans.length; index++)
          UnderlineTabData(
            label: titleCase(plans[index].name),
            onTap:
                index == selectedIndex
                    ? null
                    : () => onSelect(plans[index], index),
          ),
      ],
    );
  }
}
