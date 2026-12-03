import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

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
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/utils/split_identity.dart';

import 'support/coach_keys.dart';
import 'support/hive_test_harness.dart';

const _uuid = Uuid();
final _stamp = DateTime.utc(2026, 3, 1);
const _signInLink =
    'io.opengym.app://callback/#access_token=test-token&refresh_token=refresh-token&expires_in=3600&token_type=bearer&type=signup';

/// Answers every Coach question with [output].
class _Coach implements CoachClient {
  _Coach(this.output);
  final String output;

  @override
  Future<CoachClientResult> send(CoachRequest request) async =>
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
              {'reps': 10, 'kg': 22.5},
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
              {'reps': 5, 'kg': 100},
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
    AdoptLocalData.accountSplitIds = (_) async => <String>{};
    AdoptLocalData.takeAdoptionNotice();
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
    account = userId;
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
    final splits = SplitProvider(onSplitDeleted: () async {});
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
    await splits.deleteSplit(temporary, upper.id);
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
    await AdoptLocalData.prepareLocalForUser(a);

    // Every split, live or deleted, with everything in it, is the account's
    // and waits to upload.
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
    expect(HiveService.getSplitById(temporary)!.deletedAt, isNotNull);
    // The active split carries over, and the local entry goes.
    expect(HiveService.getSplitPreference(a)!.activeSplitId, installed.splitId);
    expect(HiveService.getSplitPreference(kLocalPreferenceKey), isNull);
    // No split of the account's own was synthesized beside them.
    expect(HiveService.getSplitById(defaultSplitIdForUser(a)), isNull);
    // The key moved to the account.
    expect(await storedKey(a), kTestCoachKey);
    expect(await storedKey(null), isNull);
    expect(AdoptLocalData.takeAdoptionNotice(), isNull);
    expect(await WaitingSplits.exists(a), isFalse);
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

