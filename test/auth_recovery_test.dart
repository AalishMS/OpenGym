import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/auth/auth_gate.dart';
import 'package:gymapp/screens/login_screen.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/floating_notice.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

void main() {
  final harness = HiveTestHarness();
  final requests = <http.Request>[];
  Completer<http.Response>? pending;
  final user = {
    'id': 'user-1',
    'aud': 'authenticated',
    'role': 'authenticated',
    'email': 'person@example.com',
    'created_at': '2026-01-01T00:00:00Z',
    'app_metadata': <String, dynamic>{},
    'user_metadata': <String, dynamic>{},
  };

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        if (pending != null) return pending!.future;
        if (request.url.path.endsWith('/user')) {
          return http.Response(jsonEncode(user), 200);
        }
        if (request.url.path.startsWith('/rest/')) {
          return http.Response('[]', 200);
        }
        return http.Response('{}', 200);
      }),
    );
    await harness.open(includeSplits: true);
  });
  setUp(() {
    requests.clear();
    pending = null;
    user['id'] = 'user-1';
    SupabaseService.passwordRecoveryPending = false;
  });
  tearDown(() async {
    pending = null;
    await SupabaseService.signOut();
  });
  tearDownAll(() async {
    await Supabase.instance.dispose();
    await harness.close();
  });

  Widget host(Widget child) => MaterialApp(
    theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
    home: child,
  );

  Widget gateHost() {
    var navigatorKey = GlobalKey<NavigatorState>();
    return StatefulBuilder(
      builder:
          (context, setHostState) => MaterialApp(
            navigatorKey: navigatorKey,
            theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
            builder:
                (context, navigator) => AuthGate(
                  child: navigator!,
                  onAccountChanged:
                      (_) => setHostState(
                        () => navigatorKey = GlobalKey<NavigatorState>(),
                      ),
                ),
            home: const Scaffold(body: Text('Signed-in home')),
          ),
    );
  }

  /// Follows an email link of [type]: `signup` signs in, `recovery` resets the
  /// password.
  Future<void> openLink(String type) => SupabaseService.auth.getSessionFromUrl(
    Uri.parse(
      'io.opengym.app://callback/#access_token=test-token'
      '&refresh_token=refresh-token&expires_in=3600&token_type=bearer'
      '&type=$type',
    ),
  );

  Future<void> openRecovery(WidgetTester tester) async {
    await tester.pumpWidget(host(const LoginScreen()));
    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'reset request validates email, sends redirect, and announces result',
    (tester) async {
      final semantics = tester.ensureSemantics();
      await openRecovery(tester);
      expect(find.widgetWithText(TextField, 'Password'), findsNothing);
      await tester.tap(find.text('Send reset email'));
      await tester.pump();
      expect(find.text('Enter your email.'), findsOneWidget);
      expect(requests, isEmpty);
      await tester.enterText(find.byType(TextField), ' person@example.com ');
      await tester.runAsync(() => tester.tap(find.text('Send reset email')));
      final result = find.textContaining('If an account uses this email');
      await pumpUntil(tester, () => result.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      final request = requests.single;
      expect(request.url.path, '/auth/v1/recover');
      expect(jsonDecode(request.body)['email'], 'person@example.com');
      expect(
        request.url.queryParameters['redirect_to'],
        SupabaseService.recoveryAppUrl,
      );
      expect(
        tester
            .getSemantics(result)
            .getSemanticsData()
            .flagsCollection
            .isLiveRegion,
        isTrue,
      );
      semantics.dispose();
    },
  );

  testWidgets(
    'reset email busy state guards duplicate requests and exposes errors',
    (tester) async {
      await openRecovery(tester);
      await tester.enterText(find.byType(TextField), 'person@example.com');
      pending = Completer<http.Response>();
      await tester.runAsync(() => tester.tap(find.text('Send reset email')));
      await pumpUntil(tester, () => requests.isNotEmpty);
      await tester.pump();
      expect(find.bySemanticsLabel('Sending reset email'), findsOneWidget);
      expect(
        tester.widget<ElevatedButton>(find.byType(ElevatedButton)).onPressed,
        isNull,
      );
      expect(tester.widget<TextField>(find.byType(TextField)).enabled, isFalse);
      pending!.complete(
        http.Response(jsonEncode({'msg': 'Try again later'}), 429),
      );
      await pumpUntil(
        tester,
        () => find.text('Try again later').evaluate().isNotEmpty,
      );
      expect(requests, hasLength(1));
    },
  );

  testWidgets(
    'new password validates confirmation then reports success before continuing',
    (tester) async {
      var continued = false;
      // Recovery session from an incoming link; no real account or email needed.
      await openLink('recovery');
      await tester.pumpWidget(
        host(
          LoginScreen(
            passwordRecovery: true,
            onPasswordRecovered: () => continued = true,
          ),
        ),
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'New password'),
        'new-password',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Confirm password'),
        'different',
      );
      await tester.tap(find.text('Save password'));
      await tester.pump();
      expect(find.text('Passwords do not match.'), findsOneWidget);
      expect(
        tester
            .widget<TextField>(
              find.widgetWithText(TextField, 'Confirm password'),
            )
            .focusNode!
            .hasFocus,
        isTrue,
      );
      expect(requests.where((r) => r.method == 'PUT'), isEmpty);
      await tester.enterText(
        find.widgetWithText(TextField, 'Confirm password'),
        'new-password',
      );
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('Password updated.'), findsOneWidget);
      expect(continued, isFalse);
      final update = requests.singleWhere((r) => r.method == 'PUT');
      expect(jsonDecode(update.body)['password'], 'new-password');
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(continued, isTrue);
    },
  );

  testWidgets(
    'AuthGate catches a replayed recovery and keeps it through user updates',
    (tester) async {
      await openLink('recovery');
      await tester.pumpWidget(gateHost());
      await tester.pump();
      expect(find.text('Choose a new password'), findsOneWidget);
      await SupabaseService.updatePassword('another-password');
      await tester.pump();
      expect(find.text('Choose a new password'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('a stale recovery form cannot update a changed account', (
    tester,
  ) async {
    await openLink('recovery');
    await tester.pumpWidget(host(const LoginScreen(passwordRecovery: true)));
    await tester.enterText(
      find.widgetWithText(TextField, 'New password'),
      'first-password',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm password'),
      'first-password',
    );
    user['id'] = 'user-2';
    await openLink('recovery');
    await tester.tap(find.text('Save password'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Your account changed'), findsOneWidget);
    expect(requests.where((request) => request.method == 'PUT'), isEmpty);
  });

  testWidgets('recovery appears above a pushed route and restores its draft', (
    tester,
  ) async {
    await openLink('signup');
    await tester.pumpWidget(gateHost());
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(
        builder:
            (_) => const Scaffold(
              body: TextField(
                decoration: InputDecoration(labelText: 'Workout draft'),
              ),
            ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Unsaved notes');
    await openLink('recovery');
    await tester.pumpAndSettle();
    expect(find.text('Choose a new password'), findsOneWidget);
    expect(find.text('Workout draft'), findsNothing);
    await tester.enterText(
      find.widgetWithText(TextField, 'New password'),
      'new-password',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Confirm password'),
      'new-password',
    );
    await tester.tap(find.text('Save password'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Workout draft'), findsOneWidget);
    expect(find.text('Unsaved notes'), findsOneWidget);
    expect(
      identical(
        tester.state<NavigatorState>(find.byType(Navigator)),
        navigator,
      ),
      isTrue,
    );
  });

  testWidgets(
    'another account recovery replaces the previous account navigator',
    (tester) async {
      await openLink('signup');
      await tester.pumpWidget(gateHost());
      await tester.pumpAndSettle();
      final firstNavigator = tester.state<NavigatorState>(
        find.byType(Navigator),
      );
      firstNavigator.push(
        MaterialPageRoute<void>(
          builder:
              (_) => const Scaffold(
                body: TextField(
                  decoration: InputDecoration(labelText: 'Account A draft'),
                ),
              ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Account A unsaved notes');
      user['id'] = 'user-2';
      await openLink('recovery');
      await tester.pumpAndSettle();
      expect(find.text('Choose a new password'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'New password'),
        'second-password',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Confirm password'),
        'second-password',
      );
      await tester.tap(find.text('Save password'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Signed-in home'), findsOneWidget);
      expect(
        find.text('Account A unsaved notes', skipOffstage: false),
        findsNothing,
      );
      expect(
        identical(
          tester.state<NavigatorState>(find.byType(Navigator)),
          firstNavigator,
        ),
        isFalse,
      );
    },
  );

  testWidgets('link failure banner preserves a pushed route and its draft', (
    tester,
  ) async {
    await openLink('signup');
    await tester.pumpWidget(gateHost());
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(
        builder:
            (_) => const Scaffold(
              body: TextField(
                decoration: InputDecoration(labelText: 'Workout draft'),
              ),
            ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Unsaved notes');
    // ignore: invalid_use_of_internal_member
    SupabaseService.auth.notifyException(
      const AuthException('Expired link'),
      StackTrace.current,
    );
    await tester.pumpAndSettle();
    expect(find.byType(FloatingNotice), findsOneWidget);
    expect(find.text('Unsaved notes'), findsOneWidget);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingNotice), findsNothing);
    expect(find.text('Unsaved notes'), findsOneWidget);
    expect(
      identical(
        tester.state<NavigatorState>(find.byType(Navigator)),
        navigator,
      ),
      isTrue,
    );
  });

  testWidgets('an offline token refresh reports offline, not a bad link', (
    tester,
  ) async {
    await openLink('signup');
    await tester.pumpWidget(gateHost());
    await tester.pumpAndSettle();
    // What the SDK emits when a background token refresh has no network.
    // ignore: invalid_use_of_internal_member
    SupabaseService.auth.notifyException(
      AuthRetryableFetchException(
        message:
            "ClientException with SocketException: Failed host lookup: 'example.supabase.co'",
      ),
      StackTrace.current,
    );
    await tester.pumpAndSettle();
    expect(find.byType(FloatingNotice), findsOneWidget);
    expect(find.textContaining("You're offline"), findsOneWidget);
    expect(
      find.textContaining('Could not verify the sign-in or reset link'),
      findsNothing,
    );
    expect(find.text('Signed-in home'), findsOneWidget);
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
