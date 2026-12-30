import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/coach/coach_partial.dart';

void main() {
  CoachPartial read(String output) => CoachPartial.parse(output);

  test('the stage and the reply follow what is written so far', () {
    for (final (output, stage, reply) in [
      ('', CoachStage.thinking, ''),
      ('{"lookups":[', CoachStage.thinking, ''),
      ('{"lookups": [{"type":', CoachStage.lookingUp, ''),
      ('{"lookups":[],"reply":"Your ben', CoachStage.replying, 'Your ben'),
      (
        '{"reply":"Done.","proposal":null,"remember":[',
        CoachStage.replying,
        'Done.',
      ),
      ('{"reply":"Done.","proposal":{"tar', CoachStage.planning, 'Done.'),
      (r'{"reply":"Tr\u00e', CoachStage.replying, 'Tr'),
    ]) {
      final partial = read(output);
      expect((partial.stage, partial.reply), (stage, reply), reason: output);
    }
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
