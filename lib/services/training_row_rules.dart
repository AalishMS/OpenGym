import 'dart:convert';

import '../models/training_block.dart';

/// The rules one training row meets on its own, wherever it comes from.
/// `TrainingBlockGraph.validate` applies them to a backup and to this device's
/// data, and `SyncService` to the rows it pulls and sends, so a row that one
/// lets in can never be one the other refuses.
///
/// The size limits ([storableId], [blockLength], [weekNumber]) apply only to
/// what comes in. No version of the app writes anything near them.
abstract final class TrainingRowRules {
  /// The longest ID this app keeps, the same as the server's limit.
  static const int maxIdBytes = 200;

  /// The longest ID storage itself takes, for what a device already holds.
  static const int maxStoredIdBytes = 255;

  static bool splitName(String name) => _name(name, 24);

  static bool blockName(String name) => _name(name, 40);

  static bool _name(String name, int most) =>
      name.isNotEmpty && name.length <= most && name.trim() == name;

  /// Only the bundled library's IDs start this way.
  static bool exerciseOrigin(String id, {required bool builtIn}) =>
      !builtIn || id.startsWith('builtin:');

  static bool storableId(String id) =>
      id.length * 3 <= maxIdBytes || utf8.encode(id).length <= maxIdBytes;

  static bool blockLength(int? weeks) =>
      weeks == null || (weeks >= 1 && weeks <= kMaxStoredBlockWeeks);

  static bool weekNumber(int number) =>
      number >= 1 && number <= kMaxStoredBlockWeeks;
}
