import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/workout_plan.dart';
import '../../models/workout_session.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../plan_title_hero.dart';
import '../underline_tab_strip.dart';

/// The workout header's two lines while the plan tabs under it name the plan:
/// what the lifter is on, then what that belongs to. The first is the log's
/// week, and the session clock from Start until Finish, large enough to read
/// at arm's length. A split with one plan has no tabs, so there the first
/// line is the plan's name ([WorkoutPlanTitle]).
class WorkoutWeekTitle extends StatelessWidget {
  /// For a screen reader, which hears the title before it reaches the tabs.
  final String planName;
  final String blockName;
  final int week;
  final WorkoutSession session;
  final ValueListenable<DateTime> now;

  const WorkoutWeekTitle({
    super.key,
    required this.planName,
    required this.blockName,
    required this.week,
    required this.session,
    required this.now,
  });

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(
      context,
    ).textTheme.headlineSmall!.copyWith(color: textPrimaryColor(context));
    final live = session.hasStarted && !session.isCompleted;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (live)
          _TickingClock(
            session: session,
            now: now,
            style: AppTypography.figures(
              fontSize: AppFontSize.headlineSmall,
              fontWeight: FontWeight.w700,
              height: style.height,
            ),
          )
        else
          Text(
            'Week $week',
            semanticsLabel: '$planName, Week $week',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        const SizedBox(height: AppSpacing.xs),
        if (live)
          _ContextLabel('$blockName · Week $week')
        else
          WorkoutSessionMeta(label: blockName, session: session, now: now),
      ],
    );
  }
}

/// The plan's marker and name, the first line of the workout header in a
/// split with no other plan to switch to.
class WorkoutPlanTitle extends StatelessWidget {
  final WorkoutPlan plan;

  /// The active plan's resolved identity-marker colour.
  final Color color;
  final String? heroTag;

  const WorkoutPlanTitle({
    super.key,
    required this.plan,
    required this.color,
    this.heroTag,
  });

  @override
  Widget build(BuildContext context) {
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
          child: PlanTitleHero(
            tag: heroTag,
            text: titleCase(plan.name),
            overflow: TextOverflow.ellipsis,
            maxLines: 1,
            style: Theme.of(context).textTheme.headlineSmall!.copyWith(
              color: textPrimaryColor(context),
            ),
          ),
        ),
      ],
    );
  }
}

/// Where a log sits in its training block.
class _ContextLabel extends StatelessWidget {
  final String label;

  const _ContextLabel(this.label);

  @override
  Widget build(BuildContext context) => Semantics(
    // "Block 1 · Week 2" is read with its dot otherwise.
    label: label.replaceAll(' · ', ', '),
    excludeSemantics: true,
    child: Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodySmall,
    ),
  );
}

/// The header's second line under a name or a week: [label] until Start, then
/// the session clock, and both on a finished log. Beside *Finish* a phone has
/// no room for the two at a readable size, and the week bar names the block
/// and week throughout, so the clock has the line to itself.
class WorkoutSessionMeta extends StatelessWidget {
  final String label;
  final WorkoutSession session;
  final ValueListenable<DateTime> now;

  const WorkoutSessionMeta({
    super.key,
    required this.label,
    required this.session,
    required this.now,
  });

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall!;
    final where = _ContextLabel(label);
    final hasTime = session.hasStarted || (session.durationSeconds ?? 0) > 0;
    if (!hasTime) return where;
    final clock = _TickingClock(
      session: session,
      now: now,
      style: AppTypography.figures(
        fontSize: style.fontSize,
        fontWeight: FontWeight.w600,
        height: style.height,
      ),
    );
    if (!session.isCompleted) return clock;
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
              child: clock,
            ),
          ],
        );
      },
    );
  }
}

/// [_SessionClock] at [now], which ticks while the clock runs.
class _TickingClock extends StatelessWidget {
  final WorkoutSession session;
  final ValueListenable<DateTime> now;
  final TextStyle style;

  const _TickingClock({
    required this.session,
    required this.now,
    required this.style,
  });

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<DateTime>(
    valueListenable: now,
    builder:
        (context, now, _) => _SessionClock(
          elapsed: formatDuration(session.elapsedSeconds(now)),
          session: session,
          style: style,
        ),
  );
}

/// The session clock. It is read-only, so it gets no ground: a running clock
/// leads with an accent dot in primary ink, a paused one with the pause glyph
/// and a finished log with a timer, both in secondary ink.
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
    final glyphSize = MediaQuery.textScalerOf(context).scale(style.fontSize!);
    final Widget glyph =
        running
            ? Container(
              width: glyphSize * .45,
              height: glyphSize * .45,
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

/// The plan tabs' underline in the accent where it is built.
class _AccentMark extends StatelessWidget {
  const _AccentMark();

  @override
  Widget build(BuildContext context) => ColoredBox(color: accentColor(context));
}

/// The plan switcher under the app bar.
///
/// Every tab used to carry a 2px bottom border, which made the "active"
/// indicator indistinguishable from a baseline rule that stopped mid-screen.
/// Now the bar owns one continuous hairline, and the only mark is a 2px
/// underline sized to the active tab's label.
///
/// The marked tab is also the plan's name on this screen: the title above
/// doesn't repeat it, so the tabs are set a step larger than the week bar's.
///
/// The mark is the global accent, not the plan's own colour. A plan's colour
/// identifies it in a *set* — the home grid, the dashboard's plan list — where
/// several plans are on screen at once and hue is what tells them apart. In
/// here you are inside one plan, and colouring every tab its own hue only
/// fights the accent everywhere else on the screen.
class WorkoutPlanTabs extends StatelessWidget implements PreferredSizeWidget {
  static const double _barHeight = 48;

  /// The underline's colour; the accent where this is built when null.
  final Color? accent;
  final List<WorkoutPlan> plans;
  final int selectedIndex;
  final ScrollController? controller;

  /// How far the plan pager has carried the selection toward a neighbouring
  /// plan, for the underline to travel with the pages.
  final Animation<double>? markOffset;

  /// Dresses the underline while it travels in the colours of the plans it
  /// travels between; without it the underline keeps [accent].
  final Widget Function(Widget mark)? carry;

  /// Set when opened from Home's Next up card: its plan name flies into the
  /// selected tab.
  final String? heroTag;

  /// Chooses the plan at an index other than [selectedIndex].
  final void Function(WorkoutPlan plan, int index) onSelect;

  const WorkoutPlanTabs({
    super.key,
    this.accent,
    required this.plans,
    required this.selectedIndex,
    required this.controller,
    this.markOffset,
    this.carry,
    this.heroTag,
    required this.onSelect,
  });

  @override
  Size get preferredSize => const Size.fromHeight(_barHeight);

  @override
  Widget build(BuildContext context) {
    return UnderlineTabStrip(
      rule: StripRule.bottom,
      height: _barHeight,
      color: accent ?? accentColor(context),
      selectedIndex: selectedIndex,
      controller: controller,
      // The underline travels with the pages as they are swiped.
      markOffset: markOffset,
      carriedMark: carry?.call(const _AccentMark()),
      labelStyle: Theme.of(context).textTheme.labelLarge,
      tabs: [
        for (var index = 0; index < plans.length; index++)
          UnderlineTabData(
            label: titleCase(plans[index].name),
            heroTag: index == selectedIndex ? heroTag : null,
            onTap:
                index == selectedIndex
                    ? null
                    : () => onSelect(plans[index], index),
          ),
      ],
    );
  }
}
