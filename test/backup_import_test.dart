import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/hive_service.dart';

import 'support/hive_test_harness.dart';

const user = '00000000-0000-4000-8000-0000000000a1';
const otherUser = '00000000-0000-4000-8000-0000000000b2';

String fixture(String name) =>
    File('test/fixtures/backups/$name').readAsStringSync();

/// A backup in the old shape, edited by [edit] after decoding.
String edited(String name, void Function(Map<String, dynamic>) edit) {
  final json = jsonDecode(fixture(name)) as Map<String, dynamic>;
  edit(json);
  return jsonEncode(json);
}

void main() {
  final storage = HiveTestHarness();
  setUp(() => storage.open(includeSplits: true));
  tearDown(storage.close);

  group('old backups import into one My Split', () {
    for (final entry in {'backup_v1.json': 1, 'backup_v2.json': 2}.entries) {
      test('${entry.key} keeps every plan and session', () {
        final result = BackupService.importData(
          fixture(entry.key),
          userId: user,
        );

        expect(result.success, isTrue, reason: result.errorMessage);
        expect(result.version, entry.value);
        expect(result.splits, hasLength(1));
        final split = result.splits!.single;
        expect(split.name, 'My Split');
        expect(result.activeSplitId, split.id);
        expect(split.userId, user);

        expect(
          result.plans!.map((p) => p.name),
          unorderedEquals(
            entry.value == 1 ? ['Push', 'Pull'] : ['Push', 'Legs'],
          ),
        );
        expect(result.sessions, hasLength(2));
        for (final plan in result.plans!) {
          expect(plan.splitId, split.id);
          expect(plan.userId, user);
          expect(plan.id, isNotNull);
        }
        for (final session in result.sessions!) {
          expect(session.splitId, split.id);
          expect(session.userId, user);
          expect(session.id, isNotNull);
        }
        final planIds = result.plans!.map((p) => p.id).toSet();
        expect(planIds, hasLength(2));
        // Every session still points at a plan from the same backup.
        for (final session in result.sessions!) {
          final plan = result.plans!.firstWhere(
            (p) => p.name == session.planName,
          );
          expect(session.planId, plan.id);
        }
        expect(result.settings, isNotEmpty);
      });
    }

    test('v1 keeps set data, notes and exercise names', () {
      final result = BackupService.importData(
        fixture('backup_v1.json'),
        userId: user,
      );
      final push = result.plans!.firstWhere((p) => p.name == 'Push');
      expect(push.exercises.map((e) => (e.name, e.sets)), [
        ('Bench Press', 3),
        ('Overhead Press', 3),
      ]);
      final bench =
          result.sessions!
              .firstWhere((s) => s.planName == 'Push')
              .exercises
              .single;
      expect(bench.name, 'Bench Press');
      expect(bench.note, 'paused reps');
      expect(bench.sets.map((s) => (s.reps, s.weight, s.rpe, s.note)), [
        (8, 60.0, 8, null),
        (8, 60.0, 9, 'grindy'),
      ]);
      expect(result.settings, {'weightUnit': 'kg', 'darkMode': true});
    });

    test('v2 keeps plan colours, ids and session weeks', () {
      final result = BackupService.importData(
        fixture('backup_v2.json'),
        userId: user,
      );
      final push = result.plans!.firstWhere((p) => p.name == 'Push');
      expect(push.planColor, 4283215696);
      expect(result.sessions!.map((s) => s.weekNumber), everyElement(2));
      final squat =
          result.sessions!
              .firstWhere((s) => s.planName == 'Legs')
              .exercises
              .single;
      expect(squat.sets.single.note, 'belt');
      expect(squat.note, 'felt heavy');
    });

    test('a v2 backup from another account is re-owned by the importer', () {
      final result = BackupService.importData(
        edited('backup_v2.json', (j) => j['sourceAccountId'] = otherUser),
        userId: user,
      );
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.splits!.single.userId, user);
      expect(result.plans!.map((p) => p.userId), everyElement(user));
    });
  });

  test('a v3 backup keeps its splits and the plans and sessions in each', () {
    final result = BackupService.importData(
      edited('backup_v3.json', (j) => j['sourceAccountId'] = user),
      userId: user,
    );
    expect(result.success, isTrue, reason: result.errorMessage);
    expect(result.version, 3);
    expect(result.splits!.map((s) => s.name), ['Strength', 'Hypertrophy']);
    expect(result.activeSplitId, '5c0a7e00-0000-4000-8000-000000000002');
    expect(
      result.plans!.map((p) => (p.name, p.splitId)),
      unorderedEquals([
        ('Squat day', '5c0a7e00-0000-4000-8000-000000000001'),
        ('Chest day', '5c0a7e00-0000-4000-8000-000000000002'),
      ]),
    );
    final squat = result.plans!.firstWhere((p) => p.name == 'Squat day');
    expect(squat.exercises.single.setTargets!.map((t) => (t.reps, t.weight)), [
      (5, 100.0),
      (5, 105.0),
    ]);
    expect(
      result.sessions!.map((s) => (s.planName, s.splitId)),
      unorderedEquals([
        ('Squat day', '5c0a7e00-0000-4000-8000-000000000001'),
        ('Chest day', '5c0a7e00-0000-4000-8000-000000000002'),
      ]),
    );
  });

  group('v4 and v5 backups', () {
    /// A current export reshaped the way [version] wrote it: v5 had no
    /// exercise identities, and v4 also had no block lengths or available
    /// weeks (see BackupService.importData).
    String olderExport(int version) {
      final split = Split(
        id: 'c4d5e6f7-0000-4000-8000-000000000001',
        name: 'Full body',
        createdAt: DateTime.utc(2026),
        userId: user,
        updatedAt: DateTime.utc(2026),
      );
      final plan = WorkoutPlan(
        id: 'c4d5e6f7-0000-4000-8000-000000000101',
        name: 'Day A',
        exercises: [ExerciseTemplate(name: 'Bench Press', sets: 3)],
        splitId: split.id,
        userId: user,
        updatedAt: DateTime.utc(2026),
      );
      final session = WorkoutSession(
        id: 'c4d5e6f7-0000-4000-8000-000000000201',
        date: DateTime.utc(2026, 3, 2),
        planName: plan.name,
        planId: plan.id,
        splitId: split.id,
        userId: user,
        updatedAt: DateTime.utc(2026),
        exercises: [
          Exercise(
            name: 'Bench Press',
            sets: [Set(reps: 8, weight: 80, rpe: 8, note: null)],
          ),
        ],
      );
      final json =
          jsonDecode(
                BackupService.exportData(
                  sourceAccountId: user,
                  splits: [split],
                  activeSplitId: split.id,
                  plans: [plan],
                  sessions: [session],
                  settings: {'weightUnit': 'kg'},
                ).jsonString,
              )
              as Map<String, dynamic>;
      json['version'] = version;
      json.remove('exerciseDefinitions');
      for (final key in ['workoutPlans', 'workoutSessions']) {
        for (final row in json[key] as List) {
          for (final e in row['exercises'] as List) {
            (e as Map).remove('exerciseId');
          }
        }
      }
      for (final b in json['trainingBlocks'] as List) {
        (b as Map).remove('plannedWeekCountUpdatedAt');
        if (version < 5) b.remove('plannedWeekCount');
      }
      if (version < 5) {
        for (final p in json['workoutProgress'] as List) {
          (p as Map).remove('availableWeekIds');
        }
      }
      return jsonEncode(json);
    }

    for (final version in [4, 5]) {
      test('a v$version backup keeps its plans, sessions and blocks', () {
        final json = olderExport(version);
        expect(json, isNot(contains('exerciseId')));

        final result = BackupService.importData(json, userId: user);

        expect(result.success, isTrue, reason: result.errorMessage);
        expect(result.version, version);
        expect(result.splits!.map((s) => s.name), ['Full body']);
        expect(result.plans!.map((p) => p.name), ['Day A']);
        expect(result.sessions, hasLength(1));
        final set = result.sessions!.single.exercises.single.sets.single;
        expect((set.reps, set.weight), (8, 80.0));
        // Identities are assigned on import, so the result is a valid v6
        // graph: built-in exercises map to the catalog.
        expect(result.plans!.single.exercises.single.exerciseId, isNotNull);
        expect(result.blocks, isNotEmpty);
        expect(result.blocks!.every((b) => b.plannedWeekCount != null), isTrue);
        expect(
          result.progress!.every((p) => p.availableWeekIds != null),
          isTrue,
        );
      });
    }

    test('a v5 backup without block lengths is refused', () {
      final json = jsonDecode(olderExport(5)) as Map<String, dynamic>;
      for (final b in json['trainingBlocks'] as List) {
        (b as Map).remove('plannedWeekCount');
      }
      final result = BackupService.importData(jsonEncode(json), userId: user);
      expect(result.success, isFalse);
      expect(
        result.errorMessage,
        'Backup is missing block duration or available weeks.',
      );
    });
  });

  group('current exports', () {
    test('an export round-trips with split structure', () {
      final splits = [
        Split(
          id: 'a1b2c3d4-0000-4000-8000-000000000001',
          name: 'Upper/Lower',
          createdAt: DateTime.utc(2026),
          userId: user,
          updatedAt: DateTime.utc(2026),
        ),
        Split(
          id: 'a1b2c3d4-0000-4000-8000-000000000002',
          name: 'Bro split',
          createdAt: DateTime.utc(2026),
          userId: user,
          updatedAt: DateTime.utc(2026),
        ),
      ];
      final plans = [
        for (final (i, s) in splits.indexed)
          WorkoutPlan(
            id: 'a1b2c3d4-0000-4000-8000-0000000001${i}0',
            name: 'Plan $i',
            exercises: [ExerciseTemplate(name: 'Custom lift $i', sets: 3)],
            splitId: s.id,
            userId: user,
            updatedAt: DateTime.utc(2026),
          ),
      ];
      final sessions = [
        for (final p in plans)
          WorkoutSession(
            id:
                'a1b2c3d4-0000-4000-8000-0000000002${p.id!.substring(p.id!.length - 2)}',
            date: DateTime.utc(2026, 2, 1),
            planName: p.name,
            planId: p.id,
            splitId: p.splitId,
            userId: user,
            updatedAt: DateTime.utc(2026),
            exercises: [
              Exercise(
                name: p.exercises.single.name,
                sets: [Set(reps: 5, weight: 100, rpe: 8, note: 'ok')],
              ),
            ],
          ),
      ];

      final export = BackupService.exportData(
        sourceAccountId: user,
        splits: splits,
        activeSplitId: splits.last.id,
        plans: plans,
        sessions: sessions,
        settings: {'weightUnit': 'kg'},
      );
      expect(
        jsonDecode(export.jsonString)['version'],
        BackupService.currentVersion,
      );

      final result = BackupService.importData(export.jsonString, userId: user);
      expect(result.success, isTrue, reason: result.errorMessage);
      expect(result.splits!.map((s) => s.name), ['Upper/Lower', 'Bro split']);
      expect(result.activeSplitId, splits.last.id);
      expect(
        result.plans!.map((p) => (p.id, p.name, p.splitId)),
        unorderedEquals(plans.map((p) => (p.id, p.name, p.splitId))),
      );
      expect(
        result.sessions!.map((s) => (s.id, s.planId, s.splitId)),
        unorderedEquals(sessions.map((s) => (s.id, s.planId, s.splitId))),
      );
      final set = result.sessions!.first.exercises.single.sets.single;
      expect((set.reps, set.weight, set.rpe, set.note), (5, 100.0, 8, 'ok'));
      expect(result.settings, {'weightUnit': 'kg'});

      // Exporting what was imported yields the same records again.
      final again = BackupService.exportData(
        sourceAccountId: user,
        splits: result.splits!,
        activeSplitId: result.activeSplitId!,
        plans: result.plans!,
        sessions: result.sessions!,
        exerciseDefinitions: result.graph!.exerciseDefinitions,
        blocks: result.blocks!,
        weeks: result.weeks!,
        progress: result.progress!,
        settings: result.settings!,
      );
      final first = jsonDecode(export.jsonString) as Map<String, dynamic>;
      final second = jsonDecode(again.jsonString) as Map<String, dynamic>;
      for (final key in [
        'splits',
        'workoutPlans',
        'workoutSessions',
        'trainingBlocks',
        'trainingWeeks',
        'workoutProgress',
      ]) {
        expect(second[key], first[key], reason: key);
      }
    });
  });

  group('refused backups', () {
    final cases = <String, String Function()>{
      'not JSON': () => 'this is not json',
      'a JSON array': () => '[]',
      'an empty file': () => '',
      'no version': () => edited('backup_v2.json', (j) => j.remove('version')),
      'a string version':
          () => edited('backup_v2.json', (j) => j['version'] = '2'),
      'version 0': () => edited('backup_v2.json', (j) => j['version'] = 0),
      'a negative version':
          () => edited('backup_v2.json', (j) => j['version'] = -1),
      'a future version':
          () => edited(
            'backup_v2.json',
            (j) => j['version'] = BackupService.currentVersion + 1,
          ),
      'missing settings':
          () => edited('backup_v2.json', (j) => j.remove('settings')),
      'settings that are not a map':
          () => edited('backup_v2.json', (j) => j['settings'] = []),
      'plans that are not a list':
          () => edited('backup_v2.json', (j) => j['workoutPlans'] = {}),
      'missing sessions':
          () => edited('backup_v1.json', (j) => j.remove('workoutSessions')),
      'a plan without a name':
          () => edited(
            'backup_v1.json',
            (j) => (j['workoutPlans'] as List).first.remove('name'),
          ),
      'a session with a bad date':
          () => edited(
            'backup_v2.json',
            (j) => (j['workoutSessions'] as List).first['date'] = 'yesterday',
          ),
      'a v3 backup with no splits':
          () => edited('backup_v2.json', (j) {
            j['version'] = 3;
            j['activeSplitId'] = 'x';
            j['splits'] = [];
          }),
      'a v3 backup naming no active split':
          () => edited('backup_v2.json', (j) {
            j['version'] = 3;
            j['splits'] = [
              {
                'id': 's1',
                'name': 'A',
                'createdAt': '2026-01-01T00:00:00.000Z',
                'userId': null,
              },
            ];
          }),
      'a v3 plan in an unknown split':
          () => edited('backup_v2.json', (j) {
            j['version'] = 3;
            j['activeSplitId'] = 's1';
            j['splits'] = [
              {
                'id': 's1',
                'name': 'A',
                'createdAt': '2026-01-01T00:00:00.000Z',
                'userId': null,
              },
            ];
            for (final p in j['workoutPlans'] as List) {
              p['splitId'] = 'missing';
            }
          }),
    };

    for (final entry in cases.entries) {
      // importData only parses and validates; nothing is written until the
      // caller applies a successful result, so a refusal is the whole check.
      test('${entry.key} is refused', () {
        final result = BackupService.importData(entry.value(), userId: user);

        expect(result.success, isFalse);
        expect(result.errorMessage, isNotEmpty);
        expect(result.graph, isNull);
      });
    }

    test('a future version reports the unsupported version', () {
      final result = BackupService.importData(
        edited('backup_v2.json', (j) => j['version'] = 99),
        userId: user,
      );
      expect(result.success, isFalse);
      expect(result.version, 99);
      expect(result.errorMessage, 'Unsupported backup version: 99');
    });
  });
}
