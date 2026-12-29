import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/coach_chat.dart';
import 'package:gymapp/models/coach_profile.dart';
import 'package:gymapp/services/coach/coach_memory.dart';
import 'package:hive_ce/hive_ce.dart';

CoachChat chat(String id, {String splitId = 'split-1', int minute = 0}) =>
    CoachChat(
      id: id,
      splitId: splitId,
      title: 'Question $id',
      updatedAt: DateTime(2026, 10, 9, 12, minute),
      entries: const [
        {'role': 'user', 'text': 'Hi'},
      ],
    );

const CoachProfile profile = CoachProfile(
  goal: 'Build muscle',
  days: 4,
  notes: ['Trains at home'],
);

void main() {
  late Directory folder;

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('coach_memory');
    Hive.init(folder.path);
  });

  tearDown(() async {
    await Hive.close();
    await folder.delete(recursive: true);
  });

  for (final (name, create) in [
    ('on the device', () => const DeviceCoachMemory()),
    ('for the session', SessionCoachMemory.new),
  ]) {
    group('memory $name', () {
      late CoachMemory memory;
      setUp(() => memory = create());

      test('keeps a profile for each owner', () async {
        expect((await memory.profile('a')).isBlank, isTrue);
        await memory.saveProfile('a', profile);
        expect((await memory.profile('a')).toJson(), profile.toJson());
        expect((await memory.profile('b')).isBlank, isTrue);
      });

      test('lists the chats of one split, newest first', () async {
        await memory.saveChat('a', chat('old', minute: 1));
        await memory.saveChat('a', chat('new', minute: 2));
        await memory.saveChat('a', chat('elsewhere', splitId: 'split-2'));
        await memory.saveChat('b', chat('theirs'));

        Future<List<String>> ids(String owner, String split) async => [
          for (final chat in await memory.chats(owner, split)) chat.id,
        ];
        expect(await ids('a', 'split-1'), ['new', 'old']);
        await memory.deleteChat('a', 'new');
        expect(await ids('a', 'split-1'), ['old']);
        await memory.deleteChats('a');
        expect(await ids('a', 'split-2'), isEmpty);
        expect(await ids('b', 'split-1'), ['theirs']);
      });
    });
  }

  group('on the device', () {
    const memory = DeviceCoachMemory();

    test('it is still there after the app closes', () async {
      await memory.saveProfile('a', profile);
      await memory.saveChat('a', chat('kept'));
      await Hive.close();
      Hive.init(folder.path);

      expect((await memory.profile('a')).goal, 'Build muscle');
      final kept = (await memory.chats('a', 'split-1')).single;
      expect(kept.toJson(), chat('kept').toJson());
    });

    test('only the newest chats are kept', () async {
      for (var minute = 0; minute < DeviceCoachMemory.maxChats + 3; minute++) {
        await memory.saveChat('a', chat('$minute', minute: minute));
      }
      final kept = await memory.chats('a', 'split-1');
      expect(kept, hasLength(DeviceCoachMemory.maxChats));
      expect(kept.last.id, '3');
    });

    test('a row it cannot read is passed over', () async {
      await memory.saveChat('a', chat('fine'));
      final box = await Hive.openBox<String>(DeviceCoachMemory.boxName);
      await box.put('chat:a:broken', '{not json');
      await box.put('chat:a:odd', '{"id":1}');
      await box.put('profile:a', '[]');

      expect((await memory.chats('a', 'split-1')).single.id, 'fine');
      expect((await memory.profile('a')).isBlank, isTrue);
    });
  });

  group('when an account comes or goes', () {
    const memory = DeviceCoachMemory();

    test('someone who never used the Coach gets no box', () async {
      await CoachMemorySlots.moveDeviceTo('a');
      await CoachMemorySlots.deleteFor('a');
      expect(await Hive.boxExists(DeviceCoachMemory.boxName), isFalse);
    });

    test('signing in brings the device\'s profile and chats along', () async {
      await memory.saveProfile('device', profile);
      await memory.saveChat('device', chat('local'));
      await CoachMemorySlots.moveDeviceTo('a');

      expect((await memory.profile('a')).goal, 'Build muscle');
      expect((await memory.chats('a', 'split-1')).single.id, 'local');
      expect((await memory.profile('device')).isBlank, isTrue);
      expect(await memory.chats('device', 'split-1'), isEmpty);
    });

    test('an account keeps the profile it already has', () async {
      await memory.saveProfile('device', profile);
      await memory.saveProfile('a', const CoachProfile(goal: 'Get stronger'));
      await CoachMemorySlots.moveDeviceTo('a');
      expect((await memory.profile('a')).goal, 'Get stronger');
    });

    test('signing out removes only that account\'s', () async {
      await memory.saveProfile('a', profile);
      await memory.saveChat('a', chat('mine'));
      await memory.saveChat('ab', chat('theirs'));
      await CoachMemorySlots.deleteFor('a');

      expect((await memory.profile('a')).isBlank, isTrue);
      expect(await memory.chats('a', 'split-1'), isEmpty);
      expect((await memory.chats('ab', 'split-1')).single.id, 'theirs');
    });
  });

  group('the profile', () {
    test('remembers each fact once and forgets it again', () {
      final kept = profile.remembering([
        'trains at home',
        '  Hates   lunges ',
        '',
      ]);
      expect(kept.notes, ['Trains at home', 'Hates lunges']);
      expect(kept.forgetting(['Hates lunges']).notes, ['Trains at home']);
    });

    test('drops the oldest facts past the limit', () {
      final many = CoachProfile.empty.remembering([
        for (var i = 0; i < CoachProfile.maxNotes + 2; i++) 'Fact $i',
      ]);
      expect(many.notes, hasLength(CoachProfile.maxNotes));
      expect(many.notes.first, 'Fact 2');
    });

    test('a field of the wrong type is dropped', () {
      final read = CoachProfile.fromJson(const {
        'goal': 3,
        'days': 'four',
        'minutes': 45,
        'notes': ['ok', 1],
      });
      expect(read.goal, isNull);
      expect(read.days, isNull);
      expect(read.minutes, 45);
      expect(read.notes, ['ok']);
    });
  });
}
