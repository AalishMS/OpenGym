import 'package:shared_preferences/shared_preferences.dart';

/// Bump when the disclosure text changes, so every user is asked again.
const int kCoachDisclosureVersion = 2;

/// Whether an owner (the signed-in user, or the device when there is no
/// account) accepted the Coach's first-use disclosure, including the age
/// confirmation. Stored per owner and per disclosure version.
class CoachDisclosure {
  const CoachDisclosure._();

  static String _key(String ownerId) =>
      'coach_disclosure_v${kCoachDisclosureVersion}_$ownerId';

  static Future<bool> isAccepted(String ownerId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_key(ownerId)) ?? false;
  }

  static Future<void> accept(String ownerId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key(ownerId), true);
  }
}
