import 'dart:io';

import 'package:hive_ce/hive_ce.dart';

import '../models/workout_session.dart';
import 'hive_service.dart';

String _root() =>
    File(Hive.box<WorkoutSession>(HiveService.sessionsBox).path!).parent.path;

String snapshotPath(String kind, String ownerKey) =>
    '${_root()}/training-$kind-$ownerKey.json';

Future<bool> anyOfKind(String kind) async {
  await for (final entry in Directory(_root()).list(followLinks: false)) {
    final name = entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
    if (entry is File && name.startsWith('training-$kind-')) return true;
  }
  return false;
}

Future<bool> exists(String path) => File(path).exists();
Future<String> read(String path) => File(path).readAsString();
Future<void> write(String path, String value) async {
  final pending = File('$path.pending');
  await pending.writeAsString(value, flush: true);
  await pending.rename(path);
}

Future<void> remove(String path) async {
  final file = File(path);
  if (await file.exists()) await file.delete();
}
