// Runs under flutter_test, but lives outside test/ so CI does not run it.
// ignore_for_file: invalid_use_of_visible_for_testing_member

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
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/widgets/coach/coach_ask_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test/support/coach_fixtures.dart';
import '../../test/support/coach_keys.dart';
import '../../test/support/hive_test_harness.dart';
import '../../test/support/pump_with_storage.dart';
import 'sheet_preview.dart';

/// Renders the Coach's screen and sheets with realistic data. Run with
/// `--dart-define=SHEETS_PREVIEW=true` to write PNGs to build/previews/sheets.
const String _user = 'coach-preview-user';
final DateTime _today = DateTime(2026, 10, 9, 18);

class _Client implements CoachClient {
  Map<String, Object?> next = const {};
  String? draft;

  @override
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async {
    if (draft case final draft?) {
      onOutput!(draft);
      await abort;
    }
    return CoachAnswer(
      output: jsonEncode({'proposal': null, ...next}),
      model: 'gemini-3.5-flash-lite',
    );
  }
}

void main() {
  final harness = HiveTestHarness();
  late _Client client;
  late SplitProvider splits;
  late CoachProvider coach;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await harness.open(includeSplits: true);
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
        template('Bench Press', [(5, 80), (5, 80), (5, 80)]),
        template('Overhead Press', [(8, 40), (8, 40), (8, 40)]),
        template('Lateral Raise', [(15, 10), (15, 10)]),
      ], position: 0).copyWith(userId: _user, dirty: false),
      'b': plan('b', 'Legs', [
        template('Squat', [(5, 100), (5, 100), (5, 100)]),
        template('Leg Curl', [(12, 45), (12, 45)]),
      ], position: 1).copyWith(userId: _user, dirty: false),
    });
    final sessions = <WorkoutSession>[
      for (var day = 2; day < 60; day += 4)
        session(DateTime(2026, 10, 9 - day, 9), {
          'Bench Press': [(5, 80), (5, 80), (5, 80)],
          'Squat': [(5, 100 - (day ~/ 6) * 2.5), (5, 100 - (day ~/ 6) * 2.5)],
        }),
    ];
    client = _Client();
    splits = SplitProvider(userIdProvider: () => _user);
    coach = CoachProvider(
      splitProvider: splits,
      client: client,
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

  Future<void> preview(
    WidgetTester tester,
    String name, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
    void Function(BuildContext context)? open,
    Future<void> Function()? interact,
  }) => previewSurface(
    tester,
    name: name,
    brightness: brightness,
    textScale: textScale,
    accent: const Color(0xFF00A2FF),
    wrap:
        (app) => MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: splits),
            ChangeNotifierProvider.value(value: coach),
          ],
          child: app,
        ),
    open:
        open ??
        (context) => Navigator.of(
          context,
        ).push(MaterialPageRoute<void>(builder: (_) => const CoachScreen())),
    interact: () async {
      await pumpWithStorage(tester);
      await interact?.call();
    },
  );

  Future<void> ask(
    WidgetTester tester,
    String text,
    Map<String, Object?> answer,
  ) async {
    client.next = answer;
    await tester.enterText(find.byKey(const ValueKey('coach-input')), text);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('coach-send')));
    await pumpWithStorage(tester);
    FocusManager.instance.primaryFocus?.unfocus();
    await pumpWithStorage(tester);
  }

  const squat = {
    'reply':
        'Your squat is climbing nicely:\n'
        '- Estimated max is **116.5 kg**, up from 93.5 kg in August.\n'
        '- You train it about every 4 days, which is plenty.\n\n'
        'Bench is the one to look at. It has been at **80 kg** all block.',
    'charts': [
      {'exercise': 'Squat', 'metric': 'strength'},
    ],
    'followUps': ['Fix my bench', 'Is my leg volume enough?'],
  };
  const fix = {
    'reply':
        'Bench has sat at **80 kg** for 8 weeks. I would drop to **72.5 kg** '
        'and work up to 3 sets of 8 before adding weight again.',
    'proposal': {
      'target': 'active_split',
      'newSplitName': null,
      'plans': [
        {
          'ref': 'p1',
          'name': 'Push',
          'exercises': [
            {
              'name': 'Bench Press',
              'sets': [
                {'reps': 8, 'weight': 72.5},
                {'reps': 8, 'weight': 72.5},
                {'reps': 8, 'weight': 72.5},
              ],
              'note': null,
              'custom': false,
            },
            {
              'name': 'Overhead Press',
              'sets': [
                {'reps': 8, 'weight': 40},
                {'reps': 8, 'weight': 40},
                {'reps': 8, 'weight': 40},
              ],
              'note': null,
              'custom': false,
            },
            {
              'name': 'Lateral Raise',
              'sets': [
                {'reps': 15, 'weight': 10},
                {'reps': 15, 'weight': 10},
              ],
              'note': null,
              'custom': false,
            },
          ],
        },
      ],
      'removePlanRefs': <String>[],
    },
    'remember': ['Wants to bench 100 kg by summer.'],
    'followUps': ['Why 8 reps?'],
  };

  for (final brightness in Brightness.values) {
    testWidgets('welcome, ${brightness.name}', (tester) async {
      await preview(tester, 'coach_welcome', brightness: brightness);
    });

    testWidgets('an answer with a chart, ${brightness.name}', (tester) async {
      await preview(
        tester,
        'coach_answer',
        brightness: brightness,
        interact: () => ask(tester, 'How is my squat going?', squat),
      );
    });

    testWidgets('a proposal, ${brightness.name}', (tester) async {
      await preview(
        tester,
        'coach_proposal',
        brightness: brightness,
        interact: () async {
          await ask(tester, 'Fix my bench', fix);
          expect(coach.entries.last.proposal, isNotNull);
        },
      );
    });

    testWidgets('the menu, ${brightness.name}', (tester) async {
      await preview(
        tester,
        'coach_menu',
        brightness: brightness,
        interact: () async {
          await ask(tester, 'How is my squat going?', squat);
          await tester.tap(find.byKey(const ValueKey('coach-menu')));
          await tester.pumpAndSettle();
        },
      );
    });

    testWidgets('about you, ${brightness.name}', (tester) async {
      await coach.saveProfile(
        const CoachProfile(
          goal: 'Build muscle',
          days: 4,
          minutes: 60,
          limits: 'Sore left shoulder',
          notes: ['Trains at home on Sundays.'],
        ),
      );
      await preview(
        tester,
        'coach_about_you',
        brightness: brightness,
        interact: () async {
          await tester.tap(find.byKey(const ValueKey('coach-menu')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('About you'));
          await tester.pumpAndSettle();
        },
      );
    });

    testWidgets('past chats, ${brightness.name}', (tester) async {
      await preview(
        tester,
        'coach_chats',
        brightness: brightness,
        interact: () async {
          for (final question in ['How is my squat going?', 'Fix my bench']) {
            await ask(tester, question, squat);
            await tester.tap(find.byKey(const ValueKey('coach-new-chat')));
            await pumpWithStorage(tester);
          }
          await tester.tap(find.byKey(const ValueKey('coach-menu')));
          await tester.pumpAndSettle();
          await tester.tap(find.text('Past chats'));
          await tester.pumpAndSettle();
        },
      );
    });

    testWidgets('ask about an exercise, ${brightness.name}', (tester) async {
      await preview(
        tester,
        'coach_ask',
        brightness: brightness,
        open: (context) => showCoachAskSheet(context, exercise: 'Bench Press'),
      );
    });
  }

  testWidgets('writing', (tester) async {
    await preview(
      tester,
      'coach_writing',
      interact: () async {
        client.draft =
            '{"lookups":[],"reply":"Bench has sat at **80 kg** for 8 weeks.",'
            '"proposal":{';
        await tester.enterText(
          find.byKey(const ValueKey('coach-input')),
          'Fix my bench',
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('coach-send')));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
      },
    );
    coach.stop();
    await pumpWithStorage(tester);
  });

  testWidgets('large text', (tester) async {
    await preview(
      tester,
      'coach_large_text',
      textScale: 1.6,
      interact: () => ask(tester, 'Fix my bench', fix),
    );
  });
}
