import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

/// Rewrites the ledger as the keys an app before it kept, and removes it:
/// the bookkeeping the same steps leave on an install of 1.0.27. Journals
/// are the same maps either way; only where they are kept changes.
Future<void> _moveToOldKeys() async {
  final prefs = await SharedPreferences.getInstance();
  final record = await _record();
  if (record == null) return;
  if (record['idKeysMigrated'] == true) {
    await prefs.setBool('idkey_migration_v1_done', true);
  }
  if (record['cacheOwner'] case final String owner) {
    await prefs.setString('lastUserId', owner);
  }
  Future<void> section(String? owner, Map<dynamic, dynamic> fields) async {
    final key = owner == null ? 'offline' : Uri.encodeComponent(owner);
    if (fields['adopted'] == true) await prefs.setBool('adopted_$owner', true);
    if (fields['splitScopeBackedUp'] == true) {
      await prefs.setBool('split_scope_migration_$owner', true);
    }
    if (fields['exerciseNamesKept'] == true) {
      await prefs.setBool('exercise_names_adopted_${owner ?? 'local'}', true);
    }
    if (fields['normalization'] case final Map journal) {
      await prefs.setString('training_migration_$key', jsonEncode(journal));
    }
    if (fields['restore'] case final Map journal) {
      await prefs.setString(
        'training_restore_pending_$key',
        jsonEncode(journal),
      );
    }
  }

  if (record['local'] case final Map local) await section(null, local);
  for (final MapEntry(:key, :value)
      in (record['accounts'] as Map? ?? const {}).entries) {
    await section(key as String, value as Map);
  }
  await prefs.remove(RecoveryLedger.storageKey);
}

class _InterruptedRestore extends TrainingBlockRestore {
  _InterruptedRestore(this.stopAfter);
  final String stopAfter;

  @override
  Future<void> checkpoint(Map<String, dynamic> journal, String phase) async {
    await super.checkpoint(journal, phase);
    if (phase == stopAfter) throw StateError('Interrupted replacement');
  }
}

class _InterruptedMigration extends TrainingBlockMigration {
  _InterruptedMigration(this.stopAfter);
  final String stopAfter;

