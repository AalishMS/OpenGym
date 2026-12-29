import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide Split;
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_profile.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/coach_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/screens/coach_screen.dart';
import 'package:gymapp/services/coach/coach_client.dart';
import 'package:gymapp/services/coach/coach_context_builder.dart';
import 'package:gymapp/services/coach/coach_disclosure.dart';
import 'package:gymapp/services/coach/coach_memory.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/coach/coach_ask_sheet.dart';
import 'package:gymapp/widgets/coach/coach_button.dart';
import 'package:gymapp/widgets/coach/coach_chart_view.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/coach_fixtures.dart';
import 'support/coach_keys.dart';
import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

const String _user = 'coach-features-user';
final DateTime _today = DateTime(2026, 10, 9, 18);

/// Holds each answer until the test writes it.
class _Client implements CoachClient {
  final List<CoachRequest> requests = [];
  void Function(String output) write = (_) {};
  Completer<CoachClientResult> _held = Completer();

  @override
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) {
    requests.add(request);
    write = onOutput!;
    _held = Completer();
    return Future.any([
      _held.future,
      abort!.then((_) => const CoachFailure(CoachFailureKind.noConnection)),
    ]);
  }

  void finish(String reply, [Map<String, Object?> extras = const {}]) =>
      _held.complete(
        CoachAnswer(
          output: jsonEncode({'reply': reply, 'proposal': null, ...extras}),
        ),
      );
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

