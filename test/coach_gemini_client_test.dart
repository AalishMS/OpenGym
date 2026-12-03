import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/coach/coach_client.dart';
import 'package:gymapp/services/coach/coach_prompt.dart';
import 'package:gymapp/services/coach/gemini_coach_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/coach_keys.dart';

const CoachRequest _request = CoachRequest(
  context: {'today': '2026-10-09'},
  messages: [CoachMessage.user('Build me a 4-day upper/lower')],
);

const String _okOutput = '{"reply":"Hi","proposal":null}';

String _geminiBody(
  String text, {
  int input = 1200,
  int output = 90,
  int thoughts = 0,
}) => jsonEncode({
  'candidates': [
    {
      'content': {
        'role': 'model',
        'parts': [
          {'text': text},
        ],
      },
      'finishReason': 'STOP',
    },
  ],
  'usageMetadata': {
    'promptTokenCount': input,
    'candidatesTokenCount': output,
    'thoughtsTokenCount': thoughts,
  },
});

http.Response _error(int status, [Object? body]) =>
    http.Response(body is String ? body : jsonEncode(body ?? {}), status);

http.Response _ok([String text = _okOutput]) =>
    http.Response(_geminiBody(text), 200);

/// A client whose Gemini endpoint answers from [responses], one per call,
/// recording what it was sent.
class _Fixture {
  final List<http.Request> sent = [];
  final List<FutureOr<http.Response> Function(http.Request)> _script;
  final MemoryCoachKeyStore keys = MemoryCoachKeyStore(kTestCoachKey);
  late final GeminiCoachClient client;

  _Fixture(
    List<Object> responses, {
    Duration timeout = kCoachAttemptTimeout,
    String? fallbackModel = kCoachFallbackModel,
  }) : _script = [
         for (final response in responses)
           response is http.Response
               ? (_) => response
               : response as FutureOr<http.Response> Function(http.Request),
       ] {
    client = GeminiCoachClient(
      keys: keys,
      httpClient: MockClient((request) async {
        sent.add(request);
        if (_script.isEmpty) return _error(500);
        return _script.removeAt(0)(request);
      }),
      timeout: timeout,
      fallbackModel: fallbackModel,
    );
  }

  List<String> get models =>
      sent.map((request) {
        final path = request.url.path;
        return path.substring(
          path.indexOf('/models/') + '/models/'.length,
          path.indexOf(':generateContent'),
        );
      }).toList();

  Future<CoachClientResult> send([CoachRequest request = _request]) =>
      client.send(request);
}

CoachFailureKind _kind(CoachClientResult result) {
  expect(result, isA<CoachFailure>());
  return (result as CoachFailure).kind;
}

