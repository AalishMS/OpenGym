import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:hive_ce/hive_ce.dart';

import '../models/exercise_definition.dart';

/// Takes entries that cannot be read back out of the exercise catalog's file,
/// so the rest of the app opens.
///
/// Only the catalog: a movement it loses still has its name in every plan and
/// workout that uses it, and comes back from there or from the account. The
/// file as it was is kept beside the new one. Returns false, having changed
/// nothing, when no entry is at fault.
Future<bool> removeUnreadableExercises(String boxName) async {
  // The catalog itself is not open, so another box says where the files are.
  final beside = await Hive.openBox<dynamic>('${boxName}_repair');
  final path = beside.path;
  await beside.deleteFromDisk();
  if (path == null) return false;
  final file = File('${File(path).parent.path}/$boxName.hive');
  if (!await file.exists()) return false;

  final bytes = await file.readAsBytes();
  final data = ByteData.sublistView(bytes);
  final kept = BytesBuilder();
  var dropped = 0;
  var offset = 0;
  // Each entry starts with its own length, so a bad one can be stepped over.
  while (offset + 4 <= bytes.length) {
    final length = data.getUint32(offset, Endian.little);
    // An entry cut short by a crash. Hive drops it when it opens the file.
    if (length < 8 || offset + length > bytes.length) break;
    final entry = Uint8List.sublistView(bytes, offset, offset + length);
    if (await _readable(boxName, entry)) {
      kept.add(entry);
    } else {
      dropped++;
    }
    offset += length;
  }
  if (dropped == 0) return false;

  await file.copy('${file.path}.unreadable');
  final repaired = File('${file.path}.repaired');
  await repaired.writeAsBytes(kept.takeBytes(), flush: true);
  await repaired.rename(file.path);
  debugPrint('Removed $dropped unreadable entries from the exercise catalog.');
  return true;
}

/// Whether Hive's own reader gets an exercise, or a removed one, from [entry].
Future<bool> _readable(String boxName, Uint8List entry) async {
  Box<dynamic>? box;
  try {
    box = await Hive.openBox<dynamic>('${boxName}_entry', bytes: entry);
    for (final key in box.keys) {
      final value = ExerciseDefinition.fromJson(
        Map<String, dynamic>.from(box.get(key) as Map),
      );
      if (value.id != key) return false;
    }
    return true;
  } catch (_) {
    return false;
  } finally {
    await box?.close();
  }
}
