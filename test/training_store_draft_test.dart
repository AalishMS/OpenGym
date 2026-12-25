import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/training_block_provider.dart';
import 'package:gymapp/providers/workout_controller.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

/// The training store the workout screen's plans share, as one unfinished
/// workout in it is saved.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = HiveTestHarness();
  late WorkoutPlan plan;
  late TrainingBlockProvider store;
  late WorkoutSessionProvider sessions;
  late int told;

  setUpAll(() async {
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

  setUp(() async {
    await harness.open();
    final started = DateTime.now().subtract(const Duration(minutes: 30));
    final row = WorkoutPlan(
      id: 'p',
      name: 'Push',
      exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
    );
    await HiveService.putPlanRaw(row);
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: 'draft',
        planId: 'p',
        planName: 'Push',
        date: started,
        startedAt: started,
        timerStartedAt: started,
        durationSeconds: 0,
        isCompleted: false,
        exercises: [
          Exercise(
            name: 'Bench Press',
            sets: [gym.Set(weight: 60, reps: 5, done: false)],
          ),
        ],
      ),
    );
    await harness.prepareTraining([row]);
    plan = HiveService.getPlanById('p')!;
    sessions = WorkoutSessionProvider();
    store = TrainingBlockProvider(
      splitIdProvider: () => plan.splitId,
      ownerId: () => plan.userId,
    );
    told = 0;
    store.addListener(() => told++);
  });
  tearDown(() async {
    store.dispose();
    sessions.dispose();
    await harness.close();
  });

  WorkoutSession stored() => HiveService.getSessionById('draft')!;

  test('takes a saved set in, reading and telling nothing else', () async {
    final weeks = store.weekById;
    final week = stored().trainingWeekId!;
    await sessions.upsertSession(
      stored().copyWith(
        exercises: [
          Exercise(name: 'Bench Press', sets: [gym.Set(weight: 80, reps: 5)]),
        ],
      ),
    );
    final scans = HiveService.sessionScans;
    expect(store.adoptDraft('draft'), isTrue);
    expect(HiveService.sessionScans, scans);
    expect(told, 0);
    expect(identical(store.weekById, weeks), isTrue);
    for (final held in [
      store.sessionById['draft'],
      store.sessionsForSlot('p', week).single,
      store.destination('p', week),
    ]) {
      expect(held!.exercises.single.sets.single.weight, 80);
    }
  });

  test('any other change needs the whole reload', () async {
    Future<void> refuses(String change, WorkoutSession row) async {
      await HiveService.putSessionRaw(row);
      expect(store.adoptDraft(row.id!), isFalse, reason: change);
      expect(store.sessionById['draft']!.isCompleted, isFalse);
    }

    final draft = stored();
    await refuses('a new workout', draft.copyWith(id: 'other'));
    await refuses('logged', draft.copyWith(isCompleted: true));
    await refuses('deleted', draft.copyWith(deletedAt: DateTime.now()));
    await refuses('another week', draft.copyWith(trainingWeekId: 'w2'));
    await refuses('another plan', draft.copyWith(planId: 'q'));
    expect(store.adoptDraft('missing'), isFalse);
  });

  test('says which unfinished workout was saved, and only then', () async {
    final heard = <String?>[];
    sessions.addListener(() => heard.add(sessions.changedDraft));
    await sessions.upsertSession(stored().copyWith(durationSeconds: 5));
    sessions.loadSessions();
    await sessions.upsertSession(stored().copyWith(isCompleted: true));
    await sessions.deleteSession('draft');
    expect(heard, ['draft', null, null, null]);
    expect(sessions.changedDraft, isNull);
  });

  test('a timer paused from its notification shows at once', () async {
    final workout = WorkoutController(
      plan: plan,
      destination: WorkoutDestination.week(
        'p',
        legacyTrainingWeekId(plan.splitId!, 1),
      ),
      weightUnit: () => 'kg',
      provided: store,
      sessions: () => sessions,
      showMessage: (_) {},
      confirmPauseOther: (_) async => false,
    );
    addTearDown(workout.dispose);
    expect(workout.currentSession().isTimerRunning, isTrue);
    await sessions.upsertSession(
      stored().copyWith(timerStartedAt: null, durationSeconds: 1800),
    );
    expect(store.adoptDraft('draft'), isTrue);
    workout.draftSaved('draft');
    expect(workout.currentSession().isTimerRunning, isFalse);
    expect(workout.currentSession().durationSeconds, 1800);
  });
}
