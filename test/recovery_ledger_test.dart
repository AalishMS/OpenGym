import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/account_set_aside.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/exercise_name_adoption.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/local_only_mode.dart';
import 'package:gymapp/services/recovery_ledger.dart';
import 'package:gymapp/services/training_block_graph.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/training_recovery_snapshots.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';

const _bench = 'builtin:bench-press';
final _stamp = DateTime.utc(2026, 3, 1);

/// Whether [key] is one the recovery paths kept before the ledger, as every
/// app up to 1.0.27 named them.
bool _isOldKey(String key) =>
    key == 'idkey_migration_v1_done' ||
    key == 'lastUserId' ||
    [
      'adopted_',
      'split_scope_migration_',
      'exercise_names_adopted_',
      'training_migration_',
      'training_restore_pending_',
    ].any(key.startsWith);

Future<Map<String, dynamic>?> _record() async {
  final raw = (await SharedPreferences.getInstance()).getString(
    RecoveryLedger.storageKey,
  );
  return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
}

Future<Iterable<String>> _oldKeys() async =>
    (await SharedPreferences.getInstance()).getKeys().where(_isOldKey);

class _InterruptedRestore extends TrainingBlockRestore {
  _InterruptedRestore(this.stopAfter);
  final String stopAfter;

  @override
  Future<void> checkpoint(Map<String, dynamic> journal, String phase) async {
    await super.checkpoint(journal, phase);
    if (phase == stopAfter) throw StateError('Interrupted replacement');
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  group('folding the keys kept before the ledger', () {
    final normalization = {
      'path': '/data/training-safety.json',
      'phase': 'links',
    };
    final restore = {
      'ownerId': 'account-a',
      'operationId': 'operation-1',
      'path': '/data/training-restore.json',
      'phase': 'plans',
    };
    test('every key at once, for several owners', () async {
      SharedPreferences.setMockInitialValues({
        'idkey_migration_v1_done': true,
        'lastUserId': 'account-b',
        'adopted_account-a': true,
        'adopted_account-b': true,
        'split_scope_migration_account-a': true,
        'exercise_names_adopted_local': true,
        'exercise_names_adopted_account-b': true,
        'training_migration_offline': jsonEncode(normalization),
        'training_migration_account-b': jsonEncode({
          ...normalization,
          'phase': 'complete',
        }),
        'training_restore_pending_account-a': jsonEncode(restore),
      });
      expect(await RecoveryLedger.cacheOwner(), 'account-b');
      expect(await _oldKeys(), isEmpty);
      expect(await _record(), {
        'version': 1,
        'idKeysMigrated': true,
        'cacheOwner': 'account-b',
        'local': {'exerciseNamesKept': true, 'normalization': normalization},
        'accounts': {
          'account-a': {
            'adopted': true,
            'splitScopeBackedUp': true,
            'restore': restore,
          },
          'account-b': {
            'adopted': true,
            'exerciseNamesKept': true,
            'normalization': {...normalization, 'phase': 'complete'},
          },
        },
      });
    });

    test('a journal that does not read is kept, and still stops the recovery '
        'that reads it', () async {
      SharedPreferences.setMockInitialValues({
        'training_restore_pending_offline': '{',
      });
      expect(
        await RecoveryLedger.hasJournal(OwnerJournal.restore, null),
        isTrue,
      );
      await expectLater(
        RecoveryLedger.journal(OwnerJournal.restore, null),
        throwsFormatException,
      );
      await expectLater(
        TrainingBlockRestore().recover(ownerId: null),
        throwsFormatException,
      );
      expect((await _record())!['local'], {'restore': '{'});
      expect(await _oldKeys(), isEmpty);
    });

    test('an old key found again wins: a fold the app stopped in, or an older '
        'app run since, wrote it after the ledger', () async {
      SharedPreferences.setMockInitialValues({});
      await RecoveryLedger.setCacheOwner('account-a');
      await RecoveryLedger.writeJournal(OwnerJournal.restore, 'account-a', {
        ...restore,
        'phase': 'progress',
      });
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('lastUserId', 'account-b');
      await prefs.setString(
        'training_restore_pending_account-a',
        jsonEncode(restore),
      );
      expect(await RecoveryLedger.cacheOwner(), 'account-b');
      expect(
        await RecoveryLedger.journal(OwnerJournal.restore, 'account-a'),
        restore,
      );
      // Folding the same keys twice gives the same record.
      final once = await _record();
      await prefs.setString('lastUserId', 'account-b');
      await prefs.setString(
        'training_restore_pending_account-a',
        jsonEncode(restore),
      );
      await RecoveryLedger.cacheOwner();
      expect(await _record(), once);
    });

    test('callers overlapping a fold keep each other\'s changes, and the '
        'fold comes first', () async {
      SharedPreferences.setMockInitialValues({
        'lastUserId': 'account-a',
        'training_restore_pending_account-a': jsonEncode(restore),
      });
      await Future.wait([
        RecoveryLedger.markDone(OwnerStep.adopted, 'account-a'),
        RecoveryLedger.clearJournals('account-a', [OwnerJournal.restore]),
        RecoveryLedger.markDone(OwnerStep.exerciseNamesKept, null),
        RecoveryLedger.setCacheOwner('account-b'),
        RecoveryLedger.writeJournal(
          OwnerJournal.normalization,
          'account-a',
          normalization,
        ),
      ]);
      expect(await _oldKeys(), isEmpty);
      expect(await _record(), {
        'version': 1,
        'cacheOwner': 'account-b',
        'local': {'exerciseNamesKept': true},
        'accounts': {
          'account-a': {'adopted': true, 'normalization': normalization},
        },
      });
    });
  });

  test('a ledger that does not read is never started over', () async {
    SharedPreferences.setMockInitialValues({
      RecoveryLedger.storageKey: '{',
      'lastUserId': 'account-a',
    });
    await expectLater(RecoveryLedger.cacheOwner(), throwsFormatException);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(RecoveryLedger.storageKey), '{');
    // The old key stays for a ledger that reads.
    expect(prefs.getString('lastUserId'), 'account-a');
  });

