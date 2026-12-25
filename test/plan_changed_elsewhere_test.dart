import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/plan_editor_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

ExerciseTemplate _lift(String name) => ExerciseTemplate(
  name: name,
  sets: 3,
  setTargets: [for (var i = 0; i < 3; i++) SetTemplate(weight: 60, reps: 5)],
);

/// A sync stores another device's version of a plan while this one is being
/// changed here.
void main() {
  final harness = HiveTestHarness();
  late WorkoutPlanProvider provider;

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(harness.open);

  WorkoutPlan stored() => HiveService.getPlanById('p')!;
  List<String> lifts(WorkoutPlan plan) => [
    for (final e in plan.exercises) e.name,
  ];

  /// What a pull does with another device's version.
  Future<void> arrive(
    WidgetTester tester,
    WorkoutPlan Function(WorkoutPlan stored) change,
  ) => tester.runAsync(() async {
    await HiveService.putPlanRaw(
      change(stored()).copyWith(updatedAt: DateTime.now(), dirty: false),
    );
    provider.loadPlans();
  });

  void editorTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await tester.runAsync(
            () => harness.prepareTraining([
              WorkoutPlan(
                id: 'p',
                name: 'Push',
                planColor: kPlanColors[0],
                position: 0,
                exercises: [_lift('Bench Press')],
              ),
            ]),
          );
          provider = WorkoutPlanProvider();
          await tester.pumpWidget(
            ChangeNotifierProvider.value(
              value: provider,
              child: MaterialApp(
                home: Builder(
                  builder:
                      (context) => TextButton(
                        onPressed:
                            () => Navigator.push(
                              context,
                              MaterialPageRoute<void>(
                                builder: (_) => PlanEditorScreen.edit(stored()),
                              ),
                            ),
                        child: const Text('Open'),
                      ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, () async {
            provider.dispose();
            await harness.close();
          });
        }
      });

  WorkoutPlan heavier(WorkoutPlan plan) => plan.copyWith(
    name: 'Push heavy',
    exercises: [...plan.exercises, _lift('Overhead Press')],
  );
  Future<void> rename(WidgetTester tester) =>
      tester.enterText(find.byType(TextField).first, 'Push day');
  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save'));
    await pumpWithStorage(tester);
  }

  editorTest('saving asks before replacing a newer version', (tester) async {
    await rename(tester);
    await arrive(tester, heavier);
    await save(tester);
    expect(find.text('Plan changed on another device'), findsOneWidget);
    expect(stored().name, 'Push heavy');

    await tester.tap(find.text('Keep editing'));
    await pumpWithStorage(tester);
    expect(stored().name, 'Push heavy');
    expect(lifts(stored()), ['Bench Press', 'Overhead Press']);
    expect(find.text('Push day'), findsOneWidget);

    await save(tester);
    await tester.tap(find.text('Save mine'));
    await pumpWithStorage(tester);
    expect(stored().name, 'Push day');
    expect(lifts(stored()), ['Bench Press']);
    expect(stored().dirty, isTrue);
    expect(find.text('Open'), findsOneWidget);
  });

  editorTest('a version arriving during the question is asked about too', (
    tester,
  ) async {
    await rename(tester);
    await arrive(tester, heavier);
    await save(tester);
    await arrive(tester, (plan) => plan.copyWith(name: 'Push heavier'));
    await tester.tap(find.text('Save mine'));
    await pumpWithStorage(tester);
    expect(find.text('Plan changed on another device'), findsOneWidget);
    expect(stored().name, 'Push heavier');
  });

  editorTest('saving without an edit keeps the newer version', (tester) async {
    await arrive(tester, heavier);
    await save(tester);
    expect(find.text('Plan changed on another device'), findsNothing);
    expect(stored().name, 'Push heavy');
    expect(lifts(stored()), ['Bench Press', 'Overhead Press']);
  });

  editorTest('what the editor does not edit is kept without a question', (
    tester,
  ) async {
    await rename(tester);
    const program = {
      'block-a': {
        'weeks': [
          {'loadPercent': 5},
        ],
      },
    };
    await arrive(
      tester,
      (plan) => plan.copyWith(position: 4, blockPrograms: program),
    );
    await save(tester);
    expect(find.text('Plan changed on another device'), findsNothing);
    expect(stored().name, 'Push day');
    expect(stored().position, 4);
    expect(stored().blockPrograms, program);
  });

  editorTest('a plan deleted elsewhere stays deleted, and the edit can be '
      'kept as a new plan', (tester) async {
    await rename(tester);
    await arrive(tester, (plan) => plan.copyWith(deletedAt: DateTime.now()));
    await save(tester);
    expect(find.text('Plan deleted on another device'), findsOneWidget);
    await tester.tap(find.text('Save as new plan'));
    await pumpWithStorage(tester);
    expect(stored().deletedAt, isNotNull);
    final kept = HiveService.getPlans().single;
    expect(kept.id, isNot('p'));
    expect(kept.name, 'Push day');
    expect(lifts(kept), ['Bench Press']);
    expect(find.text('Open'), findsOneWidget);
  });

  editorTest('a new colour is the only thing Home saves', (tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: provider),
          ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
          home: const HomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Plan actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Change color'));
    await tester.pumpAndSettle();
    await arrive(tester, heavier);
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.label == 'Red',
      ),
    );
    await tester.tap(find.text('Save'));
    await pumpWithStorage(tester);
    expect(stored().planColor, isNot(kPlanColors[0]));
    expect(stored().name, 'Push heavy');
    expect(lifts(stored()), ['Bench Press', 'Overhead Press']);
    expect(stored().dirty, isTrue);
  });
}
