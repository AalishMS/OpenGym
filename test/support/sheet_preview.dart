import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:gymapp/theme/app_theme.dart';

/// Renders a sheet, dialog or screen at phone size and, with
/// `--dart-define=SHEETS_PREVIEW=true`, writes it as a PNG to
/// `build/previews/sheets/<name>_<light|dark>.png` for a designer to look at.
/// Without the define it only checks the surface builds without errors.
const bool kCaptureSheets = bool.fromEnvironment('SHEETS_PREVIEW');

bool _fontsLoaded = false;

/// Pumps [open]'s surface over a plain page in [brightness] and captures it.
/// [open] is called with a context under the app's Navigator and should
/// show the sheet or dialog without awaiting it; [wrap] adds providers.
Future<void> previewSurface(
  WidgetTester tester, {
  required String name,
  required Brightness brightness,
  required void Function(BuildContext context) open,
  Widget Function(Widget app)? wrap,
  Color accent = const Color(0xFFE5709B),
  Size size = const Size(390, 844),
  double textScale = 1,
  Future<void> Function()? interact,
}) async {
  if (kCaptureSheets && !_fontsLoaded) {
    await _loadPreviewFonts();
    _fontsLoaded = true;
  }
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final boundary = GlobalKey();
  late BuildContext pageContext;
  final app = MaterialApp(
    key: UniqueKey(),
    debugShowCheckedModeBanner: false,
    theme: buildTheme(accent, brightness),
    builder:
        (context, child) => RepaintBoundary(
          key: boundary,
          child: MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
        ),
    home: Builder(
      builder: (context) {
        pageContext = context;
        return Scaffold(
          appBar: AppBar(title: const Text('Upper A')),
          body: ListView(
            children: [
              for (final name in ['Bench Press', 'Barbell Row', 'Overhead'])
                ListTile(title: Text(name), subtitle: const Text('3 × 8')),
            ],
          ),
        );
      },
    ),
  );
  await tester.pumpWidget(wrap == null ? app : wrap(app));
  open(pageContext);
  // Let the sheet or dialog finish arriving.
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  if (interact != null) {
    await interact();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  expect(tester.takeException(), isNull);
  if (!kCaptureSheets) return;
  final render =
      boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await render.toImage(pixelRatio: 2);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await Directory('build/previews/sheets').create(recursive: true);
    await File(
      'build/previews/sheets/${name}_${brightness.name}.png',
    ).writeAsBytes(bytes!.buffer.asUint8List());
    image.dispose();
  });
}

/// Serves the real Manrope weights from build/previews/fonts to google_fonts.
Future<void> _loadPreviewFonts() async {
  GoogleFonts.config.allowRuntimeFetching = false;
  await (FontLoader('packages/lucide_icons_flutter/Lucide')..addFont(
    rootBundle.load('packages/lucide_icons_flutter/assets/lucide.ttf'),
  )).load();
  const weights = ['Regular', 'Medium', 'SemiBold', 'Bold', 'ExtraBold'];
  final manifest = const StandardMessageCodec().encodeMessage({
    for (final weight in weights)
      'Manrope-$weight.ttf': [
        {'asset': 'Manrope-$weight.ttf'},
      ],
  });
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMessageHandler('flutter/assets', (message) async {
        final asset = utf8.decode(message!.buffer.asUint8List());
        if (asset == 'AssetManifest.bin') return manifest;
        if (asset.startsWith('Manrope-')) {
          return ByteData.sublistView(
            File('build/previews/fonts/$asset').readAsBytesSync(),
          );
        }
        return null;
      });
  for (final weight in [
    FontWeight.w400,
    FontWeight.w500,
    FontWeight.w600,
    FontWeight.w700,
    FontWeight.w800,
  ]) {
    GoogleFonts.manrope(fontWeight: weight);
  }
  await GoogleFonts.pendingFonts();
}