  group('an older app run since the ledger was written', () {
    final restore = {
      'ownerId': 'account-a',
      'operationId': 'operation-1',
      'path': '/data/training-restore.json',
      'phase': 'plans',
    };
    final normalization = {
      'path': '/data/training-safety.json',
      'phase': 'complete',
    };

    /// What 1.0.27 leaves when it starts signed in as account-a: the id-key
    /// flag it finds missing, the cache owner, an adoption, the split copy
    /// and a normalization.
    final signedInStart = <String, Object>{
      'idkey_migration_v1_done': true,
      'lastUserId': 'account-a',
      'adopted_account-a': true,
      'split_scope_migration_account-a': true,
      'training_migration_account-a': jsonEncode(normalization),
    };

    Map<String, Object> withLedger(
      Map<String, dynamic> record,
      Map<String, Object> old,
    ) => {RecoveryLedger.storageKey: jsonEncode(record), ...old};

    test('drops a replacement only the ledger knew of, rather than roll it '
        'forward over what was done there', () async {
      SharedPreferences.setMockInitialValues(
        withLedger({
          'version': 1,
          'cacheOwner': 'account-a',
          'accounts': {
            'account-a': {'adopted': true, 'restore': restore},
          },
        }, signedInStart),
      );
      expect(
        await RecoveryLedger.journal(OwnerJournal.restore, 'account-a'),
        isNull,
      );
      expect(await _oldKeys(), isEmpty);
      expect(await _record(), {
        'version': 1,
        'idKeysMigrated': true,
        'cacheOwner': 'account-a',
        'accounts': {
          'account-a': {
            'adopted': true,
            'splitScopeBackedUp': true,
            'normalization': normalization,
          },
        },
      });
    });

    test('rolls forward a replacement the older app left unfinished', () async {
      final its = {
        ...restore,
        'operationId': 'operation-2',
        'phase': 'parents',
      };
      SharedPreferences.setMockInitialValues(
        withLedger(
          {
            'version': 1,
            'accounts': {
              'account-a': {'restore': restore},
            },
          },
          {
            ...signedInStart,
            'training_restore_pending_account-a': jsonEncode(its),
          },
        ),
      );
      expect(
        await RecoveryLedger.journal(OwnerJournal.restore, 'account-a'),
        its,
      );
    });

    test('forgets a cache owner the older app never set', () async {
      SharedPreferences.setMockInitialValues(
        withLedger(
          {'version': 1, 'cacheOwner': 'account-a'},
          {'idkey_migration_v1_done': true},
        ),
      );
      expect(await RecoveryLedger.cacheOwner(), isNull);
    });

    test(
      'keeps every step done, and adds the ones the older app did',
      () async {
        SharedPreferences.setMockInitialValues(
          withLedger(
            {
              'version': 1,
              'idKeysMigrated': true,
              'accounts': {
                'account-a': {
                  'adopted': true,
                  'splitScopeBackedUp': true,
                  'exerciseNamesKept': true,
                },
              },
            },
            {
              'idkey_migration_v1_done': true,
              'adopted_account-a': false,
              'adopted_account-b': true,
            },
          ),
        );
        for (final step in OwnerStep.values) {
          expect(await RecoveryLedger.isDone(step, 'account-a'), isTrue);
        }
        expect(
          await RecoveryLedger.isDone(OwnerStep.adopted, 'account-b'),
          isTrue,
        );
        expect(await RecoveryLedger.idKeysMigrated(), isTrue);
      },
    );
  });

