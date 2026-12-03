// The Coach's model call: Gemini's native `generateContent`, called straight
// from the phone with the user's own key. See docs/coach.md, "The model call".
//
// Kept free of Flutter so tool/coach_eval can drive it with `dart run`.
//
// Nothing here logs: not the key, not the prompt, not the answer, and not
// Google's error bodies, which can quote the request.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:http/http.dart' as http;

import 'coach_client.dart';
import 'coach_key_store.dart';
import 'coach_prompt.dart';

/// Gemini's API, native style: `models/{model}:generateContent`.
const String kGeminiBaseUrl =
    'https://generativelanguage.googleapis.com/v1beta';

/// The Flash-Lite model every turn tries first. It scored best on the eval
/// set for its price and speed (docs/coach.md, "Eval"). The 2.5 models answer
/// 404 to new projects, so check current IDs with `GET {base}/models` before
/// changing this.
const String kCoachModel = 'gemini-3.5-flash-lite';

/// A second Flash-Lite generation with its own free-tier quota, tried once
/// when the first model is rate limited or failing.
const String kCoachFallbackModel = 'gemini-3.1-flash-lite';

/// How long one model call may take before it counts as failed.
const Duration kCoachAttemptTimeout = Duration(seconds: 40);

/// How one call to one model ended, reduced to what the fallback and the
/// message need.
enum GeminiAttemptKind {
  ok,

  /// 429: the key's quota for this model is used up.
  rateLimited,

  /// 5xx or a timeout: worth trying another model.
  retryable,

  /// The request never reached Google.
  offline,

  /// Google didn't accept the key. Another model won't help.
  invalidKey,

  /// Anything else: a rejected request, or a 200 with no answer text.
  failed,
}

/// One call to one model. Only [GeminiAttemptKind.ok] carries an answer.
class GeminiAttempt {
  final GeminiAttemptKind kind;
  final String model;

  /// The HTTP status, or 0 when there was none (offline, timeout).
  final int status;
  final String? output;
  final int inputTokens;
  final int outputTokens;

  const GeminiAttempt({
    required this.kind,
    required this.model,
    required this.status,
    this.output,
    this.inputTokens = 0,
    this.outputTokens = 0,
  });
}

/// [CoachClient] over Gemini, with the key read from a [CoachKeyStore] at
/// send time, so a key changed in Settings applies to the next turn.
class GeminiCoachClient implements CoachClient {
  final CoachKeyStore _keys;
  final http.Client _http;
  final String _baseUrl;
  final String _model;

  /// Null for no fallback.
  final String? _fallbackModel;
  final Duration _timeout;
  final String _systemPrompt;

