import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

/// The files written to and not yet forced to disk.
final _unflushed = <String>{};

/// Hive's files, noting what a power cut would lose.
base class _Files extends IOOverrides {
  @override
  File createFile(String path) {
    final file = super.createFile(path);
    return path.endsWith('.hive') ? _File(file) : file;
  }
}

class _File implements File {
  _File(this._file);
  final File _file;

  @override
  String get path => _file.path;
  @override
  Directory get parent => _file.parent;
  @override
  Future<bool> exists() => _file.exists();
  @override
  Future<int> length() => _file.length();
  @override
  Future<Uint8List> readAsBytes() => _file.readAsBytes();
  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async =>
      _File(await _file.create(recursive: recursive, exclusive: exclusive));
  @override
  Future<File> rename(String newPath) async =>
      _File(await _file.rename(newPath));
  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _file.delete(recursive: recursive);
  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async =>
      _Handle(await _file.open(mode: mode));
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('File.${invocation.memberName}');
}

class _Handle implements RandomAccessFile {
  _Handle(this._handle);
  final RandomAccessFile _handle;

  @override
  String get path => _handle.path;
  @override
  Future<RandomAccessFile> writeFrom(
    List<int> buffer, [
    int start = 0,
    int? end,
  ]) async {
    _unflushed.add(path);
    await _handle.writeFrom(buffer, start, end);
    return this;
  }

  @override
  Future<RandomAccessFile> flush() async {
    await _handle.flush();
    _unflushed.remove(path);
    return this;
  }

  @override
  Future<Uint8List> read(int count) => _handle.read(count);
  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) =>
      _handle.readInto(buffer, start, end);
  @override
  Future<int> position() => _handle.position();
  @override
  Future<int> length() => _handle.length();
  @override
  Future<RandomAccessFile> setPosition(int position) async {
    await _handle.setPosition(position);
    return this;
  }

  @override
  Future<RandomAccessFile> truncate(int length) async {
    await _handle.truncate(length);
    return this;
  }

  @override
  Future<RandomAccessFile> lock([
    FileLock mode = FileLock.exclusive,
    int start = 0,
    int end = -1,
  ]) async {
    await _handle.lock(mode, start, end);
    return this;
  }

  @override
  Future<void> close() => _handle.close();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('RandomAccessFile.${invocation.memberName}');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final storage = HiveTestHarness();
  final api =
      ReplicaApi()
        ..serverSchema = 5
        ..judgesEditTimes = true;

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

  test('what a sync downloads is on disk before it moves on', () {
    return IOOverrides.runWithIOOverrides(() async {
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
      await HiveService.flushAllWorkoutData();

      void arrives(String table, Map<String, dynamic> row) {
        final seq = api.nextSequence();
        api.tables.putIfAbsent(table, () => []).add({
          'user_id': owner,
          'updated_at': '2026-02-01T00:00:00Z',
          'deleted_at': null,
          ...row,
          'server_seq': seq,
          'accepted_at': seq,
        });
      }

      arrives('exercise_definitions', {
        'id': '00000000-0000-4000-8000-0000000000e1',
        'data': {
          'id': '00000000-0000-4000-8000-0000000000e1',
          'name': 'Sled drag',
          'aliases': <String>[],
          'category': 'Custom',
          'builtIn': false,
        },
      });
      arrives('workout_plans', {
        'id': planId,
        'split_id': splitId,
        'data': {
          'id': planId,
          'name': 'Push',
          'splitId': splitId,
          'exercises': <Map<String, dynamic>>[],
        },
      });
      await SyncService.instance.syncNow();
      expect(HiveService.getPlanById(planId)?.name, 'Push');
      expect(
        _unflushed.where(
          (path) =>
              path.contains(HiveService.plansBox) ||
              path.contains('exercise_definitions'),
        ),
        isEmpty,
      );
      await SupabaseService.signOut();
      await storage.close();
    }, _Files());
  });
}
