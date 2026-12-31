import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
import 'package:gymapp/models/coach_profile.dart';
import 'package:gymapp/models/coach_proposal.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/coach_provider.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/providers/update_provider.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/screens/coach_screen.dart';
import 'package:gymapp/screens/settings_screen.dart';
import 'package:gymapp/services/coach/coach_applier.dart';
import 'package:gymapp/services/coach/coach_client.dart';
import 'package:gymapp/services/coach/coach_disclosure.dart';
import 'package:gymapp/services/coach/coach_memory.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/app_bottom_nav.dart';
import 'package:gymapp/widgets/coach/coach_button.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/coach_fixtures.dart';
import 'support/coach_keys.dart';
import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const String _userId = 'coach-ui-user';
final DateTime _seeded = DateTime(2026, 9, 1);

/// Answers from a queue and records every request.
class _Client implements CoachClient {
  final List<CoachRequest> requests = [];
  final List<CoachClientResult> _queue = [];

  void answer(String output) => _queue.add(CoachAnswer(output: output));

  void fail(CoachFailureKind kind) => _queue.add(CoachFailure(kind));

  @override
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async {
    requests.add(request);
    if (_queue.isEmpty) fail(CoachFailureKind.unavailable);
    return _queue.removeAt(0);
  }
}

String _output(
  String reply, {
  Map<String, dynamic>? proposal,
  Map<String, Object?> extras = const {},
}) => jsonEncode({'reply': reply, 'proposal': proposal, ...extras});

Map<String, dynamic> _exercise(String name, int reps, double weight) => {
  'name': name,
  'sets': [
    {'reps': reps, 'weight': weight},
    {'reps': reps, 'weight': weight},
  ],
  'note': null,
  'custom': false,
};

/// Swaps Push's bench press for an incline press and adds a Legs plan.
final String _validProposal = _output(
  'Swapped bench for incline and added a leg day.',
  proposal: {
    'target': 'active_split',
    'newSplitName': null,
    'plans': [
      {
        'ref': 'p1',
        'name': 'Push',
        'exercises': [_exercise('Incline Dumbbell Press', 10, 22.5)],
      },
      {
        'ref': null,
        'name': 'Legs',
        'exercises': [_exercise('Squat', 5, 100)],
      },
    ],
    'removePlanRefs': <String>[],
  },
);

Future<void> _seed() async {
  await HiveService.putSplitRaw(
    Split(
      id: kSplitId,
      name: 'Push Pull Legs',
      userId: _userId,
      createdAt: _seeded,
      updatedAt: _seeded,
      dirty: false,
    ),
  );
  await HiveService.putSplitPreferenceRaw(
    SplitPreference(
      userId: _userId,
      activeSplitId: kSplitId,
      updatedAt: _seeded,
      dirty: false,
    ),
  );
  await HiveService.putPlansRaw({
    'a': plan('a', 'Push', [
      template('Bench Press', [(8, 60), (8, 60)]),
    ], position: 0).copyWith(userId: _userId, dirty: false),
    'b': plan('b', 'Pull', [
      template('Barbell Row', [(10, 50)]),
    ], position: 1).copyWith(userId: _userId, dirty: false),
  });
}

/// Hands the write back to the test, which runs the real applier inside
/// `runAsync`: Hive file writes started in the widget test's fake-async zone
/// leave the box unable to close.
class _DeferredApplier extends CoachApplier {
  ValidatedProposal? proposal;
  Map<String, String> starts = {};
  Completer<CoachApplyOutcome> result = Completer();

  @override
  Future<CoachApplyOutcome> apply(
    ValidatedProposal proposal, {
    required String? userId,
    Map<String, String> startingWeekIds = const {},
  }) {
    this.proposal = proposal;
    starts = startingWeekIds;
    return result.future;
  }

  Future<void> complete(WidgetTester tester) async {
    final outcome = await tester.runAsync(
      () => const CoachApplier().apply(
        proposal!,
        userId: _userId,
        startingWeekIds: starts,
      ),
    );
    result.complete(outcome);
  }
}

/// A store whose profile takes until [ready] to read.
class _SlowMemory extends SessionCoachMemory {
  Future<void> ready = Future.value();

