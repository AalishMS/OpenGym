import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/data/workout_presets.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/coach_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/services/account_set_aside.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/coach/coach_applier.dart';
import 'package:gymapp/services/coach/coach_client.dart';
import 'package:gymapp/services/coach/coach_key_store.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/local_only_mode.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/utils/split_identity.dart';
import 'package:gymapp/widgets/splits/split_dialogs.dart'
    show splitCountLabel, splitLimitMessage;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'support/coach_keys.dart';
import 'support/hive_test_harness.dart';
import 'support/replica_api.dart' show ReplicaApi;

const _uuid = Uuid();
final _stamp = DateTime.utc(2026, 3, 1);
const _signInLink =
    'io.opengym.app://callback/#access_token=test-token&refresh_token=refresh-token&expires_in=3600&token_type=bearer&type=signup';

/// Answers every Coach question with [output].
class _Coach implements CoachClient {
  _Coach(this.output);
  final String output;

  @override
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async =>
      CoachAnswer(output: output);
}

/// Renames the first plan and adds a leg day to the active split.
final String _proposal = jsonEncode({
  'reply': 'Added a leg day.',
  'proposal': {
    'target': 'active_split',
    'newSplitName': null,
    'plans': [
      {
        'ref': 'p1',
        'name': 'Full body A',
        'exercises': [
          {
            'name': 'Incline Dumbbell Press',
            'sets': [
              {'reps': 10, 'weight': 22.5},
            ],
            'note': null,
            'custom': false,
          },
        ],
      },
      {
        'ref': null,
        'name': 'Legs',
        'exercises': [
          {
            'name': 'Squat',
            'sets': [
              {'reps': 5, 'weight': 100},
            ],
            'note': null,
            'custom': false,
          },
        ],
      },
    ],
    'removePlanRefs': <String>[],
  },
});

