import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:gymapp/widgets/motion/collapsible.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/set_done_toggle.dart';
import 'package:gymapp/widgets/workout/workout_gestures_hint.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final harness = HiveTestHarness();
  void workoutTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, harness.close);
        }
      });

  final plan = WorkoutPlan(
    id: 'gestures-hint',
    name: 'Push day',
    planColor: 4,
    exercises: [
      ExerciseTemplate(name: 'Bench Press', sets: 2),
      ExerciseTemplate(name: 'Overhead Press', sets: 2),
    ],
  );
  final exercises = [
    Exercise(
      name: 'Bench Press',
      sets: [gym.Set(weight: 70, reps: 8), gym.Set(weight: 70, reps: 8)],
    ),
    Exercise(
      name: 'Overhead Press',
      sets: [gym.Set(weight: 50, reps: 8), gym.Set(weight: 50, reps: 8)],
    ),
  ];

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(harness.open);
  tearDownAll(harness.close);

  Future<void> seed({required bool logged}) async {
    final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
    await box.clear();
    for (final week in [5, 6]) {
      final session = WorkoutSession(
        id: 'week-$week',
        planId: plan.id,
        planName: plan.name,
        date: DateTime(2026, 9, week),
        weekNumber: week,
        isCompleted: week == 5 || logged,
        durationSeconds: 0,
        exercises: exercises,
      );
      await box.put(session.id, session);
    }
    await harness.prepareTraining([plan]);
  }

  Widget host({double scale = 1}) => MultiProvider(
    key: UniqueKey(),
    providers: [
      ChangeNotifierProvider<WorkoutPlanProvider>(
        create: (_) => _Plans([plan]),
      ),
      ChangeNotifierProvider<WorkoutSessionProvider>(
        create: (_) => WorkoutSessionProvider(),
      ),
    ],
    child: MaterialApp(
      theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
      builder:
          (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
      home: WorkoutScreen(
        plan: plan,
        planIndex: 0,
        destination: WorkoutDestination.week(
          plan.id!,
          legacyTrainingWeekId(plan.splitId!, 6),
        ),
      ),
    ),
  );

  Future<void> open(
    WidgetTester tester, {
    required bool logged,
    required bool pending,
    bool? setDone = false,
  }) async {
    final stored = <String, Object>{
      TutorialPreferences.workoutGesturesHintKey: pending,
    };
    if (setDone != null) stored[TutorialPreferences.setDoneGuideKey] = setDone;
    SharedPreferences.setMockInitialValues(stored);
    await tester.runAsync(() => seed(logged: logged));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host());
    await pumpWithStorage(tester);
  }

  final hint = find.text(kWorkoutGesturesHint);
  final guide = find.text(kSetDoneGuideTitle);

  workoutTest('the hint shows above the first exercise of a draft while it '
      'is pending', (tester) async {
    await open(tester, logged: false, pending: true);
    expect(hint, findsOneWidget);
    expect(
      tester.getRect(hint).bottom,
      lessThan(tester.getRect(find.byType(ExerciseCard).first).top),
    );
    expect(find.widgetWithText(TextButton, 'Got it'), findsOneWidget);

    // One quiet node that reads the sentence, with a real button; nothing
    // is announced as it appears.
    final semantics = tester.ensureSemantics();
    final node = tester.getSemantics(hint);
    expect(node.label, contains('Hold a set to delete it'));
    expect(node.getSemanticsData().flagsCollection.isLiveRegion, isFalse);
    expect(
      tester.getSemantics(find.widgetWithText(TextButton, 'Got it')),
      matchesSemantics(
        label: 'Got it',
        isButton: true,
        hasTapAction: true,
        hasFocusAction: true,
        isFocusable: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    semantics.dispose();
  });

  workoutTest('Got it folds the hint away for good', (tester) async {
    await open(tester, logged: false, pending: true);
    await tester.tap(find.widgetWithText(TextButton, 'Got it'));
    await tester.pump();
    // It folds closed rather than vanishing, and takes no more taps.
    expect(
      find.ancestor(of: hint, matching: find.byType(Collapsible)),
      findsOneWidget,
    );
    await pumpWithStorage(tester);
    expect(hint, findsNothing);
    expect(await TutorialPreferences.isWorkoutGesturesHintPending(), isFalse);

    // Opening the workout again does not bring it back.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(host());
    await pumpWithStorage(tester);
    expect(find.text('Bench Press'), findsOneWidget);
    expect(hint, findsNothing);
  });

  workoutTest('a logged workout has no hint', (tester) async {
    await open(tester, logged: true, pending: true);
    expect(find.text('Bench Press'), findsOneWidget);
    expect(hint, findsNothing);
    expect(await TutorialPreferences.isWorkoutGesturesHintPending(), isTrue);
  });

  workoutTest('no hint unless the tour left it pending', (tester) async {
    await open(tester, logged: false, pending: false);
    expect(find.text('Bench Press'), findsOneWidget);
    // Closed it has no height, which a scrolling list counts as offstage.
    expect(
      find.byType(WorkoutGesturesHint, skipOffstage: false),
      findsOneWidget,
    );
    expect(hint, findsNothing);
    expect(guide, findsNothing);
  });

  workoutTest('an installation that never had the tour is shown, once, how '
      'a set is marked done, with a number to try it on', (tester) async {
    // No stored choice: the guide is new to every installation.
    await open(tester, logged: false, pending: false, setDone: null);
    expect(hint, findsNothing);
    expect(guide, findsOneWidget);
    expect(find.text(kSetDoneGuide), findsOneWidget);
    expect(
      tester.getRect(guide).bottom,
      lessThan(tester.getRect(find.byType(ExerciseCard).first).top),
    );

    // The sample number ticks like a real one, and logs nothing.
    final demo = find.byKey(const ValueKey('set-done-demo'));
    final mark = find.descendant(of: demo, matching: find.byType(SetDoneMark));
    expect(tester.widget<SetDoneMark>(mark).done, isFalse);
    expect(find.text('Try it: tap this number.'), findsOneWidget);
    await tester.tap(demo);
    await tester.pumpAndSettle();
    expect(tester.widget<SetDoneMark>(mark).done, isTrue);
    expect(find.text('Done. Tap the check to undo.'), findsOneWidget);
    expect(
      HiveService.getSessionById(
        'week-6',
      )!.exercises.expand((e) => e.sets).every((set) => set.done != true),
      isTrue,
    );
    await tester.tap(demo);
    await tester.pumpAndSettle();
    expect(tester.widget<SetDoneMark>(mark).done, isFalse);

    // The sample says nothing to a screen reader: the sentence does.
    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel(RegExp('Try it')), findsNothing);
    semantics.dispose();

    await tester.tap(find.widgetWithText(TextButton, 'Got it'));
    await pumpWithStorage(tester);
    expect(guide, findsNothing);
    expect(await TutorialPreferences.isSetDoneGuidePending(), isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(host());
    await pumpWithStorage(tester);
    expect(find.text('Bench Press'), findsOneWidget);
    expect(guide, findsNothing);
  });

  workoutTest('someone learning the gestures learns the ticks in the same '
      'notice, and Got it settles both', (tester) async {
    await open(tester, logged: false, pending: true, setDone: null);
    expect(hint, findsOneWidget);
    expect(guide, findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Got it'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Got it'));
    await pumpWithStorage(tester);
    expect(hint, findsNothing);
    expect(guide, findsNothing);
    expect(await TutorialPreferences.isWorkoutGesturesHintPending(), isFalse);
    expect(await TutorialPreferences.isSetDoneGuidePending(), isFalse);
  });

  workoutTest('the whole notice fits a 320dp phone at twice the text size', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.workoutGesturesHintKey: true,
    });
    await tester.runAsync(() => seed(logged: false));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(scale: 2));
    await pumpWithStorage(tester);
    expect(tester.takeException(), isNull);
    expect(hint, findsOneWidget);
    expect(guide, findsOneWidget);
    // It scrolls with the log, so the exercises are still reachable.
    await tester.scrollUntilVisible(
      find.text('Bench Press'),
      120,
      scrollable:
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Bench Press'), findsOneWidget);
  });

  workoutTest('a logged workout keeps the set-done guide for later', (
    tester,
  ) async {
    await open(tester, logged: true, pending: false, setDone: null);
    expect(find.text('Bench Press'), findsOneWidget);
    expect(guide, findsNothing);
    expect(await TutorialPreferences.isSetDoneGuidePending(), isTrue);
  });
}

class _Plans extends WorkoutPlanProvider {
  final List<WorkoutPlan> values;
  _Plans(this.values);

  @override
  List<WorkoutPlan> get plans => values;
}