  @override
  Future<CoachProfile> profile(String owner) async {
    await ready;
    return super.profile(owner);
  }
}

class _Fixture {
  final _Client client = _Client();
  final _DeferredApplier applier = _DeferredApplier();
  late final SplitProvider splits;
  late final CoachProvider coach;
  final MemoryCoachKeyStore keys = MemoryCoachKeyStore(kTestCoachKey);
  final _SlowMemory memory = _SlowMemory();

  _Fixture() {
    splits = SplitProvider(
      userIdProvider: () => _userId,
      coachApplier: applier,
    );
    coach = CoachProvider(
      splitProvider: splits,
      client: client,
      keyStore: keys,
      memory: memory,
      userIdProvider: () => _userId,
      probeConnection: () async => true,
    );
  }

  Widget app(Widget home, {double textScale = 1}) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: splits),
      ChangeNotifierProvider.value(value: coach),
    ],
    child: MaterialApp(
      theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
      builder:
          (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: textScale,
            maxScaleFactor: textScale,
            child: child!,
          ),
      home: home,
    ),
  );

  void dispose() {
    coach.dispose();
    splits.dispose();
  }
}

/// A Home stand-in: the Coach button and nothing else.
class _Home extends StatelessWidget {
  const _Home();

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: CoachButton()));
}

Future<_Fixture> _open(
  WidgetTester tester, {
  Widget home = const CoachScreen(),
  String? key = kTestCoachKey,
  double textScale = 1,
}) async {
  final fixture = _Fixture()..keys.value = key;
  addTearDown(fixture.dispose);
  await tester.pumpWidget(fixture.app(home, textScale: textScale));
  await pumpWithStorage(tester);
  return fixture;
}