  group('a fold the app stops in', () {
    final restore = {
      'ownerId': 'account-a',
      'operationId': 'operation-1',
      'path': '/data/training-restore.json',
      'phase': 'plans',
    };
    // An install of 1.0.27 stopped mid-replacement, in the order the fold
    // deletes its keys: the id-key flag first, replacements last.
    final oldInstall = <String, Object>{
      'idkey_migration_v1_done': true,
      'lastUserId': 'account-a',
      'adopted_account-a': true,
      'training_migration_account-a': jsonEncode({
        'path': '/data/training-safety.json',
        'phase': 'complete',
      }),
      'training_restore_pending_account-a': jsonEncode(restore),
    };
    tearDown(() => RecoveryLedger.debugFoldStep = null);

    /// The record a fold of [start] gives when nothing stops it.
    Future<Map<String, dynamic>?> cleanFold(Map<String, Object> start) async {
      SharedPreferences.setMockInitialValues(start);
      await RecoveryLedger.cacheOwner();
      return _record();
    }

    /// [start] folded until [deleted] old keys are gone, then stopped.
    Future<void> stoppedFold(Map<String, Object> start, int deleted) async {
      SharedPreferences.setMockInitialValues(start);
      RecoveryLedger.debugFoldStep = (step) async {
        if (step == deleted) throw StateError('The app stopped.');
      };
      await expectLater(RecoveryLedger.cacheOwner(), throwsStateError);
      RecoveryLedger.debugFoldStep = null;
    }

    final starts = [
      oldInstall,
      // Folded over a ledger another account already has.
      {
        RecoveryLedger.storageKey: jsonEncode({
          'version': 1,
          'cacheOwner': 'account-b',
          'accounts': {
            'account-b': {
              'adopted': true,
              'restore': {...restore, 'ownerId': 'account-b'},
            },
          },
        }),
        ...oldInstall,
      },
    ];

    test('ends as one never stopped, whichever keys were gone', () async {
      for (final start in starts) {
        for (var deleted = 0; deleted <= oldInstall.length; deleted++) {
          final expected = await cleanFold(start);
          await stoppedFold(start, deleted);
          expect((await _record())!.containsKey('folding'), isTrue);
          await RecoveryLedger.cacheOwner();
          expect(await _record(), expected, reason: '$deleted keys gone');
          expect(await _oldKeys(), isEmpty);
        }
      }
    });

    test('and an older app started next: its replacement is rolled forward '
        'only if that app could see it', () async {
      for (final start in starts) {
        for (var deleted = 0; deleted <= oldInstall.length; deleted++) {
          await stoppedFold(start, deleted);
          // 1.0.27 signed in as account-a: it sets the flag and the owner,
          // whatever is there, and sees only the keys still present.
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('idkey_migration_v1_done', true);
          await prefs.setString('lastUserId', 'account-a');
          final sawIt = prefs.containsKey('training_restore_pending_account-a');
          expect(sawIt, deleted < oldInstall.length);
          expect(
            await RecoveryLedger.journal(OwnerJournal.restore, 'account-a'),
            sawIt ? restore : isNull,
            reason: '$deleted keys gone',
          );
          expect(await RecoveryLedger.cacheOwner(), 'account-a');
          // A replacement of an account the older app never had stays gone.
          expect(
            await RecoveryLedger.hasJournal(OwnerJournal.restore, 'account-b'),
            isFalse,
          );
          expect((await _record())!.containsKey('folding'), isFalse);
          expect(await _oldKeys(), isEmpty);
        }
      }
    });
  });

