import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/motion.dart';
import 'package:gymapp/widgets/underline_tab_strip.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final harness = HiveTestHarness();
  final plans = [
    for (final name in ['Push', 'Pull', 'Legs'])
      WorkoutPlan(
        id: name,
        name: name,
        exercises: [
          for (var index = 0; index < 8; index++)
            ExerciseTemplate(name: '$name exercise $index', sets: 1),
        ],
      ),
  ];

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await loadTestFonts();
    await harness.open();
  });
  tearDownAll(harness.close);
  setUp(() async {
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    for (final plan in plans) {
      for (final week in [1, 2]) {
        final session = WorkoutSession(
          id: '${plan.id}-$week',
          planId: plan.id,
          planName: plan.name,
          weekNumber: week,
          date: DateTime(2026, 9, week),
          isCompleted: week == 1,
          exercises: [
            for (final template in plan.exercises)
              Exercise(name: template.name, sets: []),
          ],
        );
        await Hive.box<WorkoutSession>(
          HiveService.sessionsBox,
        ).put(session.id, session);
      }
    }
  });

  Future<void> open(
    WidgetTester tester, {
    int index = 1,
    _Plans? planProvider,
    _Sessions? sessions,
    WorkoutPlan? plan,
    bool reduceMotion = false,
    bool fromHome = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 844);
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => harness.prepareTraining([
        ...planProvider?.plans ?? plans,
        if (plan != null && !(planProvider?.plans ?? plans).contains(plan))
          plan,
      ]),
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<WorkoutPlanProvider>.value(
            value: planProvider ?? _Plans(plans),
          ),
          ChangeNotifierProvider<WorkoutSessionProvider>.value(
            value: sessions ?? _Sessions(),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(disableAnimations: reduceMotion),
                child: child!,
              ),
          home:
              fromHome
                  ? Builder(
                    builder:
                        (context) => Scaffold(
                          body: TextButton(
                            onPressed:
                                () => Navigator.push(
                                  context,
                                  MaterialPageRoute<void>(
                                    builder:
                                        (_) => WorkoutScreen(
                                          plan: plan ?? plans[index],
                                          planIndex: index,
                                        ),
                                  ),
                                ),
                            child: const Text('Open workout'),
                          ),
                        ),
                  )
                  : WorkoutScreen(plan: plan ?? plans[index], planIndex: index),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (fromHome) {
      await tester.tap(find.text('Open workout'));
      await tester.pumpAndSettle();
    }
  }

  String currentPlan(WidgetTester tester) =>
      tester.widget<WorkoutScreen>(find.byType(WorkoutScreen)).plan.name;

  int selectedWeek(WidgetTester tester) {
    final strip = tester.widget<TrainingBlockStrip>(
      find.byType(TrainingBlockStrip),
    );
    return strip.weeksByBlock.values
            .expand((weeks) => weeks)
            .firstWhere((w) => w.id == strip.selectedWeekId)
            .number -
        1;
  }

  Future<void> swipe(WidgetTester tester, double dx) async {
    await tester.drag(find.byType(CustomScrollView), Offset(dx, 0));
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
  }

  testWidgets('body swipes follow plan order and stop at both boundaries', (
    tester,
  ) async {
    await open(tester);
    for (final step in [
      (dx: -160.0, name: 'Legs'),
      (dx: -160.0, name: 'Legs'),
      (dx: 160.0, name: 'Pull'),
      (dx: 160.0, name: 'Push'),
      (dx: 160.0, name: 'Push'),
    ]) {
      await swipe(tester, step.dx);
      expect(currentPlan(tester), step.name);
      expect(selectedWeek(tester), 1);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('body swipes use the current plan identity after reordering', (
    tester,
  ) async {
    final provider = _Plans(plans);
    await open(tester, planProvider: provider);
    provider.replace([plans[1], plans[2], plans[0]]);
    await tester.pump();
    await swipe(tester, -160);
    expect(currentPlan(tester), 'Legs');
    await swipe(tester, 160);
    expect(currentPlan(tester), 'Pull');
  });

  testWidgets(
    'header and body swipes distinguish migrated plans by their assigned IDs',
    (tester) async {
      final legacyPlans = [
        for (final plan in plans)
          WorkoutPlan(name: plan.name, exercises: plan.exercises),
      ];
      await open(
        tester,
        plan: legacyPlans[1],
        planProvider: _Plans(legacyPlans),
      );
      final header =
          find
              .descendant(of: find.byType(AppBar), matching: find.text('Pull'))
              .first;
      await tester.drag(header, const Offset(130, 0));
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Push');
      await swipe(tester, -160);
      expect(currentPlan(tester), 'Pull');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'switching by swipes and tabs leaves one workout route to close',
    (tester) async {
      await open(tester, fromHome: true);
      await swipe(tester, -160);
      await swipe(tester, 160);
      final planStrip = find.byWidgetPredicate(
        (widget) =>
            widget is UnderlineTabStrip && widget.rule == StripRule.bottom,
      );
      await tester.tap(
        find.descendant(of: planStrip, matching: find.text('Push')),
      );
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Push');
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(WorkoutScreen), findsNothing);
      expect(find.text('Open workout'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('vertical and diagonal scrolling and short drags keep the plan', (
    tester,
  ) async {
    await open(tester);
    final scrollable =
        find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first;
    final position = tester.state<ScrollableState>(scrollable).position;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(0));
    expect(currentPlan(tester), 'Pull');
    await tester.drag(find.byType(CustomScrollView), const Offset(-120, -160));
    await tester.pumpAndSettle();
    expect(currentPlan(tester), 'Pull');
    await tester.drag(find.byType(CustomScrollView), const Offset(-25, 0));
    await tester.pumpAndSettle();
    expect(currentPlan(tester), 'Pull');
    expect(selectedWeek(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a missing active plan does not impersonate another plan', (
    tester,
  ) async {
    await open(tester, planProvider: _Plans([plans[0], plans[2]]));
    await swipe(tester, -160);
    expect(currentPlan(tester), 'Pull');
    expect(find.text('Pull').first, findsOneWidget);
    expect(selectedWeek(tester), 1);
  });

  /// How far [plan]'s log has moved sideways, and how visible it is.
  (double, double) logOf(WidgetTester tester, String plan) {
    final log = find.ancestor(
      of: find.text('$plan exercise 0'),
      matching: find.byType(CustomScrollView),
    );
    final offset =
        tester
            .widget<Transform>(
              find.ancestor(of: log, matching: find.byType(Transform)).first,
            )
            .transform
            .storage[12];
    final opacity =
        tester
            .widget<Opacity>(
              find.ancestor(of: log, matching: find.byType(Opacity)).first,
            )
            .opacity;
    return (offset, opacity);
  }

  testWidgets('plan transitions trade logs in the swipe direction', (
    tester,
  ) async {
    await open(tester);
    for (final dx in [-160.0, 160.0]) {
      final from = dx < 0 ? 'Pull' : 'Legs';
      final to = dx < 0 ? 'Legs' : 'Pull';
      await tester.drag(find.byType(CustomScrollView), Offset(dx, 0));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 140));
      final title =
          find
              .descendant(of: find.byType(AppBar), matching: find.text(to))
              .last;
      final route = ModalRoute.of(tester.element(title))!;
      expect(route.animation!.value, inExclusiveRange(0, 1));
      // The old log went on the way the finger went, and has cleared out.
      final (leaving, leavingOpacity) = logOf(tester, from);
      expect(leaving.sign, dx.sign);
      expect(leavingOpacity, 0);
      // The new one comes in from the side the finger came from, fading in.
      final (arriving, arrivingOpacity) = logOf(tester, to);
      expect(arriving.sign, -dx.sign);
      expect(arriving.abs(), lessThan(AppMotion.swipeShift(600)));
      expect(arrivingOpacity, inExclusiveRange(0, 1));
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(currentPlan(tester), to);
      expect(logOf(tester, to), (0.0, 1.0));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('workout content follows a swipe before the plan changes', (
    tester,
  ) async {
    await open(tester);
    final gesture = await tester.startGesture(const Offset(300, 450));
    await gesture.moveBy(const Offset(-20, 0));
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    final (offset, opacity) = logOf(tester, 'Pull');
    expect(offset, -80);
    expect(opacity, inExclusiveRange(0.5, 1));
    expect(currentPlan(tester), 'Pull');
    await gesture.up();
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(currentPlan(tester), 'Legs');
  });

  testWidgets(
    'a switch with the keypad open saves what was typed and closes the keypad',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final sessions = _Sessions();
      await open(tester, sessions: sessions);
      await tester.tap(
        find.descendant(
          of: find.byType(ExerciseCard).first,
          matching: find.text('Add set'),
        ),
      );
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Close keypad'), findsOneWidget);
      await tester.tap(find.text('5').last);
      await tester.pump();
      // Swiped on the log above the open keypad.
      await tester.dragFrom(const Offset(300, 250), const Offset(-160, 0));
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      final saved = sessions.writes.lastWhere(
        (write) => write.planId == 'Pull',
      );
      expect(saved.exercises.first.sets.single.weight, 5);
      expect(find.bySemanticsLabel('Close keypad'), findsNothing);
      expect(SetEntryTable.keyboardHeight.value, 0);
      expect(find.byType(WorkoutScreen), findsOneWidget);
      semantics.dispose();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion switches plans immediately', (tester) async {
    await open(tester, reduceMotion: true);
    await swipe(tester, -160);
    final route = ModalRoute.of(tester.element(find.byType(WorkoutScreen)))!;
    expect(currentPlan(tester), 'Legs');
    expect(route.transitionDuration, Duration.zero);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'swipes wait for saving and a failed save keeps edits available',
    (tester) async {
      final sessions = _Sessions()..pending = Completer<void>();
      await open(tester, sessions: sessions);
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      expect(sessions.writes, hasLength(1));
      await tester.drag(find.byType(CustomScrollView), const Offset(-160, 0));
      await tester.pump();
      expect(currentPlan(tester), 'Pull');
      await tester.dragFrom(const Offset(300, 450), const Offset(-160, 0));
      await tester.pump();
      expect(sessions.writes, hasLength(1));
      sessions.pending!.completeError(StateError('disk full'));
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Pull');
      expect(find.text('Retry'), findsOneWidget);
      expect(
        tester
            .widget<ExerciseCard>(find.byType(ExerciseCard).first)
            .exercise
            .sets,
        hasLength(1),
      );

      sessions.pending = Completer<void>();
      await tester.drag(find.byType(CustomScrollView), const Offset(-160, 0));
      await tester.pump();
      expect(currentPlan(tester), 'Pull');
      expect(sessions.writes, hasLength(2));
      sessions.pending!.complete();
      await pumpWithStorage(tester);
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
      final saved = sessions.writes.last;
      expect(saved.planId, 'Pull');
      expect(saved.weekNumber, 2);
      expect(saved.exercises.first.sets, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );
}

class _Plans extends WorkoutPlanProvider {
  List<WorkoutPlan> values;
  _Plans(this.values);

  @override
  List<WorkoutPlan> get plans => values;

  void replace(List<WorkoutPlan> plans) {
    values = plans;
    notifyListeners();
  }
}

class _Sessions extends WorkoutSessionProvider {
  final List<WorkoutSession> writes = [];
  Completer<void>? pending;

  @override
  Future<void> upsertSession(WorkoutSession session) async {
    writes.add(session);
    await pending?.future;
  }
}
