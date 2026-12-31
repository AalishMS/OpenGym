import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';

/// Tells Android which theme the app wears, so the launch screen wears it too.
///
/// The system draws that screen before any of the app's code runs, in the
/// phone's own light or dark mode unless the app has named another: an app
/// kept dark on a light phone would open with a flash of white. Android keeps
/// the answer between launches. It can be told from Android 12; before that
/// the launch screen follows the phone.
abstract final class LaunchTheme {
  static const MethodChannel _channel = MethodChannel(
    'com.aalishms.opengym/appearance',
  );

  static Future<void> follow(ThemeMode mode) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('setThemeMode', mode.name);
    } catch (error) {
      // Only the launch screen's colour hangs on it.
      debugPrint('Could not set the launch theme: $error');
    }
  }
}
