import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/account_set_aside.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/coach/coach_key_store.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/local_only_mode.dart';
import 'package:gymapp/services/recovery_ledger.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/training_recovery_snapshots.dart';
import 'package:gymapp/utils/split_identity.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'support/hive_test_harness.dart';

const _uuid = Uuid();
final _stamp = DateTime.utc(2026, 3, 1);
const _signInLink =
    'io.opengym.app://callback/#access_token=test-token&refresh_token=refresh-token&expires_in=3600&token_type=bearer&type=signup';

class _Seeded {
  _Seeded(this.split, this.plan, this.session, this.exercise);
  final String split;
  final String plan;
  final String session;
  final String exercise;
}

void main() {
  final storage = HiveTestHarness();
  // The account the auth server reports for the next sign-in.
  var account = '';

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/user')) {
          return http.Response(
            jsonEncode({
              'id': account,
              'aud': 'authenticated',
              'role': 'authenticated',
              'email': 'person@example.com',
              'created_at': '2026-01-01T00:00:00Z',
              'app_metadata': <String, dynamic>{},
              'user_metadata': <String, dynamic>{},
            }),
            200,
          );
        }
        // The database is out of reach, so a sync leaves its work queued.
        if (request.url.path.startsWith('/rest/')) {
          return http.Response(
            '{"message":"offline","code":"OFFLINE"}',
            503,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 200);
      }),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    LocalOnlyMode.active.value = false;
    await storage.open(includeSplits: true);
  });
  tearDown(() async {
    AdoptLocalData.debugAfterSetAside = null;
    if (SupabaseService.currentUserId != null) {
      await SupabaseService.signOut();
    }
    await storage.close();
  });

  Future<void> signIn(String userId) async {
    account = userId;
    await SupabaseService.auth.getSessionFromUrl(Uri.parse(_signInLink));
    expect(SupabaseService.currentUserId, userId);
  }

  Future<void> markAllSynced() async {
    for (final r in HiveService.getAllSplitsRaw()) {
      await HiveService.putSplitRaw(r.copyWith(dirty: false));
    }
    for (final r in HiveService.getAllPlansRaw()) {
      await HiveService.putPlanRaw(r.copyWith(dirty: false));
    }
    for (final r in HiveService.getAllSessionsRaw()) {
      await HiveService.putSessionRaw(r.copyWith(dirty: false));
    }
    for (final r in HiveService.getAllTrainingBlocksRaw()) {
      await HiveService.putTrainingBlockRaw(r.copyWith(dirty: false));
    }
    for (final r in HiveService.getAllTrainingWeeksRaw()) {
      await HiveService.putTrainingWeekRaw(r.copyWith(dirty: false));
    }
    for (final r in HiveService.getAllWorkoutProgressRaw()) {
      await HiveService.putWorkoutProgressRaw(r.copyWith(dirty: false));
    }
    for (final r in HiveService.getAllSplitPreferencesRaw()) {
      await HiveService.putSplitPreferenceRaw(
        SplitPreference(
          userId: r.userId,
          activeSplitId: r.activeSplitId,
          updatedAt: r.updatedAt,
          dirty: false,
        ),
      );
    }
    for (final d in ExerciseCatalog.stored) {
      await ExerciseCatalog.put(d.copyWith(dirty: false));
    }
  }

  /// [owner]'s cache as a signed-in device holds it: a split, a plan, a
  /// logged workout and a custom exercise, all synced unless
  /// [unsyncedWorkout].
  Future<_Seeded> seedAccount(
    String owner, {
    bool unsyncedWorkout = false,
  }) async {
    final seeded = _Seeded(_uuid.v4(), _uuid.v4(), _uuid.v4(), _uuid.v4());
    await HiveService.putSplitRaw(
      Split(
        id: seeded.split,
        name: 'Upper lower',
        createdAt: _stamp,
        userId: owner,
        updatedAt: _stamp,
      ),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: seeded.plan,
        name: 'Push',
        exercises: [],
        splitId: seeded.split,
        userId: owner,
        updatedAt: _stamp,
      ),
    );
    await TrainingBlockMigration().normalize(ownerId: owner);
    final week = HiveService.getAllTrainingWeeksRaw().firstWhere(
      (w) => w.splitId == seeded.split,
    );
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: seeded.session,
        date: _stamp,
        planName: 'Push',
        planId: seeded.plan,
        splitId: seeded.split,
        userId: owner,
        trainingWeekId: week.id,
        updatedAt: _stamp,
        exercises: [],
      ),
    );
    await ExerciseCatalog.put(
      ExerciseDefinition(
        id: seeded.exercise,
        name: 'Private press $owner',
        userId: owner,
        updatedAt: _stamp,
      ),
    );
    await markAllSynced();
    if (unsyncedWorkout) {
      final session = HiveService.getSessionById(seeded.session)!;
      await HiveService.putSessionRaw(
        session.copyWith(
          dirty: true,
          updatedAt: _stamp.add(const Duration(days: 1)),
        ),
      );
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('lastUserId', owner);
    await prefs.setBool('adopted_$owner', true);
    return seeded;
  }

  /// Nothing [owner] had is in the live cache.
  void expectNothingOf(String owner, _Seeded seeded) {
    expect(HiveService.getSessionById(seeded.session), isNull);
    expect(HiveService.getPlanById(seeded.plan), isNull);
    expect(HiveService.getSplitById(seeded.split), isNull);
    expect(ExerciseCatalog.findByName('Private press $owner'), isNull);
    final owners = {
      ...HiveService.getAllSplitsRaw().map((r) => r.userId),
      ...HiveService.getAllPlansRaw().map((r) => r.userId),
      ...HiveService.getAllSessionsRaw().map((r) => r.userId),
      ...HiveService.getAllTrainingBlocksRaw().map((r) => r.userId),
      ...HiveService.getAllTrainingWeeksRaw().map((r) => r.userId),
      ...HiveService.getAllWorkoutProgressRaw().map((r) => r.userId),
      ...HiveService.getAllSplitPreferencesRaw().map((r) => r.userId),
      ...ExerciseCatalog.stored.map((r) => r.userId),
    };
    expect(owners, isNot(contains(owner)));
  }

  bool cacheIsEmpty() =>
      HiveService.getAllSplitsRaw().isEmpty &&
      HiveService.getAllPlansRaw().isEmpty &&
      HiveService.getAllSessionsRaw().isEmpty &&
      HiveService.getAllTrainingBlocksRaw().isEmpty &&
      HiveService.getAllTrainingWeeksRaw().isEmpty &&
      HiveService.getAllWorkoutProgressRaw().isEmpty &&
      HiveService.getAllSplitPreferencesRaw().isEmpty &&
      ExerciseCatalog.stored.isEmpty;

  group('pending changes', () {
    test('name workouts and plans, and other changes only alone', () {
      expect(
        const PendingChanges(workouts: 2, plans: 1, other: 4).sentence,
        "2 workouts and 1 plan haven't reached your account yet.",
      );
      expect(
        const PendingChanges(workouts: 1, other: 2).sentence,
        "1 workout hasn't reached your account yet.",
      );
      expect(
        const PendingChanges(other: 3).sentence,
        "3 changes haven't reached your account yet.",
      );
      expect(const PendingChanges().isEmpty, isTrue);
    });
  });

  group('signing out', () {
    test(
      'with everything synced removes the account copy from the device',
      () async {
        final a = _uuid.v4();
        await signIn(a);
        await seedAccount(a);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('plans_last_pulled', '2026-03-01T00:00:00Z');
        await prefs.setString('sessions_last_pulled', '2026-03-01T00:00:00Z');
        await prefs.setString('training_full_pull_$a', '2026-03-01T00:00:00Z');
        await prefs.setString('split_scope_backup_plans_$a', '[]');
        final recovery = TrainingBlockRestore().snapshotPath(a);
        await TrainingRecoverySnapshots.write(recovery, '{}');

        final pending = await AdoptLocalData.syncBeforeSignOut();
        expect(pending.isEmpty, isTrue);
        await AdoptLocalData.signOut();

        expect(SupabaseService.currentUserId, isNull);
        expect(cacheIsEmpty(), isTrue);
        expect(prefs.getString('lastUserId'), isNull);
        expect(await RecoveryLedger.cacheOwner(), isNull);
        expect(prefs.getString('plans_last_pulled'), isNull);
        expect(prefs.getString('sessions_last_pulled'), isNull);
        expect(prefs.getString('training_full_pull_$a'), isNull);
        expect(prefs.getString('split_scope_backup_plans_$a'), isNull);
        expect(await TrainingRecoverySnapshots.exists(recovery), isFalse);
        // Nothing was waiting, so nothing is kept for the account either.
        expect(await AccountSetAside.exists(a), isFalse);
        expect(LocalOnlyMode.active.value, isFalse);
      },
    );

    test('with an unsynced workout reports it, and signing out anyway sets '
        'it aside for the account alone', () async {
      final a = _uuid.v4();
      final b = _uuid.v4();
      await signIn(a);
      final seeded = await seedAccount(a, unsyncedWorkout: true);

      final pending = await AdoptLocalData.syncBeforeSignOut();
      expect(pending.workouts, 1);
      expect(pending.sentence, "1 workout hasn't reached your account yet.");

      await AdoptLocalData.signOut();
      expect(cacheIsEmpty(), isTrue);
      expect(await AccountSetAside.exists(a), isTrue);

      // Another account on this device sees nothing of it.
      await AdoptLocalData.prepareLocalForUser(b);
      expectNothingOf(a, seeded);
      expect(await AccountSetAside.exists(a), isTrue);

      // It comes back when its own account signs in here again, still
      // waiting to sync.
      await AdoptLocalData.prepareLocalForUser(a);
      final session = HiveService.getSessionById(seeded.session)!;
      expect(session.userId, a);
      expect(session.dirty, isTrue);
      expect(HiveService.getPlanById(seeded.plan)!.userId, a);
      expect(ExerciseCatalog.getById(seeded.exercise)!.userId, a);
      expect(await AccountSetAside.exists(a), isFalse);
      // And the account in between is gone from the cache in turn.
      expect(HiveService.getAllSplitsRaw().map((s) => s.userId).toSet(), {a});
    });
  });

  group('another account signing in', () {
    test('without a sign-out sets the previous unsynced rows aside, and only '
        'their owner gets them back', () async {
      final a = _uuid.v4();
      final b = _uuid.v4();
      final c = _uuid.v4();
      // The session expired: the cache is still the previous account's.
      final seeded = await seedAccount(a, unsyncedWorkout: true);

      await AdoptLocalData.prepareLocalForUser(b);
      expectNothingOf(a, seeded);
      expect(await AccountSetAside.exists(a), isTrue);

      await AdoptLocalData.prepareLocalForUser(c);
      expectNothingOf(a, seeded);
      expect(await AccountSetAside.exists(a), isTrue);

      await AdoptLocalData.prepareLocalForUser(a);
      expect(HiveService.getSessionById(seeded.session)!.dirty, isTrue);
      expect(HiveService.getSplitById(seeded.split)!.userId, a);
      expect(await AccountSetAside.exists(a), isFalse);
    });

    test('still hides a fully synced previous account and keeps nothing of '
        'it', () async {
      final a = _uuid.v4();
      final b = _uuid.v4();
      final seeded = await seedAccount(a);

      await AdoptLocalData.prepareLocalForUser(b);
      expectNothingOf(a, seeded);
      expect(await AccountSetAside.exists(a), isFalse);
      expect(HiveService.getSplits().single.id, defaultSplitIdForUser(b));
    });

    test('sets aside a save that landed after the handover rather than '
        'adopting it', () async {
      final a = _uuid.v4();
      final b = _uuid.v4();
      await signIn(a);
      final seeded = await seedAccount(a);
      await AdoptLocalData.signOut();
      expect(cacheIsEmpty(), isTrue);

      // A closing workout screen saves one last time.
      final late = WorkoutSession(
        id: _uuid.v4(),
        date: _stamp,
        planName: 'Push',
        planId: seeded.plan,
        splitId: seeded.split,
        userId: a,
        updatedAt: _stamp,
        dirty: true,
        exercises: [],
      );
      await HiveService.putSessionRaw(late);

      await AdoptLocalData.prepareLocalForUser(b);
      expect(HiveService.getSessionById(late.id!), isNull);
      final copy = await AccountSetAside.read(a);
      expect(copy!.graph.sessions.map((s) => s.id), [late.id]);
    });
  });

  test('signing in again keeps a save of its own that landed after signing '
      'out', () async {
    final a = _uuid.v4();
    await signIn(a);
    await seedAccount(a);
    await AdoptLocalData.signOut();
    await signIn(a);

    // A closing screen saves the account's default split and a new block.
    final split = defaultSplitIdForUser(a);
    await HiveService.putSplitRaw(
      Split(
        id: split,
        name: 'My Split',
        createdAt: _stamp,
        userId: a,
        updatedAt: _stamp,
        dirty: true,
      ),
    );
    final block = TrainingBlock(
      id: _uuid.v4(),
      splitId: split,
      name: 'Deload',
      position: 0,
      createdAt: _stamp,
      updatedAt: _stamp,
      userId: a,
      dirty: true,
    );
    await HiveService.putTrainingBlockRaw(block);
    await HiveService.putTrainingWeekRaw(
      TrainingWeek(
        id: _uuid.v4(),
        splitId: split,
        blockId: block.id,
        number: 1,
        createdAt: _stamp,
        updatedAt: _stamp,
        userId: a,
        dirty: true,
      ),
    );

    await AdoptLocalData.prepareLocalForUser(a);
    final kept = HiveService.getTrainingBlockById(block.id)!;
    expect(kept.name, 'Deload');
    expect(kept.dirty, isTrue);
    expect(await AccountSetAside.exists(a), isFalse);
  });

  group('local-only use', () {
    test('is adopted when an account signs in later, beside what that '
        'account had set aside here', () async {
      final b = _uuid.v4();
      // The account used this device before and signed out with a workout
      // still unsynced.
      await signIn(b);
      final earlier = await seedAccount(b, unsyncedWorkout: true);
      await AdoptLocalData.signOut();

      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      final local = HiveService.getSplits().single;
      expect(local.userId, isNull);
      final localPlan = _uuid.v4();
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: localPlan,
          name: 'Legs',
          exercises: [],
          splitId: local.id,
          updatedAt: _stamp,
          dirty: true,
        ),
      );
      await TrainingBlockMigration().normalize(ownerId: null);

      await AdoptLocalData.prepareLocalForUser(b, addLocalData: true);
      final adopted = HiveService.getPlanById(localPlan)!;
      expect(adopted.userId, b);
      expect(adopted.dirty, isTrue);
      expect(HiveService.getSplitById(local.id)!.userId, b);
      expect(HiveService.getSessionById(earlier.session)!.dirty, isTrue);
      expect(HiveService.getPlanById(earlier.plan), isNotNull);
      // Every row now belongs to the account; none is left unowned.
      expect(
        {
          ...HiveService.getAllSplitsRaw().map((r) => r.userId),
          ...HiveService.getAllPlansRaw().map((r) => r.userId),
          ...HiveService.getAllSessionsRaw().map((r) => r.userId),
          ...HiveService.getAllTrainingBlocksRaw().map((r) => r.userId),
          ...HiveService.getAllTrainingWeeksRaw().map((r) => r.userId),
          ...HiveService.getAllWorkoutProgressRaw().map((r) => r.userId),
        },
        {b},
      );
      expect(HiveService.getSplitPreference(kLocalPreferenceKey), isNull);
      expect(LocalOnlyMode.active.value, isFalse);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('local_only_mode'), isNull);
    });

    test('is adopted by an account that was here before, when the app stopped '
        'during its sign-in', () async {
      final b = _uuid.v4();
      await signIn(b);
      final earlier = await seedAccount(b, unsyncedWorkout: true);
      await AdoptLocalData.signOut();
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      final local = HiveService.getSplits().single;
      final plans = [_uuid.v4(), _uuid.v4()];
      for (final (index, id) in plans.indexed) {
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: id,
            name: 'Legs $index',
            exercises: [],
            splitId: local.id,
            updatedAt: _stamp,
            dirty: true,
          ),
        );
      }
      await TrainingBlockMigration().normalize(ownerId: null);
      // It stopped once the cache was the account's, with one plan adopted.
      await RecoveryLedger.setCacheOwner(b);
      await HiveService.putPlanRaw(
        HiveService.getPlanById(plans.first)!.copyWith(userId: b),
      );

      await AdoptLocalData.prepareLocalForUser(b);
      for (final id in plans) {
        expect(HiveService.getPlanById(id)!.userId, b);
        expect(HiveService.getPlanById(id)!.dirty, isTrue);
      }
      expect(HiveService.getSplitById(local.id)!.userId, b);
      expect(HiveService.getSessionById(earlier.session)!.userId, b);
      expect(
        HiveService.getAllTrainingWeeksRaw().map((w) => w.userId).toSet(),
        {b},
      );
    });

    test('that was never used adds no empty split to the account', () async {
      final c = _uuid.v4();
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      final local = HiveService.getSplits().single;

      await AdoptLocalData.prepareLocalForUser(c);
      expect(HiveService.getSplitById(local.id), isNull);
      final split = HiveService.getSplits().single;
      expect(split.id, defaultSplitIdForUser(c));
      // Provisional, so the account's own copy wins the first sync.
      expect(split.updatedAt, isNull);
    });

    test('takes over from an account whose session ended, and sets its '
        'unsynced rows aside', () async {
      final a = _uuid.v4();
      final seeded = await seedAccount(a, unsyncedWorkout: true);

      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      expectNothingOf(a, seeded);
      expect(await AccountSetAside.exists(a), isTrue);
      expect(HiveService.getSplits().single.userId, isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('lastUserId'), isNull);
      expect(await RecoveryLedger.cacheOwner(), isNull);
    });

    test('is remembered across launches', () async {
      await LocalOnlyMode.start();
      LocalOnlyMode.active.value = false;
      await LocalOnlyMode.load();
      expect(LocalOnlyMode.active.value, isTrue);
      await LocalOnlyMode.end();
      await LocalOnlyMode.load();
      expect(LocalOnlyMode.active.value, isFalse);
    });
  });

  group('an interrupted handover', () {
    test('drops the pull cursors before any row, and a sign-in over the '
        'cleared cache never overwrites the account workspace', () async {
      final a = _uuid.v4();
      await signIn(a);
      await seedAccount(a);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('splits_last_pulled', '5');
      await prefs.setString('training_full_pull_$a', '2026-03-01T00:00:00Z');
      var checked = false;
      AdoptLocalData.debugAfterSetAside = () async {
        // The rows are still here, the cursors already gone.
        expect(HiveService.getAllSplitsRaw(), isNotEmpty);
        expect(prefs.getString('splits_last_pulled'), isNull);
        expect(prefs.getString('training_full_pull_$a'), isNull);
        checked = true;
      };
      await AdoptLocalData.signOut();
      expect(checked, isTrue);
      AdoptLocalData.debugAfterSetAside = null;

      // As if the app stopped once the rows were gone, before the owner was
      // forgotten: the account signs in again over an empty cache.
      await prefs.setString('lastUserId', a);
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      final split = HiveService.getSplits().single;
      expect(split.id, defaultSplitIdForUser(a));
      // Provisional: the server's split, name and active choice win.
      expect(split.updatedAt, isNull);
      expect(HiveService.getSplitPreference(a)!.updatedAt, isNull);
    });

    test('keeps a save that lands while the copy is set aside, for its '
        'account', () async {
      final a = _uuid.v4();
      await signIn(a);
      final seeded = await seedAccount(a, unsyncedWorkout: true);
      final late = HiveService.getSessionById(
        seeded.session,
      )!.copyWith(id: _uuid.v4(), dirty: true);
      AdoptLocalData.debugAfterSetAside = () async {
        AdoptLocalData.debugAfterSetAside = null;
        await HiveService.putSessionRaw(late);
      };
      await AdoptLocalData.signOut();
      final kept = HiveService.getSessionById(late.id!)!;
      expect(kept.userId, a);
      expect(HiveService.getSessionById(seeded.session), isNull);

      // The next preparation sets it aside with the rest.
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      expect(HiveService.getSessionById(late.id!), isNull);
      final copy = await AccountSetAside.read(a);
      expect(
        copy!.graph.sessions.map((s) => s.id),
        containsAll([seeded.session, late.id]),
      );
    });

    test('finishes a write the app stopped in before setting the copy '
        'aside', () async {
      final a = _uuid.v4();
      await signIn(a);
      final seeded = await seedAccount(a);
      final graph = HiveService.readTrainingGraph(ownerId: a);
      final added = HiveService.getSessionById(
        seeded.session,
      )!.copyWith(id: _uuid.v4(), dirty: true);
      await expectLater(
        TrainingBlockRestore(
          onPhase: (phase) async {
            if (phase == 'plans') throw StateError('The app stopped.');
          },
        ).replace(
          graph: graph.copyWith(sessions: [...graph.sessions, added]),
          stampRecords: false,
        ),
        throwsStateError,
      );
      expect(HiveService.getSessionById(added.id!), isNull);

      await AdoptLocalData.signOut();
      final copy = await AccountSetAside.read(a);
      expect(copy!.graph.sessions.map((s) => s.id), contains(added.id));
      expect(
        await TrainingRecoverySnapshots.exists(
          TrainingBlockRestore().snapshotPath(a),
        ),
        isFalse,
      );
    });

    test('an unreadable set-aside copy is kept, and blocks no sign-out or '
        'sign-in', () async {
      final a = _uuid.v4();
      final b = _uuid.v4();
      await TrainingRecoverySnapshots.write(
        AccountSetAside.path(a),
        'not a copy',
      );
      await signIn(a);
      final seeded = await seedAccount(a, unsyncedWorkout: true);
      await AdoptLocalData.signOut();

      // Another account, and local-only use, still take the device.
      await AdoptLocalData.prepareLocalForUser(b);
      await AdoptLocalData.signOut();
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();

      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      expect(HiveService.getSessionById(seeded.session)!.dirty, isTrue);
      expect(
        await TrainingRecoverySnapshots.read(AccountSetAside.path(a)),
        'not a copy',
      );
    });
  });

  test('a save of a row already in the cache that lands mid-handover is kept '
      'for its account, never deleted unseen', () async {
    final a = _uuid.v4();
    await signIn(a);
    final seeded = await seedAccount(a);
    final edited = HiveService.getSessionById(
      seeded.session,
    )!.copyWith(dirty: true, updatedAt: _stamp.add(const Duration(days: 2)));
    AdoptLocalData.debugAfterSetAside = () async {
      AdoptLocalData.debugAfterSetAside = null;
      await HiveService.putSessionRaw(edited);
    };
    await AdoptLocalData.signOut();
    // The rest left; the edited workout stayed, still the account's.
    expect(HiveService.getPlanById(seeded.plan), isNull);
    final kept = HiveService.getSessionById(seeded.session)!;
    expect(kept.userId, a);
    expect(kept.updatedAt, edited.updatedAt);

    await LocalOnlyMode.start();
    await AdoptLocalData.prepareLocalOnly();
    expect(HiveService.getSessionById(seeded.session), isNull);
    final copy = await AccountSetAside.read(a);
    final setAside = copy!.graph.sessions.singleWhere(
      (s) => s.id == seeded.session,
    );
    expect(setAside.updatedAt, edited.updatedAt);
    expect(setAside.dirty, isTrue);
  });

  test('a workout deleted in place mid-handover keeps its tombstone for its '
      'account', () async {
    final a = _uuid.v4();
    await signIn(a);
    final seeded = await seedAccount(a);
    AdoptLocalData.debugAfterSetAside = () async {
      AdoptLocalData.debugAfterSetAside = null;
      // Edits the very object the handover read.
      await HiveService.softDeleteSession(seeded.session);
    };
    await AdoptLocalData.signOut();
    final kept = HiveService.getSessionById(seeded.session)!;
    expect(kept.deletedAt, isNotNull);
    expect(kept.dirty, isTrue);

    await LocalOnlyMode.start();
    await AdoptLocalData.prepareLocalOnly();
    expect(HiveService.getSessionById(seeded.session), isNull);
    final copy = await AccountSetAside.read(a);
    final tombstone = copy!.graph.sessions.singleWhere(
      (s) => s.id == seeded.session,
    );
    expect(tombstone.deletedAt, isNotNull);
    expect(tombstone.dirty, isTrue);
  });

  group('the Coach key', () {
    Future<String?> key(String? owner) =>
        CoachKeySlots.storage.read(key: CoachKeySlots.nameFor(owner));

    test('leaves with an account handed over without signing out', () async {
      final a = _uuid.v4();
      final b = _uuid.v4();
      await seedAccount(a);
      await CoachKeySlots.storage.write(
        key: CoachKeySlots.nameFor(a),
        value: 'key-a',
      );
      // A's session ended; B signs in on the device.
      await AdoptLocalData.prepareLocalForUser(b);
      expect(await key(a), isNull);

      await CoachKeySlots.storage.write(
        key: CoachKeySlots.nameFor(b),
        value: 'key-b',
      );
      // B's session ended; local-only use takes the device.
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      expect(await key(b), isNull);
    });

    test('moves on a sign-in resumed after the app stopped', () async {
      final a = _uuid.v4();
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      await CoachKeySlots.storage.write(
        key: CoachKeySlots.nameFor(null),
        value: 'device-key',
      );
      // The sign-in stopped once the cache was the account's, before the
      // key moved.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('lastUserId', a);
      await AdoptLocalData.prepareLocalForUser(a);
      expect(await key(a), 'device-key');
      expect(await key(null), isNull);
      // And again changes nothing.
      await AdoptLocalData.prepareLocalForUser(a);
      expect(await key(a), 'device-key');
    });
  });
}
