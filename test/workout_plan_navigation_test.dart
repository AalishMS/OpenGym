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
import 'package:gymapp/widgets/underline_tab_strip.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
import 'package:gymapp/widgets/workout/workout_header.dart';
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
    _Plans? planProvider,
    _Sessions? sessions,
    bool fromHome = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(600, 844);
    addTearDown(tester.view.reset);
    await tester.runAsync(
      () => harness.prepareTraining(planProvider?.plans ?? plans),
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
                                          plan: plans[1],
                                          planIndex: 1,
                                        ),
                                  ),
                                ),
                            child: const Text('Open workout'),
                          ),
                        ),
                  )
                  : WorkoutScreen(plan: plans[1], planIndex: 1),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (fromHome) {
      await tester.tap(find.text('Open workout'));
      await tester.pumpAndSettle();
    }
  }

  /// The plan on show: the one the plan tabs have selected.
  String currentPlan(WidgetTester tester) {
    final tabs = tester.widget<WorkoutPlanTabs>(find.byType(WorkoutPlanTabs));
    return tabs.selectedIndex < 0
        ? tester.widget<WorkoutScreen>(find.byType(WorkoutScreen)).plan.name
        : tabs.plans[tabs.selectedIndex].name;
  }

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

  testWidgets(
    'a swipe goes on while saving, and a failed save brings its plan back '
    'with the edits kept',
    (tester) async {
      final sessions = _Sessions()..pending = Completer<void>();
      await open(tester, sessions: sessions);
      tester.widget<ExerciseCard>(find.byType(ExerciseCard).first).onAddSet(0);
      await tester.pump();
      expect(sessions.writes, hasLength(1));
      await tester.drag(find.byType(CustomScrollView), const Offset(-160, 0));
      await tester.pumpAndSettle();
      // The swipe doesn't wait for the save, and starts no second one.
      expect(currentPlan(tester), 'Legs');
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
      await tester.pumpAndSettle();
      expect(currentPlan(tester), 'Legs');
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
