import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/services/load_progression.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/widgets/workout/exercise_day.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'sheet_preview.dart';

/// Renders the summary, its share sheet and the exercise-day elements. Run
/// with `--dart-define=SHEETS_PREVIEW=true` to write PNGs to
/// build/previews/sheets.
void main() {
  WorkoutSession log(String id, int day, double bench, int reps) =>
      WorkoutSession(
        id: id,
        planId: 'push',
        planName: 'Push day',
        date: DateTime(2026, 11, day),
        weekNumber: 3,
        durationSeconds: 3900,
        isCompleted: true,
        exercises: [
          Exercise(
            name: 'Bench Press',
            exerciseId: 'builtin:bench-press',
            sets: [
              gym.Set(weight: bench, reps: reps),
              gym.Set(weight: 80, reps: 8),
            ],
          ),
          Exercise(
            name: 'Barbell Row',
            exerciseId: 'builtin:barbell-row',
            sets: [gym.Set(weight: 60, reps: 10)],
          ),
        ],
      );
  final today = log('today', 20, 100, 3);
  final history = [
    log('a', 6, 95, 5),
    log('b', 13, 95, 5).copyWith(
      exercises: [
        Exercise(
          name: 'Barbell Row',
          exerciseId: 'builtin:barbell-row',
          sets: [gym.Set(weight: 60, reps: 8)],
        ),
      ],
    ),
  ];

  final records = const StatisticsAnalyticsService()
      .recordJudge(history)
      .recordsFor(today);

  for (final brightness in Brightness.values) {
    for (final scale in [1.0, 1.6]) {
      final tag = scale == 1 ? '' : '_large';
      testWidgets('summary ${brightness.name}$tag', (tester) async {
        await previewSurface(
          tester,
          name: 'summary$tag',
          brightness: brightness,
          textScale: scale,
          open:
              (context) => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder:
                      (_) => WorkoutSummaryScreen(
                        session: today,
                        history: history,
                        records: records,
                      ),
                ),
              ),
        );
      });

      testWidgets('share sheet ${brightness.name}$tag', (tester) async {
        await previewSurface(
          tester,
          name: 'summary_share$tag',
          brightness: brightness,
          textScale: scale,
          open: (context) {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder:
                    (_) => WorkoutSummaryScreen(
                      session: today,
                      history: history,
                      records: records,
                    ),
              ),
            );
            // Once the page is in, press Share as a finger would.
            Future<void>.delayed(const Duration(milliseconds: 400), () {
              final share = find.byType(IconButton).last.evaluate().single;
              (share.widget as IconButton).onPressed!();
            });
          },
        );
      });
    }

    testWidgets('exercise day ${brightness.name}', (tester) async {
      await previewSurface(
        tester,
        name: 'exercise_day',
        brightness: brightness,
        open:
            (context) => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder:
                    (_) => Scaffold(
                      appBar: AppBar(title: const Text('Exercise day')),
                      body: ListView(
                        padding: const EdgeInsets.all(16),
                        children: [
                          const DayNote(
                            icon: LucideIcons.link,
                            text: 'Superset A · Round 2 of 3',
                            accent: true,
                          ),
                          const DayNote(
                            text: '3 × 8–12 · RPE 8 · Rest 2–3 min',
                          ),
                          DayBanner(
                            icon: LucideIcons.skipForward,
                            text: 'Skipped today',
                            action: 'Undo',
                            onAction: () {},
                          ),
                          DayBanner(
                            icon: LucideIcons.arrowLeftRight,
                            text: 'Swapped in for Barbell Row today',
                            action: 'Undo',
                            onAction: () {},
                          ),
                          const DayNote(
                            icon: LucideIcons.clock,
                            text: 'Moved to later',
                          ),
                          const SizedBox(height: 8),
                          SuggestionPanel(
                            suggestion: ProgressionSuggestion(
                              targets: [gym.Set(weight: 80, reps: 5)],
                              progresses: true,
                              target: '80 kg × 5',
                              reason:
                                  'Every set reached its reps last time (77.5 kg × 5). Add 2.5 kg.',
                            ),
                            onApply: () {},
                            onKeep: () {},
                          ),
                          const DayNote(text: '3 × 8–12 · RPE 8 · Linear'),
                        ],
                      ),
                    ),
              ),
            ),
      );
    });
  }
}