void _usePhone(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(390, 844)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _send(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const ValueKey('coach-input')), text);
  await tester.pump();
  await tester.tap(find.byKey(const ValueKey('coach-send')));
  await pumpWithStorage(tester);
}

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await hiveHarness.open(includeSplits: true);
    await loadTestFonts();
  });

  setUp(() async {
    await HiveService.clearTrainingData();
    SharedPreferences.setMockInitialValues({});
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    await Hive.box<Split>(HiveService.splitsBox).clear();
    await Hive.box<SplitPreference>(HiveService.splitPreferencesBox).clear();
    await _seed();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  testWidgets('the Coach asks for consent once for each account', (
    tester,
  ) async {
    await _open(tester, home: const _Home());
    final button = find.bySemanticsLabel('Coach');
    Future<bool?> accepted(String owner) =>
        tester.runAsync(() => CoachDisclosure.isAccepted(owner));

    await tester.tap(button);
    await pumpWithStorage(tester);
    await tester.tap(find.text('Not now'));
    await pumpWithStorage(tester);
    expect(find.byType(CoachScreen), findsNothing);
    expect(await accepted(_userId), isFalse);

    await tester.tap(button);
    await pumpWithStorage(tester);
    // Everything typed by hand that is sent has to be named here.
    expect(
      find.textContaining(
        'It does see the notes on your plans\' exercises and the names of '
        'your custom exercises',
      ),
      findsOneWidget,
    );
    final agree = find.widgetWithText(ElevatedButton, 'Continue');
    expect(tester.widget<ElevatedButton>(agree).onPressed, isNull);
    final age = find.byKey(const ValueKey('coach-age-checkbox'));
    await tester.ensureVisible(age);
    await tester.tap(age);
    await tester.pump();
    await tester.tap(agree);
    await pumpWithStorage(tester);
    expect(find.byType(CoachScreen), findsOneWidget);
    expect(await accepted(_userId), isTrue);
    expect(await accepted('someone-else'), isFalse);

    Navigator.of(tester.element(find.byType(CoachScreen))).pop();
    await pumpWithStorage(tester);
    await tester.tap(button);
    await pumpWithStorage(tester);
    expect(find.byType(CoachScreen), findsOneWidget);
  });

  testWidgets('a key is checked and stored before the chat opens', (
    tester,
  ) async {
    final fixture = await _open(tester, key: null);
    final field = find.byKey(const ValueKey('coach-key-input'));
    Future<void> save(String text) async {
      await tester.enterText(field, text);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('coach-key-save')));
      await pumpWithStorage(tester);
    }

    expect(tester.widget<TextField>(field).obscureText, isTrue);
    expect(find.byKey(const ValueKey('coach-input')), findsNothing);

    await save('not a key');
    expect(find.textContaining("doesn't look like a key"), findsOneWidget);
    expect(fixture.keys.value, isNull);

    fixture.keys.failing = true;
    await save(kTestCoachKey);
    expect(find.textContaining("couldn't be saved"), findsOneWidget);
    expect(fixture.coach.keyState, CoachKeyState.missing);

    fixture.keys.failing = false;
    await save('  $kTestCoachKey  ');
    expect(fixture.keys.value, kTestCoachKey);
    expect(field, findsNothing);
    // A credential doesn't stay in a field that outlives the save.
    expect(find.text(kTestCoachKey), findsNothing);
    fixture.client.answer(_output('Ready.'));
    await _send(tester, 'Hi');
    expect(find.text('Ready.'), findsOneWidget);
  });

  testWidgets('Settings removes the key, and never shows it', (tester) async {
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    final settings = SettingsProvider();
    final updates = _InstalledVersion();
    addTearDown(settings.dispose);
    addTearDown(updates.dispose);
    await tester.runAsync(() => settings.setCoachEnabled(true));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ChangeNotifierProvider<UpdateProvider>.value(value: updates),
          ChangeNotifierProvider<SplitProvider>.value(value: fixture.splits),
          ChangeNotifierProvider<CoachProvider>.value(value: fixture.coach),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
          home: const SettingsScreen(),
        ),
      ),
    );
    await pumpWithStorage(tester);

    expect(find.text('Coach key'), findsOneWidget);
    expect(
      find.text('Saved on this device. Change or remove it.'),
      findsOneWidget,
    );
    // The key itself is never shown.
    expect(find.textContaining(kTestCoachKey), findsNothing);

    await tester.ensureVisible(find.text('Coach key'));
    await tester.tap(find.text('Coach key'));
    await pumpWithStorage(tester);
    await tester.tap(find.byKey(const ValueKey('coach-key-remove')));
    await pumpWithStorage(tester);
    expect(fixture.keys.value, isNull);
    expect(
      find.text('Not set. Add your free Google AI Studio key.'),
      findsOneWidget,
    );
  });

  testWidgets('in the app the Coach opens over Home, and Back closes it', (
    tester,
  ) async {
    const timerChannel = MethodChannel(
      'com.aalishms.opengym/workout_timer_notification',
    );
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(timerChannel, (_) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(timerChannel, null));
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    final plans = WorkoutPlanProvider(fixture.splits);
    final sessions = WorkoutSessionProvider(fixture.splits);
    addTearDown(() {
      plans.dispose();
      sessions.dispose();
    });
    await tester.runAsync(() => CoachDisclosure.accept(_userId));
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: fixture.splits),
          ChangeNotifierProvider.value(value: fixture.coach),
          ChangeNotifierProvider.value(value: plans),
          ChangeNotifierProvider.value(value: sessions),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider(create: (_) => UpdateProvider()),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
          home: const AppShell(),
        ),
      ),
    );
    await pumpWithStorage(tester);

    await tester.tap(find.byKey(const ValueKey('coach-button')));
    await pumpWithStorage(tester);
    expect(find.byType(CoachScreen), findsOneWidget);
    expect(find.byType(AppBottomNav), findsOneWidget);
    await tester.binding.handlePopRoute();
    await pumpWithStorage(tester);
    expect(find.byType(CoachScreen, skipOffstage: false), findsNothing);
    expect(find.byType(AppShell), findsOneWidget);

    // Back from another tab lands on normal Home, not a hidden Coach layer.
    await tester.tap(find.byKey(const ValueKey('coach-button')));
    await pumpWithStorage(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(AppBottomNav),
        matching: find.text('History'),
      ),
    );
    await pumpWithStorage(tester);
    await tester.binding.handlePopRoute();
    await pumpWithStorage(tester);
    expect(find.byType(CoachScreen, skipOffstage: false), findsNothing);
    expect(find.byKey(const ValueKey('coach-button')), findsOneWidget);
  });

  testWidgets('a failure says what is wrong, and offers Try again only where '
      'that can help', (tester) async {
    final fixture = await _open(tester);
    fixture.client
      ..fail(CoachFailureKind.quotaExhausted)
      ..fail(CoachFailureKind.unavailable)
      ..answer(_output('Here you go.'));
    await _send(tester, 'First');
    expect(find.text(CoachFailureKind.quotaExhausted.message), findsOneWidget);
    expect(find.text('Try again'), findsNothing);

    await _send(tester, 'Second');
    expect(find.text(CoachFailureKind.unavailable.message), findsOneWidget);
    await tester.tap(find.text('Try again'));
    await pumpWithStorage(tester);

    // The failed turn is replaced rather than repeated.
    expect(find.text(CoachFailureKind.unavailable.message), findsNothing);
    expect(find.text('Second'), findsOneWidget);
    expect(find.text('Here you go.'), findsOneWidget);
    expect(fixture.client.requests, hasLength(3));
  });

  testWidgets('a rejected key can be changed, and the question is asked again '
      'with the new one', (tester) async {
    final fixture = await _open(tester);
    fixture.client
      ..fail(CoachFailureKind.invalidKey)
      ..answer(_output('Hello.'))
      ..fail(CoachFailureKind.noKey);
    await _send(tester, 'Hi');
    expect(find.text(CoachFailureKind.invalidKey.message), findsOneWidget);
    await tester.tap(find.text('Change key'));
    await pumpWithStorage(tester);
    await tester.enterText(
      find.byKey(const ValueKey('coach-key-input')),
      'AIzaSyReplacementKeyNotReal00000000000',
    );
    await tester.tap(find.byKey(const ValueKey('coach-key-save')));
    await pumpWithStorage(tester);
    expect(fixture.keys.value, 'AIzaSyReplacementKeyNotReal00000000000');
    expect(find.text('Hello.'), findsOneWidget);
    expect(fixture.client.requests, hasLength(2));

    // A key found missing while sending brings back the key screen.
    await _send(tester, 'Again');
    expect(find.text('Add your own key'), findsOneWidget);
  });

  testWidgets('a reviewed proposal writes only the kept changes, and starts a '
      'new plan at the chosen week', (tester) async {
    final start = await tester.runAsync(() async {
      await TrainingBlockMigration().normalize(ownerId: _userId);
      final block = await TrainingBlockRepository(
        ownerId: () => _userId,
      ).createBlock(splitId: kSplitId, name: 'Strength', weekCount: 2);
      return HiveService.startingWeeksForBlock(kSplitId, block.id).last.id;
    });
    final fixture = await _open(tester);
    fixture.client.answer(_validProposal);
    await _send(tester, 'Swap my bench and add legs');
    await tester.tap(find.text('Review'));
    await pumpWithStorage(tester);
    expect(find.text('3 of 3 changes selected'), findsOneWidget);
    expect(find.text('2 × 10 · 22.5 kg'), findsOneWidget);

    // Skipping the removal keeps Bench Press next to the new exercise.
    await tester.tap(find.text('Bench Press'));
    await tester.pump();
    expect(find.text('Apply 2 of 3'), findsOneWidget);

    final slot = find.byKey(const ValueKey('coach-start-Legs'));
    await tester.scrollUntilVisible(
      slot,
      240,
      scrollable: find.byType(Scrollable).last,
    );
    expect(find.text('Starts at Block 1 · Week 1'), findsOneWidget);
    await tester.tap(slot);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Strength').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Week 2').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use this week'));
    await tester.pumpAndSettle();
    expect(find.text('Starts at Strength · Week 2'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('coach-apply')));
    await tester.pump();
    await fixture.applier.complete(tester);
    await pumpWithStorage(tester);

    expect(find.text('Plans updated'), findsOneWidget);
    final push = HiveService.getPlanById('a')!;
    expect(push.exercises.map((exercise) => exercise.name), [
      'Bench Press',
      'Incline Dumbbell Press',
    ]);
    expect(push.exercises.first.setTargets!.first.weight, 60);
    final plans = HiveService.getPlans(splitId: kSplitId);
    expect(plans.map((plan) => plan.name), ['Push', 'Pull', 'Legs']);
    expect(
      HiveService.progressForPlan(kSplitId, plans.last.id!)!.activeWeekId,
      start,
    );
    final item = fixture.coach.entries.last.proposal!;
    expect(item.status, CoachProposalStatus.applied);
    expect(item.appliedPartly, isTrue);
  });

  testWidgets('changes that would empty a plan cannot be applied, and Discard '
      'writes nothing', (tester) async {
    final fixture = await _open(tester);
    fixture.client.answer(_validProposal);
    await _send(tester, 'Swap my bench');
    await tester.tap(find.text('Review'));
    await pumpWithStorage(tester);
    VoidCallback? apply() =>
        tester
            .widget<ElevatedButton>(find.byKey(const ValueKey('coach-apply')))
            .onPressed;
    expect(apply(), isNotNull);

    await tester.tap(find.text('Incline Dumbbell Press'));
    await tester.pump();
    expect(
      find.text('Push would have no exercises. Keep at least one.'),
      findsOneWidget,
    );
    expect(apply(), isNull);

    await tester.tap(find.text('Discard'));
    await pumpWithStorage(tester);
    expect(find.text('Discarded'), findsOneWidget);
    expect(HiveService.getPlanById('a')!.exercises.single.name, 'Bench Press');
  });

  testWidgets('a proposal that goes stale on screen is refused, and Ask again '
      'sends the plans as they are now', (tester) async {
    final fixture = await _open(tester);
    fixture.client
      ..answer(_validProposal)
      ..answer(_output('Updated for your latest plans.'));
    await _send(tester, 'Swap my bench');
    await tester.tap(find.text('Review'));
    await pumpWithStorage(tester);
    await tester.runAsync(
      () => HiveService.upsertPlan(
        HiveService.getPlanById('b')!.copyWith(name: 'Back'),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('coach-apply')));
    await tester.pump();
    await fixture.applier.complete(tester);
    await pumpWithStorage(tester);
    expect(
      find.text('Plans changed. Ask again with the latest?'),
      findsOneWidget,
    );
    expect(HiveService.getPlanById('a')!.exercises.single.name, 'Bench Press');

    await tester.tap(find.text('Ask again'));
    await pumpWithStorage(tester);
    final again = fixture.client.requests.last;
    expect(again.messages.last.content, endsWith('\nSwap my bench'));
    final plans = again.context['plans'] as List;
    expect((plans.last as Map)['name'], 'Back');
    expect(find.text('Updated for your latest plans.'), findsOneWidget);
  });

  testWidgets('About you waits for the stored answers rather than clear them', (
    tester,
  ) async {
    _usePhone(tester);
    final fixture = _Fixture();
    addTearDown(fixture.dispose);
    await fixture.memory.saveProfile(
      _userId,
      const CoachProfile(days: 4, limits: 'Bad knee'),
    );
    final read = Completer<void>();
    fixture.memory.ready = read.future;
    await tester.pumpWidget(fixture.app(const CoachScreen()));
    await pumpWithStorage(tester);
    await tester.tap(find.byKey(const ValueKey('coach-menu')));
    await pumpWithStorage(tester);
    await tester.tap(find.text('About you'));
    await pumpWithStorage(tester);
    final save = find.byKey(const ValueKey('coach-profile-save'));
    expect(save, findsNothing);

    read.complete();
    await pumpWithStorage(tester);
    await tester.tap(find.text('Build muscle'));
    await tester.tap(save);
    await pumpWithStorage(tester);
    final kept = await fixture.memory.profile(_userId);
    expect(
      (kept.goal, kept.days, kept.limits),
      ('Build muscle', 4, 'Bad knee'),
    );
  });

  testWidgets('the welcome and a long answer fit large text on a phone', (
    tester,
  ) async {
    _usePhone(tester);
    final fixture = await _open(tester, textScale: 2);
    expect(tester.takeException(), isNull);
    fixture.client.answer(
      _output(
        '- **Up** a lot\n- Keep going',
        extras: {
          'remember': ['Trains at home with dumbbells up to 24 kg.'],
          'followUps': ['A rather long follow-up question here?'],
        },
      ),
    );
    await _send(tester, 'How is my squat?');
    expect(tester.takeException(), isNull);
  });
}

class _InstalledVersion extends UpdateProvider {
  @override
  Future<void> loadInstalledVersion() async {}
}
