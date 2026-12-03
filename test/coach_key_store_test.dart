import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/providers/coach_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/coach/coach_key_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/coach_keys.dart';
import 'support/hive_test_harness.dart';

String _source(String path) => File(path).readAsStringSync();

void main() {
  final hive = HiveTestHarness();
  setUpAll(() => hive.open(includeSplits: true));
  tearDownAll(hive.close);

  group('CoachApiKey', () {
    test('accepts a key as Google AI Studio shows it, trimmed', () {
      expect(CoachApiKey.normalize(kTestCoachKey), kTestCoachKey);
      expect(CoachApiKey.normalize('  $kTestCoachKey \n'), kTestCoachKey);
      expect(CoachApiKey.errorFor('  $kTestCoachKey \n'), isNull);
    });

    test('rejects what pasting gets wrong', () {
      for (final raw in [
        '',
        '   ',
        'short',
        'AIzaSy has a space in the middle 0000000',
        'AIzaSy\nTwoLines0000000000000000000000000',
        'AIzaSyÄnotASCII00000000000000000000000000',
        'a' * 201,
        '"$kTestCoachKey"',
      ]) {
        expect(CoachApiKey.normalize(raw), isNull, reason: raw);
        expect(CoachApiKey.errorFor(raw), isNotNull, reason: raw);
      }
      expect(CoachApiKey.errorFor(''), 'Paste your key.');
    });

    test('an error never echoes the text it rejected', () {
      expect(CoachApiKey.errorFor('secret value 1'), isNot(contains('secret')));
    });
  });

  group('SecureCoachKeyStore', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
    });

    test('round-trips a key through secure storage', () async {
      final store = SecureCoachKeyStore(ownerId: () => 'user-1');
      expect(await store.read(), isNull);

      await store.write(kTestCoachKey);
      expect(await store.read(), kTestCoachKey);

      await store.delete();
      expect(await store.read(), isNull);
    });

    test(
      'each account has its own key, and so does a device with none',
      () async {
        var owner = 'user-1';
        final store = SecureCoachKeyStore(ownerId: () => owner);
        await store.write(kTestCoachKey);

        owner = 'user-2';
        expect(await store.read(), isNull);
        await store.write('AIzaSyUserTwoKeyNotReal000000000000000');

        owner = 'user-1';
        expect(await store.read(), kTestCoachKey);

        final device = SecureCoachKeyStore(ownerId: () => null);
        expect(await device.read(), isNull);
        await device.write('AIzaSyDeviceKeyNotReal00000000000000000');
        expect(await device.read(), 'AIzaSyDeviceKeyNotReal00000000000000000');
        expect(await store.read(), kTestCoachKey);
      },
    );

    test('the key never reaches SharedPreferences', () async {
      final store = SecureCoachKeyStore(ownerId: () => 'user-1');
      await store.write(kTestCoachKey);

      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys()) {
        expect(key, isNot(contains('gemini')));
        expect(prefs.get(key).toString(), isNot(contains(kTestCoachKey)));
      }
      expect(prefs.getKeys(), isEmpty);
    });
  });

  group('the key stays out of everything that leaves the device', () {
    test(
      'saving a key through the Coach writes nothing to SharedPreferences',
      () async {
        SharedPreferences.setMockInitialValues({});
        final keys = MemoryCoachKeyStore();
        final splits = SplitProvider(userIdProvider: () => 'user-1');
        final coach = CoachProvider(
          splitProvider: splits,
          keyStore: keys,
          userIdProvider: () => 'user-1',
        );
        addTearDown(() {
          coach.dispose();
          splits.dispose();
        });

        expect(await coach.saveKey(kTestCoachKey), isNull);

        expect(keys.value, kTestCoachKey);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys(), isEmpty);
      },
    );

    test('a backup export carries no key', () {
      final stamp = DateTime.utc(2026, 1, 1);
      final result = BackupService.exportData(
        sourceAccountId: 'user-1',
        splits: [
          Split(
            id: 'split',
            name: 'Push Pull Legs',
            userId: 'user-1',
            createdAt: stamp,
            updatedAt: stamp,
          ),
        ],
        activeSplitId: 'split',
        plans: const [],
        sessions: const [],
        settings: {
          'themeMode': 0,
          'accentIndex': 0,
          'weightUnit': 'kg',
          'weekStartsOn': 1,
        },
      );

      expect(result.jsonString, isNot(contains(kTestCoachKey)));
      expect(result.jsonString.toLowerCase(), isNot(contains('gemini')));
      expect(result.jsonString.toLowerCase(), isNot(contains('coach')));
    });

    test('the export settings are an allow-list with no Coach entry', () {
      final screen = _source('lib/screens/settings_screen.dart');
      final start = screen.indexOf('settings: {');
      final block = screen.substring(start, screen.indexOf('},', start));
      expect(block.toLowerCase(), isNot(contains('coach')));
      expect(block.toLowerCase(), isNot(contains('key')));
    });

    test(
      'the stores that persist or sync data never mention the key store',
      () {
        for (final path in [
          'lib/services/backup_service.dart',
          'lib/services/sync_service.dart',
          'lib/services/hive_service.dart',
          'lib/providers/settings_provider.dart',
          'lib/providers/split_provider.dart',
          'lib/services/coach/coach_disclosure.dart',
        ]) {
          final source = _source(path);
          expect(source, isNot(contains('coach_key_store')), reason: path);
          expect(source, isNot(contains('CoachKeyStore')), reason: path);
          expect(source, isNot(contains('coach_gemini_key')), reason: path);
        }
      },
    );

    test('the key code uses secure storage only and never logs', () {
      final store = _source('lib/services/coach/coach_key_store.dart');
      expect(store, isNot(contains('shared_preferences')));
      expect(store, isNot(contains('package:hive')));
      expect(store, contains('flutter_secure_storage'));

      for (final path in [
        'lib/services/coach/coach_key_store.dart',
        'lib/services/coach/gemini_coach_client.dart',
        'lib/widgets/coach/coach_key_entry.dart',
      ]) {
        final source = _source(path);
        expect(source, isNot(contains('debugPrint(')), reason: path);
        expect(source, isNot(contains('print(')), reason: path);
        expect(source, isNot(contains('log(')), reason: path);
        expect(source, isNot(contains('shared_preferences')), reason: path);
      }
    });

    test('the provider never logs the key either', () {
      final source = _source('lib/providers/coach_provider.dart');
      // It logs only the type of an error, never a value.
      for (final line in source
          .split('\n')
          .where((l) => l.contains('debugPrint('))) {
        expect(line, contains('runtimeType'), reason: line);
      }
    });

    // Android backs app data up by default. The key's encrypted files are left
    // out of cloud backup and device transfer, or a restore would bring back a
    // copy the new phone's Keystore can't decrypt.
    test('Android backups leave out flutter_secure_storage files', () {
      final manifest = _source('android/app/src/main/AndroidManifest.xml');
      expect(
        manifest,
        contains('android:fullBackupContent="@xml/backup_rules"'),
      );
      expect(
        manifest,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
      expect(manifest, isNot(contains('android:allowBackup="false"')));

      const files = [
        'FlutterSecureStorage.xml',
        'FlutterSecureKeyStorage.xml',
        'FlutterSecureStorageConfiguration.xml',
        'FlutterSecureStorageConfiguration:FlutterSecureStorage.xml',
      ];
      String exclude(String file) =>
          '<exclude domain="sharedpref" path="$file" />';
      final legacy = _source('android/app/src/main/res/xml/backup_rules.xml');
      final rules = _source(
        'android/app/src/main/res/xml/data_extraction_rules.xml',
      );
      for (final file in files) {
        expect(legacy, contains(exclude(file)), reason: file);
        // Once under <cloud-backup> and once under <device-transfer>.
        expect(exclude(file).allMatches(rules), hasLength(2), reason: file);
      }
      // The store must keep the plugin's default file names, which the rules
      // above name.
      final store = _source('lib/services/coach/coach_key_store.dart');
      expect(store, isNot(contains('sharedPreferencesName')));
      expect(store, isNot(contains('storageNamespace')));
    });
  });
}
