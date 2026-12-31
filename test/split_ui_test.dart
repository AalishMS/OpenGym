import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart' as gym;
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/repositories/split_repository.dart';
import 'package:gymapp/screens/history_screen.dart';
import 'package:gymapp/screens/home_screen.dart';
import 'package:gymapp/screens/stats_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_button.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/test_fonts.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    // The square test glyphs these layouts are measured against.
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open();
  });

  setUp(() async {
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  testWidgets('header menu switches the complete visible workspace', (
    tester,
  ) async {
    final harness = (await tester.runAsync(_createHarness))!;
    addTearDown(harness.dispose);
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(harness.host(const HomeScreen()));
    expect(find.text('PPL'), findsOneWidget);
    // Up next and the plan row both name the active split's plan.
    expect(find.text('PPL Plan'), findsWidgets);
    expect(find.text('UL Plan'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('split-menu')), findsOneWidget);
    final selectedSplit = tester.widget<Semantics>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics && widget.properties.label == 'PPL split',
      ),
    );
    expect(selectedSplit.properties.button, isTrue);
    expect(selectedSplit.properties.selected, isTrue);

    await tester.tap(find.text('UL'));
    await tester.pumpAndSettle();
    expect(find.text('UL'), findsOneWidget);
    expect(find.text('PPL Plan'), findsNothing);
    expect(find.text('UL Plan'), findsWidgets);
    expect(harness.sessions.sessions.single.splitId, 'ul');
    semantics.dispose();
  });

  testWidgets('history and stats follow the selected split', (tester) async {
    final harness = (await tester.runAsync(_createHarness))!;
    addTearDown(harness.dispose);
    await harness.splits.setActiveSplit('ul');

    await tester.pumpWidget(harness.host(const HistoryScreen()));
    await tester.pumpAndSettle();
    expect(find.text('UL Plan'), findsOneWidget);
    expect(find.text('PPL Plan'), findsNothing);
    // Searching finds only this split's exercises.
    final search = find.byKey(const ValueKey('history-search-field'));
    await tester.enterText(search, 'UL Only');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('history-matched-exercises')))
          .data,
      'UL Only',
    );
    await tester.enterText(search, 'PPL Only');
    await tester.pumpAndSettle();
    expect(find.text('No matching workouts'), findsOneWidget);

    await tester.pumpWidget(harness.host(const StatsScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('statistics-tab-Strength')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('UL Only'), findsWidgets);
    expect(find.text('PPL Only'), findsNothing);
  });

  testWidgets(
    'the preset browser filters by goal and shows a preset\'s workouts',
    (tester) async {
      final harness = (await tester.runAsync(_createHarness))!;
      addTearDown(harness.dispose);

      await tester.pumpWidget(harness.host(const HomeScreen()));
      await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
      await tester.pumpAndSettle();

      expect(find.text('Browse presets'), findsOneWidget);
      await tester.tap(find.text('Browse presets'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('preset-catalog')), findsOneWidget);
      expect(find.text('Workout presets'), findsOneWidget);
      expect(find.text('Full-body hypertrophy'), findsOneWidget);
      expect(find.text('Full-body strength'), findsNothing);

      await tester.tap(find.text('Strength'));
      await tester.pumpAndSettle();
      expect(find.text('Full-body strength'), findsOneWidget);
      expect(find.text('Full-body hypertrophy'), findsNothing);

      await tester.tap(find.text('Hypertrophy'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Full-body hypertrophy'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('preset-details-HYP-FB-3')),
        findsOneWidget,
      );
      await tester.scrollUntilVisible(
        find.text('Full body A'),
        200,
        scrollable:
            find
                .descendant(
                  of: find.byKey(const ValueKey('preset-details-HYP-FB-3')),
                  matching: find.byType(Scrollable),
                )
                .first,
      );
      expect(find.text('Full body A'), findsOneWidget);
      // Days start folded.
      expect(find.text('3 × 6–10'), findsNothing);
      expect(
        find.byKey(const ValueKey('install-preset-action')),
        findsOneWidget,
      );

      await tester.tap(find.text('Full body A'));
      await tester.pumpAndSettle();
      expect(find.text('3 × 6–10'), findsOneWidget);
      expect(find.text('Rest 3 min · 2 reps in reserve'), findsOneWidget);
      expect(find.textContaining('Or swap for Front Squat'), findsOneWidget);

      await tester.tap(find.byTooltip('Back to workout presets'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('preset-catalog')), findsOneWidget);
    },
  );

  testWidgets(
    'system Back steps from a preset to the catalog, then closes it',
    (tester) async {
      final harness = (await tester.runAsync(_createHarness))!;
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.host(const HomeScreen()));
      await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Browse presets'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Strength'));
      await tester.pumpAndSettle();
      final catalog = find.byKey(const ValueKey('preset-catalog'));
      await tester.tap(find.text('Full-body strength'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(catalog, findsOneWidget);
      expect(find.text('Full-body strength'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Workout presets'), findsNothing);
    },
  );

  testWidgets('new split dialog validates names and selects the result', (
    tester,
  ) async {
    final harness = (await tester.runAsync(_createHarness))!;
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.host(const HomeScreen()));

    await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New split'));
    await tester.pumpAndSettle();
    expect(find.text('New split'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('split-name-field')),
      'ppl',
    );
    await tester.tap(find.text('Create'));
    await tester.pump();
    expect(find.text('A split with that name already exists.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('split-name-field')),
      ' Full Body ',
    );
    await tester.tap(find.text('Create'));
    await tester.pumpAndSettle();
    expect(harness.splits.activeSplit?.name, 'Full Body');
    expect(find.text('Full Body'), findsOneWidget);
    expect(harness.plans.plans, isEmpty);
  });

  testWidgets('five-split limit disables creation with an explanation', (
    tester,
  ) async {
    final harness =
        (await tester.runAsync(
          () => _createHarness(
            splitNames: const ['PPL', 'UL', 'Full Body', 'Power', 'Travel'],
          ),
        ))!;
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.host(const HomeScreen()));
    await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
    await tester.pumpAndSettle();

    expect(find.text('Limit reached'), findsOneWidget);
    final action = tester.widget<InkWell>(
      find.descendant(
        of: find.byKey(const ValueKey('new-split-action')),
        matching: find.byType(InkWell),
      ),
    );
    expect(action.onTap, isNull);
  });

  testWidgets('manage supports rename and guarded active deletion', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final harness = (await tester.runAsync(_createHarness))!;
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.host(const HomeScreen()));

    await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage splits'));
    await tester.pumpAndSettle();
    expect(find.text('Manage splits'), findsOneWidget);

    await tester.tap(find.byTooltip('Rename PPL'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('split-name-field')),
      'Push Pull Legs',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Push Pull Legs'), findsNWidgets(2));

    await tester.tap(find.byTooltip('Delete Push Pull Legs'));
    await tester.pumpAndSettle();
    expect(find.text('Delete split?'), findsOneWidget);
    expect(find.textContaining('1 plan and 1 workout'), findsOneWidget);
    expect(
      tester
          .widget<AppButton>(find.widgetWithText(AppButton, 'Delete'))
          .onPressed,
      isNull,
    );

    await tester.tap(find.text('UL').last);
    await tester.pump();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(harness.splits.splits.map((split) => split.name), ['UL']);
    expect(harness.splits.activeSplitId, 'ul');
    expect(harness.plans.plans.single.name, 'UL Plan');
    expect(harness.sessions.sessions.single.planName, 'UL Plan');
    semantics.dispose();
  });

  testWidgets('system Back closes the open menu and keeps the app open', (
    tester,
  ) async {
    final harness = (await tester.runAsync(_createHarness))!;
    addTearDown(harness.dispose);
    var exitRequests = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') exitRequests++;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(harness.host(const HomeScreen()));

    await tester.tap(find.byKey(const ValueKey('split-switcher-button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('split-menu')), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('split-menu')), findsNothing);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(exitRequests, 0);

    // With the menu closed, Back is the app's again.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(exitRequests, 1);
  });
}

Future<_Harness> _createHarness({
  List<String> splitNames = const ['PPL', 'UL'],
}) async {
  final now = DateTime(2026);
  final splitValues = [
    for (var index = 0; index < splitNames.length; index++)
      gym.Split(
        id: index == 0 ? 'ppl' : (index == 1 ? 'ul' : 'split-$index'),
        name: splitNames[index],
        userId: 'user-1',
        createdAt: now.add(Duration(minutes: index)),
      ),
  ];
  final repository = _FakeSplitRepository(splitValues, splitValues.first.id);

  if (splitValues.length >= 2) {
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: 'ppl-plan',
        splitId: splitValues[0].id,
        name: 'PPL Plan',
        exercises: [],
      ),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: 'ul-plan',
        splitId: splitValues[1].id,
        name: 'UL Plan',
        exercises: [],
      ),
    );
    await HiveService.putSessionRaw(
      _session('ppl-session', splitValues[0].id, 'PPL Plan', 'PPL Only'),
    );
    await HiveService.putSessionRaw(
      _session('ul-session', splitValues[1].id, 'UL Plan', 'UL Only'),
    );
  }
  final splits = SplitProvider(
    repository: repository,
    userIdProvider: () => 'user-1',
  );
  final plans = WorkoutPlanProvider(splits);
  final sessions = WorkoutSessionProvider(splits);
  return _Harness(splits, plans, sessions);
}

