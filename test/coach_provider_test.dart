import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_chat.dart';
import 'package:gymapp/models/coach_profile.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/coach_provider.dart';
import 'package:gymapp/providers/split_provider.dart';
import 'package:gymapp/services/coach/coach_applier.dart';
import 'package:gymapp/services/coach/coach_client.dart';
import 'package:gymapp/services/coach/coach_context_builder.dart';
import 'package:gymapp/services/coach/coach_memory.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Session, User;

import 'support/coach_fixtures.dart';
import 'support/coach_keys.dart';
import 'support/hive_test_harness.dart';

const String _user = 'coach-user';

typedef _Answer =
    FutureOr<CoachClientResult> Function(
      void Function(String output) write,
      Future<void> abort,
    );

/// Answers from a script and records every request.
class _Client implements CoachClient {
  final List<CoachRequest> requests = [];
  final List<_Answer> _script = [];

  void add(_Answer answer) => _script.add(answer);

  void answer(Map<String, Object?> output) =>
      add((_, _) => CoachAnswer(output: jsonEncode(output), model: 'model-a'));

  void fail(CoachFailureKind kind) => add((_, _) => CoachFailure(kind));

  @override
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async {
    requests.add(request);
    return _script.removeAt(0)(onOutput!, abort!);
  }
}

/// Storage that can't be read while [failing], and answers late while [held].
class _PatchyMemory extends SessionCoachMemory {
  bool failing = false;
  Completer<void>? held;

  @override
  Future<CoachProfile> profile(String owner) async {
    if (failing) throw StateError('storage unavailable');
    final stored = await super.profile(owner);
    await held?.future;
    return stored;
  }
}

Map<String, Object?> _reply(
  String text, {
  Object? proposal,
  Map<String, Object?> extras = const {},
}) => {'lookups': <Object>[], 'reply': text, 'proposal': proposal, ...extras};

Map<String, Object?> _lookup(List<Map<String, Object?>> lookups) => {
  'lookups': lookups,
  'reply': '',
  'proposal': null,
};

/// Pull's rows at [weight], as a change to `p2`.
Map<String, Object?> _rows(double weight, {String name = 'Barbell Row'}) => {
  'target': 'active_split',
  'newSplitName': null,
  'plans': [
    {
      'ref': 'p2',
      'name': 'Pull',
      'exercises': [
        {
          'name': name,
          'sets': [
            {'reps': 10, 'weight': weight},
          ],
          'note': null,
          'custom': false,
        },
      ],
    },
  ],
  'removePlanRefs': <String>[],
};