  group('an install upgrading from before the ledger', () {
    final storage = HiveTestHarness();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      LocalOnlyMode.active.value = false;
      AdoptLocalData.debugForgetPreparation();
      await storage.open(includeSplits: true);
    });
    tearDown(() async {
      AdoptLocalData.debugForgetPreparation();
      await storage.close();
    });

    Future<void> setOld(Map<String, Object> keys) async {
      final prefs = await SharedPreferences.getInstance();
      for (final MapEntry(:key, :value) in keys.entries) {
        switch (value) {
          case bool v:
            await prefs.setBool(key, v);
          case String v:
            await prefs.setString(key, v);
        }
      }
    }

    WorkoutPlan plan(
      String id, {
      required String splitId,
      String? owner,
      bool dirty = false,
    }) => WorkoutPlan(
      id: id,
      name: 'Plan $id',
      splitId: splitId,
      userId: owner,
      updatedAt: _stamp,
      dirty: dirty,
      exercises: [
        ExerciseTemplate(name: 'Flat bench', exerciseId: _bench, sets: 3),
      ],
    );

    Future<void> seedSplit(
      String id, {
      String? owner,
      String name = 'Gym',
      bool dirty = false,
    }) => HiveService.putSplitRaw(
      Split(
        id: id,
        name: name,
        createdAt: _stamp,
        updatedAt: _stamp,
        userId: owner,
        dirty: dirty,
      ),
    );