WorkoutSession _session(
  String id,
  String splitId,
  String planName,
  String exerciseName,
) => WorkoutSession(
  id: id,
  splitId: splitId,
  // Recent, so Stats lists the lift under its default four-week range. A
  // lift's first workout sets no record, so the records list can't show it.
  date: DateTime.now().subtract(const Duration(days: 1)),
  planName: planName,
  exercises: [
    Exercise(name: exerciseName, sets: [Set(reps: 5, weight: 50)]),
  ],
);

const _screen = Size(390, 800);

class _Harness {
  final SplitProvider splits;
  final WorkoutPlanProvider plans;
  final WorkoutSessionProvider sessions;

  const _Harness(this.splits, this.plans, this.sessions);

  Widget host(Widget child) => MultiProvider(
    providers: [
      ChangeNotifierProvider<SplitProvider>.value(value: splits),
      ChangeNotifierProvider<WorkoutPlanProvider>.value(value: plans),
      ChangeNotifierProvider<WorkoutSessionProvider>.value(value: sessions),
      ChangeNotifierProvider<SettingsProvider>(
        create: (_) => SettingsProvider(),
      ),
    ],
    child: MaterialApp(
      key: UniqueKey(),
      theme: buildTheme(const Color(0xFF00A8FF), Brightness.dark),
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox.fromSize(
          size: _screen,
          child: MediaQuery(
            data: const MediaQueryData(size: _screen),
            child: child,
          ),
        ),
      ),
    ),
  );

  void dispose() {
    sessions.dispose();
    plans.dispose();
    splits.dispose();
  }
}

