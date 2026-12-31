import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../models/workout_plan.dart';
import '../../models/workout_session.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import '../../theme/radii.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import 'home_plan_row.dart';

/// The days trained this week, with a dot under today's letter.
///
/// The week starts on [firstDayOfWeek], so a training week that runs Sunday
/// to Friday reads left to right as the user trains it.
///
/// The seven days are always drawn, one line high, so the week keeps its
/// frame and today stays marked before anything is logged, and the plans
/// below stay on the first screen.
///
/// Laid out [HomePlanRow.bleed] wider than the page's content on both sides,
/// as a plan's row is, so the link's press shape has room round its text.
class TrainingSnapshot extends StatelessWidget {
  final List<WorkoutPlan> plans;
  final List<WorkoutSession> sessions;
  final VoidCallback? onOpenWeeklyTraining;
  final ValueChanged<WorkoutSession>? onOpenLastWorkout;
  final DateTime? now;

  /// The weekday the strip starts on (`DateTime.monday` … `DateTime.sunday`),
  /// the user's *Week starts on* setting.
  final int firstDayOfWeek;

  const TrainingSnapshot({
    required this.plans,
    required this.sessions,
    this.onOpenWeeklyTraining,
    this.onOpenLastWorkout,
    this.now,
    this.firstDayOfWeek = DateTime.monday,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final today = now ?? DateTime.now();
    final weekStart = startOfWeek(today, firstDay: firstDayOfWeek);
    final todayIndex = calendarDaysBetween(weekStart, today);
    final dailySets = List<int>.filled(7, 0);
    final dailyWorkouts = List<int>.filled(7, 0);
    final latestByDay = List<WorkoutSession?>.filled(7, null);
    for (final session in sessions) {
      if (!session.isCompleted) continue;
      final index = calendarDaysBetween(weekStart, session.date);
      if (index < 0 || index > todayIndex) continue;
      dailyWorkouts[index]++;
      dailySets[index] += session.exercises.fold<int>(
        0,
        (sum, exercise) =>
            sum + exercise.sets.where((set) => set.reps > 0).length,
      );
      final latest = latestByDay[index];
      if (latest == null || session.date.isAfter(latest.date)) {
        latestByDay[index] = session;
      }
    }
    final workouts = dailyWorkouts.fold<int>(0, (sum, value) => sum + value);
    final sets = dailySets.fold<int>(0, (sum, value) => sum + value);
    final textTheme = Theme.of(context).textTheme;
    final secondary = textSecondaryColor(context);
    final weekdays = weekdaysFrom(firstDayOfWeek);
    final names = [for (final day in weekdays) kWeekdayNames[day - 1]];

    // Keep the same summary and navigation affordance before the first log.
    final summary =
        workouts == 0
            ? '0 workouts'
            : '${countOf(workouts, 'workout')} · ${countOf(sets, 'set')}';
    final summaryLink = Semantics(
      button: onOpenWeeklyTraining != null,
      label: 'This week: $summary. View weekly training statistics',
      excludeSemantics: true,
      child: InkWell(
        key: const ValueKey('weekly-training-link'),
        onTap: onOpenWeeklyTraining,
        borderRadius: AppRadius.control,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            // Less at the end, where the chevron fills only the middle of its
            // box: its point is what meets the page's edge.
            padding: EdgeInsetsDirectional.fromSTEB(
              HomePlanRow.bleed,
              AppSpacing.sm,
              onOpenWeeklyTraining == null ? HomePlanRow.bleed : AppSpacing.sm,
              AppSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: AppSpacing.md,
                    runSpacing: AppSpacing.xs,
                    children: [
                      // Set like its sibling heading, *Your plans*.
                      Text(
                        'This week',
                        style: textTheme.titleMedium?.copyWith(
                          color: textPrimaryColor(context),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        summary,
                        style: textTheme.bodySmall?.copyWith(color: secondary),
                      ),
                    ],
                  ),
                ),
                if (onOpenWeeklyTraining != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Icon(LucideIcons.chevronRight, size: 16, color: secondary),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          summaryLink,
          const SizedBox(height: AppSpacing.sm),
          Semantics(
            label: 'Days trained this week. Today is marked with a dot.',
            // Seven contiguous, equal targets always share the card width, so
            // Sunday never scrolls off a phone: 48dp each from a 390dp phone,
            // about 47dp at 360dp, never under the 24dp minimum. The circles
            // are inset inside their targets instead of gapped between them.
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: HomePlanRow.bleed,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var index = 0; index < 7; index++)
                    Expanded(
                      child: Semantics(
                        label:
                            '${names[index]}: '
                            '${countOf(dailyWorkouts[index], 'workout')}, '
                            '${countOf(dailySets[index], 'set')}'
                            '${index == todayIndex ? ', today' : ''}',
                        button:
                            latestByDay[index] != null &&
                            onOpenLastWorkout != null,
                        child: Tooltip(
                          message:
                              '${names[index]} · '
                              '${countOf(dailyWorkouts[index], 'workout')} · '
                              '${countOf(dailySets[index], 'set')}',
                          child: InkWell(
                            key: ValueKey('training-day-$index'),
                            onTap:
                                latestByDay[index] == null ||
                                        onOpenLastWorkout == null
                                    ? null
                                    : () =>
                                        onOpenLastWorkout!(latestByDay[index]!),
                            borderRadius: AppRadius.control,
                            child: ExcludeSemantics(
                              child: _DayColumn(
                                letter: weekdayLetter(weekdays[index]),
                                trained: dailyWorkouts[index] > 0,
                                today: index == todayIndex,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One day: its letter in a circle, washed in the accent once the day has a
/// finished workout. Today reads apart through a bold letter and a small
/// accent dot under it, the same mark the workout uses for the week being
/// trained now.
///
/// The week answers "did I train", not "how much": a bar chart of sets per
/// day stood taller than the plans below it, and the counts are a tap away on
/// Stats. A day's wash crosses in over [AppMotion.standard] only while Home
/// can be seen; a change made under a page (the workout just finished) lands
/// at once, so coming back replays nothing.
class _DayColumn extends StatelessWidget {
  final String letter;
  final bool trained;
  final bool today;

  const _DayColumn({
    required this.letter,
    required this.trained,
    required this.today,
  });

  static const double _circle = 32;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    // Read here so the day also rebuilds as Home is covered and uncovered.
    final seen = TickerMode.valuesOf(context).enabled;
    final duration =
        seen ? AppMotion.of(context, AppMotion.standard) : Duration.zero;
    final Color ink =
        trained
            ? accentOnMutedColor(context)
            : today
            ? textPrimaryColor(context)
            : textSecondaryColor(context);
    // The circle and the dot fill the day's 48dp target between them.
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          AnimatedContainer(
            duration: duration,
            curve: AppMotion.curve,
            width: _circle,
            height: _circle,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color:
                  trained
                      ? accentMutedColor(context)
                      : accentMutedColor(context).withAlpha(0),
              shape: BoxShape.circle,
            ),
            child: Text(
              letter,
              style: textTheme.labelSmall?.copyWith(
                color: ink,
                fontWeight: trained || today ? FontWeight.w700 : null,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xxs),
          SizedBox(
            height: 4,
            child:
                today
                    ? DecoratedBox(
                      key: const ValueKey('training-day-today-dot'),
                      decoration: BoxDecoration(
                        color: accentColor(context),
                        shape: BoxShape.circle,
                      ),
                      child: const SizedBox(width: 4, height: 4),
                    )
                    : null,
          ),
        ],
      ),
    );
  }
}