  GeminiCoachClient({
    required CoachKeyStore keys,
    http.Client? httpClient,
    String baseUrl = kGeminiBaseUrl,
    String model = kCoachModel,
    String? fallbackModel = kCoachFallbackModel,
    Duration timeout = kCoachAttemptTimeout,
    String systemPrompt = kCoachSystemPrompt,
  }) : _keys = keys,
       _http = httpClient ?? http.Client(),
       _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), ''),
       _model = model,
       _fallbackModel = fallbackModel,
       _timeout = timeout,
       _systemPrompt = systemPrompt;

  @override
  Future<CoachClientResult> send(CoachRequest request) async {
    final String? key;
    try {
      key = await _keys.read();
    } catch (_) {
      // Unreadable storage is the same to the user as no key.
      return const CoachFailure(CoachFailureKind.noKey);
    }
    if (key == null || key.isEmpty) {
      return const CoachFailure(CoachFailureKind.noKey);
    }

    try {
      final attempts = await _callWithFallback(key, request);
      return _result(attempts.last);
    } catch (_) {
      // Nothing above throws on purpose; this keeps the contract if it does.
      return const CoachFailure(CoachFailureKind.unavailable);
    }
  }

  /// Calls the primary model and, on a 429, 5xx, network error, or timeout,
  /// tries the fallback model once. The last attempt decides the outcome. A
  /// rejected key or request never falls back: another model would be
  /// refused the same way.
  Future<List<GeminiAttempt>> _callWithFallback(
    String key,
    CoachRequest request,
  ) async {
    final first = await attempt(key, request, _model);
    final canFallBack =
        first.kind == GeminiAttemptKind.rateLimited ||
        first.kind == GeminiAttemptKind.retryable ||
        first.kind == GeminiAttemptKind.offline;
    final fallback = _fallbackModel;
    if (!canFallBack || fallback == null || fallback == _model) return [first];
    return [first, await attempt(key, request, fallback)];
  }

  static CoachClientResult _result(GeminiAttempt last) => switch (last.kind) {
    GeminiAttemptKind.ok => CoachAnswer(
      output: last.output!,
      model: last.model,
    ),
    GeminiAttemptKind.rateLimited => const CoachFailure(
      CoachFailureKind.quotaExhausted,
    ),
    GeminiAttemptKind.offline => const CoachFailure(
      CoachFailureKind.noConnection,
    ),
    GeminiAttemptKind.invalidKey => const CoachFailure(
      CoachFailureKind.invalidKey,
    ),
    GeminiAttemptKind.retryable when last.status == 0 => const CoachFailure(
      CoachFailureKind.upstream,
    ),
    GeminiAttemptKind.retryable => const CoachFailure(
      CoachFailureKind.unavailable,
    ),
    GeminiAttemptKind.failed => CoachFailure(_failedKind(last.status)),
  };

  static CoachFailureKind _failedKind(int status) => switch (status) {
    400 || 413 || 422 => CoachFailureKind.badRequest,
    // A 200 with no answer text (blocked or empty).
    200 => CoachFailureKind.upstream,
    _ => CoachFailureKind.unavailable,
  };

  /// One call to one [model]. Public so the eval can score a single model
  /// without the fallback.
  Future<GeminiAttempt> attempt(
    String key,
    CoachRequest request,
    String model,
  ) async {
    final http.Response response;
    try {
      response = await _http
          .post(
            Uri.parse(
              '$_baseUrl/models/${Uri.encodeComponent(model)}:generateContent',
            ),
            headers: {
              'Content-Type': 'application/json',
              // In a header, not the URL, so it can't end up in a log of
              // requested addresses.
              'x-goog-api-key': key,
            },
            body: jsonEncode(buildRequestBody(request, _systemPrompt)),
          )
          .timeout(_timeout);
    } on TimeoutException {
      return GeminiAttempt(
        kind: GeminiAttemptKind.retryable,
        model: model,
        status: 0,
      );
    } on SocketException {
      return GeminiAttempt(
        kind: GeminiAttemptKind.offline,
        model: model,
        status: 0,
      );
    } on http.ClientException {
      return GeminiAttempt(
        kind: GeminiAttemptKind.offline,
        model: model,
        status: 0,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      return GeminiAttempt(
        kind: classifyFailure(response.statusCode, response.body),
        model: model,
        status: response.statusCode,
      );
    }
    final answer = parseResponse(response.body);
    if (answer == null) {
      return GeminiAttempt(
        kind: GeminiAttemptKind.failed,
        model: model,
        status: response.statusCode,
      );
    }
    return GeminiAttempt(
      kind: GeminiAttemptKind.ok,
      model: model,
      status: response.statusCode,
      output: answer.output,
      inputTokens: answer.inputTokens,
      outputTokens: answer.outputTokens,
    );
  }

  /// The JSON body of one `generateContent` call: instructions and data as
  /// the system instruction, the conversation as contents, and the response
  /// schema, which Gemini enforces or answers with a 400.
  static Map<String, dynamic> buildRequestBody(
    CoachRequest request, [
    String systemPrompt = kCoachSystemPrompt,
  ]) {
    final conversation = buildCoachConversation(
      request,
      systemPrompt: systemPrompt,
    );
    return {
      'systemInstruction': {
        'parts': [
          for (final text in conversation.system) {'text': text},
        ],
      },
      'contents': [
        for (final turn in conversation.turns)
          {
            'role': turn.role,
            'parts': [
              {'text': turn.text},
            ],
          },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseJsonSchema': coachResponseSchema,
      },
    };
  }

  /// Maps a non-2xx status to what the fallback and the message need.
  /// The body is read only to tell a rejected key from another 400, and is
  /// never kept or logged.
  static GeminiAttemptKind classifyFailure(int status, String body) {
    if (status == 429) return GeminiAttemptKind.rateLimited;
    if (status >= 500) return GeminiAttemptKind.retryable;
    if (status == 401 || status == 403) return GeminiAttemptKind.invalidKey;
    if (status == 400 && _rejectsKey(body)) return GeminiAttemptKind.invalidKey;
    return GeminiAttemptKind.failed;
  }

  /// Google answers a wrong key with a 400 `API_KEY_INVALID`, and an expired
  /// one with a 400 whose message says so.
  static bool _rejectsKey(String body) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return false;
    }
    final error = decoded is Map ? decoded['error'] : null;
    if (error is! Map) return false;
    final details = error['details'];
    if (details is List) {
      for (final detail in details) {
        if (detail is Map && detail['reason'] == 'API_KEY_INVALID') return true;
      }
    }
    final message = error['message'];
    return message is String &&
        RegExp(
          r'api key (not valid|expired)',
          caseSensitive: false,
        ).hasMatch(message);
  }

  /// The answer text of a 2xx body, or null when it carries none (blocked,
  /// empty, or not what this build expects).
  static ({String output, int inputTokens, int outputTokens})? parseResponse(
    String body,
  ) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) return null;
    final candidate = candidates.first;
    final content = candidate is Map ? candidate['content'] : null;
    final parts = content is Map ? content['parts'] : null;
    if (parts is! List) return null;
    // Thinking models can return thought parts; they aren't the answer.
    final output =
        parts
            .whereType<Map>()
            .where((part) => part['thought'] != true && part['text'] is String)
            .map((part) => part['text'] as String)
            .join();
    if (output.trim().isEmpty) return null;
    final usage = decoded['usageMetadata'];
    int count(String field) =>
        usage is Map && usage[field] is num ? (usage[field] as num).toInt() : 0;
    return (
      output: output,
      inputTokens: count('promptTokenCount'),
      // Thinking tokens are billed as output.
      outputTokens: count('candidatesTokenCount') + count('thoughtsTokenCount'),
    );
  }

  /// Releases the HTTP client's connections.
  void close() => _http.close();
}
