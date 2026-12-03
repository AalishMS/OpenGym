import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/settings_screen.dart';
import 'package:gymapp/services/account_set_aside.dart';
import 'package:gymapp/theme/app_theme.dart';

import 'support/hive_test_harness.dart';
import 'support/test_fonts.dart';

/// Settings → Sign out. What signing out does to the data on the device is
/// covered in `account_handover_test.dart`.
void main() {
  final storage = HiveTestHarness();

  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
    await storage.open(includeSplits: true);
  });
  tearDownAll(() async {
    await Supabase.instance.dispose();
    await storage.close();
  });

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

  Future<void> startSignOut(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Sign out?'), findsOneWidget);
    await tester.tap(
      find.descendant(of: find.byType(Dialog), matching: find.text('Sign out')),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('sign out asks first, then signs out once everything synced', (
    tester,
  ) async {
    var syncs = 0;
    var signOuts = 0;
    await tester.pumpWidget(
      settingsHost(
        SettingsScreen(
          onSignOut: () async => signOuts++,
          syncBeforeSignOut: () async {
            syncs++;
            return const PendingChanges();
          },
        ),
      ),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('Sign out'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    // Nothing happens before the person confirms.
    expect(syncs, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(signOuts, 0);

    await startSignOut(tester);
    expect(syncs, 1);
    expect(find.byType(Dialog), findsNothing);
    expect(signOuts, 1);
  });

  testWidgets('sign out with unsynced changes warns with what is pending, '
      'and trying again can clear it', (tester) async {
    final results = [
      const PendingChanges(workouts: 2, plans: 1, other: 3),
      const PendingChanges(workouts: 1),
      const PendingChanges(),
    ];
    var syncs = 0;
    var signOuts = 0;
    await tester.pumpWidget(
      settingsHost(
        SettingsScreen(
          onSignOut: () async => signOuts++,
          syncBeforeSignOut: () async => results[syncs++],
        ),
      ),
    );
    await tester.pump();
    await startSignOut(tester);
    expect(find.text("Some changes haven't synced"), findsOneWidget);
    expect(
      find.text("2 workouts and 1 plan haven't reached your account yet."),
      findsOneWidget,
    );
    expect(signOuts, 0);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(
      find.text("1 workout hasn't reached your account yet."),
      findsOneWidget,
    );
    expect(
      find.text('Still not synced. Check your connection and try again.'),
      findsOneWidget,
    );
    expect(signOuts, 0);

    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(syncs, 3);
    expect(signOuts, 1);
  });

  testWidgets('unsynced changes: cancel stays signed in, sign out anyway '
      'signs out', (tester) async {
    var signOuts = 0;
    await tester.pumpWidget(
      settingsHost(
        SettingsScreen(
          onSignOut: () async => signOuts++,
          syncBeforeSignOut: () async => const PendingChanges(workouts: 1),
        ),
      ),
    );
    await tester.pump();
    await startSignOut(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(signOuts, 0);

    await startSignOut(tester);
    await tester.tap(find.text('Sign out anyway'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
    expect(signOuts, 1);
  });
}

class _QuietUpdates extends UpdateProvider {
  @override
  Future<void> checkOnStartup() async {}

  @override
  Future<void> loadInstalledVersion() async {}
}
