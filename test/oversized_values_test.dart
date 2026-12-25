import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/statistics_analytics_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/training_week_choices.dart';
import 'package:gymapp/widgets/workout/training_block_strip.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

/// Just over [TrainingRowRules.maxIdBytes] and [kMaxStoredBlockWeeks].
final _longId = 'builtin:${'x' * 200}';
const _longBlock = 521;

/// A backup made by the app's own import and export.
Map<String, dynamic> _backup() {
  final old = BackupService.importData(
    File('test/fixtures/backups/backup_v3.json').readAsStringSync(),
    userId: null,
  );
  final graph = old.graph!;
  final exported = BackupService.exportData(
    activeSplitId: graph.activeSplitId!,
    splits: graph.splits,
    plans: graph.plans,
    sessions: graph.sessions,
    blocks: graph.blocks,
    weeks: graph.weeks,
    progress: graph.progress,
    exerciseDefinitions: graph.exerciseDefinitions,
    settings: old.settings!,
  );
  return jsonDecode(exported.jsonString) as Map<String, dynamic>;
}

ImportResult _import(void Function(Map<String, dynamic> backup) edit) {
  final backup = _backup();
  edit(backup);
  return BackupService.importData(jsonEncode(backup), userId: null);
}

void main() {
  final storage = HiveTestHarness();
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
  });

  group('a backup', () {
    setUp(() => storage.open(includeSplits: true));
    tearDown(storage.close);

    test('made by the app still imports', () {
      expect(_import((_) {}).success, isTrue);
    });

    test('is refused for an exercise ID over the limit', () {
      final result = _import(
        (backup) => (backup['exerciseDefinitions'] as List).add({
          'id': _longId,
          'name': 'x',
          'builtIn': true,
        }),
      );
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('exercise ID'));
    });

    test('is refused for a block over the limit', () {
      final result = _import(
        (backup) =>
            ((backup['trainingBlocks'] as List).first
                    as Map)['plannedWeekCount'] =
                _longBlock,
      );
      expect(result.success, isFalse);
      expect(result.errorMessage, contains('520 weeks'));
    });

    test('keeps a block longer than one can be made here', () {
      final result = _import(
        (backup) =>
            ((backup['trainingBlocks'] as List).first
                    as Map)['plannedWeekCount'] =
                80,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
    });
  });

  group('data already on a device', () {
    setUp(() => storage.open(includeSplits: true));
    tearDown(storage.close);

    Future<void> prepareSplit() async {
      await HiveService.putSplitRaw(
        Split(id: splitId, name: 'A', createdAt: stamp),
      );
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: planId,
          name: 'Push',
          splitId: splitId,
          exercises: [
            ExerciseTemplate(name: 'My press', exerciseId: _longId, sets: 3),
          ],
        ),
      );
    }

    test('an exercise with a long ID stays, and imports go on', () async {
      await prepareSplit();
      await ExerciseCatalog.put(
        ExerciseDefinition(id: _longId, name: 'My press'),
      );
      await storage.reopen();
      expect(ExerciseCatalog.stored.single.id, _longId);

      await TrainingBlockRestore().replace(graph: _import((_) {}).graph!);
      await storage.reopen();
      expect(ExerciseCatalog.stored.map((d) => d.id), contains(_longId));
      expect(HiveService.getSessions(), isNotEmpty);
    });

    test('a catalog is left as it is', () async {
      await ExerciseCatalog.createCustom('Sled drag');
      final file = File(Hive.box<dynamic>(ExerciseCatalog.boxName).path!);
      await storage.reopen();
      expect(ExerciseCatalog.stored.single.name, 'Sled drag');
      expect(
        file.parent.listSync().map((f) => f.path),
        isNot(contains('${file.path}.unreadable')),
      );
    });

    test('a long block can be shortened', () async {
      await prepareSplit();
      await TrainingBlockMigration().normalize(ownerId: null);
      final stored = HiveService.blocksForSplit(splitId).single;
      await HiveService.putTrainingBlockRaw(
        stored.copyWith(plannedWeekCount: _longBlock),
      );
      await storage.reopen();
      await TrainingBlockMigration().normalize(ownerId: null);

      final block = HiveService.blocksForSplit(splitId).single;
      final weeks = HiveService.weeksForBlock(splitId, block.id);
      expect(trainingBlockLength(block, weeks), kMaxStoredBlockWeeks);
      expect(plannedTrainingWeeks(block, weeks), hasLength(520));
      expect(
        const StatisticsAnalyticsService()
            .blockStatistics(
              const [],
              blocks: [block],
              weeksByBlock: {block.id: weeks},
            )
            .single
            .weeks,
        hasLength(520),
      );
      final shorter = await TrainingBlockRepository(
        ownerId: () => null,
      ).updateBlock(
        splitId: splitId,
        blockId: block.id,
        name: block.name,
        weekCount: 6,
      );
      expect(shorter.plannedWeekCount, 6);
    });
  });

  group('a synced row', () {
    late ReplicaApi api;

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
      api =
          ReplicaApi()
            ..serverSchema = 5
            ..judgesEditTimes = true;
      SharedPreferences.setMockInitialValues({});
      SyncService.instance.forgetNegotiatedSchemas();
      await storage.open(includeSplits: true);
      await SupabaseService.auth.setInitialSession(
        jsonEncode({
          'access_token': 'test',
          'refresh_token': 'test',
          'token_type': 'bearer',
          'expires_in': 3600,
          'user': {
            'id': owner,
            'aud': 'authenticated',
            'created_at': '2026-01-01T00:00:00Z',
            'app_metadata': <String, dynamic>{},
            'user_metadata': <String, dynamic>{},
          },
        }),
      );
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
      await TrainingBlockMigration().normalize(ownerId: owner);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
    });
    tearDown(() async {
      await SupabaseService.signOut();
      await storage.close();
    });

    void arrives(String table, Map<String, dynamic> row) {
      final rows = api.tables.putIfAbsent(table, () => []);
      final seq = api.nextSequence();
      rows
        ..removeWhere((r) => r['id'] == row['id'])
        ..add({
          'user_id': owner,
          'updated_at': '2026-02-01T00:00:00Z',
          'deleted_at': null,
          ...row,
          'server_seq': seq,
          'accepted_at': seq,
        });
    }

    test('is set aside where a backup would be refused', () async {
      arrives('exercise_definitions', {
        'id': _longId,
        'data': {
          'id': _longId,
          'name': 'x',
          'aliases': <String>[],
          'category': 'Custom',
          'builtIn': true,
        },
      });
      final block = api.tables['training_blocks']!.single;
      arrives('training_blocks', {...block, 'planned_week_count': _longBlock});
      arrives('splits', {
        'id': '00000000-0000-4000-8000-0000000000aa',
        'name': '\u00a0B',
        'created_at': '2026-02-01T00:00:00Z',
      });
      await SyncService.instance.syncNow();
      expect(
        SyncService.instance.rejectedRows.keys,
        unorderedEquals([
          'exercise_definitions/$_longId',
          'training_blocks/${block['id']}',
          'splits/00000000-0000-4000-8000-0000000000aa',
        ]),
      );
      await storage.reopen();
      await TrainingBlockMigration().normalize(ownerId: owner);
      expect(ExerciseCatalog.stored, isEmpty);
    });

    test('deleting the block is still taken', () async {
      final block = api.tables['training_blocks']!.single;
      arrives('training_blocks', {
        ...block,
        'id': '00000000-0000-4000-8000-0000000000bb',
        'planned_week_count': _longBlock,
        'deleted_at': '2026-02-01T00:00:00Z',
      });
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
    });
  });
}
