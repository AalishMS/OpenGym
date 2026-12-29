import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/main.dart';
import 'package:gymapp/models/coach_chat.dart';
import 'package:gymapp/models/coach_profile.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/providers/coach_provider.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/screens/intro_screen.dart';
import 'package:gymapp/services/adopt_local_data.dart';
import 'package:gymapp/services/coach/coach_memory.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/local_only_mode.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const _userId = '00000000-0000-4000-8000-0000000000e1';
const _signInLink =
    'io.opengym.app://callback/#access_token=test-token&refresh_token=refresh-token&expires_in=3600&token_type=bearer&type=signup';

/// The Coach as `main.dart` sets it up, in the real app.
void main() {
  final storage = HiveTestHarness();

  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
        final body = switch (request.url.path) {
          final path when path.endsWith('/user') => jsonEncode({
            'id': _userId,
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': 'person@example.com',
            'created_at': '2026-01-01T00:00:00Z',
            'app_metadata': <String, dynamic>{},
            'user_metadata': <String, dynamic>{},
          }),
          // An empty database: the account has nothing yet.
          final path when path.startsWith('/rest/') => '[]',
          _ => '{}',
        };
        return http.Response(
          body,
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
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
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'coach_enabled': true,
      'weight_unit': 'lbs',
    });
    LocalOnlyMode.active.value = false;
    await storage.open(includeSplits: true);
  });
  tearDown(() async {
    if (SupabaseService.currentUserId != null) {
      await SupabaseService.signOut();
    }
    await storage.close();
  });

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

  /// Closes storage in the test's own zone even when [body] fails: left to
  /// `tearDown`, the close would wait for frames that never come.
  void testApp(String description, Future<void> Function(WidgetTester) body) =>
      testWidgets(description, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, storage.close);
        }
      });

  bool showsApp() => find.byType(AppShell).evaluate().isNotEmpty;

  testApp('the Coach has the stored settings from the first frame', (
    tester,
  ) async {
    // As main() does before the first frame, so nothing is announced later.
    await SettingsProvider.preload();
    await tester.pumpWidget(const MyApp(showIntro: true));

    final coach =
        tester.element(find.byType(IntroScreen)).read<CoachProvider>();
    expect(coach.weightUnit, 'lbs');
    expect(coach.enabled, isTrue);
  });

  testApp('signing in from local-only use keeps what the Coach knew', (
    tester,
  ) async {
    const planId = '00000000-0000-4000-8000-0000000000e2';
    const memory = DeviceCoachMemory();
    await tester.runAsync(() async {
      await SettingsProvider.preload();
      await LocalOnlyMode.start();
      await AdoptLocalData.prepareLocal();
      final splitId = HiveService.getSplits().single.id;
      // Work of the device's own, so its split is adopted and stays active.
      await HiveService.putPlanRaw(
        WorkoutPlan(
          id: planId,
          name: 'Legs',
          exercises: [],
          splitId: splitId,
          updatedAt: DateTime.utc(2026, 3, 1),
          dirty: true,
        ),
      );
      await TrainingBlockMigration().normalize(ownerId: null);
      await memory.saveProfile(
        CoachMemorySlots.device,
        const CoachProfile(goal: 'Get stronger', limits: 'Bad knee'),
      );
      await memory.saveChat(
        CoachMemorySlots.device,
        CoachChat(
          id: 'chat',
          splitId: splitId,
          title: 'How is my squat?',
          updatedAt: DateTime(2026, 3, 1),
          entries: const [],
        ),
      );
    });
    await tester.pumpWidget(const MyApp());
    await pumpUntil(tester, showsApp);
    CoachProvider coach() =>
        tester.element(find.byType(AppShell)).read<CoachProvider>();
    // Not awaited in runAsync: a read the app started itself finishes in the
    // test's own zone, which needs frames.
    unawaited(coach().loadMemory());
    await pumpUntil(tester, () => coach().profile.goal == 'Get stronger');

    await tester.runAsync(
      () => SupabaseService.auth.getSessionFromUrl(Uri.parse(_signInLink)),
    );
    await pumpUntil(
      tester,
      () => find.text('Add to account').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('Add to account'));
    await pumpUntil(
      tester,
      () => HiveService.getPlanById(planId)?.userId == _userId,
    );
    await pumpUntil(tester, showsApp);

    expect(coach().ownerId, _userId);
    var read = false;
    unawaited(coach().loadMemory().then((_) => read = true));
    await pumpUntil(tester, () => read);
    expect(coach().profile.goal, 'Get stronger');
    expect(coach().chats.single.title, 'How is my squat?');

    // As a remembered fact is saved.
    bool? saved;
    unawaited(
      coach()
          .saveProfile(coach().profile.remembering(['Trains at home']))
          .then((done) => saved = done),
    );
    await pumpUntil(tester, () => saved != null);
    expect(saved, isTrue);
    final kept = (await tester.runAsync(() => memory.profile(_userId)))!;
    expect(kept.goal, 'Get stronger');
    expect(kept.limits, 'Bad knee');
    expect(kept.notes, ['Trains at home']);
  });
}
