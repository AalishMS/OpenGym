import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/open_workout.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/live_session_index.dart';
import 'package:gymapp/services/unfinished_workouts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

/// Deleting a plan must not strand the workout still open in it.
void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
  });
  setUp(harness.open);

  /// Push, with a paused draft holding [done] sets marked done of three.
  Future<void> seed({int done = 2, DateTime? started}) async {
    final plan = WorkoutPlan(
      id: 'p',
      name: 'Push',
      exercises: [ExerciseTemplate(name: 'Bench Press', sets: 3)],
    );
    await HiveService.putPlanRaw(plan);
    final at = started ?? DateTime.now().subtract(const Duration(hours: 1));
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: 'draft',
        planId: 'p',
        planName: 'Push',
        date: at,
        startedAt: at,
        durationSeconds: 1800,
        isCompleted: false,
        exercises: [
          Exercise(
            name: 'Bench Press',
            sets: [
              for (var i = 0; i < 3; i++)
                gym.Set(weight: 60, reps: 5, done: i < done),
            ],
          ),
        ],
      ),
    );
    await harness.prepareTraining([plan]);
  }

  WorkoutSession stored() => HiveService.getSessionById('draft')!;
  bool planDeleted() => HiveService.getPlanById('p')!.deletedAt != null;

  void app(
    String name,
    Widget home,
    Future<void> Function(WidgetTester) body, {
    int done = 2,
  }) => testWidgets(name, (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 880);
    addTearDown(tester.view.reset);
    try {
      await tester.runAsync(() => seed(done: done));
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
            ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
          ],
          child: MaterialApp(home: home),
        ),
      );
      await pumpWithStorage(tester);
      await body(tester);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });

  Future<void> askToDelete(WidgetTester tester) async {
    await tester.tap(find.text('Manage'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Plan actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete plan'));
    await tester.pumpAndSettle();
  }

  group('deleting a plan', () {
    app('can finish its workout first', const HomeScreen(), (tester) async {
      await askToDelete(tester);
      expect(find.textContaining('2 sets done'), findsOneWidget);
      await tester.tap(find.text('Finish and delete plan'));
      await pumpWithStorage(tester);
      expect(planDeleted(), isTrue);
      expect(stored().isCompleted, isTrue);
      expect(stored().durationSeconds, 1800);
      // Only what was done is logged.
      expect(stored().exercises.single.sets, hasLength(2));
      expect(HiveService.getCompletedSessions(), hasLength(1));
      expect(find.text('Workout logged and plan deleted'), findsOneWidget);
    });

    app(
      'says when another of its workouts has nothing done',
      const HomeScreen(),
      (tester) async {
        await tester.runAsync(
          () => HiveService.putSessionRaw(
            stored().copyWith(
              id: 'other',
              exercises: [
                Exercise(
                  name: 'Bench Press',
                  sets: [gym.Set(weight: 60, reps: 5, done: false)],
                ),
              ],
            ),
          ),
        );
        await askToDelete(tester);
        expect(
          find.textContaining(
            'One has no sets marked done and will be discarded either way.',
          ),
          findsOneWidget,
        );
        await tester.tap(find.text('Finish and delete plan'));
        await pumpWithStorage(tester);
        expect(stored().isCompleted, isTrue);
        expect(HiveService.getSessionById('other')!.deletedAt, isNotNull);
      },
    );

    app('can discard its workout', const HomeScreen(), (tester) async {
      await askToDelete(tester);
      await tester.tap(find.text('Discard and delete plan'));
      await pumpWithStorage(tester);
      expect(planDeleted(), isTrue);
      expect(stored().deletedAt, isNotNull);
    });

    app('can be called off', const HomeScreen(), (tester) async {
      await askToDelete(tester);
      await tester.tap(find.text('Cancel'));
      await pumpWithStorage(tester);
      expect(planDeleted(), isFalse);
      expect(stored().deletedAt, isNull);
      expect(stored().isCompleted, isFalse);
      // Closes the 12-hour timer an open workout keeps.
      await tester.runAsync(() => HiveService.softDeleteSession('draft'));
    });

    app('says when nothing in its workout was done', const HomeScreen(), (
      tester,
    ) async {
      await askToDelete(tester);
      expect(find.textContaining('no sets marked done'), findsOneWidget);
      await tester.tap(find.text('Delete').last);
      await pumpWithStorage(tester);
      expect(planDeleted(), isTrue);
      expect(stored().deletedAt, isNotNull);
    }, done: 0);
  });

  group('a workout whose plan is gone', () {
    Widget opener() => Builder(
      builder:
          (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                await HiveService.softDeletePlan('p');
                if (context.mounted) await openLoggedWorkout(context, stored());
              },
              child: const Text('Open'),
            ),
          ),
    );

    app('can be finished from the editor', opener(), (tester) async {
      await tester.tap(find.text('Open'));
      await pumpWithStorage(tester);
      expect(find.byType(EditSessionScreen), findsOneWidget);
      await tester.tap(find.text('Finish'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('finish-performed-only')));
      await pumpWithStorage(tester);
      expect(find.byType(EditSessionScreen), findsNothing);
      expect(stored().isCompleted, isTrue);
      expect(stored().exercises.single.sets, hasLength(2));
      expect(HiveService.getCompletedSessions(), hasLength(1));
    });

    app('can be discarded from the editor', opener(), (tester) async {
      await tester.tap(find.text('Open'));
      await pumpWithStorage(tester);
      await tester.tap(find.byTooltip('Workout actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard workout'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await pumpWithStorage(tester);
      expect(find.byType(EditSessionScreen), findsNothing);
      expect(stored().deletedAt, isNotNull);
      expect(stored().isCompleted, isFalse);
    });
  });

  group('storage', () {
    tearDown(harness.close);

    test('a stranded workout stays in reach however old it is', () async {
      await seed(started: DateTime.now().subtract(const Duration(days: 40)));
      LiveSessionIndex index() {
        final index = LiveSessionIndex(
          HiveService.liveSessionIndex().box,
          isStranded: HiveService.planWasDeleted,
        );
        addTearDown(index.dispose);
        return index;
      }

      expect(index().live, isNull);
      await HiveService.softDeletePlan('p');
      final after = index();
      expect(after.live?.id, 'draft');
      var notified = 0;
      after.addListener(() => notified++);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(notified, 0, reason: 'No expiry to wait for.');
      expect(HiveService.liveSessionIndex().live?.id, 'draft');
    });

    test('a workout that changed since is not discarded', () async {
      await seed();
      final asked = [stored().copyWith()];
      await HiveService.putSessionRaw(
        stored().copyWith(
          exercises: [
            for (final e in stored().exercises)
              e.copyWith(
                sets: [for (final s in e.sets) s.copyWith(done: true)],
              ),
          ],
        ),
      );
      await expectLater(
        UnfinishedWorkouts.settle('p', asked, finish: false),
        throwsStateError,
      );
      expect(stored().deletedAt, isNull);
    });

    test('one another device logged is not discarded', () async {
      await seed();
      final seen = stored();
      await HiveService.putSessionRaw(seen.copyWith(isCompleted: true));
      await expectLater(
        UnfinishedWorkouts.discard(seen),
        throwsA(isA<WorkoutChangedElsewhere>()),
      );
      expect(stored().deletedAt, isNull);
    });

    test('sets another device added are not written over', () async {
      await seed();
      final opened = stored();
      await HiveService.putSessionRaw(
        opened.copyWith(
          exercises: [
            for (final e in opened.exercises)
              e.copyWith(
                sets: [...e.sets, gym.Set(weight: 65, reps: 5, done: true)],
              ),
          ],
        ),
      );
      await expectLater(
        UnfinishedWorkouts.finish(
          opened.copyWith(planName: 'Mine'),
          confirmRemaining: false,
          opened: opened,
        ),
        throwsA(isA<WorkoutChangedElsewhere>()),
      );
      expect(stored().isCompleted, isFalse);
      expect(stored().exercises.single.sets, hasLength(4));
      // Seen as it is now, it can be finished.
      await UnfinishedWorkouts.finish(
        stored(),
        confirmRemaining: false,
        opened: stored(),
      );
      expect(stored().exercises.single.sets, hasLength(3));
    });

    test('a week that was only opened is not unfinished', () async {
      await seed(done: 0);
      await HiveService.putSessionRaw(
        stored().copyWith(startedAt: null, durationSeconds: 0),
      );
      expect(UnfinishedWorkouts.ofPlan('p'), isEmpty);
    });
  });
}