  @override
  Future<void> checkpoint(
    String owner,
    Map<String, dynamic> journal,
    String phase,
  ) async {
    await super.checkpoint(owner, journal, phase);
    if (phase == stopAfter) throw const FileSystemException('Interrupted');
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
    // An account id that only reads back through URI decoding.
    const odd = 'person/ü';

    for (final (name, old, read, expected, record) in <
      (
        String,
        Map<String, Object>,
        Future<Object?> Function(),
        Object?,
        Map<String, dynamic>,
      )
    >[
      (
        'the id-key migration',
        {'idkey_migration_v1_done': true},
        RecoveryLedger.idKeysMigrated,
        true,
        {'version': 1, 'idKeysMigrated': true},
      ),
      (
        'the cache owner',
        {'lastUserId': 'account-a'},
        RecoveryLedger.cacheOwner,
        'account-a',
        {'version': 1, 'cacheOwner': 'account-a'},
      ),
      (
        'an adoption',
        {'adopted_account-a': true},
        () => RecoveryLedger.isDone(OwnerStep.adopted, 'account-a'),
        true,
        {
          'version': 1,
          'accounts': {
            'account-a': {'adopted': true},
          },
        },
      ),
      (
        'the split migration copy',
        {'split_scope_migration_account-a': true},
        () => RecoveryLedger.isDone(OwnerStep.splitScopeBackedUp, 'account-a'),
        true,
        {
          'version': 1,
          'accounts': {
            'account-a': {'splitScopeBackedUp': true},
          },
        },
      ),
      (
        'an account keeping its exercise names',
        {'exercise_names_adopted_account-a': true},
        () => RecoveryLedger.isDone(OwnerStep.exerciseNamesKept, 'account-a'),
        true,
        {
          'version': 1,
          'accounts': {
            'account-a': {'exerciseNamesKept': true},
          },
        },
      ),
      (
        'the unowned cache keeping its exercise names',
        {'exercise_names_adopted_local': true},
        () => RecoveryLedger.isDone(OwnerStep.exerciseNamesKept, null),
        true,
        {
          'version': 1,
          'local': {'exerciseNamesKept': true},
        },
      ),
      (
        'the unowned normalization journal',
        {'training_migration_offline': jsonEncode(normalization)},
        () => RecoveryLedger.journal(OwnerJournal.normalization, null),
        normalization,
        {
          'version': 1,
          'local': {'normalization': normalization},
        },
      ),
      (
        "an account's normalization journal",
        {
          'training_migration_${Uri.encodeComponent(odd)}': jsonEncode(
            normalization,
          ),
        },
        () => RecoveryLedger.journal(OwnerJournal.normalization, odd),
        normalization,
        {
          'version': 1,
          'accounts': {
            odd: {'normalization': normalization},
          },
        },
      ),
      (
        'an unfinished replacement',
        {'training_restore_pending_account-a': jsonEncode(restore)},
        () => RecoveryLedger.journal(OwnerJournal.restore, 'account-a'),
        restore,
        {
          'version': 1,
          'accounts': {
            'account-a': {'restore': restore},
          },
        },
      ),
    ]) {
      test('$name moves into the ledger and nothing else changes', () async {
        SharedPreferences.setMockInitialValues({
          ...old,
          // Recovery data and sync state stay where they are.
          'split_scope_backup_plans_account-a': '[]',
          'idkey_backup_plans': '[]',
          'training_full_pull_account-a': '2026-03-01T00:00:00Z',
          'plans_last_pulled': '5',
        });
        expect(await read(), expected);
        expect(await _record(), record);
        expect(await _oldKeys(), isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys(), {
          RecoveryLedger.storageKey,
          'split_scope_backup_plans_account-a',
          'idkey_backup_plans',
          'training_full_pull_account-a',
          'plans_last_pulled',
        });
      });
    }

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

    test(
      'an old flag that is not true counts as not done, as it did',
      () async {
        SharedPreferences.setMockInitialValues({
          'adopted_account-a': false,
          'idkey_migration_v1_done': false,
        });
        expect(
          await RecoveryLedger.isDone(OwnerStep.adopted, 'account-a'),
          isFalse,
        );
        expect(await RecoveryLedger.idKeysMigrated(), isFalse);
        expect(await _oldKeys(), isEmpty);
      },
    );

    for (final unreadable in ['{', '[1, 2]', '"text"']) {
      test('a journal that does not read ($unreadable) is kept, and still '
          'stops the recovery that reads it', () async {
        SharedPreferences.setMockInitialValues({
          'training_restore_pending_offline': unreadable,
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
        expect((await _record())!['local'], {'restore': unreadable});
        expect(await _oldKeys(), isEmpty);
      });
    }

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

    for (final stored in ['{"version":2}', '{', '[]']) {
      test(
        'a ledger that does not read ($stored) is never started over',
        () async {
          SharedPreferences.setMockInitialValues({
            RecoveryLedger.storageKey: stored,
            'lastUserId': 'account-a',
          });
          await expectLater(RecoveryLedger.cacheOwner(), throwsFormatException);
          final prefs = await SharedPreferences.getInstance();
          expect(prefs.getString(RecoveryLedger.storageKey), stored);
          // The old key stays for a ledger that reads.
          expect(prefs.getString('lastUserId'), 'account-a');
        },
      );
    }

    test('clearing a journal leaves the owner\'s steps', () async {
      SharedPreferences.setMockInitialValues({});
      await RecoveryLedger.markDone(OwnerStep.adopted, 'account-a');
      await RecoveryLedger.writeJournal(
        OwnerJournal.restore,
        'account-a',
        restore,
      );
      await RecoveryLedger.writeJournal(
        OwnerJournal.normalization,
        'account-a',
        normalization,
      );
      await RecoveryLedger.clearJournals('account-a');
      expect(await _record(), {
        'version': 1,
        'accounts': {
          'account-a': {'adopted': true},
        },
      });
      await RecoveryLedger.writeJournal(OwnerJournal.restore, null, restore);
      await RecoveryLedger.clearJournals(null);
      expect((await _record())!.containsKey('local'), isFalse);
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
      String exercise = 'Flat bench',
    }) => WorkoutPlan(
      id: id,
      name: 'Plan $id',
      splitId: splitId,
      userId: owner,
      updatedAt: _stamp,
      dirty: dirty,
      exercises: [
        ExerciseTemplate(name: exercise, exerciseId: _bench, sets: 3),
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
      test('is skipped where it ran, as before', () async {
        await setOld({'idkey_migration_v1_done': true});
        await seedSplit('split-l');
        await HiveService.putPlanRaw(plan('p', splitId: 'split-l'));
        await HiveService.debugMigrateToIdKeys();
        expect(HiveService.getPlanById('p')!.dirty, isFalse);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('idkey_backup_plans'), isNull);
        expect(await RecoveryLedger.idKeysMigrated(), isTrue);
        expect(await _oldKeys(), isEmpty);
      });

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
      test('is not taken again where it was', () async {
        await setOld({'split_scope_migration_account-a': true});
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.ensureSplitWorkspace('account-a');
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('split_scope_backup_plans_account-a'), isNull);
        expect(
          await RecoveryLedger.isDone(
            OwnerStep.splitScopeBackedUp,
            'account-a',
          ),
          isTrue,
        );
      });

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
      test('are not taken again where they were', () async {
        await setOld({'exercise_names_adopted_account-a': true});
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.putPlanRaw(
          plan('p', splitId: 'split-a', owner: 'account-a'),
        );
        await ExerciseNameAdoption.run(userId: 'account-a');
        expect(ExerciseCatalog.getById(_bench)!.name, 'Bench Press');
      });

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
          await AdoptLocalData.prepareLocalForUser('account-a');
          expect(HiveService.getPlanById('synced')!.dirty, isFalse);
          expect(HiveService.getPlanById('local')!.userId, 'account-a');
          expect(HiveService.getPlanById('local')!.dirty, isTrue);
          expect(await RecoveryLedger.cacheOwner(), 'account-a');
          expect(await _oldKeys(), isEmpty);
        },
      );

      test('a first adoption takes every row, as it always has', () async {
        await seedMixed('account-a');
        await AdoptLocalData.prepareLocalForUser('account-a');
        expect(HiveService.getPlanById('synced')!.dirty, isTrue);
        expect(HiveService.getPlanById('local')!.userId, 'account-a');
        expect(
          await RecoveryLedger.isDone(OwnerStep.adopted, 'account-a'),
          isTrue,
        );
      });

      test('a returning account is not adopted again', () async {
        await setOld({'lastUserId': 'account-a', 'adopted_account-a': true});
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.putPlanRaw(
          plan('synced', splitId: 'split-a', owner: 'account-a'),
        );
        await AdoptLocalData.prepareLocalForUser('account-a');
        expect(HiveService.getPlanById('synced')!.dirty, isFalse);
        expect(await RecoveryLedger.cacheOwner(), 'account-a');
      });

      test('the account an older app left on the device is handed over, and '
          'keeps its steps', () async {
        await setOld({
          'lastUserId': 'account-a',
          'adopted_account-a': true,
          'split_scope_migration_account-a': true,
        });
        await seedSplit('split-a', owner: 'account-a');
        await HiveService.putPlanRaw(
          plan('unsynced', splitId: 'split-a', owner: 'account-a', dirty: true),
        );
        await AdoptLocalData.prepareLocalForUser('account-b');
        expect(HiveService.getPlanById('unsynced'), isNull);
        expect(
          (await AccountSetAside.read('account-a'))!.graph.plans.single.id,
          'unsynced',
        );
        expect(await RecoveryLedger.cacheOwner(), 'account-b');
        expect(
          await RecoveryLedger.isDone(OwnerStep.adopted, 'account-a'),
          isTrue,
        );
        expect(
          await RecoveryLedger.isDone(
            OwnerStep.splitScopeBackedUp,
            'account-a',
          ),
          isTrue,
        );
        expect(
          await RecoveryLedger.isDone(OwnerStep.adopted, 'account-b'),
          isTrue,
        );
      });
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

      for (final phase in [
        'parents',
        'plans',
        'sessions',
        'progress',
        'settings',
      ]) {
        test('after $phase is finished from its old journal', () async {
          final graph = await renamedGraph();
          await expectLater(
            _InterruptedRestore(phase).replace(graph: graph),
            throwsStateError,
          );
          await _moveToOldKeys();
          final prefs = await SharedPreferences.getInstance();
          expect(
            jsonDecode(prefs.getString('training_restore_pending_$owner')!),
            containsPair('phase', phase),
          );
          expect(
            HiveService.getPlanById('p')!.name,
            phase == 'parents' ? 'Plan p' : 'Renamed',
          );

          await TrainingBlockRestore().recover(ownerId: owner);
          // Every row of the fixed replacement is in place, and the active
          // split carries the replacement's stamp: the roll-forward ran.
          final payload =
              jsonDecode(
                    await TrainingRecoverySnapshots.read(
                      TrainingBlockRestore().snapshotPath(owner),
                    ),
                  )
                  as Map<String, dynamic>;
          final desired = TrainingBlockGraph.fromJson(
            Map<String, dynamic>.from(payload['desired'] as Map),
          );
          expect(HiveService.getPlanById('p')!.name, 'Renamed');
          for (final row in desired.progress) {
            expect(
              HiveService.getWorkoutProgressById(row.id)!.toJson(),
              row.toJson(),
            );
          }
          for (final row in desired.blocks) {
            expect(
              HiveService.getTrainingBlockById(row.id)!.toJson(),
              row.toJson(),
            );
          }
          expect(
            HiveService.getSplitPreference(owner)!.updatedAt,
            DateTime.parse(payload['preferenceUpdatedAt'] as String),
          );
          HiveService.readTrainingGraph(ownerId: owner).validate();
          expect(
            await RecoveryLedger.hasJournal(OwnerJournal.restore, owner),
            isFalse,
          );
          expect(await _oldKeys(), isEmpty);
        });
      }

      test('is finished before its account hands the device over', () async {
        final graph = await renamedGraph();
        await RecoveryLedger.setCacheOwner(owner);
        await expectLater(
          _InterruptedRestore('parents').replace(graph: graph),
          throwsStateError,
        );
        final snapshot = TrainingBlockRestore().snapshotPath(owner);
        await _moveToOldKeys();
        await AdoptLocalData.prepareLocalForUser('account-b');
        // What was set aside is the finished replacement.
        expect(
          (await AccountSetAside.read(owner))!.graph.plans.single.name,
          'Renamed',
        );
        expect(await TrainingRecoverySnapshots.exists(snapshot), isFalse);
        expect(
          await RecoveryLedger.hasJournal(OwnerJournal.restore, owner),
          isFalse,
        );
        expect(await RecoveryLedger.cacheOwner(), 'account-b');
        expect(await _oldKeys(), isEmpty);
      });

      test('with every other old key too, the account signing in again '
          'finishes it and keeps its steps', () async {
        final graph = await renamedGraph();
        await RecoveryLedger.setCacheOwner(owner);
        await RecoveryLedger.markDone(OwnerStep.adopted, owner);
        await RecoveryLedger.markDone(OwnerStep.splitScopeBackedUp, owner);
        await RecoveryLedger.markDone(OwnerStep.exerciseNamesKept, owner);
        await RecoveryLedger.markIdKeysMigrated();
        await expectLater(
          _InterruptedRestore('sessions').replace(graph: graph),
          throwsStateError,
        );
        await _moveToOldKeys();
        expect((await _oldKeys()).toSet(), {
          'idkey_migration_v1_done',
          'lastUserId',
          'adopted_$owner',
          'split_scope_migration_$owner',
          'exercise_names_adopted_$owner',
          'training_migration_$owner',
          'training_restore_pending_$owner',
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

    group('a normalization an older app ran', () {
      Future<void> seedLegacy() async {
        await seedSplit('split-l');
        await HiveService.putPlanRaw(plan('p', splitId: 'split-l'));
        await HiveService.putSessionRaw(
          WorkoutSession(
            id: 'logged',
            date: _stamp,
            planName: 'Plan p',
            planId: 'p',
            splitId: 'split-l',
            weekNumber: 2,
            isCompleted: true,
            updatedAt: _stamp,
            dirty: false,
            exercises: const [],
          ),
        );
      }

      Future<void> addLateLegacySession() => HiveService.putSessionRaw(
        WorkoutSession(
          id: 'late',
          date: _stamp,
          planName: 'Plan p',
          planId: 'p',
          splitId: 'split-l',
          weekNumber: 3,
          isCompleted: true,
          updatedAt: _stamp,
          dirty: false,
          exercises: const [],
        ),
      );

      for (final phase in [
        'snapshot',
        'parents',
        'links',
        'progress',
        'verification',
      ]) {
        test('stopped after $phase rolls forward and keeps its first safety '
            'copy, even with late legacy rows', () async {
          await seedLegacy();
          await expectLater(
            _InterruptedMigration(phase).normalize(ownerId: null),
            throwsA(isA<TrainingPreparationException>()),
          );
          await _moveToOldKeys();
          final path = TrainingBlockMigration().snapshotPath(null);
          final bytes = await File(path).readAsBytes();
          await addLateLegacySession();

          await TrainingBlockMigration().normalize(ownerId: null);
          expect(await File(path).readAsBytes(), bytes);
          expect(HiveService.getSessionById('late')!.trainingWeekId, isNotNull);
          expect(
            (await RecoveryLedger.journal(
              OwnerJournal.normalization,
              null,
            ))!['phase'],
            'complete',
          );
          expect(await _oldKeys(), isEmpty);
        });
      }

      test(
        'to completion takes a new safety copy for late legacy rows',
        () async {
          await seedLegacy();
          await TrainingBlockMigration().normalize(ownerId: null);
          await _moveToOldKeys();
          expect(
            (await SharedPreferences.getInstance()).getString(
              'training_migration_offline',
            ),
            isNotNull,
          );
          final path = TrainingBlockMigration().snapshotPath(null);
          final bytes = await File(path).readAsBytes();
          await addLateLegacySession();

          await TrainingBlockMigration().normalize(ownerId: null);
          expect(await File(path).readAsBytes(), isNot(bytes));
          expect(
            jsonDecode(await File(path).readAsString())['sessions'],
            hasLength(2),
          );
        },
      );

      test('with a journal that does not read stops, as before', () async {
        await seedLegacy();
        await setOld({'training_migration_offline': '{'});
        await expectLater(
          TrainingBlockMigration().normalize(ownerId: null),
          throwsA(isA<TrainingPreparationException>()),
        );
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
      await AdoptLocalData.prepareLocalForUser('account-a');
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
