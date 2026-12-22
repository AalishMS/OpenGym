import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/theme/app_typography.dart';

/// Deterministic test typography for behavior/semantics tests: the SDK's square
/// glyphs under the app's own family names. These tests do not certify the
/// production fonts' layout; [loadBundledFonts] is for the ones that do.
Future<void> loadTestFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  final configFile = File('.dart_tool/package_config.json');
  final config = jsonDecode(configFile.readAsStringSync()) as Map;
  final flutterPackage = (config['packages'] as List).cast<Map>().singleWhere(
    (package) => package['name'] == 'flutter',
  );
  final flutterRoot = configFile.absolute.uri.resolve(
    '${flutterPackage['rootUri']}/',
  );
  final ahem = File.fromUri(
    flutterRoot.resolve('../flutter_tools/static/Ahem.ttf'),
  );
  for (final family in [AppFontFamily.manrope, AppFontFamily.jetBrainsMono]) {
    await _load(family, [ahem]);
  }
}

/// The font files the app ships, for tests that measure or picture real text.
/// A test runner does not read the `fonts:` section of pubspec.yaml by itself.
Future<void> loadBundledFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await _load(AppFontFamily.manrope, [
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold'])
      File('assets/fonts/Manrope-$weight.ttf'),
  ]);
  await _load(AppFontFamily.jetBrainsMono, [
    File('assets/fonts/JetBrainsMono-SemiBold.ttf'),
  ]);
}

Future<void> _load(String family, List<File> files) async {
  final loader = FontLoader(family);
  for (final file in files) {
    loader.addFont(Future.value(ByteData.sublistView(file.readAsBytesSync())));
  }
  await loader.load();
}