void main() {
  final storage = HiveTestHarness();
  // The server: a replica of the REST API that answers every sync call.
  late ReplicaApi api;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
        if (!request.url.path.startsWith('/rest/') &&
            !request.url.path.endsWith('/user')) {
          return http.Response('{}', 200, request: request);
        }
        final response = await api.handle(request);
        return http.Response(
          response.body,
          response.statusCode,
          headers: {'content-type': 'application/json', ...response.headers},
          request: request,
        );
      }),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  setUp(() async {
    api = ReplicaApi()..enforceSplitForeignKey = true;
    SyncService.instance.forgetNegotiatedSchemas();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    LocalOnlyMode.active.value = false;
    await storage.open(includeSplits: true);
  });
  tearDown(() async {
    if (SupabaseService.currentUserId != null) {
      await SupabaseService.signOut();
    }
    await storage.close();
  });

  Future<void> signIn(String userId) async {
    api.userId = userId;
    await SupabaseService.auth.getSessionFromUrl(Uri.parse(_signInLink));
    expect(SupabaseService.currentUserId, userId);
  }

  Future<void> startLocalOnly() async {
    await LocalOnlyMode.start();
    await AdoptLocalData.prepareLocalOnly();
  }

  /// A plan in [splitId] with its training structure, as the editor saves it.
  Future<String> addPlan(String splitId, String name, {String? owner}) async {
    final id = _uuid.v4();
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: id,
        name: name,
        exercises: [],
        splitId: splitId,
        userId: owner,
        updatedAt: _stamp,
        dirty: true,
      ),
    );
    await TrainingBlockMigration().normalize(ownerId: owner);
    return id;
  }

  Set<String?> owners() => {
    ...HiveService.getAllSplitsRaw().map((r) => r.userId),
    ...HiveService.getAllPlansRaw().map((r) => r.userId),
    ...HiveService.getAllSessionsRaw().map((r) => r.userId),
    ...HiveService.getAllTrainingBlocksRaw().map((r) => r.userId),
    ...HiveService.getAllTrainingWeeksRaw().map((r) => r.userId),
    ...HiveService.getAllWorkoutProgressRaw().map((r) => r.userId),
    ...ExerciseCatalog.stored.map((r) => r.userId),
  };

  Future<String?> storedKey(String? owner) =>
      CoachKeySlots.storage.read(key: CoachKeySlots.nameFor(owner));

  test('local-only use manages splits, installs a program and applies a '
      'Coach proposal; signing in adopts all of it, the active split and '
      'the Coach key', () async {
    await startLocalOnly();
    final splits = SplitProvider();
    addTearDown(splits.dispose);
    expect(splits.splits.single.userId, isNull);

    // A ready-made program takes the untouched local `My Split`.
    final program = workoutPresets.first;
    final installed = await splits.installPreset(program);
    expect(installed.reusedDefaultSplit, isTrue);
    expect(splits.splits, hasLength(1));
    expect(HiveService.getPlans(splitId: installed.splitId), isNotEmpty);

    await splits.createSplit('Upper lower');
    final upper = splits.activeSplit!;
    expect(upper.name, 'Upper lower');
    await splits.renameSplit(upper.id, 'Upper lower A');
    expect(splits.activeSplit!.name, 'Upper lower A');

    await splits.createSplit('Temporary');
    final temporary = splits.activeSplitId!;
    final temporaryPlan = await addPlan(temporary, 'Gone');
    await splits.deleteSplit(temporary, upper.id);
    expect(HiveService.getPlanById(temporaryPlan)!.deletedAt, isNotNull);
    expect(splits.splits.map((s) => s.id), [installed.splitId, upper.id]);
    expect(splits.activeSplitId, upper.id);
    expect(HiveService.getSplitById(temporary)!.deletedAt, isNotNull);

    await splits.setActiveSplit(installed.splitId);
    expect(splits.activeSplitId, installed.splitId);
    expect(
      HiveService.getSplitPreference(kLocalPreferenceKey)!.activeSplitId,
      installed.splitId,
    );

    // The Coach, on a key pasted without an account.
    final coach = CoachProvider(
      splitProvider: splits,
      client: _Coach(_proposal),
      keyStore: SecureCoachKeyStore(ownerId: () => null),
      probeConnection: () async => true,
    );
    addTearDown(coach.dispose);
    expect(await coach.saveKey(kTestCoachKey), isNull);
    await coach.send('Add a leg day');
    final entry = coach.entries.lastWhere((e) => e.proposal != null);
    // Review opens: the proposal is still current.
    expect(coach.refreshStale(entry), isTrue);
    final outcome = await coach.apply(entry);
    expect(outcome, isA<CoachApplied>());
    final plans = HiveService.getPlans(splitId: installed.splitId);
    expect(plans.map((p) => p.name), containsAll(['Full body A', 'Legs']));

    // A workout and a custom exercise of the device's own.
    final week = HiveService.getAllTrainingWeeksRaw().firstWhere(
      (w) => w.splitId == installed.splitId && w.deletedAt == null,
    );
    final sessionId = _uuid.v4();
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: sessionId,
        date: _stamp,
        planName: plans.first.name,
        planId: plans.first.id,
        splitId: installed.splitId,
        trainingWeekId: week.id,
        updatedAt: _stamp,
        dirty: true,
        exercises: [],
      ),
    );
    final exerciseId = _uuid.v4();
    await ExerciseCatalog.put(
      ExerciseDefinition(id: exerciseId, name: 'Sled push', updatedAt: _stamp),
    );
    expect(owners(), {null});

    final a = _uuid.v4();
    await signIn(a);
    await AdoptLocalData.prepareLocalForUser(a, addLocalData: true);

    // Every live split, with everything in it, is the account's and waits to
    // upload.
    expect(owners(), {a});
    expect(HiveService.getSplits().map((s) => s.id), [
      installed.splitId,
      upper.id,
    ]);
    for (final split in HiveService.getAllSplitsRaw()) {
      expect(split.dirty, isTrue, reason: split.name);
    }
    expect(HiveService.getAllPlansRaw().every((p) => p.dirty == true), isTrue);
    expect(HiveService.getSessionById(sessionId)!.dirty, isTrue);
    expect(
      HiveService.getAllTrainingBlocksRaw().every((b) => b.dirty == true),
      isTrue,
    );
    expect(
      HiveService.getAllTrainingWeeksRaw().every((w) => w.dirty == true),
      isTrue,
    );
    expect(
      HiveService.getAllWorkoutProgressRaw().every((p) => p.dirty == true),
      isTrue,
    );
    expect(ExerciseCatalog.getById(exerciseId)!.dirty, isTrue);
    // The split deleted on this device never reached a server, so it and
    // everything in it leave rather than upload under a missing parent.
    expect(HiveService.getSplitById(temporary), isNull);
    expect(HiveService.getPlanById(temporaryPlan), isNull);
    expect(
      HiveService.getAllTrainingBlocksRaw().where(
        (b) => b.splitId == temporary,
      ),
      isEmpty,
    );
    // The active split carries over, and the local entry goes.
    expect(HiveService.getSplitPreference(a)!.activeSplitId, installed.splitId);
    expect(HiveService.getSplitPreference(kLocalPreferenceKey), isNull);
    // No split of the account's own was synthesized beside them.
    expect(HiveService.getSplitById(defaultSplitIdForUser(a)), isNull);
    // The key moved to the account.
    expect(await storedKey(a), kTestCoachKey);
    expect(await storedKey(null), isNull);

    // All of it uploads, with every parent before its children.
    await SyncService.instance.syncNow();
    expect(SyncService.instance.rejectedRows, isEmpty);
    expect(SyncService.instance.status, SyncStatus.synced);
    expect(api.tables['splits']!.map((r) => r['id']).toSet(), {
      installed.splitId,
      upper.id,
    });
    expect(api.byId('workout_sessions', sessionId), isNotNull);
    expect(api.byId('workout_plans', temporaryPlan), isNull);
  });

  test('a key the account already has is kept over the device key', () async {
    final a = _uuid.v4();
    await CoachKeySlots.storage.write(
      key: CoachKeySlots.nameFor(a),
      value: 'account-key',
    );
    await CoachKeySlots.storage.write(
      key: CoachKeySlots.nameFor(null),
      value: 'device-key',
    );
    await startLocalOnly();
    await signIn(a);
    await AdoptLocalData.prepareLocalForUser(a);
    expect(await storedKey(a), 'account-key');
    expect(await storedKey(null), isNull);
  });

  /// Three local splits with a plan each, as local-only use makes them.
  Future<List<Split>> threeLocalSplits() async {
    await startLocalOnly();
    final splits = SplitProvider();
    addTearDown(splits.dispose);
    await splits.renameSplit(splits.splits.single.id, 'Alpha');
    await splits.createSplit('Bravo');
    await splits.createSplit('Charlie');
    for (final split in splits.splits) {
      await addPlan(split.id, '${split.name} day');
    }
    return splits.splits;
  }

  /// [count] live splits of [a]'s on the server.
  List<String> serverSplits(String a, int count) {
    final ids = [for (var i = 0; i < count; i++) _uuid.v4()];
    api.tables['splits'] = [
      for (final (index, id) in ids.indexed)
        {
          'id': id,
          'user_id': a,
          'name': 'Server $index',
          'created_at': _stamp.toIso8601String(),
          'updated_at': _stamp.toIso8601String(),
          'deleted_at': null,
          'server_seq': _stamp.toIso8601String(),
        },
    ];
    return ids;
  }

  test('nothing syncs between a sign-in and its preparation', () async {
    final a = _uuid.v4();
    await signIn(a);
    final before = api.requests.length;
    await SyncService.instance.syncNow();
    expect(api.requests.length, before);
    await AdoptLocalData.prepareLocalForUser(a);
    await SyncService.instance.syncNow();
    expect(api.requests.length, greaterThan(before));
  });

  test('replacing data while the account is not prepared asks for a sync '
      'first', () async {
    await signIn(_uuid.v4());
    await expectLater(
      SyncService.instance.syncBeforeReplacing(),
      throwsA(isA<SyncRequiredException>()),
    );
  });

  group('a sync stopped after the splits arrived', () {
    /// Local-only use with workouts in its own `My Split`, signed in to an
    /// account that has a `My Split` of its own.
    Future<(String, String, String)> clashingMySplits() async {
      await startLocalOnly();
      final local = HiveService.getSplits().single;
      expect(local.name, 'My Split');
      final plan = await addPlan(local.id, 'Push');
      final a = _uuid.v4();
      serverSplits(a, 1);
      api.tables['splits']!.single['name'] = 'My Split';
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a, addLocalData: true);
      return (a, local.id, plan);
    }

    test('has already renamed the local split, and the next launch '
        'prepares and syncs', () async {
      final (a, local, plan) = await clashingMySplits();
      // The connection drops once the splits are in: the workouts never
      // arrive.
      var failed = false;
      api.intercept = (request) async {
        if (request.method == 'GET' &&
            request.url.path.endsWith('/workout_sessions')) {
          failed = true;
          return http.Response('{"message":"offline"}', 503);
        }
        return null;
      };
      await SyncService.instance.syncNow();
      api.intercept = null;
      expect(failed, isTrue);
      expect(SyncService.instance.status, SyncStatus.retryableError);
      expect(HiveService.getSplitById(local)!.name, 'My Split (2)');

      AdoptLocalData.debugForgetPreparation();
      await AdoptLocalData.prepareLocalForUser(a);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(api.byId('splits', local)!['name'], 'My Split (2)');
      expect(api.byId('workout_plans', plan), isNotNull);
    });

    test(
      'before the rename still prepares, and the next sync renames',
      () async {
        final (a, local, plan) = await clashingMySplits();
        // The app stopped once the account's split was written, before the
        // rename: two live splits of one name in the cache.
        final server = api.tables['splits']!.single;
        await HiveService.putSplitRaw(
          Split(
            id: server['id'] as String,
            name: 'My Split',
            userId: a,
            createdAt: _stamp,
            updatedAt: _stamp,
            dirty: false,
          ),
        );
        expect(
          HiveService.getSplits().where((s) => s.name == 'My Split'),
          hasLength(2),
        );

        AdoptLocalData.debugForgetPreparation();
        await AdoptLocalData.prepareLocalForUser(a);
        // A plan can still be added meanwhile.
        await addPlan(local, 'Pull', owner: a);

        await SyncService.instance.syncNow();
        expect(SyncService.instance.rejectedRows, isEmpty);
        expect(HiveService.getSplitById(local)!.name, 'My Split (2)');
        expect(api.byId('splits', local)!['name'], 'My Split (2)');
        expect(api.byId('workout_plans', plan), isNotNull);
      },
    );
  });

  test('split counts past the limit read as such', () {
    expect(splitCountLabel(3), '3 of 5');
    expect(splitCountLabel(3, noun: 'workspaces'), '3 of 5 workspaces');
    expect(splitCountLabel(6), '6 splits, 1 over the limit');
    expect(
      splitCountLabel(6, noun: 'workspaces'),
      "6 splits, 1 over your account's limit",
    );
  });

  group('the split limit', () {
    test('adopts every split; sync sets aside the one over the limit with '
        'its children and says why, and uploads it once a split is '
        'deleted', () async {
      final local = await threeLocalSplits();
      final a = _uuid.v4();
      final server = serverSplits(a, 3);

      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a, addLocalData: true);
      // All three are adopted, with no question to the server.
      expect(
        HiveService.getSplits().map((s) => s.id).toSet(),
        local.map((s) => s.id).toSet(),
      );
      expect(owners(), {a});

      await SyncService.instance.syncNow();
      final over = SyncService.instance.splitsOverLimit;
      expect(over, hasLength(1));
      final refused = over.single;
      final name = HiveService.getSplitById(refused)!.name;
      expect(
        api.tables['splits']!.where((r) => r['deleted_at'] == null),
        hasLength(5),
      );
      expect(api.byId('splits', refused), isNull);
      // Its plan waits for it, without a request.
      final plan = HiveService.getPlans(splitId: refused).single;
      expect(
        SyncService.instance.rejectedRows['workout_plans/${plan.id}'],
        contains('Waits for splits/$refused'),
      );
      expect(api.byId('workout_plans', plan.id), isNull);
      expect(SyncService.instance.status, SyncStatus.notAllSynced);
      expect(
        splitLimitMessage([name]),
        'Your account allows 5 splits. Delete one to sync $name.',
      );
      final splits = SplitProvider();
      addTearDown(splits.dispose);
      expect(splits.isOverSplitLimit(refused), isTrue);
      expect(splits.isOverSplitLimit(server.first), isFalse);
      // Everything else of the account's uploaded.
      for (final id in local.map((s) => s.id).where((id) => id != refused)) {
        expect(api.byId('splits', id), isNotNull);
      }

      await splits.deleteSplit(server.first, local.first.id);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(splits.isOverSplitLimit(refused), isFalse);
      expect(api.byId('splits', refused)!['deleted_at'], isNull);
      expect(api.byId('splits', server.first)!['deleted_at'], isNotNull);
      expect(api.byId('workout_plans', plan.id), isNotNull);
      expect(
        (api.tables['training_blocks'] ?? []).where(
          (b) => b['split_id'] == refused,
        ),
        isNotEmpty,
      );
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test('the My Split made while the cache was empty never uploads beside '
        "the account's own splits", () async {
      final a = _uuid.v4();
      final server = serverSplits(a, 5);
      await startLocalOnly();
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      final placeholder = HiveService.getSplits().single;
      expect(placeholder.id, defaultSplitIdForUser(a));
      expect(placeholder.updatedAt, isNull);

      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(HiveService.getSplitById(placeholder.id), isNull);
      expect(HiveService.getSplits().map((s) => s.id).toSet(), server.toSet());
      expect(api.byId('splits', placeholder.id), isNull);
      expect(server, contains(HiveService.getActiveSplitId(a)));
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test("a local split named like one of the account's is renamed, and "
        'both sync', () async {
      final local = await threeLocalSplits();
      final a = _uuid.v4();
      serverSplits(a, 1);
      api.tables['splits']!.single['name'] = 'Bravo';
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a, addLocalData: true);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(HiveService.getSplitById(local[1].id)!.name, 'Bravo (2)');
      expect(api.byId('splits', local[1].id)!['name'], 'Bravo (2)');
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test('an account with no splits keeps and uploads that My Split', () async {
      final a = _uuid.v4();
      await startLocalOnly();
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(api.byId('splits', defaultSplitIdForUser(a)), isNotNull);
    });
  });

  test('a split made and deleted before it ever uploaded sends nothing, and '
      'blocks nothing', () async {
    final a = _uuid.v4();
    await signIn(a);
    await AdoptLocalData.prepareLocalForUser(a);
    await SyncService.instance.syncNow();
    final splits = SplitProvider();
    addTearDown(splits.dispose);
    final kept = splits.activeSplitId!;

    // Between two syncs: a new split with a plan, then deleted.
    await splits.createSplit('Short lived');
    final gone = splits.activeSplitId!;
    final plan = await addPlan(gone, 'Gone day', owner: a);
    await splits.deleteSplit(gone, kept);

    await SyncService.instance.syncNow();
    expect(SyncService.instance.rejectedRows, isEmpty);
    expect(api.byId('splits', gone), isNull);
    expect(api.byId('workout_plans', plan), isNull);
    expect(HiveService.getPlanById(plan)!.dirty, isFalse);
    expect(HiveService.getSplitById(gone)!.dirty, isFalse);
    expect(SyncService.instance.status, SyncStatus.synced);
  });

  group('signing out', () {
    test('removes the account Coach key with its data', () async {
      final a = _uuid.v4();
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      await CoachKeySlots.storage.write(
        key: CoachKeySlots.nameFor(a),
        value: kTestCoachKey,
      );
      await AdoptLocalData.signOut();
      expect(await storedKey(a), isNull);
    });

    test('removes the key when the data is only set aside, too', () async {
      final a = _uuid.v4();
      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      await addPlan(HiveService.getSplits().single.id, 'Unsynced', owner: a);
      await CoachKeySlots.storage.write(
        key: CoachKeySlots.nameFor(a),
        value: kTestCoachKey,
      );
      await AdoptLocalData.signOut();
      expect(await AccountSetAside.exists(a), isTrue);
      expect(await storedKey(a), isNull);
    });
  });
}
