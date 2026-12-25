import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/auth/add_local_data_screen.dart';
import 'package:gymapp/auth/auth_gate.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/login_screen.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/local_only_mode.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const _me = '00000000-0000-4000-8000-0000000000a1';
const _planId = '00000000-0000-4000-8000-0000000000d1';

/// The app's real Supabase options, a real gate and the links Android hands
/// the app, over a fake server.
void main() {
  final storage = HiveTestHarness();
  final requests = <http.Request>[];
  MockStreamHandlerEventSink? links;

  // The request made from this device that the next one-time code answers.
  var challengeOnServer = false;

  http.Response json(Object body, http.Request request) => http.Response(
    jsonEncode(body),
    200,
    request: request,
    headers: {'content-type': 'application/json'},
  );

  Map<String, dynamic> user() => {
    'id': _me,
    'aud': 'authenticated',
    'role': 'authenticated',
    'email': 'me@example.com',
    'created_at': '2026-01-01T00:00:00Z',
    'app_metadata': <String, dynamic>{},
    'user_metadata': <String, dynamic>{},
  };

  Map<String, dynamic> sessionJson() => {
    'access_token': 'token-$_me',
    'token_type': 'bearer',
    'expires_in': 3600,
    'refresh_token': 'refresh-$_me',
    'user': user(),
  };

  final server = MockClient((request) async {
    requests.add(request);
    final path = request.url.path;
    if (path.startsWith('/rest/')) return json(const [], request);
    if (path.endsWith('/user')) return json(user(), request);
    if (path.endsWith('/recover') || path.endsWith('/signup')) {
      final body = jsonDecode(request.body) as Map;
      challengeOnServer = body['code_challenge'] != null;
      return json(path.endsWith('/recover') ? const {} : user(), request);
    }
    if (path.endsWith('/token')) {
      if (request.url.queryParameters['grant_type'] == 'pkce') {
        final body = jsonDecode(request.body) as Map;
        if (!challengeOnServer || body['auth_code'] != 'one-time-code') {
          return http.Response(jsonEncode({'msg': 'invalid code'}), 400);
        }
      }
      return json(sessionJson(), request);
    }
    return json(const {}, request);
  });

  Future<void> startSdk() => SupabaseService.init(httpClient: server);

  setUpAll(loadTestFonts);

  setUp(() async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      const EventChannel('com.llfbandit.app_links/events'),
      MockStreamHandler.inline(
        onListen: (_, sink) {
          links = sink;
        },
      ),
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.aalishms.opengym/workout_timer_notification'),
      (_) async => null,
    );
    SharedPreferences.setMockInitialValues({});
    LocalOnlyMode.active.value = false;
    SupabaseService.passwordRecoveryPending = false;
    requests.clear();
    challengeOnServer = false;
    await startSdk();
    await storage.open(includeSplits: true);
  });
  tearDown(() async {
    if (SupabaseService.currentUserId != null) await SupabaseService.signOut();
    await Supabase.instance.dispose();
    await storage.close();
  });

  /// Closes storage even when the test fails, so the next one can open it.
  void linkTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, storage.close);
        }
      });

  Widget appHost() {
    var navigatorKey = GlobalKey<NavigatorState>();
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => SplitProvider()),
        ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
        ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider<UpdateProvider>(create: (_) => _QuietUpdates()),
      ],
      child: MediaQuery(
        data: const MediaQueryData(size: Size(390, 800)),
        child: StatefulBuilder(
          builder:
              (context, setHostState) => MaterialApp(
                navigatorKey: navigatorKey,
                theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
                builder:
                    (context, navigator) => AuthGate(
                      onAccountChanged:
                          (_) => setHostState(
                            () => navigatorKey = GlobalKey<NavigatorState>(),
                          ),
                      child: navigator!,
                    ),
                home: const AuthenticatedHome(),
              ),
        ),
      ),
    );
  }

  /// Lets real storage and channel work finish between frames.
  Future<void> settle(WidgetTester tester, {int rounds = 30}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 20 && !done(); i++) {
      await settle(tester, rounds: 10);
    }
    expect(done(), isTrue);
  }

  bool shows(Finder finder) => finder.evaluate().isNotEmpty;
  bool showsApp() => shows(find.byType(AppShell));
  Iterable<http.Request> uploads() => requests.where(
    (r) => r.url.path.startsWith('/rest/') && r.method != 'GET',
  );

  /// Local-only use with a plan made on this device.
  Future<void> prepareLocalPlan(WidgetTester tester) =>
      tester.runAsync(() async {
        await LocalOnlyMode.start();
        await AdoptLocalData.prepareLocal();
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: _planId,
            name: 'Legs',
            exercises: [],
            splitId: HiveService.getSplits().single.id,
            updatedAt: DateTime.utc(2026, 3, 1),
            dirty: true,
          ),
        );
        await TrainingBlockMigration().normalize(ownerId: null);
      });

  Future<void> signIn(WidgetTester tester) => tester.runAsync(
    () => SupabaseService.signIn('me@example.com', 'password123'),
  );

  /// The app closed and opened again, keeping what it had stored.
  Future<void> restartSdk(WidgetTester tester) => tester.runAsync(() async {
    await Supabase.instance.dispose();
    await startSdk();
  });

  group('a password reset', () {
    const link = 'io.opengym.app://reset-password/?code=one-time-code';

    linkTest('opens the new-password screen in the open app', (tester) async {
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, () => shows(find.byType(LoginScreen)));
      await tester.runAsync(
        () => SupabaseService.requestPasswordReset('me@example.com'),
      );
      links!.success(link);
      await pumpUntil(tester, () => shows(find.text('Choose a new password')));
      expect(SupabaseService.currentUserId, _me);
    });

    linkTest('opens the new-password screen when the link starts the app', (
      tester,
    ) async {
      await tester.runAsync(
        () => SupabaseService.requestPasswordReset('me@example.com'),
      );
      await restartSdk(tester);
      // The platform hands over the link that started the app as soon as the
      // SDK listens, before the first frame.
      links!.success(link);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.runAsync(AdoptLocalData.prepareAtStartup);
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, () => shows(find.text('Choose a new password')));
    });

    linkTest('says so when its link has expired', (tester) async {
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, () => shows(find.byType(LoginScreen)));
      links!.success(
        'io.opengym.app://reset-password/?error=access_denied&error_code=otp_expired&error_description=Email+link+is+invalid+or+has+expired',
      );
      await pumpUntil(
        tester,
        () => shows(find.textContaining('Request a new link')),
      );
      expect(SupabaseService.currentUserId, isNull);
    });
  });

  group('confirming the email of a new account', () {
    for (final closed in [false, true]) {
      linkTest('signs in when the app was ${closed ? 'closed' : 'open'}', (
        tester,
      ) async {
        await tester.runAsync(
          () => SupabaseService.signUp('me@example.com', 'password123'),
        );
        expect(SupabaseService.currentUserId, isNull);
        if (closed) await restartSdk(tester);
        if (!closed) {
          await tester.pumpWidget(appHost());
          await pumpUntil(tester, () => shows(find.byType(LoginScreen)));
        }
        links!.success('io.opengym.app://callback/?code=one-time-code');
        if (closed) await tester.pumpWidget(appHost());
        await pumpUntil(tester, showsApp);
        expect(SupabaseService.currentUserId, _me);
      });
    }
  });

  group('signing in on a device used without an account', () {
    linkTest('names the account and adds nothing until told to', (
      tester,
    ) async {
      await prepareLocalPlan(tester);
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, showsApp);

      await signIn(tester);
      await pumpUntil(tester, () => shows(find.byType(AddLocalDataScreen)));
      await settle(tester);
      expect(find.text('me@example.com'), findsOneWidget);
      expect(find.textContaining('The 1 plan on this device'), findsOneWidget);
      expect(HiveService.getPlanById(_planId)!.userId, isNull);
      expect(LocalOnlyMode.active.value, isTrue);
      expect(uploads(), isEmpty);

      await tester.tap(find.text('Add to account'));
      await pumpUntil(tester, showsApp);
      expect(HiveService.getPlanById(_planId)!.userId, _me);
      expect(LocalOnlyMode.active.value, isFalse);
    });

    linkTest('cancelling goes back to it with everything in place', (
      tester,
    ) async {
      await prepareLocalPlan(tester);
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, showsApp);
      await signIn(tester);
      await pumpUntil(tester, () => shows(find.byType(AddLocalDataScreen)));

      await tester.tap(find.text('Cancel sign-in'));
      await pumpUntil(tester, showsApp);
      expect(SupabaseService.currentUserId, isNull);
      expect(LocalOnlyMode.active.value, isTrue);
      final plan = HiveService.getPlanById(_planId)!;
      expect(plan.userId, isNull);
      expect(plan.deletedAt, isNull);
      expect(uploads(), isEmpty);
    });

    linkTest('asks again after the app was closed on the question', (
      tester,
    ) async {
      await prepareLocalPlan(tester);
      await signIn(tester);
      await tester.runAsync(AdoptLocalData.prepareAtStartup);
      expect(HiveService.getPlanById(_planId)!.userId, isNull);
      await tester.runAsync(AdoptLocalData.syncInBackground);
      expect(uploads(), isEmpty);
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, () => shows(find.byType(AddLocalDataScreen)));
    });

    linkTest('asks nothing when nothing was made on it', (tester) async {
      await tester.runAsync(() async {
        await LocalOnlyMode.start();
        await AdoptLocalData.prepareLocal();
      });
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, showsApp);
      await signIn(tester);
      await pumpUntil(
        tester,
        () => showsApp() && HiveService.getSplits().any((s) => s.userId == _me),
      );
      expect(find.byType(AddLocalDataScreen), findsNothing);
    });
  });
}

class _QuietUpdates extends UpdateProvider {
  @override
  Future<void> checkOnStartup() async {}

  @override
  Future<void> loadInstalledVersion() async {}
}
