import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/coach/coach_partial.dart';

void main() {
  CoachPartial read(String output) => CoachPartial.parse(output);

  test('nothing yet reads as thinking', () {
    for (final output in [
      '',
      '  ',
      '{',
      '{"loo',
      '{"lookups":',
      '{"lookups":[',
    ]) {
      expect(read(output).stage, CoachStage.thinking, reason: output);
      expect(read(output).reply, isEmpty);
    }
  });

  test('a lookup is known from its first entry', () {
    expect(read('{"lookups": [{"type":').stage, CoachStage.lookingUp);
    expect(
      read('{"lookups":[{"type":"records"}],"reply":""').stage,
      CoachStage.lookingUp,
    );
  });

  test('the reply is read as far as it is written', () {
    final partial = read('{"lookups":[],"reply":"Your bench has sta');
    expect(partial.stage, CoachStage.replying);
    expect(partial.reply, 'Your bench has sta');
  });

  test('a plan being written comes after the whole reply', () {
    final partial = read(
      '{"lookups":[],"reply":"Done.","charts":[],"proposal":{"target":"act',
    );
    expect(partial.stage, CoachStage.planning);
    expect(partial.reply, 'Done.');
    expect(
      read('{"reply":"Done.","proposal":null,"remember":[').stage,
      CoachStage.replying,
    );
  });

  test('every prefix of a real answer is readable and only grows', () {
    final output = const JsonEncoder.withIndent('  ').convert({
      'lookups': <Object>[],
      'reply': 'Line "one"\n- Très bien 💪 \\ done',
      'charts': [
        {'exercise': 'Squat, {deep}', 'metric': 'strength'},
      ],
      'proposal': {
        'target': 'active_split',
        'plans': [
          {'name': 'A "quoted" ] name'},
        ],
      },
      'remember': <String>[],
    });
    var last = '';
    for (var end = 0; end <= output.length; end++) {
      final reply = read(output.substring(0, end)).reply;
      expect(reply, startsWith(last));
      last = reply;
    }
    expect(last, 'Line "one"\n- Très bien 💪 \\ done');
    expect(read(output).stage, CoachStage.planning);
  });

  test('an escape cut in half waits for the rest', () {
    expect(read(r'{"reply":"Tr\u00e').reply, 'Tr');
    expect(read(r'{"reply":"Tr\u00e8s').reply, 'Très');
    expect(read('{"reply":"a\\').reply, 'a');
  });

  test('text that is no answer never throws', () {
    for (final output in [
      'null',
      '[]',
      '{]',
      '{"reply" "x"',
      '```json',
      '{"a":}',
    ]) {
      expect(read(output).reply, isEmpty, reason: output);
    }
  });
}