void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-publishable-key',
    );
    await harness.open(includeSplits: true);
  });
  tearDownAll(harness.close);

  late _Client client;
  late SplitProvider splits;
  late MemoryCoachKeyStore keys;
  late CoachMemory memory;
  late String? owner;
  late CoachProvider coach;
  late List<WorkoutSession> history;

  CoachContext context(Split split) => const CoachContextBuilder().build(
    split: split,
    splits: splits.splits,
    plans: HiveService.getPlans(splitId: split.id),
    sessions: history,
    now: DateTime(2026, 10, 9, 18),
    weightUnit: coach.weightUnit,
    profile: coach.profile,
  );

  CoachProvider create() => CoachProvider(
    splitProvider: splits,
    client: client,
    keyStore: keys,
    memory: memory,
    userIdProvider: () => owner,
    contextSource: context,
    probeConnection: () async => true,
  );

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
    await HiveService.putPlansRaw({
      for (final item in [
        plan('a', 'Push', [
          template('Bench Press', [(8, 60)]),
        ], position: 0),
        plan('b', 'Pull', [
          template('Barbell Row', [(10, 50)]),
        ], position: 1),
      ])
        item.id!: item.copyWith(userId: _user, dirty: false),
    });
    history = [
      for (var week = 0; week < 6; week++)
        session(DateTime(2026, 10, 8 - week * 7, 9), {
          'Bench Press': [(8, 60)],
          'Squat': [(5, 100.0 - week * 2.5)],
        }),
    ];
    client = _Client();
    splits = SplitProvider(userIdProvider: () => _user);
    keys = MemoryCoachKeyStore(kTestCoachKey);
    memory = SessionCoachMemory();
    owner = _user;
    coach = create();
  });

  tearDown(() {
    coach.dispose();
    splits.dispose();
  });

  List<CoachMessage> lastMessages() => client.requests.last.messages;

  group('looking things up', () {
    test('the phone answers from the log, then the Coach replies', () async {
      client
        ..answer(
          _lookup([
            {'type': 'exercise_history', 'exercise': 'Squat'},
          ]),
        )
        ..answer(_reply('Up 12.5 kg.'));
      await coach.send('How is my squat?');

      expect(client.requests, hasLength(2));
      final round = client.requests.last.lookups.single;
      expect(round.results.single['exercise'], 'Squat');
      expect(round.results.single['timesTrained'], 6);
      expect(coach.entries.last.text, 'Up 12.5 kg.');
      // Only the question and the answer are part of the chat.
      expect(coach.entries, hasLength(2));
    });

    test('it says what it is checking while it does', () async {
      final seen = <String?>[];
      coach.progress.addListener(
        () => seen.add(coach.progress.value.lookingUp),
      );
      client
        ..answer(
          _lookup([
            {'type': 'exercise_history', 'exercise': 'squat'},
          ]),
        )
        ..add((write, _) {
          // The next call starts from nothing: the line stays until the
          // reply begins.
          write('');
          return CoachAnswer(output: jsonEncode(_reply('Fine.')));
        });
      await coach.send('How is my squat?');
      expect(seen.last, 'Checking your Squat history');
    });

    test('a third round is refused, and asked for an answer instead', () async {
      final more = _lookup([
        {'type': 'records'},
      ]);
      client
        ..answer(more)
        ..answer(more)
        ..answer(more)
        ..answer(_reply('Here is what I have.'));
      await coach.send('Tell me everything');

      expect(client.requests, hasLength(4));
      expect(client.requests.last.lookups, hasLength(kCoachMaxLookupRounds));
      expect(client.requests.last.retry, isNotNull);
      expect(coach.entries.last.text, 'Here is what I have.');
    });

    test('a plan corrected after a lookup keeps what was looked up', () async {
      client
        ..answer(
          _lookup([
            {'type': 'records'},
          ]),
        )
        ..answer(_reply('Here.', proposal: _rows(55, name: 'Barbel Rwo')))
        ..answer(_reply('Here.', proposal: _rows(55)));
      await coach.send('Bump my rows');

      expect(client.requests.last.lookups, hasLength(1));
      expect(client.requests.last.retry!.errors.single, contains('library'));
      expect(coach.entries.last.proposal, isNotNull);
    });
  });

  group('the answer as it is written', () {
    test('the draft grows and becomes the answer', () async {
      final drafts = <(CoachStage, String)>[];
      coach.progress.addListener(() {
        final now = coach.progress.value;
        drafts.add((now.stage, now.draft));
      });
      client.add((write, _) {
        write('');
        write('{"lookups":[],"reply":"Ro');
        write('{"lookups":[],"reply":"Rows up.","proposal":{"tar');
        return CoachAnswer(
          output: jsonEncode(_reply('Rows up.', proposal: _rows(55))),
        );
      });
      await coach.send('Bump my rows');

      expect(drafts, [
        (CoachStage.replying, 'Ro'),
        (CoachStage.planning, 'Rows up.'),
      ]);
      expect(coach.entries.last.streamed, isTrue);
    });

    test('a correction keeps the reply already read on screen', () async {
      final drafts = <String>[];
      coach.progress.addListener(() => drafts.add(coach.progress.value.draft));
      client
        ..add((write, _) {
          write('{"reply":"First words');
          return CoachAnswer(
            output: jsonEncode(
              _reply('First words', proposal: _rows(55, name: 'Nope')),
            ),
          );
        })
        ..add((write, _) {
          write('');
          write('{"reply":"Second');
          return CoachAnswer(
            output: jsonEncode(_reply('Second words', proposal: _rows(55))),
          );
        });
      await coach.send('Bump my rows');
      expect(drafts.toSet(), {'First words'});
      expect(coach.entries.last.text, 'Second words');
    });

    test('Stop ends the call and gives the question back', () async {
      var aborted = false;
      client.add((write, abort) async {
        write('{"reply":"Well');
        await abort;
        aborted = true;
        return CoachAnswer(output: jsonEncode(_reply('Too late')));
      });
      final sent = coach.send('A question');
      await pumpEventQueue();
      expect(coach.sending, isTrue);

      final question = coach.stop();
      expect(question!.text, 'A question');
      await sent;
      expect(aborted, isTrue);
      expect(coach.sending, isFalse);
      expect(coach.entries, isEmpty);
      expect(coach.stop(), isNull);
    });
  });

  group('what earlier turns say', () {
    Future<void> propose([double weight = 55]) async {
      client.answer(_reply('Rows up.', proposal: _rows(weight)));
      await coach.send('Bump my rows');
    }

    Future<String> next() async {
      client.answer(_reply('OK.'));
      await coach.send('Make it four sets');
      return lastMessages().last.content;
    }

    test('a proposal still open is said to be so', () async {
      await propose();
      expect(
        await next(),
        allOf(
          contains('has not been applied'),
          endsWith('\nMake it four sets'),
        ),
      );
    });

    test('so is one that was applied, or discarded', () async {
      await propose();
      expect(await coach.apply(coach.entries.last), isA<CoachApplied>());
      expect(await next(), contains('was applied'));

      await propose(57.5);
      coach.discard(coach.entries.last);
      expect(await next(), contains('discarded'));
    });

    test('a question without a proposal behind it goes as it is', () async {
      client.answer(_reply('Hello.'));
      await coach.send('Hi');
      expect(await next(), 'Make it four sets');
    });

    test('photos go once, and later turns say there were some', () async {
      final photo = CoachImage(
        bytes: Uint8List.fromList([1]),
        mimeType: 'image/png',
      );
      client.answer(_reply('Copied.'));
      await coach.send('Copy this', images: [photo]);
      expect(client.requests.single.images, [photo]);

      await next();
      expect(client.requests.last.images, isEmpty);
      expect(
        lastMessages().first.content,
        startsWith('Copy this\n[App: with 1 photo, not attached again.]'),
      );
    });
  });

  group('charts, and what it remembers', () {
    test('a chart is drawn from the log, never from the model', () async {
      client.answer(
        _reply(
          'Up.',
          extras: {
            'charts': [
              {'exercise': 'squat', 'metric': 'strength'},
              {'exercise': 'Deadlift', 'metric': 'strength'},
            ],
          },
        ),
      );
      await coach.send('Is my squat going up?');
      final chart = coach.entries.last.charts.single;
      expect(chart.ref.exercise, 'Squat');
      expect(chart.progress.points, hasLength(6));
    });

    test('a fact joins the profile, and Undo takes it back', () async {
      await coach.saveProfile(const CoachProfile(goal: 'Get stronger'));
      client
        ..answer(
          _reply(
            'Noted.',
            extras: {
              'remember': ['Trains at home'],
            },
          ),
        )
        ..answer(_reply('OK.'));
      await coach.send('I train at home');
      expect(coach.entries.last.remembered, ['Trains at home']);
      expect((await memory.profile(_user)).notes, ['Trains at home']);

      await coach.send('What now?');
      expect(client.requests.last.context['user'], {
        'goal': 'Get stronger',
        'remembered': ['Trains at home'],
      });

      await coach.forget(coach.entries[1]);
      expect(coach.entries[1].forgotten, isTrue);
      expect((await memory.profile(_user)).notes, isEmpty);
      expect(coach.profile.goal, 'Get stronger');
    });

    test('a fact it already knew is not announced again', () async {
      await coach.saveProfile(const CoachProfile(notes: ['Trains at home']));
      client.answer(
        _reply(
          'Yes.',
          extras: {
            'remember': ['trains at home'],
          },
        ),
      );
      await coach.send('I train at home');
      expect(coach.entries.last.remembered, isEmpty);
    });
  });

  group('questions from other screens', () {
    test('ask starts a chat of its own', () async {
      client
        ..answer(_reply('One.'))
        ..answer(_reply('Two.'));
      await coach.send('First');
      await coach.ask('Second');
      expect(coach.entries.first.text, 'Second');
      expect(lastMessages(), hasLength(1));
      expect(coach.chats.single.title, 'First');
    });

    test('without a key it waits for one', () async {
      keys.value = null;
      await coach.ask('How did it go?');
      expect(coach.keyState, CoachKeyState.missing);
      expect(client.requests, isEmpty);

      client.answer(_reply('Well.'));
      expect(await coach.saveKey(kTestCoachKey), isNull);
      await pumpEventQueue();
      expect(coach.entries.first.text, 'How did it go?');
      expect(coach.entries.last.text, 'Well.');
    });
  });

  group('chats', () {
    /// The app closed and opened again.
    Future<void> restart() async {
      coach.dispose();
      coach = create();
      await coach.loadMemory();
    }

    test('one is there after a restart, and goes on where it was', () async {
      client.answer(
        _reply(
          'Rows up.',
          proposal: _rows(55),
          extras: {
            'charts': [
              {'exercise': 'Squat', 'metric': 'weight'},
            ],
            'followUps': ['And my bench?'],
          },
        ),
      );
      await coach.send('Bump my rows');
      await restart();

      expect(coach.entries, isEmpty);
      coach.openChat(coach.chats.single);
      expect(coach.chats, isEmpty);
      final [question, answer] = coach.entries;
      expect(question.text, 'Bump my rows');
      expect(answer.restored, isTrue);
      expect(answer.followUps, ['And my bench?']);
      expect(answer.charts.single.progress.points, isNotEmpty);
      // Still for the plans as they are, so still there to apply.
      expect(answer.proposal!.status, CoachProposalStatus.pending);
      expect(await coach.apply(answer), isA<CoachApplied>());
      expect(
        HiveService.getPlanById(
          'b',
        )!.exercises.single.setTargets!.single.weight,
        55,
      );
      expect((await memory.chats(_user, kSplitId)), hasLength(1));
    });

    test('a proposal whose plans have changed since is out of date', () async {
      client.answer(_reply('Rows up.', proposal: _rows(55)));
      await coach.send('Bump my rows');
      final push = HiveService.getPlanById('a')!;
      await HiveService.upsertPlan(push.copyWith(name: 'Push day'));
      await restart();
      coach.openChat(coach.chats.single);

      final proposal = coach.entries.last.proposal!;
      expect(proposal.status, CoachProposalStatus.stale);
      expect(proposal.reviewable, isFalse);
      expect(proposal.summary, '1 plan changed');
    });

    test('a failed question alone is not a chat worth keeping', () async {
      client.fail(CoachFailureKind.unavailable);
      await coach.send('Hi');
      coach.newChat();
      expect(coach.chats, isEmpty);
    });

    test('deleting them all empties the screen too', () async {
      client
        ..answer(_reply('One.'))
        ..answer(_reply('Two.'));
      await coach.send('First');
      coach.newChat();
      await coach.send('Second');
      await coach.deleteAllChats();
      expect(coach.entries, isEmpty);
      expect(coach.chats, isEmpty);
      expect(await memory.chats(_user, kSplitId), isEmpty);
    });
  });

  group('after the unit is changed', () {
    /// The app closed and opened again, with [unit] picked.
    Future<void> restartIn(String unit) async {
      coach.dispose();
      coach = create()..weightUnit = unit;
      await coach.loadMemory();
    }

    Future<void> proposeInPounds() async {
      coach.weightUnit = 'lbs';
      client.answer(_reply('Rows at 135 lbs.', proposal: _rows(135)));
      await coach.send('Bump my rows');
    }

    /// The saved chat as another version of the app would have left it.
    Future<void> rewriteUnit(Object? unit) async {
      final chat = (await memory.chats(_user, kSplitId)).single;
      await memory.saveChat(
        _user,
        CoachChat(
          id: chat.id,
          splitId: chat.splitId,
          title: chat.title,
          updatedAt: chat.updatedAt,
          entries: [
            for (final entry in chat.entries)
              {...entry, 'weightUnit': unit}..removeWhere(
                (key, value) => key == 'weightUnit' && unit == null,
              ),
          ],
        ),
      );
    }

    const kilograms = 135 * 0.45359237;

    test('a saved proposal still means the weight it was made with', () async {
      await proposeInPounds();
      await restartIn('kg');
      coach.openChat(coach.chats.single);

      final answer = coach.entries.last;
      expect(answer.proposal!.status, CoachProposalStatus.pending);
      final [plan] = answer.proposal!.proposal.plans;
      expect(plan.exercises.single.sets.single.kg, closeTo(kilograms, 1e-9));
      expect(await coach.apply(answer), isA<CoachApplied>());
      expect(
        HiveService.getPlanById(
          'b',
        )!.exercises.single.setTargets!.single.weight,
        closeTo(kilograms, 1e-9),
      );
    });

    test('it survives being saved again in the other unit', () async {
      await proposeInPounds();
      await restartIn('kg');
      coach.openChat(coach.chats.single);
      client.answer(_reply('Hello.'));
      await coach.send('Hi');
      await restartIn('kg');
      coach.openChat(coach.chats.single);
      final [plan] = coach.entries[1].proposal!.proposal.plans;
      expect(plan.exercises.single.sets.single.kg, closeTo(kilograms, 1e-9));
    });

    for (final unit in [null, 'stone', 1]) {
      test('a proposal saved with the unit $unit is out of date', () async {
        await proposeInPounds();
        await rewriteUnit(unit);
        await restartIn('lbs');
        coach.openChat(coach.chats.single);
        final proposal = coach.entries.last.proposal!;
        expect(proposal.status, CoachProposalStatus.stale);
        expect(proposal.reviewable, isFalse);

        // Nor is what it said sent back.
        client.answer(_reply('Hello.'));
        await coach.send('Hi');
        expect(lastMessages().single.content, 'Hi');
      });
    }

    test('the model sees only the turns answered in this unit', () async {
      await proposeInPounds();
      client
        ..answer(_reply('Hello.'))
        ..answer(_reply('Still here.'));
      coach.weightUnit = 'kg';
      await coach.send('Hi');
      expect(client.requests.last.context['weightUnit'], 'kg');
      expect(lastMessages().single.content, 'Hi');

      coach.weightUnit = 'lbs';
      await coach.send('And now?');
      expect(lastMessages(), hasLength(3));
      expect(lastMessages()[1].content, contains('135'));
    });

    test('nor do they come back in a chat opened again', () async {
      await proposeInPounds();
      await restartIn('kg');
      coach.openChat(coach.chats.single);
      client.answer(_reply('Hello.'));
      await coach.send('Hi');
      expect(lastMessages().single.content, 'Hi');
    });

    test('an answer on its way keeps the unit it was asked in', () async {
      coach.weightUnit = 'lbs';
      client.add((_, _) {
        coach.weightUnit = 'kg';
        return CoachAnswer(
          output: jsonEncode(_reply('Rows.', proposal: _rows(135))),
        );
      });
      await coach.send('Bump my rows');
      expect(coach.entries.last.weightUnit, 'lbs');
    });
  });

  group('a profile that was not read', () {
    const stored = CoachProfile(goal: 'Get stronger', limits: 'Bad knee');
    late _PatchyMemory patchy;

    setUp(() async {
      memory = patchy = _PatchyMemory();
      await memory.saveProfile(_user, stored);
      coach.dispose();
      coach = create();
    });

    void answerWithFact(String fact) => client.answer(
      _reply(
        'Noted.',
        extras: {
          'remember': [fact],
        },
      ),
    );

    test('is read again the next time', () async {
      patchy.failing = true;
      await coach.loadMemory();
      expect(coach.profile.isBlank, isTrue);

      patchy.failing = false;
      await coach.loadMemory();
      expect(coach.profile.goal, 'Get stronger');
    });

    test('is not replaced by a remembered fact', () async {
      patchy.failing = true;
      answerWithFact('Trains at home');
      await coach.send('I train at home');
      // The Coach goes on without it, and knows the fact for now.
      expect(coach.entries.last.text, 'Noted.');
      expect(coach.profile.notes, ['Trains at home']);

      patchy.failing = false;
      expect((await memory.profile(_user)).toJson(), stored.toJson());

      answerWithFact('Hates lunges');
      await coach.send('I hate lunges');
      final kept = await memory.profile(_user);
      expect(kept.goal, 'Get stronger');
      expect(kept.limits, 'Bad knee');
      expect(kept.notes, ['Trains at home', 'Hates lunges']);
    });

    test('keeps what a save from About you left blank', () async {
      patchy.failing = true;
      expect(await coach.saveProfile(const CoachProfile(days: 3)), isFalse);
      patchy.failing = false;
      expect(await coach.saveProfile(coach.profile), isTrue);
      expect((await memory.profile(_user)).toJson(), {
        ...stored.toJson(),
        'days': 3,
      });
    });

    test('a read from before the data was ready is dropped', () async {
      final held = patchy.held = Completer<void>();
      final early = coach.loadMemory();
      await pumpEventQueue();
      // Signing in moves the device's profile while that read is on its way.
      patchy.held = null;
      await memory.saveProfile(_user, const CoachProfile(goal: 'Moved'));
      coach.rereadMemory();
      held.complete();
      await early;
      expect(coach.profile.isBlank, isTrue);
      await coach.loadMemory();
      expect(coach.profile.goal, 'Moved');
    });
  });

  test('a new account is not read until it is wanted', () async {
    owner = null;
    await memory.saveProfile('device', const CoachProfile(goal: 'Lose fat'));
    await coach.loadMemory();

    owner = _user;
    coach.resetForAccount();
    await pumpEventQueue();
    // As signing in moves it, once the auth event has been heard.
    await memory.saveProfile(_user, await memory.profile('device'));
    await coach.loadMemory();
    expect(coach.profile.goal, 'Lose fat');
  });

  test('the first screen finds something in the log', () {
    expect(coach.insights, isNotEmpty);
    history = const [];
    // Kept until something changes, so typing doesn't read the log again.
    expect(coach.insights, isNotEmpty);
    coach.newChat();
    expect(coach.insights, isEmpty);
  });
}
