import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/statistics.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/statistics/strength_trend.dart';
import 'package:gymapp/widgets/statistics/training_overview.dart';
import 'package:gymapp/widgets/statistics/trend_line.dart';
import 'package:provider/provider.dart';

import 'support/test_fonts.dart';

class _Sessions extends WorkoutSessionProvider {
  final List<WorkoutSession> values;
  _Sessions(this.values);
  @override
  void loadSessions() {}
  @override
  List<WorkoutSession> get sessions => values;
}

void main() {
  setUpAll(loadTestFonts);
  final current = StatisticsAnalyticsService.startOfWeek(DateTime.now());
  WorkoutSession workout(String id, int daysAgo, double weight) =>
      WorkoutSession(
        id: id,
        planName: 'Push',
        date: current.subtract(Duration(days: daysAgo)),
        exercises: [
          Exercise(
            name: 'Bench press',
            sets: [
              gym.Set(weight: weight, reps: 8),
              gym.Set(weight: 99, reps: 0),
            ],
          ),
        ],
      );
  final sessions = [
    workout('before', 14, 25),
    workout('last', 7, 50),
    workout('current', 0, 60),
  ];

  Widget host({Brightness brightness = Brightness.light, double scale = 1}) =>
      ChangeNotifierProvider<WorkoutSessionProvider>(
        create: (_) => _Sessions(sessions),
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF41B9B9), brightness),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: const Scaffold(
              body: StatsScreen(),
              bottomNavigationBar: SizedBox(height: 72),
            ),
          ),
        ),
      );

  testWidgets(
    'weekly selection keeps exact volume and performed totals together',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      expect(find.text('400 kg'), findsOneWidget);
      expect(find.text('+100% vs previous week'), findsOneWidget);
      expect(find.text('8'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('training-week-2')));
      await tester.pump();
      expect(find.text('480 kg'), findsOneWidget);
      expect(find.text('Week in progress'), findsOneWidget);
      expect(find.textContaining('vs previous week'), findsNothing);
      // The zero-rep set never enters volume, set count, or rep count.
      expect(find.text('1'), findsNWidgets(2));
      expect(find.text('8'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('training-week-0')));
      await tester.pump();
      expect(find.text('200 kg'), findsOneWidget);
      expect(find.text('Week in progress'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'strength points select recorded values and support flat or single histories',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('statistics-tab-Strength')));
      await tester.pumpAndSettle();
      expect(find.text('Latest workout'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('progress-metric-info')));
      await tester.pumpAndSettle();
      expect(
        find.text(ExerciseMetric.estimatedOneRepMax.description),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('strength-point-0')));
      await tester.pump();
      expect(find.text('Selected workout'), findsOneWidget);
      expect(find.text('31.7 kg'), findsOneWidget);
      for (final data in [
        <WorkoutSession>[],
        [workout('single', 0, 0)],
        [workout('flat-a', 1, 50), workout('flat-b', 0, 50)],
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(const Color(0xFF41B9B9), Brightness.dark),
            home: Scaffold(
              body: SingleChildScrollView(
                child: StrengthTrend(
                  key: UniqueKey(),
                  progress: const StatisticsAnalyticsService().exerciseProgress(
                    data,
                    'Bench press',
                    ExerciseMetric.bestWeight,
                  ),
                  metric: ExerciseMetric.bestWeight,
                  weightUnit: 'lbs',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets('the Lifts plot labels round bounds at its top and baseline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = [
      workout('a', 14, 40),
      workout('b', 7, 50),
      workout('c', 0, 60),
    ];
    ExerciseProgress manual(List<double> values, ProgressFallback fallback) =>
        ExerciseProgress(
          points: [
            for (final (i, value) in values.indexed)
              ExerciseProgressPoint(
                session: workout('m$i', 14 - i * 7, 0),
                value: value,
                bestSetWeight: 0,
                bestSetReps: 8,
              ),
          ],
          currentValue: values.last,
          change: values.last - values.first,
          bestSetWeight: 0,
          bestSetReps: 8,
          sessionCount: values.length,
          fallback: fallback,
        );
    Future<(String, String)> labels(
      ExerciseProgress progress,
      ExerciseMetric metric,
      String unit,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: StrengthTrend(
                key: UniqueKey(),
                progress: progress,
                metric: metric,
                weightUnit: unit,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      String text(String key) =>
          tester.widget<Text>(find.byKey(ValueKey(key))).data!;
      return (text('strength-axis-top'), text('strength-axis-baseline'));
    }

    const analytics = StatisticsAnalyticsService();
    const e1rm = ExerciseMetric.estimatedOneRepMax;
    const best = ExerciseMetric.bestWeight;
    // e1RM from 50.7 to 76 kg: the top used to read the padded maximum.
    expect(
      await labels(
        analytics.exerciseProgress(data, 'Bench press', e1rm),
        e1rm,
        'kg',
      ),
      ('90 kg', '40 kg'),
    );
    // 88 to 132 lbs: round in pounds, not converted kilograms.
    expect(
      await labels(
        analytics.exerciseProgress(data, 'Bench press', best),
        best,
        'lbs',
      ),
      ('160 lbs', '60 lbs'),
    );
    // Assistance, where less is better, still reads as assistance, and the
    // best workout is the one with the least.
    expect(
      await labels(
        manual([20, 15, 10], ProgressFallback.assistance),
        best,
        'kg',
      ),
      ('25 kg assist', '5 kg assist'),
    );
    expect(find.text('10 kg assist'), findsNWidgets(2));
    // Holds round to the clock.
    expect(
      await labels(manual([45, 60, 95], ProgressFallback.bestTime), best, 'kg'),
      ('2:00', '30 s'),
    );
    // The baseline sits under the plot, clear of the dates below it.
    final baseline = tester.getRect(
      find.byKey(const ValueKey('strength-axis-baseline')),
    );
    final timeline = find.byKey(const ValueKey('strength-timeline'));
    expect(baseline.top, closeTo(tester.getRect(timeline).top + 182, 0.5));
    final dates = find.descendant(of: timeline, matching: find.byType(Text));
    expect(dates, findsWidgets);
    for (final date in dates.evaluate()) {
      final rect = tester.getRect(find.byWidget(date.widget));
      expect(rect.top, greaterThanOrEqualTo(baseline.bottom), reason: '$date');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the Lifts plot spaces workouts by the time between them', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Future<void> show(List<WorkoutSession> data, {double scale = 1}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SingleChildScrollView(
                child: StrengthTrend(
                  key: UniqueKey(),
                  progress: const StatisticsAnalyticsService().exerciseProgress(
                    data,
                    'Bench press',
                    ExerciseMetric.bestWeight,
                  ),
                  metric: ExerciseMetric.bestWeight,
                  weightUnit: 'kg',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    List<Offset> plotted() =>
        (tester
                    .widgetList<CustomPaint>(find.byType(CustomPaint))
                    .firstWhere((paint) => paint.painter is TrendLinePainter)
                    .painter!
                as TrendLinePainter)
            .points;
    Rect target(int i) =>
        tester.getRect(find.byKey(ValueKey('strength-point-$i')));
    List<Rect> dateLabels() => [
      for (final element
          in find
              .byWidgetPredicate(
                (widget) =>
                    widget is Text &&
                    widget.key is ValueKey<String> &&
                    (widget.key! as ValueKey<String>).value.startsWith(
                      'strength-date-',
                    ),
              )
              .evaluate())
        tester.getRect(find.byWidget(element.widget)),
    ]..sort((a, b) => a.left.compareTo(b.left));

    // Three days, then two weeks: the second gap is drawn 14/3 as wide.
    await show([
      workout('a', 17, 40),
      workout('b', 14, 45),
      workout('c', 0, 50),
    ]);
    final points = plotted();
    expect(
      (points[2].dx - points[1].dx) / (points[1].dx - points[0].dx),
      closeTo(14 / 3, 0.01),
    );
    for (var i = 0; i < 3; i++) {
      expect(target(i).width, greaterThanOrEqualTo(48));
    }

    // Two workouts on one day keep their own targets, in date order, and
    // share one date label.
    await show([
      workout('a', 9, 40),
      workout('b', 2, 45),
      workout('c', 2, 50),
      workout('d', 0, 55),
    ]);
    expect(target(1).width, greaterThanOrEqualTo(48));
    expect(target(2).width, greaterThanOrEqualTo(48));
    expect(target(2).left, greaterThanOrEqualTo(target(1).right - 0.01));
    expect(find.byKey(const ValueKey('strength-date-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('strength-date-2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('strength-point-2')));
    await tester.pump();
    expect(find.text('Selected workout'), findsOneWidget);
    final semantics = tester.getSemantics(
      find.byKey(const ValueKey('strength-point-2')),
    );
    expect(semantics.label, contains('Push'));

    // A long, bunched history widens the plot, opens at its newest end, and
    // at large text keeps scaled targets and dates that never overlap.
    final daily = [
      for (var i = 0; i < 30; i++) workout('w$i', 29 - i, 40.0 + i),
    ];
    for (final scale in [1.0, 2.0]) {
      await show(daily, scale: scale);
      final scroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('strength-timeline')),
          matching: find.byType(Scrollable),
        ),
      );
      expect(scroll.position.pixels, 0);
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      expect(target(29).right, closeTo(390, 0.5));
      for (var i = 0; i < 30; i++) {
        expect(target(i).width, greaterThanOrEqualTo(48 * scale - 0.01));
      }
      final labels = dateLabels();
      expect(labels, isNotEmpty);
      for (var i = 1; i < labels.length; i++) {
        expect(labels[i].left, greaterThanOrEqualTo(labels[i - 1].right));
      }
      expect(find.byKey(const ValueKey('strength-date-29')), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('the weekly exercise filter sits on the trailing edge', (
    tester,
  ) async {
    // Wide enough that the square test glyphs leave the heading and the
    // filter one row; narrower, the filter takes a line of its own.
    tester.view.physicalSize = const Size(600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final content = find.byType(TrainingOverview);
    final picker = find.byKey(const ValueKey('weekly-exercise-picker'));
    final chevron = find.descendant(of: picker, matching: find.byType(Icon));
    final title = find.text('Weekly training');
    Future<void> show({String? label, double scale = 1}) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: TrainingOverview(
                  sessions: sessions,
                  weeks: const StatisticsAnalyticsService().weeklyVolume(
                    sessions,
                  ),
                  exercise: label,
                  exerciseLabel: label,
                  weightUnit: 'kg',
                  onChooseExercise: () {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show();
    final right = tester.getRect(content).right;
    // The glyph meets the content's right edge; the label no longer starts
    // at the row's midpoint.
    expect(tester.getRect(chevron).right, closeTo(right, 1));
    expect(
      tester.getRect(find.text('All exercises')).left,
      greaterThan(tester.getRect(content).center.dx),
    );
    expect(tester.getSize(picker).height, greaterThanOrEqualTo(48));
    // The heading and the filter share a baseline on one row.
    expect(
      tester.getRect(find.text('All exercises')).bottom,
      closeTo(tester.getRect(title).bottom, 6),
    );

    // A long name truncates against the heading instead of overflowing.
    const long = 'Single-arm dumbbell Romanian deadlift with pause and hold';
    await show(label: long);
    expect(tester.takeException(), isNull);
    expect(tester.getRect(chevron).right, closeTo(right, 1));
    expect(
      tester.getRect(picker).left,
      greaterThanOrEqualTo(tester.getRect(title).right),
    );

    // Large text moves the filter to its own line, still trailing.
    await show(label: long, scale: 2);
    expect(tester.takeException(), isNull);
    expect(
      tester.getRect(picker).top,
      greaterThanOrEqualTo(tester.getRect(title).bottom),
    );
    expect(tester.getRect(chevron).right, closeTo(right, 1));
  });

  testWidgets(
    'every view handles small screens and enlarged text in both themes',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final brightness in Brightness.values) {
        for (final scale in [1.0, 2.0]) {
          tester.view.physicalSize = const Size(320, 640);
          await tester.pumpWidget(host(brightness: brightness, scale: scale));
          await tester.pumpAndSettle();
          for (final label in ['Overview', 'Strength', 'Blocks', 'Records']) {
            final tab = find.byKey(ValueKey('statistics-tab-$label'));
            await tester.ensureVisible(tab);
            await tester.tap(tab);
            await tester.pumpAndSettle();
            expect(
              tester.takeException(),
              isNull,
              reason: '$label $brightness ${scale}x',
            );
          }
          await tester.pumpWidget(const SizedBox.shrink());
        }
      }
    },
  );
}