  group('the split limit', () {
    /// Three local splits with a plan each; the third is active.
    Future<List<Split>> threeLocalSplits() async {
      await startLocalOnly();
      final splits = SplitProvider(onSplitDeleted: () async {});
      addTearDown(splits.dispose);
      await splits.renameSplit(splits.splits.single.id, 'Alpha');
      await splits.createSplit('Bravo');
      await splits.createSplit('Charlie');
      for (final split in splits.splits) {
        await addPlan(split.id, '${split.name} day');
      }
      return splits.splits;
    }

    /// What the first sync does to the cache: the account's own splits
    /// arrive, and the splits pull cursor is set.
    Future<void> pullAccountSplits(String a, Iterable<String> ids) async {
      for (final (index, id) in ids.indexed) {
        await HiveService.putSplitRaw(
          Split(
            id: id,
            name: 'Server $index',
            userId: a,
            createdAt: _stamp,
            updatedAt: _stamp,
            dirty: false,
          ),
        );
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('splits_last_pulled', '1');
    }

    test('adopts what fits, keeps the rest whole on the device, and brings '
        'it back once a split is deleted', () async {
      final local = await threeLocalSplits();
      final alpha = local[0], bravo = local[1], charlie = local[2];
      final bravoPlan = HiveService.getPlans(splitId: bravo.id).single.id!;
      final a = _uuid.v4();
      final server = [for (var i = 0; i < 3; i++) _uuid.v4()];
      AdoptLocalData.accountSplitIds = (_) async => server.toSet();

      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);

      // Room for two: the active split, then the oldest.
      expect(HiveService.getSplits().map((s) => s.id).toSet(), {
        charlie.id,
        alpha.id,
      });
      expect(owners(), {a});
      expect(HiveService.getSplitById(bravo.id), isNull);
      expect(HiveService.getPlanById(bravoPlan), isNull);
      expect(HiveService.getSplitPreference(a)!.activeSplitId, charlie.id);
      final waiting = (await WaitingSplits.read(a))!.graph;
      expect(waiting.splits.map((s) => s.id), [bravo.id]);
      expect(waiting.plans.single.id, bravoPlan);
      expect(waiting.blocks, isNotEmpty);
      expect(waiting.weeks, isNotEmpty);
      for (final row in waiting.splits) {
        expect(row.userId, a);
        expect(row.dirty, isTrue);
      }
      for (final row in waiting.plans) {
        expect(row.userId, a);
        expect(row.dirty, isTrue);
      }
      expect(AdoptLocalData.waitingSplits.value, ['Bravo']);
      expect(
        AdoptLocalData.takeAdoptionNotice(),
        '1 split is kept on this device: your account holds at most 5. '
        'Delete a split to make room.',
      );

      // Nothing comes back before a sync has pulled the account's splits.
      await AdoptLocalData.bringBackWaitingSplits();
      expect(HiveService.getSplitById(bravo.id), isNull);

      await pullAccountSplits(a, server);
      await AdoptLocalData.bringBackWaitingSplits();
      expect(HiveService.getSplits(), hasLength(5));
      expect(HiveService.getSplitById(bravo.id), isNull);

      final splits = SplitProvider(onSplitDeleted: () async {});
      addTearDown(splits.dispose);
      expect(splits.waitingSplitNames, ['Bravo']);
      await splits.deleteSplit(server.first, charlie.id);
      await AdoptLocalData.bringBackWaitingSplits();

      final back = HiveService.getSplitById(bravo.id)!;
      expect(back.userId, a);
      expect(back.dirty, isTrue);
      expect(HiveService.getPlanById(bravoPlan)!.dirty, isTrue);
      expect(HiveService.getPlanById(bravoPlan)!.userId, a);
      expect(HiveService.getSplits(), hasLength(5));
      expect(await WaitingSplits.exists(a), isFalse);
      expect(splits.waitingSplitNames, isEmpty);
    });

    test('when the server cannot be asked, adopts nothing blind and brings '
        'everything back after the first pull, in place of the empty '
        'default', () async {
      final local = await threeLocalSplits();
      final a = _uuid.v4();
      AdoptLocalData.accountSplitIds = (_) async => null;

      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      expect(HiveService.getSplits().single.id, defaultSplitIdForUser(a));
      expect(HiveService.getSplits().single.updatedAt, isNull);
      expect(AdoptLocalData.waitingSplits.value, ['Alpha', 'Bravo', 'Charlie']);
      expect(AdoptLocalData.takeAdoptionNotice(), isNotNull);

      // The account had nothing: only its provisional default is here.
      await pullAccountSplits(a, const []);
      await AdoptLocalData.bringBackWaitingSplits();
      expect(HiveService.getSplits().map((s) => s.id), local.map((s) => s.id));
      expect(
        HiveService.getSplitById(defaultSplitIdForUser(a))!.deletedAt,
        isNotNull,
      );
      expect(owners(), {a});
      expect(HiveService.getActiveSplitId(a), isIn(local.map((s) => s.id)));
      expect(await WaitingSplits.exists(a), isFalse);
      expect(AdoptLocalData.waitingSplits.value, isEmpty);
    });

    test('a full account keeps every local split waiting, and the empty '
        'default made meanwhile gives up its place', () async {
      await threeLocalSplits();
      final a = _uuid.v4();
      final server = [for (var i = 0; i < 5; i++) _uuid.v4()];
      AdoptLocalData.accountSplitIds = (_) async => server.toSet();

      await signIn(a);
      await AdoptLocalData.prepareLocalForUser(a);
      expect(HiveService.getSplits().single.id, defaultSplitIdForUser(a));
      expect(AdoptLocalData.waitingSplits.value, hasLength(3));
      expect(AdoptLocalData.takeAdoptionNotice(), contains('3 splits are'));

      // The first sync pulls five splits beside the provisional default.
      await pullAccountSplits(a, server);
      expect(HiveService.getSplits(), hasLength(6));
      await AdoptLocalData.bringBackWaitingSplits();
      expect(HiveService.getSplits().map((s) => s.id).toSet(), server.toSet());
      expect(AdoptLocalData.waitingSplits.value, hasLength(3));
    });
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