    group('the id-key migration', () {
      test('runs once where it never did', () async {
        await seedSplit('split-l');
        await HiveService.putPlanRaw(plan('p', splitId: 'split-l'));
        await HiveService.debugMigrateToIdKeys();
        expect(HiveService.getPlanById('p')!.dirty, isTrue);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('idkey_backup_plans'), isNotNull);
        expect(await RecoveryLedger.idKeysMigrated(), isTrue);
        await HiveService.putPlanRaw(plan('p', splitId: 'split-l'));
        await HiveService.debugMigrateToIdKeys();
        expect(HiveService.getPlanById('p')!.dirty, isFalse);
      });
    });

    group('the split migration copy', () {
      test('is taken once where it never was', () async {
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.ensureSplitWorkspace('account-a');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('split_scope_backup_plans_account-a'), '[]');
        await HiveService.putPlanRaw(
          plan('p', splitId: 'split-a', owner: 'account-a'),
        );
        await HiveService.ensureSplitWorkspace('account-a');
        expect(prefs.getString('split_scope_backup_plans_account-a'), '[]');
      });
    });

    group('kept exercise names', () {
      test('are taken where they never were', () async {
        // Another owner's step is not this one's.
        await setOld({'exercise_names_adopted_local': true});
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.putPlanRaw(
          plan('p', splitId: 'split-a', owner: 'account-a'),
        );
        await ExerciseNameAdoption.run(userId: 'account-a');
        expect(ExerciseCatalog.getById(_bench)!.name, 'Flat bench');
        expect(
          await RecoveryLedger.isDone(OwnerStep.exerciseNamesKept, 'account-a'),
          isTrue,
        );
      });
    });

    group('adoption', () {
      // A cache with an account's synced rows and unowned local work, as a
      // sign-in after local-only use finds it.
      Future<void> seedMixed(String account) async {
        await seedSplit('split-a', owner: account);
        await HiveService.putPlanRaw(
          plan('synced', splitId: 'split-a', owner: account),
        );
        await seedSplit('split-l', name: 'Garage', dirty: true);
        await HiveService.putPlanRaw(
          plan('local', splitId: 'split-l', dirty: true),
        );
      }

      test(
        'an account that adopted here before takes only unowned rows',
        () async {
          await setOld({'adopted_account-a': true});
          await seedMixed('account-a');
          await AdoptLocalData.prepareLocalForUser(
            'account-a',
            addLocalData: true,
          );
          expect(HiveService.getPlanById('synced')!.dirty, isFalse);
          expect(HiveService.getPlanById('local')!.userId, 'account-a');
          expect(HiveService.getPlanById('local')!.dirty, isTrue);
          expect(await RecoveryLedger.cacheOwner(), 'account-a');
          expect(await _oldKeys(), isEmpty);
        },
      );
    });

    group('a replacement an older app stopped in', () {
      const owner = 'account-a';

      Future<TrainingBlockGraph> renamedGraph() async {
        await seedSplit('split-a', owner: owner);
        await HiveService.putPlanRaw(
          plan('p', splitId: 'split-a', owner: owner),
        );
        await TrainingBlockMigration().normalize(ownerId: owner);
        final graph = HiveService.readTrainingGraph(ownerId: owner);
        return graph.copyWith(
          plans: [for (final p in graph.plans) p.copyWith(name: 'Renamed')],
        );
      }

      test('stopped here, then an older app used, is not rolled forward '
          'over what was done there', () async {
        final graph = await renamedGraph();
        await RecoveryLedger.setCacheOwner(owner);
        await expectLater(
          _InterruptedRestore('parents').replace(graph: graph),
          throwsStateError,
        );
        expect(
          await RecoveryLedger.hasJournal(OwnerJournal.restore, owner),
          isTrue,
        );
        // 1.0.27 starts signed in as the account and knows nothing of the
        // replacement. The plan is renamed and a workout logged there.
        await setOld({
          'idkey_migration_v1_done': true,
          'lastUserId': owner,
          'adopted_$owner': true,
          'split_scope_migration_$owner': true,
          'training_migration_$owner': jsonEncode({
            'path': TrainingBlockMigration().snapshotPath(owner),
            'phase': 'complete',
          }),
        });
        final week = HiveService.getAllTrainingWeeksRaw().firstWhere(
          (w) => w.splitId == 'split-a' && w.deletedAt == null,
        );
        await HiveService.putPlanRaw(
          HiveService.getPlanById('p')!.copyWith(name: 'Edited there'),
        );
        await HiveService.putSessionRaw(
          WorkoutSession(
            id: 'logged-there',
            date: _stamp,
            planName: 'Edited there',
            planId: 'p',
            splitId: 'split-a',
            weekNumber: week.number,
            trainingWeekId: week.id,
            isCompleted: true,
            updatedAt: _stamp,
            userId: owner,
            dirty: true,
            exercises: const [],
          ),
        );

        await AdoptLocalData.prepareLocalForUser(owner);
        expect(HiveService.getPlanById('p')!.name, 'Edited there');
        expect(HiveService.getSessionById('logged-there')!.deletedAt, isNull);
        expect(
          await RecoveryLedger.hasJournal(OwnerJournal.restore, owner),
          isFalse,
        );
        // Its safety copy stays until the account's next handover.
        expect(
          await TrainingRecoverySnapshots.exists(
            TrainingBlockRestore().snapshotPath(owner),
          ),
          isTrue,
        );
        expect(await _oldKeys(), isEmpty);
      });

      test('with every other old key too, the account signing in again '
          'finishes it and keeps its steps', () async {
        final graph = await renamedGraph();
        await expectLater(
          _InterruptedRestore('sessions').replace(graph: graph),
          throwsStateError,
        );
        // The same journals, kept as 1.0.27 kept them.
        final restore = await RecoveryLedger.journal(
          OwnerJournal.restore,
          owner,
        );
        final normalization = await RecoveryLedger.journal(
          OwnerJournal.normalization,
          owner,
        );
        await (await SharedPreferences.getInstance()).remove(
          RecoveryLedger.storageKey,
        );
        await setOld({
          'idkey_migration_v1_done': true,
          'lastUserId': owner,
          'adopted_$owner': true,
          'split_scope_migration_$owner': true,
          'exercise_names_adopted_$owner': true,
          'training_migration_$owner': jsonEncode(normalization),
          'training_restore_pending_$owner': jsonEncode(restore),
        });

        await AdoptLocalData.prepareLocalForUser(owner);
        expect(HiveService.getPlanById('p')!.name, 'Renamed');
        // Not renamed after the plan: that step was done.
        expect(ExerciseCatalog.getById(_bench)!.name, 'Bench Press');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('split_scope_backup_plans_$owner'), isNull);
        expect(await _oldKeys(), isEmpty);
        expect(await _record(), {
          'version': 1,
          'idKeysMigrated': true,
          'cacheOwner': owner,
          'accounts': {
            owner: {
              'adopted': true,
              'splitScopeBackedUp': true,
              'exerciseNamesKept': true,
              'normalization': {
                'path': TrainingBlockMigration().snapshotPath(owner),
                'phase': 'complete',
              },
            },
          },
        });
      });
    });

    group('an older app used since the ledger was written', () {
      test('local-only use keeps what it made without an account', () async {
        // This app left the cache to account-a, with a plan not synced.
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.putPlanRaw(
          plan('mine', splitId: 'split-a', owner: 'account-a', dirty: true),
        );
        await RecoveryLedger.setCacheOwner('account-a');
        // An older app, never signed in, made a plan with no owner.
        await setOld({'idkey_migration_v1_done': true});
        await seedSplit('split-l', name: 'Garage', dirty: true);
        await HiveService.putPlanRaw(
          plan('theirs', splitId: 'split-l', dirty: true),
        );

        await LocalOnlyMode.start();
        await AdoptLocalData.prepareLocalOnly();
        expect(HiveService.getPlanById('theirs')!.userId, isNull);
        expect(HiveService.getPlanById('mine'), isNull);
        expect(
          [
            for (final p
                in (await AccountSetAside.read('account-a'))!.graph.plans)
              p.id,
          ],
          ['mine'],
        );
        expect(await RecoveryLedger.cacheOwner(), isNull);
      });
    });
  });

  group('the ledger through a change of hands', () {
    final storage = HiveTestHarness();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      LocalOnlyMode.active.value = false;
      AdoptLocalData.debugForgetPreparation();
      await storage.open(includeSplits: true);
    });
    tearDown(() async {
      AdoptLocalData.debugForgetPreparation();
      await storage.close();
    });

    test('keeps each owner\'s steps through an account switch and a '
        'local-only handover', () async {
      // Local-only use with a plan of its own.
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      final split = HiveService.getSplits().single.id;
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: 'local-plan',
          name: 'Push',
          splitId: split,
          updatedAt: _stamp,
          dirty: true,
          exercises: [
            ExerciseTemplate(name: 'Flat bench', exerciseId: _bench, sets: 3),
          ],
        ),
      );
      AdoptLocalData.debugForgetPreparation();
      await AdoptLocalData.prepareLocalOnly();
      expect(
        await RecoveryLedger.isDone(OwnerStep.exerciseNamesKept, null),
        isTrue,
      );

      Future<Map<String, Object?>> steps(String? owner) async => {
        for (final step in OwnerStep.values)
          step.field: await RecoveryLedger.isDone(step, owner),
      };

      // Account A adopts it.
      await AdoptLocalData.prepareLocalForUser('account-a', addLocalData: true);
      final a = await steps('account-a');
      expect(a, {
        'adopted': true,
        'splitScopeBackedUp': true,
        'exerciseNamesKept': true,
      });
      expect(await RecoveryLedger.cacheOwner(), 'account-a');

      // Account B takes the device.
      await AdoptLocalData.prepareLocalForUser('account-b');
      expect(await RecoveryLedger.cacheOwner(), 'account-b');
      expect(await steps('account-a'), a);
      final b = await steps('account-b');
      expect(b['adopted'], isTrue);
      expect(
        await RecoveryLedger.hasJournal(
          OwnerJournal.normalization,
          'account-a',
        ),
        isFalse,
      );

      // Local-only use takes it from B.
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocalOnly();
      expect(await RecoveryLedger.cacheOwner(), isNull);
      expect(await steps('account-a'), a);
      expect(await steps('account-b'), b);
      expect(
        await RecoveryLedger.isDone(OwnerStep.exerciseNamesKept, null),
        isTrue,
      );

      // A comes back: not a first adoption.
      AdoptLocalData.debugForgetPreparation();
      await AdoptLocalData.prepareLocalForUser('account-a');
      expect(await RecoveryLedger.cacheOwner(), 'account-a');
      expect(await steps('account-a'), a);
      expect((await AccountSetAside.read('account-a')), isNull);
      expect(await _oldKeys(), isEmpty);
    });
  });
}
