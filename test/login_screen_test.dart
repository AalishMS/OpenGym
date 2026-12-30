import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/screens/login_screen.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/test_fonts.dart';

void main() {
  Completer<http.Response>? pendingAuth;

  setUpAll(() async {
    // The page is laid out to fit one screen in the production glyphs.
    await loadBundledFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
      httpClient: MockClient((_) {
        final pending = pendingAuth;
        if (pending != null) return pending.future;
        return Future.value(http.Response('{}', 400));
      }),
    );
  });

  setUp(() => pendingAuth = null);

  Widget loginHost() => MaterialApp(
    theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
    home: const LoginScreen(),
  );

  testWidgets('empty submission reports field errors and focuses email', (
    tester,
  ) async {
    await tester.pumpWidget(loginHost());
    await tester.tap(find.widgetWithText(ElevatedButton, 'Sign in'));
    await tester.pump();
    expect(find.text('Enter your email.'), findsOneWidget);
    expect(find.text('Enter your password.'), findsOneWidget);
    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields[0].decoration?.errorText, 'Enter your email.');
    expect(fields[1].decoration?.errorText, 'Enter your password.');
    expect(fields[0].focusNode?.hasFocus, isTrue);
  });

  testWidgets('a new password needs eight characters, an old one still works', (
    tester,
  ) async {
    pendingAuth = Completer<http.Response>();
    await tester.pumpWidget(loginHost());
    Future<void> submit(String password, String action) async {
      await tester.enterText(
        find.widgetWithText(TextField, 'Email'),
        'person@example.com',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        password,
      );
      await tester.tap(find.widgetWithText(ElevatedButton, action));
      await tester.pump();
    }

    await tester.tap(find.text('No account? Create one'));
    await tester.pumpAndSettle();
    await submit('1234567', 'Create account');
    expect(find.text('Use at least 8 characters.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.tap(find.text('Have an account? Sign in'));
    await tester.pumpAndSettle();
    await submit('123456', 'Sign in');
    expect(find.textContaining('Use at least'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pendingAuth!.complete(http.Response('{}', 400));
    await tester.pumpAndSettle();
  });

  testWidgets('Forgot password on a computer opens the web app', (
    tester,
  ) async {
    final opened = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const launcher = MethodChannel('plugins.flutter.io/url_launcher');
    messenger.setMockMethodCallHandler(launcher, (call) async {
      opened.add((call.arguments as Map)['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(launcher, null));
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(loginHost());
      await tester.tap(find.text('Forgot password?'));
      await tester.pumpAndSettle();
      expect(opened, ['https://open-gym-product-page.vercel.app/app/']);
      expect(find.textContaining('in the browser'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('loading disables submission and mode switching', (tester) async {
    pendingAuth = Completer<http.Response>();
    await tester.pumpWidget(loginHost());
    await tester.enterText(
      find.widgetWithText(TextField, 'Email'),
      'person@example.com',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'password123',
    );
    await tester.tap(find.widgetWithText(ElevatedButton, 'Sign in'));
    await tester.pump();
    expect(
      tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
      isNull,
    );
    expect(
      tester
          .widgetList<TextButton>(find.byType(TextButton))
          .every((button) => button.onPressed == null),
      isTrue,
    );
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pendingAuth!.complete(http.Response('{}', 400));
    await tester.pump();
  });

  testWidgets('signing in without a connection says the device is offline', (
    tester,
  ) async {
    pendingAuth = Completer<http.Response>();
    await tester.pumpWidget(loginHost());
    await tester.enterText(
      find.widgetWithText(TextField, 'Email'),
      'person@example.com',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Password'),
      'password123',
    );
    await tester.tap(find.widgetWithText(ElevatedButton, 'Sign in'));
    await tester.pump();
    pendingAuth!.completeError(
      http.ClientException(
        "SocketException: Failed host lookup: 'example.supabase.co'",
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.text("You're offline. Check your connection and try again."),
      findsOneWidget,
    );
    expect(find.textContaining('SocketException'), findsNothing);
  });
}