void main() {
  final harness = HiveTestHarness();
  late _Client client;
  late _SlowMemory memory;
  late SplitProvider splits;
  late CoachProvider coach;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await harness.open(includeSplits: true);
    await loadTestFonts();
  });
  tearDownAll(harness.close);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await HiveService.clearTrainingData();
    await HiveService.putSplitRaw(
      Split(
        id: kSplitId,
        name: 'Push Pull Legs',
        userId: _user,
        createdAt: DateTime(2026, 9, 1),
        updatedAt: DateTime(2026, 9, 1),
        dirty: false,
      ),
    );
    await HiveService.putSplitPreferenceRaw(
      SplitPreference(
        userId: _user,
        activeSplitId: kSplitId,
        updatedAt: DateTime(2026, 9, 1),
        dirty: false,
      ),
    );
    await HiveService.putPlansRaw({
      'a': plan('a', 'Push', [
        template('Bench Press', [(5, 80)]),
        template('Squat', [(5, 100)]),
      ], position: 0).copyWith(userId: _user, dirty: false),
    });
    final sessions = <WorkoutSession>[
      for (var day = 2; day < 40; day += 3)
        session(DateTime(2026, 10, 9 - day, 9), {
          'Bench Press': [(5, 80)],
          'Squat': [(5, 100 - day / 2)],
        }),
    ];
    client = _Client();
    memory = _SlowMemory();
    splits = SplitProvider(userIdProvider: () => _user);
    coach = CoachProvider(
      splitProvider: splits,
      client: client,
      memory: memory,
      keyStore: MemoryCoachKeyStore(kTestCoachKey),
      userIdProvider: () => _user,
      contextSource:
          (split) => const CoachContextBuilder().build(
            split: split,
            splits: splits.splits,
            plans: HiveService.getPlans(splitId: split.id),
            sessions: sessions,
            now: _today,
            profile: coach.profile,
          ),
      probeConnection: () async => true,
    );
  });

  tearDown(() {
    coach.dispose();
    splits.dispose();
  });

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

  Future<void> open(WidgetTester tester, {double textScale = 1}) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(app(const CoachScreen(), textScale: textScale));
    await pumpWithStorage(tester);
  }

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byKey(const ValueKey('coach-input')), text);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('coach-send')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  /// A whole turn, settled.
  Future<void> turn(
    WidgetTester tester,
    String question,
    String reply, [
    Map<String, Object?> extras = const {},
  ]) async {
    await send(tester, question);
    client.finish(reply, extras);
    await pumpWithStorage(tester);
  }

  group('the first screen', () {
    testWidgets('leads with what the log says, and asks about it', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('From your log'), findsOneWidget);
      expect(find.text('Bench Press has stalled'), findsOneWidget);
      expect(
        find.text('Estimated max 93.3 kg, the same as two weeks before'),
        findsOneWidget,
      );

      await tester.tap(find.text('Bench Press has stalled'));
      await tester.pump();
      expect(
        client.requests.single.messages.single.content,
        'My Bench Press has stalled. How do I get it moving again?',
      );
      client.finish('Deload.');
      await pumpWithStorage(tester);
    });

    testWidgets('offers the last chat to go on with', (tester) async {
      await open(tester);
      await turn(tester, 'How is my squat?', 'Going up.');
      await tester.tap(find.byKey(const ValueKey('coach-new-chat')));
      await pumpWithStorage(tester);

      expect(find.text('Last chat'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('coach-continue')));
      await tester.tap(find.byKey(const ValueKey('coach-continue')));
      await pumpWithStorage(tester);
      expect(find.text('Going up.'), findsOneWidget);
    });

    testWidgets('fits large text on a small phone', (tester) async {
      await open(tester, textScale: 2);
      expect(tester.takeException(), isNull);
      // The header makes room for its second line.
      expect(
        tester.getRect(find.text('Push Pull Legs')).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(AppBar)).bottom),
      );
      expect(tester.getRect(find.text('Coach')).top, greaterThanOrEqualTo(0));
    });
  });

  group('an answer on its way', () {
    testWidgets('is read as it is written, then the rest arrives', (
      tester,
    ) async {
      await open(tester);
      await send(tester, 'How is my squat?');
      expect(find.text('Reading your training'), findsOneWidget);

      client.write('{"lookups":[],"reply":"Going **up');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Going up', findRichText: true), findsOneWidget);
      expect(find.text('Reading your training'), findsNothing);

      client.write('{"lookups":[],"reply":"Going **up**.","proposal":{');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Writing the plan'), findsOneWidget);

      client.finish('Going **up**.', {
        'charts': [
          {'exercise': 'Squat', 'metric': 'strength'},
        ],
        'followUps': ['What about my bench?'],
      });
      await pumpWithStorage(tester);
      expect(find.text('Going up.', findRichText: true), findsOneWidget);
      expect(find.byType(CoachChartView), findsOneWidget);
      expect(find.text('What about my bench?'), findsOneWidget);
    });

    testWidgets('Stop puts the question back in the bar', (tester) async {
      await open(tester);
      await send(tester, 'How is my sqat?');
      await tester.tap(find.bySemanticsLabel('Stop'));
      await pumpWithStorage(tester);

      expect(coach.entries, isEmpty);
      final input = tester.widget<TextField>(
        find.byKey(const ValueKey('coach-input')),
      );
      expect(input.controller!.text, 'How is my sqat?');
      expect(find.text('What should we work on?'), findsOneWidget);
    });
  });

  group('after an answer', () {
    testWidgets('a suggested question sends, and the old ones go', (
      tester,
    ) async {
      await open(tester);
      await turn(tester, 'How is my squat?', 'Up.', {
        'followUps': ['What about my bench?', 'Make it 3 days'],
      });
      await tester.tap(find.text('What about my bench?'));
      await tester.pump();
      expect(
        client.requests.last.messages.last.content,
        'What about my bench?',
      );
      client.finish('Flat.');
      await pumpWithStorage(tester);
      expect(find.text('Make it 3 days'), findsNothing);
    });

    testWidgets('a remembered fact is shown, and Undo forgets it', (
      tester,
    ) async {
      await open(tester);
      await turn(tester, 'I train at home', 'Noted.', {
        'remember': ['Trains at home.'],
      });
      expect(find.text('Saved to About you: Trains at home.'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await pumpWithStorage(tester);
      expect(find.text('Not kept in About you'), findsOneWidget);
      expect(coach.profile.notes, isEmpty);
    });

    testWidgets('a chart reads out as a sentence', (tester) async {
      final semantics = tester.ensureSemantics();
      await open(tester);
      await turn(tester, 'How is my squat?', 'Up.', {
        'charts': [
          {'exercise': 'Squat', 'metric': 'weight'},
        ],
      });
      expect(
        find.bySemanticsLabel(RegExp(r'^Squat, .+ over 13 workouts\.')),
        findsOneWidget,
      );
      semantics.dispose();
    });

    testWidgets('a long answer fits large text on a small phone', (
      tester,
    ) async {
      await open(tester, textScale: 2);
      await turn(tester, 'How is my squat?', '- **Up** a lot\n- Keep going', {
        'charts': [
          {'exercise': 'Squat', 'metric': 'strength'},
        ],
        'remember': ['Trains at home with dumbbells up to 24 kg.'],
        'followUps': ['A rather long follow-up question here?'],
      });
      expect(tester.takeException(), isNull);
    });
  });

  group('about you', () {
    Future<void> openProfile(WidgetTester tester) async {
      await tester.tap(find.byKey(const ValueKey('coach-menu')));
      await pumpWithStorage(tester);
      await tester.tap(find.text('About you'));
      await pumpWithStorage(tester);
    }

    testWidgets('what is chosen goes with the next question', (tester) async {
      await open(tester);
      await openProfile(tester);
      await tester.tap(find.text('Build muscle'));
      await tester.tap(find.text('4'));
      // A second tap on the same answer takes it back.
      await tester.tap(find.text('45 min'));
      await tester.pump();
      await tester.tap(find.text('45 min'));
      await tester.pump();
      final limits = find.byKey(const ValueKey('coach-profile-limits'));
      await tester.ensureVisible(limits);
      await tester.enterText(limits, '  Sore   shoulder ');
      await tester.tap(find.byKey(const ValueKey('coach-profile-save')));
      await pumpWithStorage(tester);

      await turn(tester, 'Build me a plan', 'Here.');
      expect(client.requests.single.context['user'], {
        'goal': 'Build muscle',
        'daysPerWeek': 4,
        'injuriesAndLimits': 'Sore shoulder',
      });
    });

    testWidgets('Cancel changes nothing', (tester) async {
      await open(tester);
      await openProfile(tester);
      await tester.tap(find.text('Get stronger'));
      await tester.tap(find.text('Cancel'));
      await pumpWithStorage(tester);
      expect(coach.profile.isBlank, isTrue);
    });

    testWidgets('opened before the stored answers are read, it waits for them '
        'rather than clear them', (tester) async {
      const stored = CoachProfile(days: 4, limits: 'Bad knee');
      await memory.saveProfile(_user, stored);
      final read = Completer<void>();
      memory.ready = read.future;
      await open(tester);
      await openProfile(tester);
      final save = find.byKey(const ValueKey('coach-profile-save'));
      expect(save, findsNothing);

      read.complete();
      await pumpWithStorage(tester);
      expect(find.text('Bad knee'), findsOneWidget);
      await tester.tap(find.text('Build muscle'));
      await tester.tap(save);
      await pumpWithStorage(tester);
      final kept = await memory.profile(_user);
      expect(
        (kept.goal, kept.days, kept.limits),
        ('Build muscle', 4, 'Bad knee'),
      );
    });

    testWidgets('a remembered fact can be removed', (tester) async {
      await open(tester);
      await coach.saveProfile(
        const CoachProfile(notes: ['Trains at home', 'Hates lunges']),
      );
      await openProfile(tester);
      await tester.ensureVisible(find.text('Trains at home'));
      await tester.tap(find.byTooltip('Forget this').first);
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('coach-profile-save')));
      await pumpWithStorage(tester);
      expect(coach.profile.notes, ['Hates lunges']);
    });
  });

  testWidgets('past chats open, and delete one by one or all at once', (
    tester,
  ) async {
    await open(tester);
    for (final question in ['First', 'Second', 'Third']) {
      await turn(tester, question, 'Answer to $question');
      await tester.tap(find.byKey(const ValueKey('coach-new-chat')));
      await pumpWithStorage(tester);
    }
    Future<void> openChats() async {
      await tester.tap(find.byKey(const ValueKey('coach-menu')));
      await pumpWithStorage(tester);
      await tester.tap(find.text('Past chats'));
      await pumpWithStorage(tester);
    }

    await openChats();
    await tester.tap(find.byTooltip('Delete chat').first);
    await pumpWithStorage(tester);
    expect([for (final chat in coach.chats) chat.title], ['Second', 'First']);
    await tester.tap(find.text('First'));
    await pumpWithStorage(tester);
    expect(find.text('Answer to First'), findsOneWidget);

    await openChats();
    await tester.tap(find.byKey(const ValueKey('coach-chats-delete-all')));
    await pumpWithStorage(tester);
    await tester.tap(find.byKey(const ValueKey('coach-chats-delete-confirm')));
    await pumpWithStorage(tester);
    expect(coach.chats, isEmpty);
    expect(find.text('What should we work on?'), findsOneWidget);
  });

  group('from another screen', () {
    testWidgets('a question opens the Coach already asking it', (tester) async {
      await tester.runAsync(() => CoachDisclosure.accept(_user));
      await tester.pumpWidget(
        app(
          const Scaffold(
            body: Center(child: CoachAskButton(prompt: 'How did it go?')),
          ),
        ),
      );
      await tester.tap(find.text('Ask the Coach'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(CoachScreen), findsOneWidget);
      expect(find.text('How did it go?'), findsOneWidget);
      client.finish('Well.');
      await pumpWithStorage(tester);
      expect(find.text('Well.'), findsOneWidget);
    });

    testWidgets('nothing offers the Coach while it is off', (tester) async {
      coach.enabled = false;
      await tester.pumpWidget(
        app(const Scaffold(body: CoachAskButton(prompt: 'Hi'))),
      );
      expect(find.text('Ask the Coach'), findsNothing);
      expect(
        coachAvailable(tester.element(find.byType(CoachAskButton))),
        isFalse,
      );
    });

    testWidgets('an exercise offers its own questions', (tester) async {
      await tester.runAsync(() => CoachDisclosure.accept(_user));
      await tester.pumpWidget(
        app(
          Scaffold(
            body: Builder(
              builder:
                  (context) => TextButton(
                    onPressed:
                        () => showCoachAskSheet(context, exercise: 'Squat'),
                    child: const Text('Open'),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('What can I do instead?'));
      await tester.pump(const Duration(seconds: 1));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        client.requests.single.messages.single.content,
        'What can I do instead of Squat today?',
      );
      client.finish('Leg press.');
      await pumpWithStorage(tester);
    });
  });
}
