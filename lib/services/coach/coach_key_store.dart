import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Where the user's Gemini API key lives.
///
/// The key is a credential, so it is kept only in the platform's secure
/// storage (Android Keystore, iOS Keychain, and so on). It is never written to
/// SharedPreferences, Hive, a backup, sync, or a log.
abstract interface class CoachKeyStore {
  /// The saved key, or null when there is none.
  Future<String?> read();

  Future<void> write(String key);

  Future<void> delete();
}

/// A key as the user pastes it, checked for the mistakes pasting makes. It
/// can't be checked against Google without spending a request, so a wrong
/// key shows up as "Google didn't accept your key" on the first message.
class CoachApiKey {
  const CoachApiKey._();

  static const int _minLength = 20;
  static const int _maxLength = 200;

  /// The key trimmed, or null when it can't be one: empty, too short or long,
  /// or containing anything but the characters keys are made of.
  static String? normalize(String raw) {
    final key = raw.trim();
    if (key.length < _minLength || key.length > _maxLength) return null;
    if (!RegExp(r'^[A-Za-z0-9_\-.]+$').hasMatch(key)) return null;
    return key;
  }

  /// A line for the user when [raw] can't be a key, or null when it can.
  static String? errorFor(String raw) {
    if (raw.trim().isEmpty) return 'Paste your key.';
    if (normalize(raw) != null) return null;
    return "That doesn't look like a key. Copy it again from Google AI Studio.";
  }
}

/// [CoachKeyStore] over `flutter_secure_storage`, one key per [ownerId].
///
/// The owner is the signed-in user, or a fixed name for a device without an
/// account, so a key saved by one account isn't spent by the next account on a
/// shared device.
class SecureCoachKeyStore implements CoachKeyStore {
  final String? Function() _ownerId;
  final FlutterSecureStorage _storage;

  SecureCoachKeyStore({
    required String? Function() ownerId,
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) : _ownerId = ownerId,
       _storage = storage;

  String get _name => CoachKeySlots.nameFor(_ownerId());

  @override
  Future<String?> read() => _storage.read(key: _name);

  @override
  Future<void> write(String key) => _storage.write(key: _name, value: key);

  @override
  Future<void> delete() => _storage.delete(key: _name);
}

/// The Coach key slots as a whole, for the moments an account comes to or
/// leaves this device. A slot is named after its owner: an account, or the
/// device when there is no account.
abstract final class CoachKeySlots {
  /// Replaced in tests.
  static FlutterSecureStorage storage = const FlutterSecureStorage();

  static String nameFor(String? owner) =>
      'coach_gemini_key_${owner ?? 'device'}';

  /// Signing in from local-only use: the key pasted without an account moves
  /// to [userId], so it needn't be pasted again. An account that already has
  /// a key keeps its own, and the device key goes either way: no account
  /// uses this device any more.
  static Future<void> moveDeviceKeyTo(String userId) async {
    final device = await storage.read(key: nameFor(null));
    if (device == null) return;
    final own = await storage.read(key: nameFor(userId));
    if (own == null || own.isEmpty) {
      await storage.write(key: nameFor(userId), value: device);
    }
    await storage.delete(key: nameFor(null));
  }

  /// Signing out removes [userId]'s key with its data. It is a credential,
  /// not data, so nothing keeps it: the next sign-in asks for it again.
  static Future<void> deleteFor(String userId) =>
      storage.delete(key: nameFor(userId));
}
