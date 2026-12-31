import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/plan_editor_screen.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/format.dart';
import 'package:gymapp/utils/plan_stats.dart';
import 'package:gymapp/widgets/home/home_plan_row.dart';
import 'package:gymapp/widgets/home/training_snapshot.dart';
import 'package:gymapp/widgets/home/up_next_card.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test',
    );
    await loadTestFonts();
    await hiveHarness.open();
  });

  setUp(() async {
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  WorkoutPlan populatedPlan() => WorkoutPlan(
    id: 'plan-1',
    name: 'Push Day',
    planColor: 0,
    exercises: [
      ExerciseTemplate(name: 'Bench Press', sets: 3),
      ExerciseTemplate(name: 'Overhead Press', sets: 3),
      ExerciseTemplate(name: 'Cable Fly', sets: 3),
      ExerciseTemplate(name: 'Triceps Extension', sets: 3),
    ],
  );

  Future<void> pumpHome(
    WidgetTester tester, {
    Size size = const Size(390, 800),
    double textScale = 1,
    required List<WorkoutPlan> plans,
    List<WorkoutSession> sessions = const [],
  }) async {
    await tester.runAsync(() async {
      for (final session in sessions) {
        session.splitId ??= 'test-split';
        await HiveService.putSessionRaw(session);
      }
      await hiveHarness.prepareTraining(plans);
    });
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkoutPlanProvider>(
            create: (_) => _PlanProvider(plans),
          ),
          ChangeNotifierProvider<WorkoutSessionProvider>(
            create: (_) => _SessionProvider(sessions),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
          home: Align(
            alignment: Alignment.topLeft,
            child: SizedBox.fromSize(
              size: size,
              child: MediaQuery(
                data: MediaQueryData(
                  size: size,
                  textScaler: TextScaler.linear(textScale),
                ),
                child: const HomeScreen(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('Back closes plan actions, then leaves Manage', (tester) async {
    await pumpHome(tester, plans: [populatedPlan()]);
    await tester.tap(find.text('Manage'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Plan actions'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Edit plan'), findsNothing);
    expect(find.text('Done'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Manage'), findsOneWidget);
  });

  testWidgets('New plan opens the plan editor', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1400);
    addTearDown(tester.view.reset);
    await pumpHome(
      tester,
      size: const Size(390, 1400),
      plans: [populatedPlan()],
    );
    await tester.tap(find.text('New plan'));
    await tester.pumpAndSettle();
    expect(find.byType(PlanEditorScreen), findsOneWidget);
  });

  testWidgets('dragging a plan onto another card changes grid order', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    final plans = [
      populatedPlan(),
      populatedPlan().copyWith(id: 'plan-2', name: 'Pull Day'),
      populatedPlan().copyWith(id: 'plan-3', name: 'Leg Day'),
    ];
    await pumpHome(tester, size: const Size(1200, 800), plans: plans);
    await tester.tap(find.text('Manage'));
    await tester.pumpAndSettle();

    final source = find.byTooltip('Drag to reorder Push Day');
    final target = find.byTooltip('Drag to reorder Pull Day');
    expect(source, findsOneWidget);
    expect(target, findsOneWidget);

    await tester.dragFrom(
      tester.getCenter(source),
      tester.getCenter(target) - tester.getCenter(source),
    );
    await tester.pumpAndSettle();

    final provider = Provider.of<WorkoutPlanProvider>(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    expect(provider.plans.map((plan) => plan.id), [
      'plan-2',
      'plan-1',
      'plan-3',
    ]);
  });

  testWidgets('Move later in plan actions reorders the plans', (tester) async {
    final plans = [
      populatedPlan(),
      populatedPlan().copyWith(id: 'plan-2', name: 'Pull Day'),
    ];
    await pumpHome(tester, plans: plans);
    await tester.tap(find.text('Manage'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Plan actions').first);
    await tester.pumpAndSettle();
    expect(find.text('Move later'), findsOneWidget);

    await tester.tap(find.text('Move later'));
    await tester.pumpAndSettle();
    final provider = Provider.of<WorkoutPlanProvider>(
      tester.element(find.byType(HomeScreen)),
      listen: false,
    );
    expect(provider.plans.first.id, 'plan-2');
  });

  List<WorkoutPlan> rotationPlans() => [
    populatedPlan(),
    populatedPlan().copyWith(
      id: 'plan-2',
      name: 'Pull Day',
      planColor: kPlanColors[3],
    ),
    populatedPlan().copyWith(
      id: 'plan-3',
      name: 'Leg Day',
      planColor: kPlanColors[6],
    ),
  ];

  WorkoutSession pullSession(DateTime date) => WorkoutSession(
    id: 'session-pull',
    planId: 'plan-2',
    planName: 'Pull Day',
    date: date,
    exercises: const [],
  );

  testWidgets('a draft does not advance the rotation or count as trained', (
    tester,
  ) async {
    final plans = rotationPlans();
    final draft = WorkoutSession(
      id: 'draft-pull',
      planId: plans[1].id,
      planName: plans[1].name,
      date: DateTime.now(),
      exercises: const [],
      isCompleted: false,
    );
    await pumpHome(tester, plans: plans, sessions: [draft]);

    expect(find.text('Workout 1 of 3'), findsOneWidget);
    expect(find.text('0 workouts'), findsOneWidget);
    expect(find.byIcon(LucideIcons.check), findsNothing);
  });

  testWidgets('up next card and button start the plan after the last trained, '
      'and a plan row only opens it', (tester) async {
    // The timer notification has no plugin in tests.
    const notifications = MethodChannel(
      'com.aalishms.opengym/workout_timer_notification',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      notifications,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        notifications,
        null,
      ),
    );
    final yesterday = DateTime.now().subtract(const Duration(days: 1));
    final plans = rotationPlans();
    await pumpHome(tester, plans: plans, sessions: [pullSession(yesterday)]);

    expect(find.text('Next up'), findsOneWidget);
    expect(find.text('Workout 3 of 3'), findsOneWidget);

    // A tap anywhere on the card does what Start does; Start itself opens
    // the workout once.
    for (final (target, starts) in [
      (
        find.descendant(
          of: find.byType(HomePlanRow),
          matching: find.text('Leg Day'),
        ),
        false,
      ),
      (
        find.descendant(
          of: find.byType(UpNextCard),
          matching: find.text('Next up'),
        ),
        true,
      ),
      (
        find.descendant(
          of: find.byType(UpNextCard),
          matching: find.text('Leg Day'),
        ),
        true,
      ),
      (find.text('Start workout'), true),
    ]) {
      await tester.tap(target);
      await pumpWithStorage(tester);
      expect(
        find.byTooltip('Pause workout'),
        starts ? findsOneWidget : findsNothing,
        reason: 'the clock runs after $target: $starts',
      );
      final opened = find.byType(WorkoutScreen, skipOffstage: false);
      expect(opened, findsOneWidget, reason: '$target');
      final workout = tester.widget<WorkoutScreen>(opened);
      expect(workout.plan.name, 'Leg Day');
      expect(workout.planIndex, 2);
      Navigator.of(tester.element(opened)).pop();
      await pumpWithStorage(tester);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(WorkoutScreen), findsNothing);
    }
  });

  testWidgets(
    'snapshot counts performed sets and excludes drafts and other weeks',
    (tester) async {
      final today = DateTime(2026, 9, 30);
      final plan = populatedPlan();
      final older = WorkoutSession(
        date: today.subtract(const Duration(days: 8)),
        planName: 'Leg Day',
        exercises: const [],
      );
      final completed = WorkoutSession(
        date: today,
        planId: plan.id,
        planName: plan.name,
        exercises: [
          Exercise(
            name: 'Bench Press',
            sets: [Set(reps: 8, weight: 50), Set(reps: 0, weight: 50)],
          ),
        ],
      );
      final draft = WorkoutSession(
        date: today.add(const Duration(hours: 1)),
        planName: 'Draft',
        exercises: [
          Exercise(name: 'Squat', sets: [Set(reps: 5, weight: 80)]),
        ],
        isCompleted: false,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
          home: Scaffold(
            body: TrainingSnapshot(
              plans: [plan],
              sessions: [draft, older, completed],
              now: today,
            ),
          ),
        ),
      );

      expect(find.text('1 workout · 1 set'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Semantics &&
              widget.properties.label == 'Wednesday: 1 workout, 1 set, today',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Draft'), findsNothing);
    },
  );

  testWidgets('Home fits a small phone at large text', (tester) async {
    await pumpHome(
      tester,
      size: const Size(320, 700),
      textScale: 2,
      plans: rotationPlans(),
      sessions: [pullSession(DateTime.now())],
    );
    await tester.pump();
    expect(find.text('Next up'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('PlanStat.nextInRotation', () {
    List<WorkoutSession> trained(Map<String, int> daysAgoByPlan) => [
      for (final entry in daysAgoByPlan.entries)
        WorkoutSession(
          planName: entry.key,
          date: DateTime.now().subtract(Duration(days: entry.value)),
          exercises: const [],
        ),
    ];

    int next(Map<String, int> daysAgoByPlan) {
      final plans = rotationPlans();
      final stats = PlanStat.compute(plans, trained(daysAgoByPlan));
      return PlanStat.nextInRotation(stats, plans.length);
    }

    test('starts at the first plan when nothing is trained', () {
      expect(next({}), 0);
    });

    test('follows whichever plan was trained last', () {
      expect(next({'Push Day': 1, 'Pull Day': 3}), 1);
      expect(next({'Push Day': 3, 'Pull Day': 1}), 2);
    });

    test('wraps from the last plan back to the first', () {
      expect(next({'Leg Day': 0}), 0);
    });

    test('uses plan ids after renames and with duplicate names', () {
      final plans = rotationPlans();
      final renamedSession = WorkoutSession(
        planId: plans[1].id,
        planName: 'Old Pull Day',
        date: DateTime(2026, 9, 29),
        exercises: const [],
      );
      final duplicateName = plans[0].copyWith(name: plans[1].name);
      final stats = PlanStat.compute(
        [duplicateName, plans[1], plans[2]],
        [renamedSession],
      );

      expect(stats.singleWhere((stat) => stat.planIndex == 0).sessionCount, 0);
      expect(stats.singleWhere((stat) => stat.planIndex == 1).sessionCount, 1);
      expect(PlanStat.nextInRotation(stats, 3), 2);
    });

    test('falls back to names for sessions without plan ids', () {
      final stats = PlanStat.compute(rotationPlans(), trained({'Pull Day': 0}));
      expect(PlanStat.nextInRotation(stats, 3), 2);
    });
  });

  group('formatDaysAgo', () {
    final now = DateTime(2026, 9, 26, 9);

    test('reads in sentence case at every range', () {
      expect(formatDaysAgo(DateTime(2026, 9, 26, 7), now: now), 'Today');
      expect(formatDaysAgo(DateTime(2026, 9, 25, 23), now: now), 'Yesterday');
      expect(formatDaysAgo(DateTime(2026, 9, 21), now: now), '5 days ago');
      expect(formatDaysAgo(DateTime(2026, 9, 5), now: now), '3 weeks ago');
      expect(formatDaysAgo(DateTime(2026, 6, 1), now: now), '3 months ago');
    });

    test('a daylight saving change does not lose a day', () {
      // Europe's clocks go forward overnight here, so in those time zones the
      // two local midnights are 23 hours apart.
      final after = DateTime(2026, 3, 30);
      expect(formatDaysAgo(DateTime(2026, 3, 29), now: after), 'Yesterday');
    });
  });

  testWidgets('the in-progress row opens the live workout, as Resume does', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1400);
    addTearDown(tester.view.reset);
    final plans = rotationPlans();
    final now = DateTime.now();
    // Paused twenty minutes ago, so it is live without a ticking clock.
    final live = WorkoutSession(
      id: 'live-pull',
      planId: plans[1].id,
      planName: plans[1].name,
      date: now.subtract(const Duration(minutes: 20)),
      startedAt: now.subtract(const Duration(minutes: 20)),
      durationSeconds: 600,
      isCompleted: false,
      exercises: const [],
    );
    await pumpHome(
      tester,
      size: const Size(390, 1400),
      plans: plans,
      sessions: [live],
    );
    await tester.pumpAndSettle();

    /// The live workout the screen opened on; closes it again.
    Future<String?> openedWorkout() async {
      final screen = find.byType(WorkoutScreen);
      final key =
          tester.widget<WorkoutScreen>(screen).destination?.navigationKey;
      Navigator.of(tester.element(screen)).pop();
      await tester.pumpAndSettle();
      return key;
    }

    await tester.tap(find.text('Resume workout'));
    await tester.pumpAndSettle();
    expect(await openedWorkout(), contains('live-pull'));

    final row = find.byWidgetPredicate(
      (widget) =>
          widget is HomePlanRow && widget.status == HomePlanStatus.inProgress,
    );
    expect(tester.widget<HomePlanRow>(row).plan.id, plans[1].id);
    await tester.tap(find.descendant(of: row, matching: find.text('Pull Day')));
    await tester.pumpAndSettle();
    expect(await openedWorkout(), contains('live-pull'));
  });
}

class _PlanProvider extends WorkoutPlanProvider {
  _PlanProvider(this.values);
  List<WorkoutPlan> values;

  @override
  List<WorkoutPlan> get plans => values;

  @override
  Future<void> reorderPlans(int oldIndex, int newIndex) async {
    final reordered = List<WorkoutPlan>.of(values);
    reordered.insert(newIndex, reordered.removeAt(oldIndex));
    values = reordered;
    notifyListeners();
  }
}

class _SessionProvider extends WorkoutSessionProvider {
  _SessionProvider(this.values);
  final List<WorkoutSession> values;
  @override
  List<WorkoutSession> get sessions => values;

  // These tests exercise navigation and layout; real writes are covered by
  // workout_entry_test and controlled failures by async_mutation_feedback_test.
  @override
  Future<void> upsertSession(WorkoutSession session) async {}
}
