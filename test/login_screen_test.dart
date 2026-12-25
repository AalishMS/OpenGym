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

  testWidgets('mode switch updates heading and primary action', (tester) async {
    await tester.pumpWidget(loginHost());
    expect(find.text('Sign in'), findsWidgets);
    expect(find.widgetWithText(ElevatedButton, 'Sign in'), findsOneWidget);
    await tester.tap(find.text('No account? Create one'));
    await tester.pump();
    expect(find.text('Create account'), findsWidgets);
    expect(
      find.widgetWithText(ElevatedButton, 'Create account'),
      findsOneWidget,
    );
  });

  testWidgets('credentials expose autofill and suitable input types', (
    tester,
  ) async {
    await tester.pumpWidget(loginHost());
    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields, hasLength(2));
    expect(fields[0].autofillHints, contains(AutofillHints.email));
    expect(fields[0].keyboardType, TextInputType.emailAddress);
    expect(fields[1].autofillHints, contains(AutofillHints.password));
    expect(fields[1].keyboardType, TextInputType.visiblePassword);
    await tester.tap(find.text('No account? Create one'));
    await tester.pump();
    expect(
      tester.widgetList<TextField>(find.byType(TextField)).last.autofillHints,
      contains(AutofillHints.newPassword),
    );
  });

  testWidgets('password visibility can be toggled', (tester) async {
    await tester.pumpWidget(loginHost());
    TextField password() =>
        tester.widgetList<TextField>(find.byType(TextField)).last;
    expect(password().obscureText, isTrue);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pump();
    expect(password().obscureText, isFalse);
    expect(find.byTooltip('Hide password'), findsOneWidget);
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
    final semantics = tester.ensureSemantics();
    final loadingSemantics = tester.getSemantics(
      find.bySemanticsLabel('Signing in'),
    );
    expect(
      loadingSemantics,
      matchesSemantics(
        label: 'Signing in',
        value: 'In progress',
        isLiveRegion: true,
        isButton: true,
        isFocusable: true,
        hasFocusAction: true,
        hasEnabledState: true,
        isEnabled: false,
      ),
    );
    semantics.dispose();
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

  testWidgets('loading spinner uses the button foreground', (tester) async {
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

    final spinner = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(
      spinner.color,
      onAccentColor(tester.element(find.byType(LoginScreen))),
    );

    pendingAuth!.complete(http.Response('{}', 400));
    await tester.pump();
  });

  testWidgets('mode switch and password visibility targets are at least 48', (
    tester,
  ) async {
    await tester.pumpWidget(loginHost());
    for (final finder in [
      find.widgetWithText(TextButton, 'No account? Create one'),
      find.byTooltip('Show password'),
    ]) {
      final size = tester.getSize(finder);
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('Continue without account is a full button under the primary '
      'one, with its note, and the text links are centred', (tester) async {
    var continued = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(430, 956)),
          child: LoginScreen(onContinueWithoutAccount: () async => continued++),
        ),
      ),
    );
    final primary = find.widgetWithText(ElevatedButton, 'Sign in');
    final secondary = find.widgetWithText(
      OutlinedButton,
      'Continue without account',
    );
    expect(secondary, findsOneWidget);
    expect(find.text(kContinueWithoutAccountNote), findsOneWidget);
    // Full width, straight under the primary button.
    expect(tester.getSize(secondary).width, tester.getSize(primary).width);
    expect(tester.getSize(secondary).height, greaterThanOrEqualTo(48));
    final primaryRect = tester.getRect(primary);
    final secondaryRect = tester.getRect(secondary);
    expect(secondaryRect.top, greaterThan(primaryRect.bottom));
    expect(secondaryRect.top - primaryRect.bottom, lessThanOrEqualTo(16));
    // The note sits under it, and the text links under that.
    final noteRect = tester.getRect(find.text(kContinueWithoutAccountNote));
    final forgot = tester.getRect(find.text('Forgot password?'));
    final modeSwitch = tester.getRect(find.text('No account? Create one'));
    expect(noteRect.top, greaterThan(secondaryRect.bottom));
    expect(forgot.top, greaterThan(noteRect.bottom));
    expect(modeSwitch.top, greaterThan(forgot.bottom));
    // One alignment for every text link: centred under the buttons.
    for (final rect in [noteRect, forgot, modeSwitch]) {
      expect(rect.center.dx, moreOrLessEquals(primaryRect.center.dx));
    }

    await tester.tap(secondary);
    await tester.pump();
    expect(continued, 1);

    // It stays in Create account and folds away for the reset modes.
    await tester.tap(find.text('No account? Create one'));
    await tester.pumpAndSettle();
    expect(secondary, findsOneWidget);
    await tester.tap(find.text('Have an account? Sign in'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();
    expect(secondary, findsNothing);
    expect(find.text(kContinueWithoutAccountNote), findsNothing);
  });
}
