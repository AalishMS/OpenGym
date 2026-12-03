import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart' hide Split;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:gymapp/auth/unreadable_ledger_screen.dart';
import 'package:gymapp/main.dart' show loadIntroPending, unreadableLedgerIn;
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/services/account_set_aside.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/recovery_ledger.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/training_recovery_snapshots.dart';

import 'support/hive_test_harness.dart';
import 'support/test_fonts.dart';

final _stamp = DateTime.utc(2026, 3, 1);

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  group('a ledger that can\'t be read', () {
    for (final (stored, newer) in [
      ('{', null),
      ('[]', null),
      ('{"version":"1"}', null),
      ('{"version":0}', null),
      ('{"version":2,"anything":true}', 2),
    ]) {
      test('$stored stops with its own exception', () async {
        SharedPreferences.setMockInitialValues({
          RecoveryLedger.storageKey: stored,
        });
        final error = await RecoveryLedger.cacheOwner().then<Object?>(
          (_) => null,
          onError: (Object e) => e,
        );
        expect(error, isA<UnreadableLedgerException>());
        expect((error as UnreadableLedgerException).newerVersion, newer);
      });
    }

    test('stops startup where it is first read, before Hive opens', () async {
      SharedPreferences.setMockInitialValues({RecoveryLedger.storageKey: '{'});
      // An install from before the intro flag asks the ledger first.
      await expectLater(
        loadIntroPending(),
        throwsA(isA<UnreadableLedgerException>()),
      );
    });

    test('is found inside a preparation failure too', () {
      const ledger = UnreadableLedgerException(newerVersion: 3);
      expect(unreadableLedgerIn(ledger), same(ledger));
      expect(
        unreadableLedgerIn(const TrainingPreparationException(ledger)),
        same(ledger),
      );
      expect(unreadableLedgerIn(StateError('other')), isNull);
      expect(
        unreadableLedgerIn(TrainingPreparationException(StateError('other'))),
        isNull,
      );
    });

    group('set aside', () {
      test('keeps the record under its own key and starts a new one', () async {
        SharedPreferences.setMockInitialValues({
          RecoveryLedger.storageKey: '{"version":1,"cacheOwner":',
        });
        final kept = await RecoveryLedger.setAsideUnreadable(
          now: DateTime.utc(2026, 12, 3),
        );
        final prefs = await SharedPreferences.getInstance();
        expect(
          kept,
          'recovery_ledger_unreadable_'
          '${DateTime.utc(2026, 12, 3).millisecondsSinceEpoch}',
        );
        expect(prefs.getString(kept), '{"version":1,"cacheOwner":');
        expect(await RecoveryLedger.idKeysMigrated(), isTrue);
        expect(await RecoveryLedger.cacheOwner(), isNull);
        await RecoveryLedger.setCacheOwner('account-a');
        expect(await RecoveryLedger.cacheOwner(), 'account-a');
      });

      test('keeps a value that is not even a string', () async {
        SharedPreferences.setMockInitialValues({RecoveryLedger.storageKey: 42});
        final kept = await RecoveryLedger.setAsideUnreadable();
        expect((await SharedPreferences.getInstance()).getString(kept), '42');
      });

      test(
        'refuses a record that reads, or one a newer OpenGym wrote',
        () async {
          SharedPreferences.setMockInitialValues({
            RecoveryLedger.storageKey: '{"version":1}',
          });
          await expectLater(
            RecoveryLedger.setAsideUnreadable(),
            throwsStateError,
          );
          SharedPreferences.setMockInitialValues({
            RecoveryLedger.storageKey: '{"version":2}',
          });
          await expectLater(
            RecoveryLedger.setAsideUnreadable(),
            throwsStateError,
          );
          expect(
            (await SharedPreferences.getInstance()).getString(
              RecoveryLedger.storageKey,
            ),
            '{"version":2}',
          );
        },
      );
    });
  });

  group('with the boxes on disk', () {
    final storage = HiveTestHarness();
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await storage.open(includeSplits: true);
    });
    tearDown(storage.close);

    Future<void> seed(String? owner, String split, String plan) async {
      await HiveService.putSplitRaw(
        Split(
          id: split,
          name: 'Gym $split',
          createdAt: _stamp,
          updatedAt: _stamp,
          userId: owner,
        ),
      );
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: plan,
          name: 'Plan $plan',
          splitId: split,
          userId: owner,
          updatedAt: _stamp,
          exercises: [],
        ),
      );
    }

    test('the id-key migration stops on it rather than run again', () async {
      SharedPreferences.setMockInitialValues({RecoveryLedger.storageKey: '{'});
      await expectLater(
        HiveService.debugMigrateToIdKeys(),
        throwsA(isA<UnreadableLedgerException>()),
      );
    });

    group('a replacement that may be unfinished', () {
      test('is none on a device without replacement copies', () async {
        await TrainingRecoverySnapshots.write(
          TrainingBlockMigration().snapshotPath(null),
          '{}',
        );
        await AccountSetAside.save(
          SetAsideCopy.of(OwnedRows('account-a')..splits.add(_split('s'))),
        );
        expect(await replacementMayBeUnfinished(), isFalse);
      });

      for (final suffix in ['', '.pending']) {
        test('is any replacement copy$suffix', () async {
          final path = TrainingBlockRestore().snapshotPath('account-a');
          await File('$path$suffix').writeAsString('{}');
          expect(await replacementMayBeUnfinished(), isTrue);
        });
      }
    });

    group('the backup', () {
      test('holds every owner\'s data, each importable', () async {
        SharedPreferences.setMockInitialValues({
          'theme_mode': 1,
          'weight_unit': 'lbs',
          // Not a setting an import accepts, so it is left out.
          'accent_color': 99,
        });
        await seed('account-a', 'split-a', 'plan-a');
        await seed(null, 'split-l', 'plan-l');
        final files = await deviceBackupFiles();
        expect(files, hasLength(2));
        expect(files.map((f) => f.name).toSet(), hasLength(2));
        final plans = <String>{};
        for (final file in files) {
          final json = file.json;
          final settings = jsonDecode(json)['settings'] as Map;
          expect(settings, {'themeMode': 1, 'weightUnit': 'lbs'});
          final owner = jsonDecode(json)['sourceAccountId'] as String?;
          final result = BackupService.importData(json, userId: owner);
          expect(result.success, isTrue, reason: result.errorMessage);
          plans.addAll(result.plans!.map((p) => p.name));
        }
        // An import may give rows new ids; the names are the user's.
        expect(plans, {'Plan plan-a', 'Plan plan-l'});
      });

      test('keeps data a backup can\'t hold as it is, whole', () async {
        // A plan whose split is gone: no backup validates it.
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: 'stranded',
            name: 'Stranded',
            splitId: 'missing',
            updatedAt: _stamp,
            exercises: [],
          ),
        );
        final files = await deviceBackupFiles();
        final json = jsonDecode(files.single.json) as Map;
        expect(files.single.name, 'opengym-data.json');
        expect([for (final p in json['plans'] as List) p['id']], ['stranded']);
      });

      test('says so when there is nothing to export', () async {
        await expectLater(deviceBackupFiles(), throwsStateError);
      });
    });
  });

  group('the recovery screen', () {
    setUpAll(loadTestFonts);

    Future<
      ({List<String> calls, void Function(bool) failExport, Widget screen})
    >
    host({int? newerVersion, bool unfinished = false}) async {
      final calls = <String>[];
      var exportFails = false;
      final screen = MaterialApp(
        home: UnreadableLedgerScreen(
          error: UnreadableLedgerException(newerVersion: newerVersion),
          onContinue: () async => calls.add('continue'),
          exportBackup: () async {
            calls.add('export');
            if (exportFails) throw StateError('Share failed');
          },
          mayHaveUnfinishedReplacement: () async {
            calls.add('check');
            return unfinished;
          },
          setAside: () async => calls.add('set aside'),
        ),
      );
      return (
        calls: calls,
        failExport: (bool fails) => exportFails = fails,
        screen: screen,
      );
    }

    testWidgets('offers a backup and, with no replacement pending, to set '
        'the record aside', (tester) async {
      final h = await host();
      await tester.pumpWidget(h.screen);
      await tester.pumpAndSettle();
      expect(find.text('OpenGym can\'t open your data yet'), findsOneWidget);
      await tester.tap(find.text('Export a backup'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set aside and continue'));
      await tester.pumpAndSettle();
      expect(find.text('Set the record aside?'), findsOneWidget);
      expect(h.calls, ['check', 'export']);
      await tester.tap(find.text('Set aside'));
      await tester.pumpAndSettle();
      expect(h.calls, ['check', 'export', 'set aside', 'continue']);
    });

    testWidgets('cancelling leaves everything as it was', (tester) async {
      final h = await host();
      await tester.pumpWidget(h.screen);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set aside and continue'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(h.calls, ['check']);
    });

    testWidgets('does not offer to start over while a replacement may be '
        'unfinished', (tester) async {
      final h = await host(unfinished: true);
      await tester.pumpWidget(h.screen);
      await tester.pumpAndSettle();
      expect(find.text('Set aside and continue'), findsNothing);
      expect(find.textContaining('A restore may not have finished'), findsOne);
      expect(find.text('Export a backup'), findsOneWidget);
    });

    testWidgets('sends a record from a newer OpenGym to that version', (
      tester,
    ) async {
      final h = await host(newerVersion: 2);
      await tester.pumpWidget(h.screen);
      await tester.pumpAndSettle();
      expect(find.text('This data needs a newer OpenGym'), findsOneWidget);
      expect(find.textContaining('Install the latest OpenGym'), findsOne);
      expect(find.text('Set aside and continue'), findsNothing);
      expect(h.calls, isEmpty);
    });

    testWidgets('says when the backup could not be exported', (tester) async {
      final h = await host();
      h.failExport(true);
      await tester.pumpWidget(h.screen);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Export a backup'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not export. Your saved data is still on this device.'),
        findsOneWidget,
      );
    });
  });
}

Split _split(String id) => Split(
  id: id,
  name: 'Gym',
  createdAt: _stamp,
  updatedAt: _stamp,
  userId: 'account-a',
  dirty: true,
);
