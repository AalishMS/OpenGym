import 'package:flutter/material.dart';

import '../../models/workout_session.dart';
import '../../providers/settings_provider.dart';
import '../../services/exercise_catalog.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/spacing.dart';
import '../../utils/format.dart';
import '../../utils/statistics_format.dart';
import 'dashboard_panel.dart';

/// One exercise's personal record and the day it was first set.
class PrEntry {
  final String exercise;
  final double weight;
  final DateTime date;

  const PrEntry({
    required this.exercise,
    required this.weight,
    required this.date,
  });

  /// Best weight per exercise, newest PR first.
  ///
  /// Walks sessions oldest → newest so [date] is the day the record was *first*
  /// reached, not the last day it was matched. Exercise names are matched
  /// case-insensitively (as elsewhere in the app) but displayed as first seen.
  static List<PrEntry> fromSessions(List<WorkoutSession> sessions) {
    final best = <String, double>{};
    final when = <String, DateTime>{};
    final display = <String, String>{};

    for (final session in sessions.reversed) {
      for (final exercise in session.exercises) {
        final key = ExerciseCatalog.identity(
          exercise.name,
          exercise.exerciseId,
        );
        display.putIfAbsent(
          key,
          () => ExerciseCatalog.label(exercise.name, exercise.exerciseId),
        );
        for (final set in exercise.sets) {
          if (set.weight > (best[key] ?? 0)) {
            best[key] = set.weight;
            when[key] = session.date;
          }
        }
      }
    }

    return best.entries
        .where((e) => e.value > 0)
        .map(
          (e) => PrEntry(
            exercise: display[e.key] ?? e.key,
            weight: e.value,
            date: when[e.key]!,
          ),
        )
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }
}

/// Newest-first feed of personal records: each lift's heaviest weight and
/// how long ago it was first reached, in rows ruled by hairlines.
class RecentPrsTile extends StatelessWidget {
  final List<PrEntry> entries;
  final int limit;

  const RecentPrsTile({required this.entries, this.limit = 8, super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final primary = textPrimaryColor(context);
    final secondary = textTheme.bodySmall?.copyWith(
      color: textSecondaryColor(context),
    );
    final weightUnit = SettingsProvider.unitOf(context);

    return DashboardRows(
      children: [
        for (final e in entries.take(limit))
          Builder(
            builder: (context) {
              final weight = formatAnalyticsWeight(e.weight, weightUnit);
              final when = formatDaysAgo(e.date);
              return Semantics(
                container: true,
                label: spokenPhrases([e.exercise, weight, when]),
                excludeSemantics: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          e.exercise,
                          style: textTheme.bodyMedium?.copyWith(color: primary),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.md),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            weight,
                            style: AppTypography.figures(
                              fontSize: AppFontSize.labelLarge,
                              fontWeight: FontWeight.w600,
                              color: primary,
                            ),
                          ),
                          Text(when, style: secondary),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}