void main() {
  group('request shaping', () {
    test(
      'calls generateContent on the primary model with the key header',
      () async {
        final fixture = _Fixture([_ok()]);
        await fixture.send();

        final request = fixture.sent.single;
        expect(request.method, 'POST');
        expect(
          request.url.toString(),
          'https://generativelanguage.googleapis.com/v1beta/models/'
          '$kCoachModel:generateContent',
        );
        expect(request.headers['x-goog-api-key'], kTestCoachKey);
        expect(request.headers['Content-Type'], startsWith('application/json'));
      },
    );

    test('the key is only ever in the header, never the URL or body', () async {
      final fixture = _Fixture([_ok()]);
      await fixture.send();

      final request = fixture.sent.single;
      expect(request.url.toString(), isNot(contains(kTestCoachKey)));
      expect(request.url.query, isEmpty);
      expect(request.body, isNot(contains(kTestCoachKey)));
    });

    test('the prompt and the context are the system instruction', () async {
      final fixture = _Fixture([_ok()]);
      await fixture.send();

      final body = jsonDecode(fixture.sent.single.body) as Map<String, dynamic>;
      final parts = (body['systemInstruction'] as Map)['parts'] as List;
      expect(parts, hasLength(2));
      expect((parts[0] as Map)['text'], kCoachSystemPrompt);
      expect(
        (parts[1] as Map)['text'],
        '$kCoachContextHeader\n{"today":"2026-10-09"}',
      );
    });

    test('the conversation alternates user and model turns', () async {
      final fixture = _Fixture([_ok()]);
      await fixture.send(
        const CoachRequest(
          context: {},
          messages: [
            CoachMessage.user('First'),
            CoachMessage.assistant('{"reply":"A","proposal":null}'),
            CoachMessage.user('Second'),
          ],
        ),
      );

      final body = jsonDecode(fixture.sent.single.body) as Map<String, dynamic>;
      final contents = body['contents'] as List;
      expect(
        [for (final turn in contents) (turn as Map)['role']],
        ['user', 'model', 'user'],
      );
      expect(((contents[1] as Map)['parts'] as List).single, {
        'text': '{"reply":"A","proposal":null}',
      });
    });

    test('a retry adds the failed output and the errors', () async {
      final fixture = _Fixture([_ok()]);
      await fixture.send(
        const CoachRequest(
          context: {},
          messages: [CoachMessage.user('Build')],
          retry: CoachRetry(
            previousOutput: '{"bad":true}',
            errors: ['proposal.plans[0].name: required'],
          ),
        ),
      );

      final body = jsonDecode(fixture.sent.single.body) as Map<String, dynamic>;
      final contents = (body['contents'] as List).cast<Map>();
      expect(contents.map((turn) => turn['role']), ['user', 'model', 'user']);
      expect((contents[1]['parts'] as List).single, {'text': '{"bad":true}'});
      final instruction =
          ((contents[2]['parts'] as List).single as Map)['text'] as String;
      expect(instruction, contains('- proposal.plans[0].name: required'));
      expect(instruction, contains('do not mention these problems'));
    });

    test('the response schema is enforced and has no maxItems', () async {
      final fixture = _Fixture([_ok()]);
      await fixture.send();

      final body = jsonDecode(fixture.sent.single.body) as Map<String, dynamic>;
      final config = body['generationConfig'] as Map<String, dynamic>;
      expect(config['responseMimeType'], 'application/json');
      final schema = config['responseJsonSchema'] as Map<String, dynamic>;
      expect(schema['required'], ['reply', 'proposal']);
      expect(schema['additionalProperties'], isFalse);
      // Gemini answers a bare 400 when nested arrays carry maxItems.
      expect(jsonEncode(schema), isNot(contains('maxItems')));
      final proposal = (schema['properties'] as Map)['proposal'] as Map;
      expect(proposal['required'], [
        'target',
        'newSplitName',
        'plans',
        'removePlanRefs',
      ]);
      final target = (proposal['properties'] as Map)['target'] as Map;
      expect(target['enum'], ['active_split', 'new_split']);
    });

    test('uses the models the Coach was evaluated on', () {
      expect(kCoachModel, 'gemini-3.5-flash-lite');
      expect(kCoachFallbackModel, 'gemini-3.1-flash-lite');
      expect(kCoachAttemptTimeout, const Duration(seconds: 40));
    });
  });

  group('response parsing', () {
    test('returns the model output and which model answered', () async {
      final result = await _Fixture([_ok()]).send();

      expect(result, isA<CoachAnswer>());
      final answer = result as CoachAnswer;
      expect(answer.output, _okOutput);
      expect(answer.model, kCoachModel);
    });

    test('joins text parts and skips thought parts', () {
      final parsed = GeminiCoachClient.parseResponse(
        jsonEncode({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': 'thinking...', 'thought': true},
                  {'text': '{"reply":'},
                  {'text': '"Hi","proposal":null}'},
                ],
              },
            },
          ],
          'usageMetadata': {
            'promptTokenCount': 100,
            'candidatesTokenCount': 20,
            'thoughtsTokenCount': 300,
          },
        }),
      );

      expect(parsed?.output, '{"reply":"Hi","proposal":null}');
      expect(parsed?.inputTokens, 100);
      // Thinking tokens are billed as output.
      expect(parsed?.outputTokens, 320);
    });

    test('has no answer when blocked, empty, or not JSON', () {
      expect(GeminiCoachClient.parseResponse('{}'), isNull);
      expect(GeminiCoachClient.parseResponse('not json'), isNull);
      expect(GeminiCoachClient.parseResponse('[]'), isNull);
      expect(
        GeminiCoachClient.parseResponse(jsonEncode({'candidates': []})),
        isNull,
      );
      expect(
        GeminiCoachClient.parseResponse(
          jsonEncode({
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': '   '},
                  ],
                },
              },
            ],
          }),
        ),
        isNull,
      );
      expect(
        GeminiCoachClient.parseResponse(
          jsonEncode({
            'candidates': [
              {'finishReason': 'SAFETY'},
            ],
          }),
        ),
        isNull,
      );
    });

    test(
      'a 200 with no answer is "couldn\'t answer", without a fallback',
      () async {
        final fixture = _Fixture([http.Response('{"candidates":[]}', 200)]);
        expect(_kind(await fixture.send()), CoachFailureKind.upstream);
        expect(fixture.sent, hasLength(1));
      },
    );
  });

  group('fallback', () {
    test('a 429 on the primary tries the fallback model once', () async {
      final fixture = _Fixture([_error(429), _ok()]);
      final result = await fixture.send();

      expect(fixture.models, [kCoachModel, kCoachFallbackModel]);
      expect((result as CoachAnswer).model, kCoachFallbackModel);
    });

    test('a 5xx on the primary tries the fallback model', () async {
      final fixture = _Fixture([_error(503), _ok()]);
      final result = await fixture.send();

      expect(fixture.models, [kCoachModel, kCoachFallbackModel]);
      expect(result, isA<CoachAnswer>());
    });

    test('a network error on the primary tries the fallback model', () async {
      final fixture = _Fixture([
        (_) => throw const SocketException('no route'),
        _ok(),
      ]);
      final result = await fixture.send();

      expect(fixture.models, [kCoachModel, kCoachFallbackModel]);
      expect(result, isA<CoachAnswer>());
    });

    test('a timeout on the primary tries the fallback model', () async {
      final fixture = _Fixture([
        (_) => Completer<http.Response>().future,
        _ok(),
      ], timeout: const Duration(milliseconds: 20));
      final result = await fixture.send();

      expect(fixture.models, [kCoachModel, kCoachFallbackModel]);
      expect(result, isA<CoachAnswer>());
    });

    test('there is at most one fallback attempt', () async {
      final fixture = _Fixture([_error(429), _error(429), _ok()]);
      await fixture.send();

      expect(fixture.sent, hasLength(2));
    });

    test('a rejected key never falls back', () async {
      final fixture = _Fixture([_error(403), _ok()]);
      expect(_kind(await fixture.send()), CoachFailureKind.invalidKey);
      expect(fixture.sent, hasLength(1));
    });

    test('a rejected request never falls back', () async {
      final fixture = _Fixture([_error(400), _ok()]);
      expect(_kind(await fixture.send()), CoachFailureKind.badRequest);
      expect(fixture.sent, hasLength(1));
    });

    test('no fallback model means one attempt', () async {
      final fixture = _Fixture([_error(429), _ok()], fallbackModel: null);
      expect(_kind(await fixture.send()), CoachFailureKind.quotaExhausted);
      expect(fixture.sent, hasLength(1));
    });

    test('the last attempt decides when both fail', () async {
      expect(
        _kind(await _Fixture([_error(503), _error(429)]).send()),
        CoachFailureKind.quotaExhausted,
      );
      expect(
        _kind(await _Fixture([_error(429), _error(503)]).send()),
        CoachFailureKind.unavailable,
      );
    });
  });

  group('error mapping', () {
    test('a wrong key (400 API_KEY_INVALID) is an invalid key', () async {
      final fixture = _Fixture([
        _error(400, {
          'error': {
            'code': 400,
            'message': 'API key not valid. Please pass a valid API key.',
            'status': 'INVALID_ARGUMENT',
            'details': [
              {
                '@type': 'type.googleapis.com/google.rpc.ErrorInfo',
                'reason': 'API_KEY_INVALID',
              },
            ],
          },
        }),
      ]);
      expect(_kind(await fixture.send()), CoachFailureKind.invalidKey);
    });

    test('an expired key (400 with the message) is an invalid key', () async {
      final fixture = _Fixture([
        _error(400, {
          'error': {'message': 'API key expired. Please renew the API key.'},
        }),
      ]);
      expect(_kind(await fixture.send()), CoachFailureKind.invalidKey);
    });

    test('401 and 403 are an invalid key', () async {
      expect(
        _kind(await _Fixture([_error(401)]).send()),
        CoachFailureKind.invalidKey,
      );
      expect(
        _kind(await _Fixture([_error(403)]).send()),
        CoachFailureKind.invalidKey,
      );
    });

    test('any other 400 is a bad request', () async {
      final fixture = _Fixture([
        _error(400, {
          'error': {
            'message': 'Invalid JSON payload received.',
            'status': 'INVALID_ARGUMENT',
          },
        }),
      ]);
      expect(_kind(await fixture.send()), CoachFailureKind.badRequest);
    });

    test('a 429 on every model is the key\'s quota', () async {
      final fixture = _Fixture([_error(429), _error(429)]);
      expect(_kind(await fixture.send()), CoachFailureKind.quotaExhausted);
    });

    test('no network is no connection', () async {
      final fixture = _Fixture([
        (_) => throw const SocketException('Failed host lookup'),
        (_) => throw const SocketException('Failed host lookup'),
      ]);
      expect(_kind(await fixture.send()), CoachFailureKind.noConnection);
    });

    test('a client exception is no connection', () async {
      final fixture = _Fixture([
        (_) => throw http.ClientException('connection closed'),
        (_) => throw http.ClientException('connection closed'),
      ]);
      expect(_kind(await fixture.send()), CoachFailureKind.noConnection);
    });

    test('a timeout on every model is "couldn\'t answer"', () async {
      final fixture = _Fixture([
        (_) => Completer<http.Response>().future,
        (_) => Completer<http.Response>().future,
      ], timeout: const Duration(milliseconds: 20));
      expect(_kind(await fixture.send()), CoachFailureKind.upstream);
    });

    test('a 5xx on every model is unavailable', () async {
      expect(
        _kind(await _Fixture([_error(500), _error(503)]).send()),
        CoachFailureKind.unavailable,
      );
    });

    test('an unknown model (404) is unavailable', () async {
      expect(
        _kind(await _Fixture([_error(404)]).send()),
        CoachFailureKind.unavailable,
      );
    });

    test('without a key it fails before any request', () async {
      final fixture = _Fixture([_ok()]);
      fixture.keys.value = null;

      expect(_kind(await fixture.send()), CoachFailureKind.noKey);
      expect(fixture.sent, isEmpty);
    });

    test('an unreadable key store is the same as no key', () async {
      final fixture = _Fixture([_ok()]);
      fixture.keys.failing = true;

      expect(_kind(await fixture.send()), CoachFailureKind.noKey);
      expect(fixture.sent, isEmpty);
    });

    test('the key is read on every send, so a changed key applies', () async {
      final fixture = _Fixture([_ok(), _ok()]);
      await fixture.send();
      fixture.keys.value = 'AIzaSyAnotherTestKeyNotReal00000000000';
      await fixture.send();

      expect(fixture.sent.first.headers['x-goog-api-key'], kTestCoachKey);
      expect(
        fixture.sent.last.headers['x-goog-api-key'],
        'AIzaSyAnotherTestKeyNotReal00000000000',
      );
    });

    test('no failure message names the key', () {
      for (final kind in CoachFailureKind.values) {
        expect(kind.message, isNot(contains(kTestCoachKey)));
        expect(kind.message, isNotEmpty);
      }
      expect(CoachFailureKind.noKey.needsKey, isTrue);
      expect(CoachFailureKind.invalidKey.needsKey, isTrue);
      expect(CoachFailureKind.quotaExhausted.needsKey, isFalse);
    });

    test('quota copy says it is the user\'s own key', () {
      expect(
        CoachFailureKind.quotaExhausted.message,
        contains('Google AI Studio key'),
      );
      expect(CoachFailureKind.invalidKey.message, contains('key'));
      expect(CoachFailureKind.noConnection.message, contains('connection'));
    });
  });
}
