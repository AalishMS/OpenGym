import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/intro_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/guided_tour.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';
import 'support/test_fonts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final hiveHarness = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    await hiveHarness.open();
  });
  tearDownAll(hiveHarness.close);
  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.tourPendingKey: true,
    });
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
  });

  Widget host({double textScale = 1}) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
        ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider(create: (_) => UpdateProvider()),
      ],
      child: MaterialApp(
        theme: buildTheme(const Color(0xFF00CED1), Brightness.light),
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
        home: const AppShell(),
      ),
    );
  }

  void setSize(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
  }

  Future<void> next(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(ElevatedButton, 'Next'));
    await tester.pumpAndSettle();
  }

  testWidgets('a first run shows one step that fits a small phone', (
    tester,
  ) async {
    const size = Size(320, 568);
    setSize(tester, size);
    await tester.pumpWidget(host(textScale: 2));
    await tester.pumpAndSettle();
    void expectCardOnScreen() {
      final card = tester.getRect(
        find.byKey(const ValueKey('tutorial-bubble')),
      );
      expect((Offset.zero & size).intersect(card), card);
      expect(tester.takeException(), isNull);
    }

    // How to start a plan is on Home itself, so the tour doesn't say it too.
    expectCardOnScreen();
    expect(find.text('Everything else is here'), findsOneWidget);
    expect(find.textContaining(' of '), findsNothing);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.byType(GuidedTour), findsNothing);
    expect(HiveService.getPlans(), isEmpty);
    expect(HiveService.getSessions(), isEmpty);
    expect(await TutorialPreferences.isWorkoutGesturesHintPending(), isTrue);
  });

  testWidgets('Back and Skip close the tour and it does not auto-replay', (
    tester,
  ) async {
    setSize(tester, const Size(390, 844));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(GuidedTour), findsNothing);
    expect(find.byType(AppShell), findsOneWidget);
    expect(await TutorialPreferences.isTourPending(), isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(find.byType(GuidedTour), findsNothing);

    // With a plan there are two steps, so there is one to skip.
    await tester.runAsync(
      () => Hive.box<WorkoutPlan>(HiveService.plansBox).put(
        'plan',
        WorkoutPlan(
          id: 'plan',
          name: 'Push',
          exercises: [ExerciseTemplate(name: 'Squat', sets: 3)],
        ),
      ),
    );
    await TutorialPreferences.markTourSeen();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(TutorialPreferences.tourPendingKey, true);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(find.byType(GuidedTour), findsNothing);
    expect(await TutorialPreferences.isTourPending(), isFalse);
    // Skipped counts as seen: the workout's gestures hint is still to come.
    expect(await TutorialPreferences.isWorkoutGesturesHintPending(), isTrue);
  });

  testWidgets('replaying the tour with existing plans leaves them alone', (
    tester,
  ) async {
    setSize(tester, const Size(390, 844));
    await tester.runAsync(() async {
      for (var index = 0; index < 12; index++) {
        final plan = WorkoutPlan(
          id: 'plan-$index',
          name: 'Plan $index',
          exercises: [ExerciseTemplate(name: 'Squat', sets: 3)],
        );
        await Hive.box<WorkoutPlan>(HiveService.plansBox).put(plan.id, plan);
      }
    });
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(TutorialPreferences.tourPendingKey, false);
    await prefs.setBool(TutorialPreferences.workoutGesturesHintKey, false);
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Replay tutorial'), 250);
    await tester.tap(find.text('Replay tutorial'));
    await tester.pumpAndSettle();
    expect(find.byType(IntroScreen), findsOneWidget);
    // Replaying brings the workout's gestures hint back.
    expect(await TutorialPreferences.isWorkoutGesturesHintPending(), isTrue);
    await next(tester);
    await tester.tap(find.text('Get started'));
    await tester.pumpAndSettle();

    expect(find.text('1 of 2'), findsOneWidget);
    expect(find.text('Make a plan'), findsOneWidget);
    await next(tester);
    expect(find.text('2 of 2'), findsOneWidget);
    await tester.tap(find.text('Back'));
    await tester.pumpAndSettle();
    expect(find.text('1 of 2'), findsOneWidget);
    await next(tester);
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(HiveService.getPlans(), hasLength(12));
    expect(HiveService.getSessions(), isEmpty);
    expect(await TutorialPreferences.isTourPending(), isFalse);
  });
}
