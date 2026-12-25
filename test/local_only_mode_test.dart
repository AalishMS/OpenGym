import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/auth/auth_gate.dart';
import 'package:gymapp/auth/data_preparation_failure.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/login_screen.dart';
import 'package:gymapp/screens/settings_screen.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/local_only_mode.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_bottom_nav.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const _userId = '00000000-0000-4000-8000-0000000000c1';
const _recoveryLink =
    'io.opengym.app://reset-password/#access_token=test-token&refresh_token=refresh-token&expires_in=3600&token_type=bearer&type=recovery';
const _signInLink =
    'io.opengym.app://callback/#access_token=test-token&refresh_token=refresh-token&expires_in=3600&token_type=bearer&type=signup';

void main() {
  final storage = HiveTestHarness();
  final requests = <http.BaseRequest>[];
  // Off: every request fails as it does with no signal.
  var online = false;

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
        requests.add(request);
        if (!online) throw http.ClientException('No connection', request.url);
        final user = {
          'id': _userId,
          'aud': 'authenticated',
          'role': 'authenticated',
          'email': 'person@example.com',
          'created_at': '2026-01-01T00:00:00Z',
          'app_metadata': <String, dynamic>{},
          'user_metadata': <String, dynamic>{},
        };
        if (request.url.path.endsWith('/user')) {
          return http.Response(jsonEncode(user), 200);
        }
        if (request.url.path.endsWith('/token')) {
          return http.Response(
            jsonEncode({
              'access_token': 'test-token',
              'token_type': 'bearer',
              'expires_in': 3600,
              'refresh_token': 'refresh-token',
              'user': user,
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path.startsWith('/rest/')) {
          // An empty database: the account has nothing yet.
          return http.Response(
            '[]',
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 200);
      }),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  setUp(() async {
    // The shell restores the native workout timer as it opens.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(
            'com.aalishms.opengym/workout_timer_notification',
          ),
          (_) async => null,
        );
    SharedPreferences.setMockInitialValues({});
    LocalOnlyMode.active.value = false;
    online = false;
    requests.clear();
    await storage.open(includeSplits: true);
  });
  tearDown(() async {
    online = true;
    if (SupabaseService.currentUserId != null) {
      await SupabaseService.signOut();
    }
    await storage.close();
  });

  /// The app as `main.dart` builds it: the gate above a navigator whose
  /// home prepares the data and opens the shell.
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

  /// Pumps while letting real storage work finish, until [condition] holds.
  Future<void> pumpUntil(WidgetTester tester, bool Function() condition) async {
    for (var i = 0; i < 200 && !condition(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(condition(), isTrue);
  }

  bool showsApp() => find.byType(AppShell).evaluate().isNotEmpty;

  group('without an account', () {
    testWidgets('Continue without account opens the app with no network, '
        'and is remembered', (tester) async {
      await tester.pumpWidget(appHost());
      await pumpUntil(
        tester,
        () => find.byType(LoginScreen).evaluate().isNotEmpty,
      );
      final before = requests.length;

      await tester.tap(find.text('Continue without account'));
      await pumpUntil(tester, showsApp);
      expect(find.byType(LoginScreen), findsNothing);
      // Nothing on the way into the app needed the network.
      expect(requests.length, before);
      expect(HiveService.getSplits(), hasLength(1));
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('local_only_mode'), isTrue);
      await closeStorageWithFrames(tester, storage.close);
    });

    testWidgets('a remembered choice opens the app at the next launch, '
        'offline, without the login screen', (tester) async {
      SharedPreferences.setMockInitialValues({'local_only_mode': true});
      await LocalOnlyMode.load();
      // As main() does before the first frame.
      await tester.runAsync(AdoptLocalData.prepareLocal);

      await tester.pumpWidget(appHost());
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.bySemanticsLabel('Checking sign-in'), findsNothing);
      await pumpUntil(tester, showsApp);
      expect(find.byType(LoginScreen), findsNothing);
      expect(requests, isEmpty);
      await closeStorageWithFrames(tester, storage.close);
    });

    testWidgets('signing in later adopts what was made on this device', (
      tester,
    ) async {
      const planId = '00000000-0000-4000-8000-0000000000d1';
      await tester.runAsync(() async {
        await LocalOnlyMode.start();
        await AdoptLocalData.prepareLocal();
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: planId,
            name: 'Legs',
            exercises: [],
            splitId: HiveService.getSplits().single.id,
            updatedAt: DateTime.utc(2026, 3, 1),
            dirty: true,
          ),
        );
        await TrainingBlockMigration().normalize(ownerId: null);
      });
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, showsApp);
      expect(HiveService.getPlanById(planId)!.userId, isNull);

      online = true;
      await tester.runAsync(
        () => SupabaseService.auth.getSessionFromUrl(Uri.parse(_signInLink)),
      );
      await pumpUntil(
        tester,
        () => find.text('Add to account').evaluate().isNotEmpty,
      );
      expect(HiveService.getPlanById(planId)!.userId, isNull);
      await tester.tap(find.text('Add to account'));
      await pumpUntil(
        tester,
        () => HiveService.getPlanById(planId)?.userId == _userId,
      );
      await pumpUntil(tester, showsApp);
      final plan = HiveService.getPlanById(planId)!;
      expect(plan.dirty, isTrue);
      expect(HiveService.getSplits().single.userId, _userId);
      expect(LocalOnlyMode.active.value, isFalse);
      await closeStorageWithFrames(tester, storage.close);
    });
  });

  group('in local-only use', () {
    /// Local-only use with a plan of the device's own, open in the app.
    Future<String> openWithLocalPlan(WidgetTester tester) async {
      const planId = '00000000-0000-4000-8000-0000000000d2';
      await tester.runAsync(() async {
        await LocalOnlyMode.start();
        await AdoptLocalData.prepareLocal();
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: planId,
            name: 'Legs',
            exercises: [],
            splitId: HiveService.getSplits().single.id,
            updatedAt: DateTime.utc(2026, 3, 1),
            dirty: true,
          ),
        );
        await TrainingBlockMigration().normalize(ownerId: null);
      });
      await tester.pumpWidget(appHost());
      await pumpUntil(tester, showsApp);
      return planId;
    }

    testWidgets('a password reset link moves nothing into the account until '
        'the new password is saved, and cancelling it keeps local-only use', (
      tester,
    ) async {
      final planId = await openWithLocalPlan(tester);

      online = true;
      await tester.runAsync(
        () => SupabaseService.auth.getSessionFromUrl(Uri.parse(_recoveryLink)),
      );
      await pumpUntil(
        tester,
        () => find.text('Choose a new password').evaluate().isNotEmpty,
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      // The app isn't built under the recovery screen, so nothing adopted.
      expect(find.byType(AuthenticatedHome), findsNothing);
      expect(HiveService.getPlanById(planId)!.userId, isNull);
      expect(LocalOnlyMode.active.value, isTrue);

      await tester.tap(find.text('Cancel password reset'));
      await pumpUntil(tester, showsApp);
      expect(SupabaseService.currentUserId, isNull);
      expect(HiveService.getPlanById(planId)!.userId, isNull);
      expect(LocalOnlyMode.active.value, isTrue);
      await closeStorageWithFrames(tester, storage.close);
    });

    testWidgets('signing in from Settings returns to the app with the '
        "device's data in the account", (tester) async {
      final planId = await openWithLocalPlan(tester);
      await tester.tap(
        find.descendant(
          of: find.byType(AppBottomNav),
          matching: find.text('Settings'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.ensureVisible(find.text('Sign in or create account'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Sign in or create account'));
      await pumpUntil(
        tester,
        () => find.byType(LoginScreen).evaluate().isNotEmpty,
      );

      online = true;
      await tester.enterText(
        find.widgetWithText(TextField, 'Email'),
        'person@example.com',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'password123',
      );
      await tester.tap(find.widgetWithText(ElevatedButton, 'Sign in'));
      await pumpUntil(
        tester,
        () => find.text('Add to account').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Add to account'));
      await pumpUntil(
        tester,
        () => HiveService.getPlanById(planId)?.userId == _userId,
      );
      await pumpUntil(
        tester,
        () => showsApp() && find.byType(LoginScreen).evaluate().isEmpty,
      );
      expect(HiveService.getPlanById(planId)!.dirty, isTrue);
      expect(HiveService.getSplits().single.userId, _userId);
      expect(LocalOnlyMode.active.value, isFalse);
      await closeStorageWithFrames(tester, storage.close);
    });

    testWidgets('a failure to prepare the data offers to sign in instead', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await LocalOnlyMode.start();
        final prefs = await SharedPreferences.getInstance();
        // A replacement journal that can't be read.
        await prefs.setString('training_restore_pending_offline', '{');
      });
      await tester.pumpWidget(appHost());
      await pumpUntil(
        tester,
        () => find.byType(DataPreparationFailure).evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Sign in instead'));
      await pumpUntil(
        tester,
        () => find.byType(LoginScreen).evaluate().isNotEmpty,
      );
      expect(LocalOnlyMode.active.value, isFalse);
      await tester.runAsync(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('training_restore_pending_offline');
      });
      await closeStorageWithFrames(tester, storage.close);
    });
  });

  group('Settings', () {
    Widget settingsHost(SettingsScreen screen) => MultiProvider(
      providers: [
        ChangeNotifierProvider(
          create: (_) => SplitProvider(userIdProvider: () => null),
        ),
        ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
        ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider<UpdateProvider>(create: (_) => _QuietUpdates()),
      ],
      child: MaterialApp(
        theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
        home: MediaQuery(
          data: const MediaQueryData(size: Size(390, 2000)),
          child: screen,
        ),
      ),
    );

    testWidgets('without an account offers to sign in, on a page that says '
        'where the data goes', (tester) async {
      await tester.pumpWidget(settingsHost(const SettingsScreen()));
      await tester.pump();
      expect(find.text('Sign out'), findsNothing);
      await tester.ensureVisible(find.text('Sign in or create account'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sign in or create account'));
      await tester.pumpAndSettle();

      expect(find.byType(LoginScreen), findsOneWidget);
      expect(
        find.text(
          'You choose whether to add the plans and workouts on this device to '
          'your account.',
        ),
        findsOneWidget,
      );
      // The app is already open, so there is nothing to continue into.
      expect(find.text('Continue without account'), findsNothing);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.byType(LoginScreen), findsNothing);
      expect(find.text('Sign in or create account'), findsOneWidget);
    });
  });
}

class _QuietUpdates extends UpdateProvider {
  @override
  Future<void> checkOnStartup() async {}

  @override
  Future<void> loadInstalledVersion() async {}
}
