import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/split_repository.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_progression_service.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

const _pullId = '00000000-0000-4000-8000-0000000000b1';
const _otherSplitId = '00000000-0000-4000-8000-0000000000b2';
const _draftId = '00000000-0000-4000-8000-0000000000c1';
const _elsewhereId = '00000000-0000-4000-8000-0000000000c2';

typedef _Phone = ({Map<String, Uint8List> files, Map<String, Object> settings});
typedef _Tables = Map<String, List<Map<String, dynamic>>>;

/// A sync gives way to a local change that waits for it, so Finish doesn't
/// wait for the network. It does so only while this phone's rows are whole:
/// as they were before the sync, or as they are after everything another
/// device did has arrived.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final sync = SyncService.instance;
  final delay = SyncService.syncDelay;
  final repository = TrainingBlockRepository(ownerId: () => owner);
  final progression = WorkoutProgressionService(ownerId: () => owner);
  late HiveTestHarness storage;
  late ReplicaApi api;
  var waited = Duration.zero;

  WorkoutSession workout(String id, String plan, {double weight = 60}) =>
      WorkoutSession(
        id: id,
        date: DateTime(2026, 5, 1, 18),
        startedAt: DateTime(2026, 5, 1, 18),
        timerStartedAt: DateTime(2026, 5, 1, 18),
        durationSeconds: 0,
        isCompleted: false,
        planName: plan == planId ? 'Push' : 'Pull',
        planId: plan,
        splitId: splitId,
        userId: owner,
        trainingWeekId:
            HiveService.progressForPlan(splitId, plan)!.activeWeekId,
        weekNumber: 1,
        exercises: [
          Exercise(
            name: 'Bench',
            sets: [
              gym.Set(reps: 8, weight: weight, done: true),
              gym.Set(reps: 8, weight: weight, done: true),
            ],
          ),
        ],
      );

  Future<void> finish([String id = _draftId]) => progression.complete(id);

  /// As in the app, an upload arrives a couple of seconds after the edit.
  Future<void> syncAll() async {
    for (var i = 0; i < 2; i++) {
      waited += const Duration(seconds: 2);
      await sync.syncNow();
    }
  }

  Future<_Phone> putDown() async {
    final prefs = await SharedPreferences.getInstance();
    final settings = {for (final key in prefs.getKeys()) key: prefs.get(key)!};
    final files = await storage.files();
    await storage.close();
    return (files: files, settings: settings);
  }

  Future<void> pickUp(_Phone phone) async {
    sync.forgetNegotiatedSchemas();
    SharedPreferences.setMockInitialValues(phone.settings);
    storage = HiveTestHarness();
    await storage.open(includeSplits: true, copyOf: phone.files);
    await sync.restoreNegotiatedSchemas();
  }

  _Tables copyOf(_Tables tables) => {
    for (final MapEntry(:key, :value)
        in (jsonDecode(jsonEncode(tables)) as Map).entries)
      key as String: [
        for (final row in value as List) Map<String, dynamic>.from(row as Map),
      ],
  };

  /// This phone after a first sync, with two plans in a block of four weeks,
  /// and a Push workout open in Week 1 that the server has too.
  Future<void> start() async {
    storage = HiveTestHarness();
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      Split(
        id: splitId,
        name: 'A',
        userId: owner,
        createdAt: stamp,
        updatedAt: stamp,
        dirty: true,
      ),
    );
    for (final (id, name) in [(planId, 'Push'), (_pullId, 'Pull')]) {
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: id,
          name: name,
          splitId: splitId,
          userId: owner,
          updatedAt: stamp,
          dirty: true,
          exercises: [ExerciseTemplate(name: 'Bench', sets: 2)],
        ),
      );
    }
    await TrainingBlockMigration().normalize(ownerId: owner);
    await repository.updateBlock(
      splitId: splitId,
      blockId: legacyTrainingBlockId(splitId),
      name: 'Base',
      weekCount: 4,
    );
    await HiveService.upsertSession(workout(_draftId, planId));
    await syncAll();
    expect(sync.status, SyncStatus.synced);
  }

  setUpAll(() async {
    SyncService.requirePreparedAccount = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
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
    // Long enough that only a test which waits for it sees it.
    SyncService.syncDelay = const Duration(minutes: 5);
    waited = Duration.zero;
    api =
        ReplicaApi()
          ..serverSchema = 5
          ..judgesEditTimes = true
          ..clockAfterWrites = true
          ..serverNow = () => DateTime.now().add(waited);
    SyncClock.reset();
    sync.forgetNegotiatedSchemas();
    SharedPreferences.setMockInitialValues({});
    await SupabaseService.auth.getSessionFromUrl(
      Uri.parse(
        'io.opengym.app://callback/#access_token=test&refresh_token=test&expires_in=3600&token_type=bearer&type=signup',
      ),
    );
    await start();
  });
  tearDown(() async {
    api.intercept = null;
    SyncService.syncDelay = delay;
    await storage.close();
  });

  /// Everything on this phone, without the moments things happened at.
  String contents() {
    Object? plain(Object? value) => switch (value) {
      final Map<dynamic, dynamic> map => {
        for (final key in map.keys.toList()..sort())
          if (key != 'durationSeconds') key: plain(map[key]),
      },
      final List<dynamic> list => [for (final item in list) plain(item)],
      final String text when RegExp(r'^\d{4}-\d\d-\d\dT').hasMatch(text) =>
        'a moment',
      _ => value,
    };
    final graph = HiveService.readTrainingGraph(ownerId: owner);
    List<Object?> rows(Iterable<dynamic> values) => [
      for (final row in values)
        plain(jsonDecode(jsonEncode((row as dynamic).toJson()))),
    ]..sort((a, b) => '${(a! as Map)['id']}'.compareTo('${(b! as Map)['id']}'));
    return const JsonEncoder.withIndent(' ').convert({
      'splits': rows(graph.splits),
      'plans': rows(graph.plans),
      'sessions': rows(graph.sessions),
      'blocks': rows(graph.blocks),
      'weeks': rows(graph.weeks),
      'progress': rows(graph.progress),
    });
  }

  /// What another phone does while this one is offline.
  final elsewhere = <String, Future<void> Function()>{
    'nothing': () async {},
    'finishes the same plan and week': () async {
      await HiveService.upsertSession(workout(_elsewhereId, planId));
      await finish(_elsewhereId);
    },
    'finishes the other plan': () async {
      await HiveService.upsertSession(workout(_elsewhereId, _pullId));
      await finish(_elsewhereId);
    },
    'extends the block and adds another': () async {
      await repository.updateBlock(
        splitId: splitId,
        blockId: legacyTrainingBlockId(splitId),
        name: 'Longer',
        weekCount: 6,
      );
      await repository.appendWeek(splitId, legacyTrainingBlockId(splitId));
      await repository.createBlock(
        splitId: splitId,
        name: 'Peak',
        weekCount: 2,
      );
    },
    'finishes this very workout': finish,
    'deletes this very workout': () => HiveService.softDeleteSession(_draftId),
    'deletes the plan': () => HiveService.softDeletePlan(planId),
    'removes the week from the plan': () async {
      await HiveService.upsertSession(workout(_elsewhereId, planId));
      await finish(_elsewhereId);
      await progression.removeWeek(
        planId: planId,
        weekId: legacyTrainingWeekId(splitId, 1),
      );
    },
    'deletes the split': () async {
      await SplitRepository().upsertSplit(
        Split(
          id: _otherSplitId,
          name: 'B',
          userId: owner,
          createdAt: stamp,
          updatedAt: SyncClock.now(),
          dirty: true,
        ),
      );
      await HiveService.softDeleteSplit(
        splitId: splitId,
        userId: owner,
        replacementSplitId: _otherSplitId,
      );
    },
  };

  for (final MapEntry(key: what, value: act) in elsewhere.entries) {
    test('another device $what: Finish at any moment of a sync comes out as '
        'before it or after it', () async {
      // Unsent here: a heavier set, and a new name for the other plan.
      final settled = await putDown();
      await pickUp(settled);
      await HiveService.upsertSession(workout(_draftId, planId, weight: 65));
      await HiveService.upsertPlan(
        HiveService.getPlanById(_pullId)!.copyWith(name: 'Pull heavy'),
      );
      final mine = await putDown();
      await pickUp(settled);
      waited += const Duration(seconds: 2);
      await act();
      await syncAll();
      expect(sync.status, SyncStatus.synced);
      final theirs = await putDown();
      final server = copyOf(api.tables);

      /// Lets [run] happen on this phone, then both phones sync until they
      /// agree, and says what they hold.
      Future<String> outcome(Future<void> Function() run) async {
        api.tables
          ..clear()
          ..addAll(copyOf(server));
        await pickUp(mine);
        waited += const Duration(seconds: 2);
        await run();
        await syncAll();
        expect(sync.status, SyncStatus.synced);
        final first = contents();
        await putDown();
        await pickUp(theirs);
        await syncAll();
        expect(contents(), first, reason: 'the phones differ');
        await storage.close();
        return first;
      }

      Future<void> tryToFinish() async {
        try {
          await finish();
        } on StateError {
          // The workout or its week is gone: nothing to finish.
        }
      }

      final before = await outcome(tryToFinish);
      late int requests;
      final after = await outcome(() async {
        api.requests.clear();
        await sync.syncNow(givesWay: true);
        requests = api.requests.length;
        await tryToFinish();
      });
      expect(requests, greaterThan(16));

      var wentFirst = 0;
      for (var at = 1; at <= requests; at++) {
        final result = await outcome(() async {
          var seen = 0;
          Future<void>? finished;
          var done = false;
          api.intercept = (_) async {
            if (++seen != at) return null;
            finished = tryToFinish().whenComplete(() => done = true);
            // This request takes its time: longer than Finish needs, unless
            // Finish is the one waiting for it.
            await Future.any([
              finished!,
              Future<void>.delayed(const Duration(milliseconds: 400)),
            ]);
            if (done) wentFirst++;
            return null;
          };
          await sync.syncNow(givesWay: true);
          api.intercept = null;
          await finished;
        });
        expect(
          result,
          anyOf(before, after),
          reason: 'Finish at request $at of $requests',
        );
      }
      printOnFailure('$wentFirst of $requests');
      // Most requests of a sync that brings nothing are reads.
      if (what == 'nothing') expect(wentFirst, requests - 2);
      // Leaves something open for tearDown to close.
      await pickUp(settled);
    }, timeout: const Timeout(Duration(minutes: 2)));
  }

  bool isRead(http.Request request, String table) =>
      request.method == 'GET' && request.url.path.endsWith('/$table');
  bool isUpload(http.Request request, String table) =>
      request.method == 'POST' && request.url.path.endsWith('/$table');

  /// Holds the first request [matches] picks until the returned completer
  /// completes, and says when it was asked.
  ({Future<void> asked, Completer<void> answer}) hold(
    bool Function(http.Request) matches,
  ) {
    final asked = Completer<void>();
    final answer = Completer<void>();
    api.intercept = (request) async {
      if (!asked.isCompleted && matches(request)) {
        asked.complete();
        await answer.future;
      }
      return null;
    };
    return (asked: asked.future, answer: answer);
  }

  WorkoutSession stored() => HiveService.getSessionById(_draftId)!;
  Map<String, dynamic> onServer(String table, String id) =>
      api.tables[table]!.firstWhere((row) => row['id'] == id);

  test('Finish goes first when the server stops answering, and the sync runs '
      'again on its own', () async {
    SyncService.syncDelay = const Duration(milliseconds: 20);
    final statuses = <SyncStatus>[];
    final heard = sync.statusChanges.listen((_) => statuses.add(sync.status));
    addTearDown(heard.cancel);
    final held = hold((request) => isRead(request, 'workout_plans'));
    unawaited(sync.syncNow(givesWay: true));
    await held.asked;
    await finish();
    expect(stored().isCompleted, isTrue);

    await expectLater(
      sync.statusChanges.map((_) => sync.status),
      emitsThrough(SyncStatus.synced),
    );
    expect(stored().dirty, isFalse);
    expect(
      (onServer('workout_sessions', _draftId)['data'] as Map)['isCompleted'],
      isTrue,
    );
    expect(statuses, isNot(contains(SyncStatus.retryableError)));
    // The answer that comes at last changes nothing.
    held.answer.complete();
    await pumpEventQueue();
    expect(stored().isCompleted, isTrue);
  });

  test('an upload under way is waited for', () async {
    await HiveService.upsertSession(workout(_draftId, planId, weight: 65));
    waited += const Duration(seconds: 2);
    final held = hold((request) => isUpload(request, 'workout_sessions'));
    unawaited(sync.syncNow(givesWay: true));
    await held.asked;
    var done = false;
    final finished = finish().whenComplete(() => done = true);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(done, isFalse);
    api.requests.clear();
    held.answer.complete();
    await finished;
    expect(api.requests, isEmpty, reason: 'it gave way after the upload');
    expect(stored().dirty, isTrue);
    await syncAll();
    expect(
      (onServer('workout_sessions', _draftId)['data'] as Map)['isCompleted'],
      isTrue,
    );
  });

  test("another device's change arrives whole before Finish runs", () async {
    final mine = await putDown();
    await pickUp(mine);
    waited += const Duration(seconds: 2);
    final block = await repository.createBlock(
      splitId: splitId,
      name: 'Peak',
      weekCount: 2,
    );
    await syncAll();
    await storage.close();
    await pickUp(mine);
    expect(HiveService.getTrainingBlockById(block.id), isNull);

    // The block is here, and its week is not.
    final held = hold((request) => isRead(request, 'training_weeks'));
    unawaited(sync.syncNow(givesWay: true));
    await held.asked;
    expect(HiveService.getTrainingBlockById(block.id), isNotNull);
    var weeks = -1;
    final change = sync.runExclusiveLocalMutation(() async {
      weeks = HiveService.weeksForBlock(splitId, block.id).length;
    });
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(weeks, -1, reason: 'the change saw a block without its week');
    api.requests.clear();
    held.answer.complete();
    await change;
    expect(weeks, 1);
    // It waited for the rest of the first pull, not for the second.
    expect(api.requests.where((r) => isRead(r, 'splits')), isEmpty);
  });

  test('a set saved during the sync does not keep Finish waiting', () async {
    final held = hold((request) => isRead(request, 'workout_plans'));
    unawaited(sync.syncNow(givesWay: true));
    await held.asked;
    await HiveService.upsertSession(workout(_draftId, planId, weight: 70));
    await finish();
    expect(stored().exercises.single.sets.first.weight, 70);
    expect(stored().isCompleted, isTrue);
    held.answer.complete();
  });

  test('a sync somebody waits for finishes first', () async {
    await HiveService.upsertSession(workout(_draftId, planId, weight: 65));
    waited += const Duration(seconds: 2);
    final held = hold((request) => isRead(request, 'workout_plans'));
    final replacing = sync.syncBeforeReplacing();
    await held.asked;
    var uploaded = false;
    final change = sync.runExclusiveLocalMutation(() async {
      uploaded = stored().dirty != true;
    });
    held.answer.complete();
    await replacing;
    await change;
    expect(uploaded, isTrue);
  });

  test('waiting for a sync that gives way runs another', () async {
    await HiveService.upsertSession(workout(_draftId, planId, weight: 65));
    waited += const Duration(seconds: 2);
    final held = hold((request) => isRead(request, 'workout_plans'));
    unawaited(sync.syncNow(givesWay: true));
    await held.asked;
    // Sign-out waits like this, then reads what was not sent.
    final waiting = sync.syncNow();
    final change = sync.runExclusiveLocalMutation(() async {});
    await waiting;
    expect(stored().dirty, isFalse);
    expect(sync.status, SyncStatus.synced);
    await change;
    held.answer.complete();
  });

  test('a sync waits for every change queued before it', () async {
    final first = Completer<void>();
    final second = Completer<void>();
    final changes = [
      sync.runExclusiveLocalMutation(() => first.future),
      sync.runExclusiveLocalMutation(() => second.future),
    ];
    await pumpEventQueue();
    api.requests.clear();
    final syncing = sync.syncNow();
    first.complete();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(api.requests, isEmpty, reason: 'the second change is under way');
    second.complete();
    await Future.wait([...changes, syncing]);
    expect(api.requests, isNotEmpty);
  });

  test(
    'a sync asked for during a sign-out does nothing and holds nothing up',
    () async {
      final left = Completer<void>();
      final signingOut = sync.runExclusiveLocalMutation(() async {
        await left.future;
        await SupabaseService.signOut();
      });
      await pumpEventQueue();
      final syncing = sync.syncNow();
      left.complete();
      await signingOut;
      await syncing;
      var ran = false;
      await sync.runExclusiveLocalMutation(() async => ran = true);
      expect(ran, isTrue);
    },
  );

  test('a change that comes before a due sync does not cancel it', () async {
    SyncService.syncDelay = const Duration(milliseconds: 20);
    await HiveService.upsertSession(workout(_draftId, planId, weight: 65));
    waited += const Duration(seconds: 2);
    sync.scheduleSync();
    await sync.runExclusiveLocalMutation(() async {});
    await expectLater(
      sync.statusChanges.map((_) => sync.status),
      emitsThrough(SyncStatus.synced),
    );
    expect(stored().dirty, isFalse);
  });

  test('what could not sync stays listed when the sync gives way', () async {
    await HiveService.upsertPlan(
      HiveService.getPlanById(_pullId)!.copyWith(name: 'Pull heavy'),
    );
    waited += const Duration(seconds: 2);
    api.intercept =
        (request) async =>
            isUpload(request, 'workout_plans')
                ? api.failure(400, '23514', 'This row is too large to sync')
                : null;
    await sync.syncNow();
    expect(sync.status, SyncStatus.notAllSynced);
    final listed = sync.rejectedRows;
    final held = hold((request) => isRead(request, 'workout_plans'));
    unawaited(sync.syncNow(givesWay: true));
    await held.asked;
    await sync.runExclusiveLocalMutation(() async {});
    expect(sync.rejectedRows, listed);
    expect(sync.status, SyncStatus.notAllSynced);
    held.answer.complete();
    api.intercept = null;
    await syncAll();
    expect(sync.status, SyncStatus.synced);
  });
}
