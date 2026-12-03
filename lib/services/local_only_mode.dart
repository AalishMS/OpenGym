import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// *Continue without account*: the app runs on this device alone, with no
/// sign-in, sync or network. The choice is remembered, so a later launch goes
/// straight into the app, offline included, until an account signs in.
abstract final class LocalOnlyMode {
  static const String _key = 'local_only_mode';

  /// Whether the signed-out app opens instead of the login screen. `AuthGate`
  /// listens to it.
  static final ValueNotifier<bool> active = ValueNotifier<bool>(false);

  /// Reads the remembered choice. Called once at startup, before the first
  /// frame.
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    active.value = prefs.getBool(_key) ?? false;
  }

  static Future<void> start() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, true);
    active.value = true;
  }

  /// An account has the device now, so signing out returns to the login
  /// screen rather than to local-only use.
  static Future<void> end() async {
    final prefs = await SharedPreferences.getInstance();
    // Runs at every signed-in launch, so it writes only when there is
    // something to forget.
    if (prefs.containsKey(_key)) await prefs.remove(_key);
    active.value = false;
  }
}