class _FakeSplitRepository extends SplitRepository {
  final List<gym.Split> values;
  SplitPreference preference;

  _FakeSplitRepository(this.values, String activeSplitId)
    : preference = SplitPreference(
        userId: 'user-1',
        activeSplitId: activeSplitId,
      );

  @override
  List<gym.Split> getSplits() => List.of(values);

  @override
  SplitPreference? getPreference(String? userId) => preference;

  @override
  Future<void> upsertSplit(gym.Split split) async {
    final index = values.indexWhere((value) => value.id == split.id);
    if (index < 0) {
      values.add(split);
    } else {
      values[index] = split;
    }
  }

  @override
  Future<void> setActive(String? userId, String splitId) async {
    preference = SplitPreference(
      userId: userId ?? kLocalPreferenceKey,
      activeSplitId: splitId,
    );
  }

  @override
  Future<void> deleteSplit({
    required String? userId,
    required String splitId,
    required String replacementSplitId,
  }) async {
    values.removeWhere((split) => split.id == splitId);
    if (preference.activeSplitId == splitId) {
      preference = SplitPreference(
        userId: userId ?? kLocalPreferenceKey,
        activeSplitId: replacementSplitId,
      );
    }
    final deletedAt = DateTime(2026, 1, 2);
    for (final plan in HiveService.getAllPlansRaw()) {
      if (plan.splitId == splitId) plan.deletedAt = deletedAt;
    }
    for (final session in HiveService.getAllSessionsRaw()) {
      if (session.splitId == splitId) session.deletedAt = deletedAt;
    }
  }
}
