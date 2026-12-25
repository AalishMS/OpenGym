import 'dart:io';

import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/settings_screen.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

/// A backup the app says it made has to exist, and has to restore.
void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(() => harness.open(includeSplits: true));

  Future<void> split(int n) => HiveService.putSplitRaw(
    Split(id: 's$n', name: 'Split $n', createdAt: DateTime(2026, 1, n)),
  );

  Future<void> export(WidgetTester tester, {required String answer}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 4000);
    addTearDown(tester.view.reset);
    final messenger = tester.binding.defaultBinaryMessenger;
    final temp = Directory.systemTemp.createTempSync('backup_export_');
    addTearDown(() => temp.deleteSync(recursive: true));
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => temp.path,
    );
    var shares = 0;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/share'),
      (_) async {
        shares++;
        return answer;
      },
    );
    await tester.runAsync(() async {
      await split(1);
      await TrainingBlockMigration().normalize(ownerId: null);
    });
    final splits = SplitProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: splits),
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider(splits)),
          ChangeNotifierProvider(create: (_) => WorkoutSessionProvider(splits)),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider(create: (_) => UpdateProvider()),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Export data'));
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text('Export').last);
    await pumpWithStorage(tester);
    expect(shares, 1);
  }

  testWidgets('closing the share sheet says no backup was saved', (
    tester,
  ) async {
    try {
      // Android's answer when nothing was chosen.
      await export(tester, answer: '');
      expect(find.text('No backup was saved'), findsOneWidget);
      expect(find.text('Backup exported successfully'), findsNothing);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });

  testWidgets('sharing the file says it was exported', (tester) async {
    try {
      await export(tester, answer: 'com.example.files/.Save');
      expect(find.text('Backup exported successfully'), findsOneWidget);
      expect(find.text('No backup was saved'), findsNothing);
    } finally {
      await closeStorageWithFrames(tester, harness.close);
    }
  });

  test('a backup of more than five splits restores', () async {
    addTearDown(harness.close);
    for (var n = 1; n <= 6; n++) {
      await split(n);
    }
    await TrainingBlockMigration().normalize(ownerId: null);
    final file = BackupService.exportData(
      splits: HiveService.getAllSplitsRaw(),
      activeSplitId: 's1',
      plans: HiveService.getAllPlansRaw(),
      sessions: HiveService.getAllSessionsRaw(),
      blocks: HiveService.getAllTrainingBlocksRaw(),
      weeks: HiveService.getAllTrainingWeeksRaw(),
      progress: HiveService.getAllWorkoutProgressRaw(),
      settings: {'themeMode': 0},
    );
    final result = BackupService.importData(file.jsonString, userId: null);
    expect(result.success, isTrue, reason: result.errorMessage);
    await TrainingBlockRestore().replace(graph: result.graph!);
    expect(HiveService.getSplits(), hasLength(6));
    await harness.reopen();
    await TrainingBlockMigration().normalize(ownerId: null);
    expect(HiveService.getSplits(), hasLength(6));
  });
}
