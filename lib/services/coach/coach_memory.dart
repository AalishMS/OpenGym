import 'dart:convert';

import 'package:hive_ce/hive_ce.dart';

import '../../models/coach_chat.dart';
import '../../models/coach_profile.dart';

/// What the Coach keeps on this device between launches: what the user told
/// it about themselves, and their chats. Each owner (an account, or the
/// device without one) has their own.
///
/// None of it is synced or backed up, and it leaves with the owner: see
/// [CoachMemorySlots].
abstract interface class CoachMemory {
  Future<CoachProfile> profile(String owner);
  Future<void> saveProfile(String owner, CoachProfile profile);

  /// The chats about one split, newest first.
  Future<List<CoachChat>> chats(String owner, String splitId);
  Future<void> saveChat(String owner, CoachChat chat);
  Future<void> deleteChat(String owner, String id);

  /// Every chat of every split.
  Future<void> deleteChats(String owner);
}

/// Memory for this run of the app only.
class SessionCoachMemory implements CoachMemory {
  final Map<String, CoachProfile> _profiles = {};
  final Map<String, Map<String, CoachChat>> _chats = {};

  @override
  Future<CoachProfile> profile(String owner) async =>
      _profiles[owner] ?? CoachProfile.empty;

  @override
  Future<void> saveProfile(String owner, CoachProfile profile) async =>
      _profiles[owner] = profile;

  @override
  Future<List<CoachChat>> chats(String owner, String splitId) async =>
      _newestFirst([
        for (final chat in (_chats[owner] ?? const {}).values)
          if (chat.splitId == splitId) chat,
      ]);

  @override
  Future<void> saveChat(String owner, CoachChat chat) async =>
      (_chats[owner] ??= {})[chat.id] = chat;

  @override
  Future<void> deleteChat(String owner, String id) async =>
      _chats[owner]?.remove(id);

  @override
  Future<void> deleteChats(String owner) async => _chats.remove(owner);
}

/// [CoachMemory] in its own Hive box of JSON, opened the first time the Coach
/// is. The box holds nothing the app needs to start, so it is not opened with
/// the others.
class DeviceCoachMemory implements CoachMemory {
  static const String boxName = 'coach_memory';

  /// The oldest chats go past this many, so the box stays small.
  static const int maxChats = 30;

  const DeviceCoachMemory();

  static Future<Box<String>> _box() async => Hive.openBox<String>(boxName);

  static String _profileKey(String owner) => 'profile:$owner';
  static String _chatPrefix(String owner) => 'chat:$owner:';

  @override
  Future<CoachProfile> profile(String owner) async {
    final json = _decode((await _box()).get(_profileKey(owner)));
    return json == null ? CoachProfile.empty : CoachProfile.fromJson(json);
  }

  @override
  Future<void> saveProfile(String owner, CoachProfile profile) async =>
      (await _box()).put(_profileKey(owner), jsonEncode(profile.toJson()));

  @override
  Future<List<CoachChat>> chats(String owner, String splitId) async => [
    for (final chat in _all(await _box(), owner))
      if (chat.splitId == splitId) chat,
  ];

  @override
  Future<void> saveChat(String owner, CoachChat chat) async {
    final box = await _box();
    await box.put('${_chatPrefix(owner)}${chat.id}', jsonEncode(chat.toJson()));
    await box.deleteAll([
      for (final old in _all(box, owner).skip(maxChats))
        '${_chatPrefix(owner)}${old.id}',
    ]);
  }

  @override
  Future<void> deleteChat(String owner, String id) async =>
      (await _box()).delete('${_chatPrefix(owner)}$id');

  @override
  Future<void> deleteChats(String owner) async {
    final box = await _box();
    await box.deleteAll(_chatKeys(box, owner));
  }

  static List<String> _chatKeys(Box<String> box, String owner) => [
    for (final key in box.keys)
      if (key is String && key.startsWith(_chatPrefix(owner))) key,
  ];

  static List<CoachChat> _all(Box<String> box, String owner) => _newestFirst([
    for (final key in _chatKeys(box, owner))
      ?CoachChat.fromJson(_decode(box.get(key))),
  ]);

  static Map<String, dynamic>? _decode(String? text) {
    if (text == null) return null;
    try {
      final json = jsonDecode(text);
      return json is Map<String, dynamic> ? json : null;
    } on FormatException {
      return null;
    }
  }
}

List<CoachChat> _newestFirst(List<CoachChat> chats) =>
    chats..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

/// The Coach's memory as a whole, for the moments an account comes to or
/// leaves this device. The key's counterpart is `CoachKeySlots`.
abstract final class CoachMemorySlots {
  static const String device = 'device';

  /// Someone who never opened the Coach has no box, and needs none.
  static Future<bool> _exists() => Hive.boxExists(DeviceCoachMemory.boxName);

  /// Signing in from local-only use brings the profile and chats along. An
  /// account that already has a profile here keeps its own.
  static Future<void> moveDeviceTo(String userId) async {
    if (!await _exists()) return;
    final box = await DeviceCoachMemory._box();
    final profile = box.get(DeviceCoachMemory._profileKey(device));
    if (profile != null &&
        !box.containsKey(DeviceCoachMemory._profileKey(userId))) {
      await box.put(DeviceCoachMemory._profileKey(userId), profile);
    }
    final from = DeviceCoachMemory._chatPrefix(device);
    final to = DeviceCoachMemory._chatPrefix(userId);
    final keys = DeviceCoachMemory._chatKeys(box, device);
    await box.putAll({
      for (final key in keys) '$to${key.substring(from.length)}': box.get(key)!,
    });
    await deleteFor(device);
  }

  /// Signing out removes them with the account's data.
  static Future<void> deleteFor(String owner) async {
    if (!await _exists()) return;
    final box = await DeviceCoachMemory._box();
    await box.deleteAll([
      DeviceCoachMemory._profileKey(owner),
      ...DeviceCoachMemory._chatKeys(box, owner),
    ]);
  }
}
