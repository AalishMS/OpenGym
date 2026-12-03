import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'hive_test_harness.dart';
import 'pump_with_storage.dart';
import 'test_fonts.dart';

/// The two phone sizes the large-text checks run at: a small, older phone and
/// a common current one.
const kA11ySizes = [Size(360, 640), Size(393, 852)];

/// Text scales the app is checked at: the common "large" settings and the
/// platform maximum on Android.
const kA11yScales = [1.3, 1.6, 2.0];

/// One-time setup shared by the accessibility suites.
Future<void> a11ySetUpAll() async {
  await loadTestFonts();
  SharedPreferences.setMockInitialValues({});
  await Supabase.initialize(
    url: 'https://example.supabase.co',
    publishableKey: 'test-publishable-key',
  );
}

/// A widget test whose Hive boxes close while the test can still pump them.
/// Open the boxes in `setUp(harness.open)`: real file I/O cannot run inside a
/// widget test's fake-async body.
void a11yTest(
  HiveTestHarness harness,
  String name,
  Future<void> Function(WidgetTester tester) body,
) => testWidgets(name, (tester) async {
  try {
    await body(tester);
  } finally {
    await closeStorageWithFrames(tester, harness.close);
  }
});

/// A push day with history: previous sets, effort, a record-worthy weight and
/// a long exercise name, so rows carry every cell the logger can show.
Future<WorkoutPlan> seedAccessibilityData(
  WidgetTester tester,
  HiveTestHarness harness,
) async {
  final plan = WorkoutPlan(
    id: 'a11y-plan',
    name: 'Push day',
    exercises: [
      ExerciseTemplate(name: 'Bench Press', sets: 3),
      ExerciseTemplate(name: 'Incline dumbbell shoulder press', sets: 2),
    ],
  );
  await tester.runAsync(() async {
    for (var week = 0; week < 4; week++) {
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'a11y-session-$week',
          planId: plan.id,
          planName: plan.name,
          splitId: 'test-split',
          date: DateTime.now().subtract(Duration(days: 7 * (week + 1))),
          weekNumber: 1,
          isCompleted: true,
          durationSeconds: 3600,
          exercises: [
            Exercise(
              name: 'Bench Press',
              sets: [
                gym.Set(weight: 80.0 + week, reps: 8, rpe: 8),
                gym.Set(weight: 82.5 + week, reps: 6, rpe: 9),
                gym.Set(weight: 100.5, reps: 12),
              ],
            ),
            Exercise(
              name: 'Incline dumbbell shoulder press',
              sets: [
                gym.Set(weight: 30, reps: 10),
                gym.Set(weight: 30, reps: 9),
              ],
            ),
          ],
        ),
      );
    }
    // A second plan gives the logger its plan tabs and Home a list.
    await harness.prepareTraining([
      plan,
      WorkoutPlan(
        id: 'a11y-plan-2',
        name: 'Pull day',
        exercises: [ExerciseTemplate(name: 'Barbell row', sets: 3)],
      ),
    ]);
  });
  return HiveService.getPlans().firstWhere((plan) => plan.id == 'a11y-plan');
}

/// Mounts [screen] under the real providers at [size] and [scale], then lets
/// storage settle.
Future<void> pumpAccessibleScreen(
  WidgetTester tester,
  Widget screen, {
  Size size = const Size(393, 852),
  double scale = 1,
  Brightness brightness = Brightness.dark,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
        ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
      ],
      child: MaterialApp(
        key: UniqueKey(),
        theme: buildTheme(const Color(0xFF00A8FF), brightness),
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
        home: screen,
      ),
    ),
  );
  await pumpWithStorage(tester);
}
