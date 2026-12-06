import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/screens/workout_summary_screen.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/plan_title_hero.dart';
import 'package:gymapp/widgets/workout/workout_dialogs.dart';
import 'package:gymapp/widgets/workout/workout_header.dart';

import 'support/test_fonts.dart';

/// A plan typed in lower case reads the way Home shows it everywhere it is
/// displayed, while the stored name keeps what the user typed.
void main() {
  setUpAll(loadTestFonts);

  Widget app(Widget home) => MaterialApp(
    theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
    home: home,
  );

  final upper = WorkoutPlan(id: 'upper', name: 'upper body', exercises: []);
  final lower = WorkoutPlan(id: 'lower', name: 'lower day', exercises: []);

  testWidgets('the workout header and plan tabs raise each word', (
    tester,
  ) async {
    await tester.pumpWidget(
      app(
        Scaffold(
          appBar: WorkoutPlanTabs(
            accent: Colors.teal,
            plans: [upper, lower],
            selectedIndex: 0,
            controller: null,
            previousIndex: null,
            onSelect: (_, _) {},
          ),
          body: WorkoutPlanTitle(
            plan: upper,
            color: Colors.teal,
            heroTag: 'plan-upper',
          ),
        ),
      ),
    );
    await tester.pump();

    // The hero carries the same text Home's card does, so the flight lands.
    final hero = tester.widget<PlanTitleHero>(find.byType(PlanTitleHero));
    expect(hero.text, 'Upper Body');
    expect(find.text('Lower Day'), findsOneWidget);
    expect(find.textContaining('upper body'), findsNothing);
    expect(upper.name, 'upper body');
  });

  testWidgets('the workout summary names the plan the same way', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final session = WorkoutSession(
      id: 'current',
      planId: 'upper',
      planName: 'upper body',
      date: DateTime(2026, 11, 5),
      weekNumber: 1,
      durationSeconds: 1800,
      isCompleted: true,
      exercises: [],
    );
    await tester.pumpWidget(
      app(
        WorkoutSummaryScreen(
          session: session,
          history: [session],
          records: const [],
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Upper Body'), findsOneWidget);
    expect(find.text('upper body'), findsNothing);
  });

  testWidgets('dialogs that name a plan raise each word', (tester) async {
    await tester.pumpWidget(
      app(
        Builder(
          builder:
              (context) => Center(
                child: TextButton(
                  onPressed:
                      () => WorkoutDialogs.showDeletePlanDialog(
                        context,
                        planName: 'upper body',
                      ),
                  child: const Text('Open'),
                ),
              ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.textContaining('"Upper Body"'), findsOneWidget);
  });
}
