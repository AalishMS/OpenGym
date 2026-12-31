import 'dart:async';

import 'package:gymapp/providers/settings_provider.dart';

/// Runs every test on a device that names no region, so a new install starts
/// on kilograms and Monday rather than on what the test machine's locale
/// (`en_US` in Flutter's own) would choose.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  SettingsProvider.deviceRegion = () => null;
  await testMain();
}
