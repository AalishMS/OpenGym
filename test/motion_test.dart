import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/motion/collapsible.dart';
import 'package:gymapp/widgets/motion/page_switcher.dart';
import 'package:gymapp/widgets/motion/state_switcher.dart';

import 'support/test_fonts.dart';

/// What motion must never get in the way of: something on its way out can't be
/// tapped or focused, "reduce motion" is respected, and a page guarding
/// unsaved work still stops a back swipe. How it looks is for the eye.
void main() {
  final theme = buildTheme(const Color(0xFF3D7BF7), Brightness.light);

  Widget host(Widget child, {bool reduceMotion = false}) => MaterialApp(
    theme: theme,
    home: Builder(
      builder:
          (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(disableAnimations: reduceMotion),
            child: Scaffold(body: child),
          ),
    ),
  );

  setUpAll(loadTestFonts);

  testWidgets('a region folding away takes no taps, focus or semantics', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var taps = 0;
    Widget form(bool open) => host(
      Align(
        alignment: Alignment.topLeft,
        child: Collapsible(
          open: open,
          child: TextButton(
            focusNode: focus,
            onPressed: () => taps++,
            child: const Text('Send'),
          ),
        ),
      ),
    );
    await tester.pumpWidget(form(true));
    focus.requestFocus();
    await tester.pump();
    expect(focus.hasFocus, isTrue);

    await tester.pumpWidget(form(false));
    await tester.pump();
    expect(find.text('Send'), findsOneWidget, reason: 'still folding');
    await tester.tap(find.text('Send'), warnIfMissed: false);
    expect(taps, 0);
    expect(focus.hasFocus, isFalse);
    expect(find.semantics.byLabel('Send'), findsNothing);

    await tester.pumpAndSettle();
    expect(find.text('Send'), findsNothing);
    handle.dispose();
  });

  testWidgets('under reduced motion every change lands at once', (
    tester,
  ) async {
    Widget all(String state) => host(
      Column(
        children: [
          Collapsible(open: state == 'old', child: Text('$state region')),
          StateSwitcher(child: Text('$state state', key: ValueKey(state))),
          SizedBox(
            height: 100,
            child: PageSwitcher(
              forward: true,
              child: Text('$state page', key: ValueKey(state)),
            ),
          ),
        ],
      ),
      reduceMotion: true,
    );
    await tester.pumpWidget(all('old'));
    expect(find.textContaining('old'), findsNWidgets(3));

    await tester.pumpWidget(all('new'));
    await tester.pump();
    expect(find.textContaining('old'), findsNothing);
    expect(find.text('new state'), findsOneWidget);
    expect(find.text('new page'), findsOneWidget);
    expect(find.text('new region'), findsNothing);
  });

  testWidgets('a page guarding its work stops an Android back swipe', (
    tester,
  ) async {
    Future<void> backGesture(String method, [Object? arguments]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
    final attempts = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Builder(
          builder:
              (context) => TextButton(
                onPressed:
                    () => Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder:
                            (_) => PopScope(
                              canPop: false,
                              onPopInvokedWithResult:
                                  (didPop, _) => attempts.add(didPop),
                              child: const Scaffold(body: Text('Unsaved')),
                            ),
                      ),
                    ),
                child: const Text('Edit'),
              ),
        ),
      ),
    );
    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    await backGesture('startBackGesture', {
      'touchOffset': [5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await tester.pump();
    await backGesture('commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('Unsaved'), findsOneWidget);
    expect(attempts, [false]);
  });

  test('every dialog and sheet in lib/ opens through the app wrappers', () {
    final direct = RegExp(
      r'\b(showDialog|showModalBottomSheet|showGeneralDialog|'
      r'showAdaptiveDialog|showCupertinoDialog|showCupertinoModalPopup)\s*[<(]',
    );
    final offenders = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final path = file.path.replaceAll(r'\', '/');
      if (path.endsWith('motion/app_modals.dart')) continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        if (direct.hasMatch(lines[i])) offenders.add('$path:${i + 1}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason: 'Use showAppDialog / showAppSheet, so every modal moves alike.',
    );
  });
}
