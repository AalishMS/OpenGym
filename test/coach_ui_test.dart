import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart' hide Split;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/app_shell.dart';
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
import 'package:gymapp/services/coach/coach_key_store.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/tones.dart';
import 'package:gymapp/widgets/app_bottom_nav.dart';
import 'package:gymapp/widgets/coach/coach_button.dart';
import 'package:gymapp/widgets/coach/coach_key_entry.dart';
import 'package:gymapp/widgets/coach/coach_welcome.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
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
class FakeCoachClient implements CoachClient {
  final List<CoachRequest> requests = [];
  final List<FutureOr<CoachClientResult>> _queue = [];

  void answer(String output, {String? model}) =>
      _queue.add(CoachAnswer(output: output, model: model));

  void fail(CoachFailureKind kind) => _queue.add(CoachFailure(kind));

  void enqueue(Future<CoachClientResult> result) => _queue.add(result);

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

String _output(String reply, [Map<String, dynamic>? proposal]) =>
    jsonEncode({'reply': reply, 'proposal': proposal});

Map<String, dynamic> _editPush(String exercise) => {
  'target': 'active_split',
  'newSplitName': null,
  'plans': [
    {
      'ref': 'p1',
      'name': 'Push',
      'exercises': [
        {
          'name': exercise,
          'sets': [
            {'reps': 10, 'weight': 22.5},
            {'reps': 10, 'weight': 22.5},
          ],
          'note': null,
          'custom': false,
        },
      ],
    },
    {
      'ref': null,
      'name': 'Legs',
      'exercises': [
        {
          'name': 'Squat',
          'sets': [
            {'reps': 5, 'weight': 100},
          ],
          'note': null,
          'custom': false,
        },
      ],
    },
  ],
  'removePlanRefs': <String>[],
};

final String _validProposal = _output(
  'Swapped bench for incline and added a leg day.',
  _editPush('Incline Dumbbell Press'),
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

class _Fixture {
  final FakeCoachClient client = FakeCoachClient();
  final _DeferredApplier applier = _DeferredApplier();
  late final SplitProvider splits;
  late final CoachProvider coach;
  final MemoryCoachKeyStore keys = MemoryCoachKeyStore(kTestCoachKey);
  String? userId = _userId;
  bool online = true;

  _Fixture() {
    splits = SplitProvider(userIdProvider: () => userId, coachApplier: applier);
    coach = CoachProvider(
      splitProvider: splits,
      client: client,
      keyStore: keys,
      userIdProvider: () => userId,
      probeConnection: () async => online,
    );
  }

  Widget app(
    Widget home, {
    Brightness brightness = Brightness.light,
    Color seed = const Color(0xFF00A2FF),
  }) => MultiProvider(
    providers: [
      ChangeNotifierProvider.value(value: splits),
      ChangeNotifierProvider.value(value: coach),
    ],
    child: MaterialApp(theme: buildTheme(seed, brightness), home: home),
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

Future<_Fixture> _openChat(WidgetTester tester) async {
  final fixture = _Fixture();
  addTearDown(fixture.dispose);
  await tester.pumpWidget(fixture.app(const _Home()));
  await pumpWithStorage(tester);
  await tester.runAsync(() => CoachDisclosure.accept(_userId));
  await tester.tap(find.byKey(const ValueKey('coach-button')));
  await pumpWithStorage(tester);
  expect(find.byType(CoachScreen), findsOneWidget);
  return fixture;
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

  group('availability and disclosure', () {
    testWidgets('Coach icon contrasts with its circle for every accent', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      for (final brightness in Brightness.values) {
        for (final accent in SettingsProvider.accents) {
          await tester.pumpWidget(
            fixture.app(
              const _Home(),
              brightness: brightness,
              seed: accent.seed,
            ),
          );
          final icon = tester.widget<Icon>(
            find.byIcon(LucideIcons.messageSquareText),
          );
          final context = tester.element(
            find.byKey(const ValueKey('coach-button')),
          );
          expect(
            contrastRatio(icon.color!, accentMutedColor(context)),
            greaterThanOrEqualTo(2.98),
            reason:
                '${accent.name}, ${brightness.name}: icon needs 3:1 contrast',
          );
        }
      }
    });

    testWidgets('Coach entry is an accessible icon-only circle', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      final semantics = tester.ensureSemantics();
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          fixture.app(const _Home(), brightness: brightness),
        );
        await pumpWithStorage(tester);
        final button = find.byKey(const ValueKey('coach-button'));
        final icon = find.descendant(
          of: button,
          matching: find.byIcon(LucideIcons.messageSquareText),
        );
        expect(icon, findsOneWidget);
        expect(tester.widget<Icon>(icon).size, 19);
        expect(
          find.descendant(of: button, matching: find.text('Coach')),
          findsNothing,
        );
        expect(find.byTooltip('Coach'), findsOneWidget);
        expect(tester.getSize(button).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        expect(find.bySemanticsLabel('Coach'), findsOneWidget);
        expect(
          tester.getSemantics(button),
          matchesSemantics(
            label: 'Coach',
            isButton: true,
            hasTapAction: true,
            isFocusable: true,
            hasFocusAction: true,
          ),
        );
        final circle = find.descendant(
          of: button,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Container &&
                widget.decoration is BoxDecoration &&
                (widget.decoration! as BoxDecoration).shape == BoxShape.circle,
          ),
        );
        expect(circle, findsOneWidget);
        expect(tester.getSize(circle), const Size(40, 40));
        final decoration =
            tester.widget<Container>(circle).decoration! as BoxDecoration;
        expect(decoration.border, isNull);
        expect(decoration.color, accentMutedColor(tester.element(circle)));
      }
      semantics.dispose();
    });

    testWidgets('the Coach needs no account: the button shows signed out', (
      tester,
    ) async {
      final fixture = _Fixture()..userId = null;
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const _Home()));
      await pumpWithStorage(tester);
      expect(find.byKey(const ValueKey('coach-button')), findsOneWidget);
      expect(fixture.coach.available, isTrue);

      // Without an account the disclosure belongs to the device.
      await tester.tap(find.byKey(const ValueKey('coach-button')));
      await pumpWithStorage(tester);
      expect(find.text('Before you use the Coach'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('coach-age-checkbox')),
      );
      await tester.tap(find.byKey(const ValueKey('coach-age-checkbox')));
      await tester.pump();
      await tester.tap(find.widgetWithText(ElevatedButton, 'Continue'));
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen), findsOneWidget);
      expect(
        await tester.runAsync(() => CoachDisclosure.isAccepted('device')),
        isTrue,
      );
    });

    testWidgets('a signed-out Coach can chat with a saved key', (tester) async {
      final fixture = _Fixture()..userId = null;
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const CoachScreen()));
      await pumpWithStorage(tester);

      expect(find.byKey(const ValueKey('coach-input')), findsOneWidget);
      expect(find.byKey(const ValueKey('coach-key-input')), findsNothing);
    });

    testWidgets('the Settings toggle hides and shows the button', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      fixture.coach.enabled = false;
      await tester.pumpWidget(fixture.app(const _Home()));
      await pumpWithStorage(tester);
      expect(find.byKey(const ValueKey('coach-button')), findsNothing);
      expect(fixture.coach.available, isFalse);

      fixture.coach.enabled = true;
      await pumpWithStorage(tester);
      expect(find.byKey(const ValueKey('coach-button')), findsOneWidget);
    });

    testWidgets('the Settings toggle explains the Coach while it is off', (
      tester,
    ) async {
      const offCopy = kCoachOffDescription;
      const onCopy = kCoachOnDescription;
      final settings = SettingsProvider();
      final updates = _InstalledVersion();
      addTearDown(settings.dispose);
      addTearDown(updates.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<UpdateProvider>.value(value: updates),
          ],
          child: MaterialApp(
            theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
            home: const SettingsScreen(),
          ),
        ),
      );
      await pumpWithStorage(tester);
      expect(settings.coachEnabled, isFalse);
      expect(find.text(offCopy), findsOneWidget);
      expect(find.text(onCopy), findsNothing);

      await tester.runAsync(() => settings.setCoachEnabled(true));
      await pumpWithStorage(tester);
      expect(find.text(onCopy), findsOneWidget);
      expect(find.text(offCopy), findsNothing);
    });

    test(
      'turning the Coach off drops the conversation and refuses sends',
      () async {
        final fixture = _Fixture();
        addTearDown(fixture.dispose);
        fixture.coach.enabled = false;
        await fixture.coach.send('Build me a plan');
        expect(fixture.coach.entries, isEmpty);
      },
    );

    testWidgets('Continue waits for the age box, then opens the Coach', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const _Home()));
      await pumpWithStorage(tester);

      await tester.tap(find.byKey(const ValueKey('coach-button')));
      await pumpWithStorage(tester);
      expect(find.text('Before you use the Coach'), findsOneWidget);
      // Everything typed by hand that is sent has to be named here.
      expect(
        find.textContaining(
          'It does see the notes on your plans\' exercises and the names of '
          'your custom exercises',
        ),
        findsOneWidget,
      );
      final continueButton = find.widgetWithText(ElevatedButton, 'Continue');
      expect(tester.widget<ElevatedButton>(continueButton).onPressed, isNull);

      await tester.ensureVisible(
        find.byKey(const ValueKey('coach-age-checkbox')),
      );
      await tester.tap(find.byKey(const ValueKey('coach-age-checkbox')));
      await tester.pump();
      expect(
        tester.widget<ElevatedButton>(continueButton).onPressed,
        isNotNull,
      );
      await tester.tap(continueButton);
      await pumpWithStorage(tester);

      expect(find.byType(CoachScreen), findsOneWidget);
      expect(
        await tester.runAsync(() => CoachDisclosure.isAccepted(_userId)),
        isTrue,
      );
      expect(
        await tester.runAsync(() => CoachDisclosure.isAccepted('someone-else')),
        isFalse,
      );

      // Accepted once: the next open goes straight to the chat.
      Navigator.of(tester.element(find.byType(CoachScreen))).pop();
      await pumpWithStorage(tester);
      await tester.tap(find.byKey(const ValueKey('coach-button')));
      await pumpWithStorage(tester);
      expect(find.text('Before you use the Coach'), findsNothing);
      expect(find.byType(CoachScreen), findsOneWidget);
    });

    testWidgets('Not now leaves the Coach closed and asks again later', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const _Home()));
      await pumpWithStorage(tester);

      await tester.tap(find.byKey(const ValueKey('coach-button')));
      await pumpWithStorage(tester);
      await tester.tap(find.text('Not now'));
      await pumpWithStorage(tester);

      expect(find.byType(CoachScreen), findsNothing);
      expect(
        await tester.runAsync(() => CoachDisclosure.isAccepted(_userId)),
        isFalse,
      );
    });
  });

  group('chat', () {
    testWidgets('the empty state offers suggestions that send', (tester) async {
      final fixture = await _openChat(tester);
      for (final suggestion in kCoachSuggestions) {
        expect(find.text(suggestion.prompt), findsOneWidget);
        expect(find.text(suggestion.hint), findsOneWidget);
      }
      fixture.client.answer(_output('Sure.'));
      const question = 'Which muscles am I neglecting?';
      await tester.ensureVisible(find.text(question));
      await tester.tap(find.text(question));
      await pumpWithStorage(tester);

      final sent = fixture.client.requests.single;
      expect(sent.messages.single.content, question);
      expect(sent.context['split'], containsPair('name', 'Push Pull Legs'));
      expect(find.text('Sure.'), findsOneWidget);
    });

    testWidgets('Send becomes Stop while a request is out', (tester) async {
      final fixture = await _openChat(tester);
      final pending = Completer<CoachClientResult>();
      fixture.client.enqueue(pending.future);

      await tester.enterText(find.byKey(const ValueKey('coach-input')), 'Hi');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('coach-send')));
      await tester.pump();

      expect(find.bySemanticsLabel('Stop'), findsOneWidget);
      expect(find.text('Reading your training'), findsOneWidget);

      pending.complete(CoachAnswer(output: _output('Hello.')));
      await pumpWithStorage(tester);
      expect(find.text('Reading your training'), findsNothing);
      expect(find.bySemanticsLabel('Send'), findsOneWidget);
      expect(find.text('Hello.'), findsOneWidget);
    });

    testWidgets('later turns send the earlier ones as history', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_output('First answer.'));
      fixture.client.answer(_output('Second answer.'));
      await _send(tester, 'First');
      await _send(tester, 'Second');

      final messages = fixture.client.requests.last.messages;
      expect([for (final m in messages) m.role], ['user', 'assistant', 'user']);
      expect(messages.first.content, 'First');
      expect(messages[1].content, _output('First answer.'));
      expect(messages.last.content, 'Second');
    });

    testWidgets('history holds the model output as compact JSON', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      const pretty = '{\n  "reply": "First answer.",\n  "proposal": null\n}';
      fixture.client.answer(pretty);
      fixture.client.answer(_output('Second answer.'));
      await _send(tester, 'First');
      await _send(tester, 'Second');

      expect(
        fixture.client.requests.last.messages[1].content,
        '{"reply":"First answer.","proposal":null}',
      );
    });

    testWidgets('a failed proposal is retried once with the errors', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(
        _output('Here you go.', _editPush('Incline Dmbbell Pres')),
      );
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench');

      expect(fixture.client.requests, hasLength(2));
      final retry = fixture.client.requests.last.retry!;
      expect(retry.previousOutput, contains('Incline Dmbbell Pres'));
      expect(
        retry.errors.single,
        contains('"Incline Dmbbell Pres" is not in the library'),
      );
      expect(
        fixture.client.requests.last.messages.last.content,
        'Swap my bench',
      );
      expect(
        find.text('Swapped bench for incline and added a leg day.'),
        findsOneWidget,
      );
      expect(
        find.text('Push Pull Legs · 1 plan changed, 1 added'),
        findsOneWidget,
      );
    });

    group('on a phone', () {
      /// Fills the screen, so the next answer lands past its end.
      Future<_Fixture> openLongChat(WidgetTester tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(400, 640);
        addTearDown(tester.view.reset);
        final fixture = await _openChat(tester);
        fixture.client.answer(_output(List.filled(60, 'Before.').join(' ')));
        await _send(tester, 'First');
        return fixture;
      }

      Rect chat(WidgetTester tester) => tester.getRect(find.byType(ListView));

      testWidgets('an answer that comes with a plan shows Review', (
        tester,
      ) async {
        final fixture = await openLongChat(tester);
        fixture.client.answer(_validProposal);
        await _send(tester, 'Swap my bench');

        final review = tester.getRect(find.text('Review'));
        expect(review.bottom, lessThanOrEqualTo(chat(tester).bottom));
        expect(find.text('Not saved yet').hitTestable(), findsOneWidget);
      });

      testWidgets('a failure shows Try again', (tester) async {
        final fixture = await openLongChat(tester);
        fixture.client.fail(CoachFailureKind.unavailable);
        await _send(tester, 'And now?');
        expect(find.text('Try again').hitTestable(), findsOneWidget);
      });

      testWidgets('a long answer is read from its question down', (
        tester,
      ) async {
        final fixture = await openLongChat(tester);
        final pending = Completer<CoachClientResult>();
        fixture.client.enqueue(pending.future);
        await tester.enterText(
          find.byKey(const ValueKey('coach-input')),
          'Tell me everything',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('coach-send')));
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('Tell me everything').hitTestable(), findsOneWidget);
        pending.complete(
          CoachAnswer(output: _output(List.filled(200, 'After.').join(' '))),
        );
        await pumpWithStorage(tester);

        final question = tester.getRect(find.text('Tell me everything'));
        expect(question.top, greaterThanOrEqualTo(chat(tester).top));
        expect(question.top, lessThan(chat(tester).top + 60));
      });

      testWidgets('the keyboard makes way for the answer', (tester) async {
        final fixture = await _openChat(tester);
        final input = find.byKey(const ValueKey('coach-input'));
        bool focused() => tester.widget<TextField>(input).focusNode!.hasFocus;

        fixture.client
          ..answer(_output('One.'))
          ..answer(_output('Two.'));
        await _send(tester, 'With a hardware keyboard');
        expect(focused(), isTrue);

        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        addTearDown(tester.view.reset);
        await tester.enterText(input, 'With one on screen');
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('coach-send')));
        await pumpWithStorage(tester);
        expect(focused(), isFalse);
      });
    });

    testWidgets('a second failure shows the reply without a plan', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_output('Try this.', _editPush('Incline DB')));
      fixture.client.answer(_output('Try this one.', _editPush('Incline DB')));
      await _send(tester, 'Swap my bench');

      expect(fixture.client.requests, hasLength(2));
      expect(find.text('Try this one.'), findsOneWidget);
      expect(
        find.textContaining("suggested a plan that couldn't be used"),
        findsOneWidget,
      );
      expect(find.text('Review'), findsNothing);
    });
  });

  group('errors', () {
    // A missing key replaces the chat with the key screen instead.
    for (final kind in CoachFailureKind.values.where(
      (kind) => kind != CoachFailureKind.noKey,
    )) {
      testWidgets('${kind.name} shows its copy', (tester) async {
        final fixture = await _openChat(tester);
        fixture.client.fail(kind);
        await _send(tester, 'Hi');

        // Once, even for no connection: the notice above the chat says the
        // same and stays away.
        expect(find.text(kind.message), findsOneWidget);
        expect(
          find.text('Change key'),
          kind == CoachFailureKind.invalidKey ? findsOneWidget : findsNothing,
        );
        expect(find.text('Try again'), switch (kind) {
          CoachFailureKind.noConnection ||
          CoachFailureKind.unavailable ||
          CoachFailureKind.upstream => findsOneWidget,
          _ => findsNothing,
        });
      });
    }

    testWidgets('Try again replaces the failed turn instead of adding one', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client
        ..fail(CoachFailureKind.unavailable)
        ..answer(_output('Here you go.'));
      await _send(tester, 'Hi');
      expect(find.text(CoachFailureKind.unavailable.message), findsOneWidget);

      await tester.tap(find.text('Try again'));
      await pumpWithStorage(tester);

      expect(fixture.client.requests, hasLength(2));
      expect(find.text('Hi'), findsOneWidget);
      expect(find.text('Here you go.'), findsOneWidget);
      expect(find.text(CoachFailureKind.unavailable.message), findsNothing);
      expect(find.text('Try again'), findsNothing);
      expect(fixture.coach.entries, hasLength(2));
    });

    testWidgets('only the newest failure offers Try again', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client
        ..fail(CoachFailureKind.unavailable)
        ..answer(_output('Fine now.'));
      await _send(tester, 'First');
      expect(find.text('Try again'), findsOneWidget);

      await _send(tester, 'Second');
      // The first failure stays as a line, without a stale button.
      expect(find.text(CoachFailureKind.unavailable.message), findsOneWidget);
      expect(find.text('Fine now.'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('a rejected key offers Change key, and the question is asked '
        'again with the new one', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client
        ..fail(CoachFailureKind.invalidKey)
        ..answer(_output('Hello.'));
      await _send(tester, 'Hi');
      expect(find.text(CoachFailureKind.invalidKey.message), findsOneWidget);

      await tester.tap(find.text('Change key'));
      await pumpWithStorage(tester);
      expect(find.text('Coach key'), findsOneWidget);
      expect(find.text('Replace key'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('coach-key-input')),
        'AIzaSyReplacementKeyNotReal00000000000',
      );
      await tester.tap(find.byKey(const ValueKey('coach-key-save')));
      await pumpWithStorage(tester);

      expect(fixture.keys.value, 'AIzaSyReplacementKeyNotReal00000000000');
      expect(find.text('Coach key'), findsNothing);
      expect(find.text(CoachFailureKind.invalidKey.message), findsNothing);
      expect(find.text('Hi'), findsOneWidget);
      expect(find.text('Hello.'), findsOneWidget);
      expect(fixture.client.requests, hasLength(2));
    });

    testWidgets('a spent key quota is a plain line and the chat stays open', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client
        ..fail(CoachFailureKind.quotaExhausted)
        ..answer(_output('Back again.'));
      await _send(tester, 'Hi');

      expect(
        find.text(CoachFailureKind.quotaExhausted.message),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsNothing);
      expect(find.text('Change key'), findsNothing);
      final input = find.byKey(const ValueKey('coach-input'));
      expect(tester.widget<TextField>(input).enabled, isNot(false));

      await _send(tester, 'Once more');
      expect(find.text('Back again.'), findsOneWidget);
    });

    testWidgets('the screen opens with the notice when offline', (
      tester,
    ) async {
      final fixture = _Fixture()..online = false;
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const CoachScreen()));
      await pumpWithStorage(tester);
      expect(
        find.text(
          'The Coach needs a connection. Your plans still work offline.',
        ),
        findsOneWidget,
      );
      // Plans still read normally underneath; the chat is still usable.
      expect(find.byKey(const ValueKey('coach-input')), findsOneWidget);
    });

    testWidgets('the header names the model that answered', (tester) async {
      final fixture = await _openChat(tester);
      expect(find.text('Push Pull Legs'), findsOneWidget);
      // There is no daily counter: the limit is Google's, on the user's key.
      expect(find.textContaining('left today'), findsNothing);

      fixture.client.answer(_output('One.'), model: 'gemini-3.5-flash-lite');
      await _send(tester, 'Hi');
      expect(
        find.text('Push Pull Legs · Gemini 3.5 Flash-Lite'),
        findsOneWidget,
      );

      // A fallback answer names the model that actually answered.
      fixture.client.answer(_output('Two.'), model: 'gemini-3.1-flash-lite');
      await _send(tester, 'Again');
      expect(
        find.text('Push Pull Legs · Gemini 3.1 Flash-Lite'),
        findsOneWidget,
      );
    });
  });

  group('the key', () {
    Future<_Fixture> openWithoutKey(WidgetTester tester) async {
      final fixture = _Fixture();
      fixture.keys.value = null;
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const CoachScreen()));
      await pumpWithStorage(tester);
      return fixture;
    }

    Future<void> paste(WidgetTester tester, String text) async {
      await tester.enterText(
        find.byKey(const ValueKey('coach-key-input')),
        text,
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('coach-key-save')));
      await pumpWithStorage(tester);
    }

    testWidgets('without a key the Coach explains and asks for one', (
      tester,
    ) async {
      await openWithoutKey(tester);

      expect(find.text('Add your own key'), findsOneWidget);
      expect(
        find.textContaining('your own free Google AI Studio key'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          "OpenGym doesn't provide one, and never sees yours",
        ),
        findsOneWidget,
      );
      expect(find.text('Get a free key'), findsOneWidget);
      expect(find.byKey(const ValueKey('coach-key-input')), findsOneWidget);
      expect(find.text('Save key'), findsOneWidget);
      expect(
        find.textContaining('straight from this phone to Google'),
        findsOne,
      );
      // No chat until there is a key.
      expect(find.byKey(const ValueKey('coach-input')), findsNothing);
      expect(find.text('What should we work on?'), findsNothing);
    });

    testWidgets('the link opens Google AI Studio', (tester) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      final opened = <Uri>[];
      await tester.pumpWidget(
        fixture.app(
          Scaffold(
            body: CoachKeyIntro(
              openLink: (uri) async {
                opened.add(uri);
                return true;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const ValueKey('coach-key-link')));
      await tester.pump();

      expect(opened.single.toString(), 'https://aistudio.google.com/apikey');
    });

    testWidgets('the field hides the key until asked', (tester) async {
      await openWithoutKey(tester);
      TextField field() => tester.widget<TextField>(
        find.byKey(const ValueKey('coach-key-input')),
      );

      expect(field().obscureText, isTrue);
      await tester.tap(find.byKey(const ValueKey('coach-key-visibility')));
      await tester.pump();
      expect(field().obscureText, isFalse);
    });

    testWidgets('pasting from the clipboard fills the field', (tester) async {
      await openWithoutKey(tester);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData'
                ? <String, dynamic>{'text': '  $kTestCoachKey  '}
                : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.tap(find.byKey(const ValueKey('coach-key-paste')));
      await tester.pump();
      await tester.pump();

      expect(
        tester
            .widget<TextField>(find.byKey(const ValueKey('coach-key-input')))
            .controller!
            .text,
        kTestCoachKey,
      );
    });

    testWidgets('something that is not a key is refused with a reason', (
      tester,
    ) async {
      final fixture = await openWithoutKey(tester);
      await paste(tester, 'not a key');

      expect(find.textContaining("doesn't look like a key"), findsOneWidget);
      expect(fixture.keys.value, isNull);
      expect(find.byKey(const ValueKey('coach-key-input')), findsOneWidget);
    });

    testWidgets('an empty field asks for the key', (tester) async {
      await openWithoutKey(tester);
      await tester.tap(find.byKey(const ValueKey('coach-key-save')));
      await pumpWithStorage(tester);

      expect(find.text('Paste your key.'), findsOneWidget);
    });

    testWidgets('a saved key opens the chat and is used for the next turn', (
      tester,
    ) async {
      final fixture = await openWithoutKey(tester);
      await paste(tester, '  $kTestCoachKey  ');

      expect(fixture.keys.value, kTestCoachKey);
      expect(find.byKey(const ValueKey('coach-key-input')), findsNothing);
      expect(find.text('What should we work on?'), findsOneWidget);
      // A credential doesn't stay in a field that outlives the save.
      expect(find.text(kTestCoachKey), findsNothing);

      fixture.client.answer(_output('Ready.'));
      await _send(tester, 'Hi');
      expect(find.text('Ready.'), findsOneWidget);
    });

    testWidgets('a key that cannot be stored says so and stays on the screen', (
      tester,
    ) async {
      final fixture = await openWithoutKey(tester);
      fixture.keys.failing = true;
      await paste(tester, kTestCoachKey);

      expect(find.textContaining("couldn't be saved"), findsOneWidget);
      expect(find.byKey(const ValueKey('coach-key-input')), findsOneWidget);
      expect(fixture.coach.keyState, CoachKeyState.missing);
    });

    testWidgets('a key already saved goes straight to the chat', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      await tester.pumpWidget(fixture.app(const CoachScreen()));
      await pumpWithStorage(tester);

      expect(fixture.coach.keyState, CoachKeyState.present);
      expect(find.text('Add your own key'), findsNothing);
      expect(find.byKey(const ValueKey('coach-input')), findsOneWidget);
    });

    testWidgets('a missing key found while sending shows the key screen', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.fail(CoachFailureKind.noKey);
      await _send(tester, 'Hi');

      expect(fixture.coach.keyState, CoachKeyState.missing);
      expect(find.text('Add your own key'), findsOneWidget);
    });

    testWidgets('removing the key in the sheet brings back the key screen', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.fail(CoachFailureKind.invalidKey);
      await _send(tester, 'Hi');
      await tester.tap(find.text('Change key'));
      await pumpWithStorage(tester);

      await tester.tap(find.byKey(const ValueKey('coach-key-remove')));
      await pumpWithStorage(tester);

      expect(fixture.keys.value, isNull);
      expect(find.text('Add your own key'), findsOneWidget);
    });

    testWidgets('the Settings row shows, replaces, and removes the key', (
      tester,
    ) async {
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
      expect(find.text('Replace key'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('coach-key-input')),
        'AIzaSyReplacementKeyNotReal00000000000',
      );
      await tester.tap(find.byKey(const ValueKey('coach-key-save')));
      await pumpWithStorage(tester);
      expect(fixture.keys.value, 'AIzaSyReplacementKeyNotReal00000000000');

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

    testWidgets('the Settings row is hidden while the Coach is off', (
      tester,
    ) async {
      final fixture = _Fixture();
      addTearDown(fixture.dispose);
      final settings = SettingsProvider();
      final updates = _InstalledVersion();
      addTearDown(settings.dispose);
      addTearDown(updates.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>.value(value: settings),
            ChangeNotifierProvider<UpdateProvider>.value(value: updates),
            ChangeNotifierProvider<CoachProvider>.value(value: fixture.coach),
          ],
          child: MaterialApp(
            theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
            home: const SettingsScreen(),
          ),
        ),
      );
      await pumpWithStorage(tester);

      expect(settings.coachEnabled, isFalse);
      expect(find.text('Coach key'), findsNothing);
    });

    test('a key saved for one account is not read for the next', () async {
      final splits = SplitProvider(userIdProvider: () => 'a');
      var owner = 'a';
      final coach = CoachProvider(
        splitProvider: splits,
        client: FakeCoachClient(),
        keyStore: _OwnerKeys(() => owner),
        userIdProvider: () => owner,
      );
      addTearDown(() {
        coach.dispose();
        splits.dispose();
      });
      expect(await coach.saveKey(kTestCoachKey), isNull);
      await coach.loadKey();
      expect(coach.keyState, CoachKeyState.present);

      owner = 'b';
      coach.resetForAccount();
      await Future<void>.delayed(Duration.zero);
      expect(coach.keyState, CoachKeyState.missing);
    });
  });

  group('inside the app shell', () {
    testWidgets('the Coach opens over Home with the navigation in view', (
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
      expect(find.textContaining('your 2 plans in Push Pull Legs'), findsOne);

      // Another tab keeps the Coach under Home; tapping Home again closes it.
      final nav = find.byType(AppBottomNav);
      await tester.tap(
        find.descendant(of: nav, matching: find.text('History')),
      );
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen), findsNothing);
      await tester.tap(find.descendant(of: nav, matching: find.text('Home')));
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen), findsOneWidget);
      await tester.tap(find.descendant(of: nav, matching: find.text('Home')));
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen, skipOffstage: false), findsNothing);

      // System back closes the Coach rather than leaving the app.
      await tester.tap(find.byKey(const ValueKey('coach-button')));
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen), findsOneWidget);
      await tester.binding.handlePopRoute();
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen, skipOffstage: false), findsNothing);
      expect(find.byType(AppShell), findsOneWidget);
      // Back from another tab lands on normal Home, not a hidden Coach layer.
      await tester.tap(find.byKey(const ValueKey('coach-button')));
      await pumpWithStorage(tester);
      await tester.tap(
        find.descendant(of: nav, matching: find.text('History')),
      );
      await pumpWithStorage(tester);
      await tester.binding.handlePopRoute();
      await pumpWithStorage(tester);
      expect(find.byType(CoachScreen, skipOffstage: false), findsNothing);
      expect(find.byKey(const ValueKey('coach-button')), findsOneWidget);
    });
  });

  group('proposals', () {
    testWidgets(
      'added plan review visibly defaults and selects a starting slot',
      (tester) async {
        final start = await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: _userId);
          final repo = TrainingBlockRepository(ownerId: () => _userId);
          final block = await repo.createBlock(
            splitId: kSplitId,
            name: 'Strength',
            weekCount: 2,
          );
          return HiveService.startingWeeksForBlock(kSplitId, block.id).last.id;
        });
        final fixture = await _openChat(tester);
        fixture.client.answer(_validProposal);
        await _send(tester, 'Add legs');
        await tester.tap(find.text('Review'));
        await pumpWithStorage(tester);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('coach-start-Legs')),
          240,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('Starts at Block 1 · Week 1'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('coach-start-Legs')));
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
        final added = HiveService.getPlans(
          splitId: kSplitId,
        ).singleWhere((p) => p.name == 'Legs');
        expect(
          HiveService.progressForPlan(kSplitId, added.id!)!.activeWeekId,
          start,
        );
      },
    );

    testWidgets(
      'reviewed default start survives a block reorder before apply',
      (tester) async {
        final ids = await tester.runAsync(() async {
          await TrainingBlockMigration().normalize(ownerId: _userId);
          final repo = TrainingBlockRepository(ownerId: () => _userId);
          final original = repo.blocksForSplit(kSplitId).single;
          final firstWeek = repo.weeksForBlock(kSplitId, original.id).single.id;
          final second = await repo.createBlock(
            splitId: kSplitId,
            name: 'Strength',
            weekCount: 1,
          );
          return (original.id, second.id, firstWeek);
        });
        final fixture = await _openChat(tester);
        fixture.client.answer(_validProposal);
        await _send(tester, 'Add legs');
        await tester.tap(find.text('Review'));
        await pumpWithStorage(tester);
        await tester.scrollUntilVisible(
          find.byKey(const ValueKey('coach-start-Legs')),
          240,
          scrollable: find.byType(Scrollable).last,
        );
        expect(find.text('Starts at Block 1 · Week 1'), findsOneWidget);
        await tester.runAsync(
          () => TrainingBlockRepository(
            ownerId: () => _userId,
          ).reorderBlocks(kSplitId, [ids!.$2, ids.$1]),
        );
        await tester.tap(find.byKey(const ValueKey('coach-apply')));
        await tester.pump();
        await fixture.applier.complete(tester);
        await pumpWithStorage(tester);
        final added = HiveService.getPlans(
          splitId: kSplitId,
        ).singleWhere((p) => p.name == 'Legs');
        expect(
          HiveService.progressForPlan(kSplitId, added.id!)!.activeWeekId,
          ids!.$3,
        );
      },
    );

    testWidgets('review shows the diff and apply writes it', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench and add legs');

      await tester.tap(find.text('Review'));
      await pumpWithStorage(tester);
      expect(find.text('Review changes'), findsOneWidget);
      expect(find.text('3 of 3 changes selected'), findsOneWidget);
      expect(find.text('Incline Dumbbell Press'), findsOneWidget);
      expect(find.text('2 × 10 · 22.5 kg'), findsOneWidget);
      expect(find.text('Bench Press'), findsOneWidget);
      expect(find.text('2 × 8 · 60 kg'), findsOneWidget);
      expect(find.text('New plan'), findsOneWidget);

      // The kind of change is a word, with colour only as a second cue.
      final context = tester.element(find.text('Bench Press'));
      expect(
        tester.widget<Text>(find.text('Remove')).style!.color,
        errorColor(context),
      );
      expect(
        tester.widget<Text>(find.text('Add')).style!.color,
        accentColor(context),
      );
      expect(find.text('Apply'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('coach-apply')));
      await tester.pump();
      expect(find.bySemanticsLabel('Applying'), findsOneWidget);
      await fixture.applier.complete(tester);
      await pumpWithStorage(tester);

      expect(find.byType(CoachScreen), findsNothing);
      expect(find.byType(_Home), findsOneWidget);
      expect(find.text('Plans updated'), findsOneWidget);
      final push = HiveService.getPlanById('a')!;
      expect(push.exercises.single.name, 'Incline Dumbbell Press');
      expect(
        HiveService.getPlans(splitId: kSplitId).map((plan) => plan.name),
        containsAll(['Push', 'Pull', 'Legs']),
      );
      final item = fixture.coach.entries.last.proposal!;
      expect(item.status, CoachProposalStatus.applied);
    });

    testWidgets('apply writes only the kept changes', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench and add legs');
      await tester.tap(find.text('Review'));
      await pumpWithStorage(tester);

      // Skipping the removal keeps Bench Press next to the new exercise.
      await tester.tap(find.text('Bench Press'));
      await tester.pump();
      expect(find.text('2 of 3 changes selected'), findsOneWidget);
      expect(find.text('Skipped'), findsOneWidget);
      expect(find.text('1 of 2 changes selected'), findsOneWidget);
      expect(find.text('Apply 2 of 3'), findsOneWidget);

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
      expect(
        HiveService.getPlans(splitId: kSplitId).map((plan) => plan.name),
        containsAll(['Push', 'Pull', 'Legs']),
      );
      final item = fixture.coach.entries.last.proposal!;
      expect(item.status, CoachProposalStatus.applied);
      expect(item.appliedPartly, isTrue);
    });

    testWidgets('apply is off until the kept changes fit together', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench');
      await tester.tap(find.text('Review'));
      await pumpWithStorage(tester);
      ElevatedButton apply() => tester.widget<ElevatedButton>(
        find.byKey(const ValueKey('coach-apply')),
      );

      // Without its replacement, removing Bench Press empties Push.
      await tester.tap(find.text('Incline Dumbbell Press'));
      await tester.pump();
      expect(
        find.text('Push would have no exercises. Keep at least one.'),
        findsOneWidget,
      );
      expect(apply().onPressed, isNull);

      await tester.tap(find.text('Select all'));
      await tester.pump();
      expect(find.text('3 of 3 changes selected'), findsOneWidget);
      expect(apply().onPressed, isNotNull);

      await tester.tap(find.text('Clear all'));
      await tester.pump();
      expect(find.text('0 of 3 changes selected'), findsOneWidget);
      expect(find.text('Select at least one change to apply.'), findsOne);
      expect(apply().onPressed, isNull);
    });

    testWidgets('discard writes nothing', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench');

      await tester.tap(find.text('Review'));
      await pumpWithStorage(tester);
      await tester.tap(find.text('Discard'));
      await pumpWithStorage(tester);

      expect(find.byType(CoachScreen), findsOneWidget);
      expect(find.text('Discarded'), findsOneWidget);
      expect(
        HiveService.getPlanById('a')!.exercises.single.name,
        'Bench Press',
      );
    });

    testWidgets('a stale proposal offers Ask again with a fresh context', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench');

      // The user edits the plan after the Coach saw it.
      await tester.runAsync(() async {
        final push = HiveService.getPlanById('a')!;
        await HiveService.upsertPlan(push.copyWith(name: 'Push day'));
      });

      await tester.tap(find.text('Review'));
      await pumpWithStorage(tester);
      expect(find.text('Review changes'), findsNothing);
      expect(
        find.text('Plans changed. Ask again with the latest?'),
        findsOneWidget,
      );

      fixture.client.answer(_output('Updated for your latest plans.'));
      await tester.tap(find.text('Ask again'));
      await pumpWithStorage(tester);

      expect(fixture.client.requests, hasLength(2));
      final again = fixture.client.requests.last;
      expect(
        again.messages.last.content,
        allOf(
          startsWith('[App: the plans changed after your last proposal'),
          endsWith('\nSwap my bench'),
        ),
      );
      final plans = again.context['plans'] as List;
      expect((plans.first as Map)['name'], 'Push day');
      expect(find.text('Updated for your latest plans.'), findsOneWidget);
      expect(
        fixture.coach.entries
            .where((entry) => entry.role == CoachEntryRole.user)
            .map((entry) => entry.text),
        ['Swap my bench', 'Swap my bench'],
      );
      expect(
        HiveService.getPlanById('a')!.exercises.single.name,
        'Bench Press',
      );
    });

    testWidgets('apply refuses a proposal that went stale on screen', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_validProposal);
      await _send(tester, 'Swap my bench');
      await tester.tap(find.text('Review'));
      await pumpWithStorage(tester);

      await tester.runAsync(() async {
        final pull = HiveService.getPlanById('b')!;
        await HiveService.upsertPlan(pull.copyWith(name: 'Back'));
      });
      await tester.tap(find.byKey(const ValueKey('coach-apply')));
      await tester.pump();
      await fixture.applier.complete(tester);
      await pumpWithStorage(tester);

      expect(find.byType(CoachScreen), findsOneWidget);
      expect(
        find.text('Plans changed. Ask again with the latest?'),
        findsOneWidget,
      );
      expect(
        HiveService.getPlanById('a')!.exercises.single.name,
        'Bench Press',
      );
    });
  });

  group('conversation lifetime', () {
    testWidgets('changing the active split starts a new conversation', (
      tester,
    ) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_output('Hello.'));
      await _send(tester, 'Hi');
      expect(find.text('Hello.'), findsOneWidget);

      await tester.runAsync(() => fixture.splits.createSplit('Upper lower'));
      await pumpWithStorage(tester);

      expect(fixture.coach.isEmpty, isTrue);
      expect(find.text('Hello.'), findsNothing);
      expect(find.text('What should we work on?'), findsOneWidget);
      expect(find.text('Upper lower'), findsOneWidget);
    });

    testWidgets('a reply for an abandoned split is dropped', (tester) async {
      final fixture = await _openChat(tester);
      final pending = Completer<CoachClientResult>();
      fixture.client.enqueue(pending.future);
      await tester.enterText(find.byKey(const ValueKey('coach-input')), 'Hi');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('coach-send')));
      await tester.pump();

      await tester.runAsync(() => fixture.splits.createSplit('Upper lower'));
      pending.complete(CoachAnswer(output: _output('Too late.')));
      await pumpWithStorage(tester);

      expect(fixture.coach.isEmpty, isTrue);
      expect(fixture.coach.sending, isFalse);
      expect(find.text('Too late.'), findsNothing);
    });

    testWidgets('an account change clears the conversation', (tester) async {
      final fixture = await _openChat(tester);
      fixture.client.answer(_output('Hello.'), model: 'gemini-3.5-flash-lite');
      await _send(tester, 'Hi');

      // The next account sees neither the conversation nor this one's model.
      fixture.userId = 'someone-else';
      fixture.coach.resetForAccount();
      await pumpWithStorage(tester);

      expect(fixture.coach.isEmpty, isTrue);
      expect(fixture.coach.model, isNull);
      expect(find.text('Hello.'), findsNothing);
    });
  });
}

class _InstalledVersion extends UpdateProvider {
  @override
  Future<void> loadInstalledVersion() async {}
}

/// One key per owner, as `SecureCoachKeyStore` keeps them.
class _OwnerKeys implements CoachKeyStore {
  final String Function() _owner;
  final Map<String, String> _values = {};

  _OwnerKeys(this._owner);

  @override
  Future<String?> read() async => _values[_owner()];

  @override
  Future<void> write(String key) async => _values[_owner()] = key;

  @override
  Future<void> delete() async => _values.remove(_owner());
}
