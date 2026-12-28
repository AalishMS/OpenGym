// The Coach's model call: Gemini's native `streamGenerateContent`, called
// straight from the phone with the user's own key, so the reply can be read
// while the rest is still being written. See docs/coach.md, "The model call".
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

/// Gemini's API, native style: `models/{model}:streamGenerateContent`.
const String kGeminiBaseUrl =
    'https://generativelanguage.googleapis.com/v1beta';

/// One model to try, and how hard it should think.
class GeminiModel {
  final String name;

  /// `minimal`, `low`, `medium` or `high`; null leaves it to the model.
  final String? thinkingLevel;

  const GeminiModel(this.name, {this.thinkingLevel});
}

/// The Flash-Lite model every turn tries first. It scored best on the eval
/// set for its price and speed (docs/coach.md, "Eval"). The 2.5 models answer
/// 404 to new projects, so check current IDs with `GET {base}/models` before
/// changing this.
const String kCoachModel = 'gemini-3.5-flash-lite';

/// A second Flash-Lite generation with its own free-tier quota, tried once
/// when the first model is rate limited or failing.
const String kCoachFallbackModel = 'gemini-3.1-flash-lite';

/// The models of a turn, in the order they are tried. `low` is the level the
/// eval settled on: `minimal` made worse plans, and `high` took two to three
/// times as long for the same ones.
const List<GeminiModel> kCoachModels = [
  GeminiModel(kCoachModel, thinkingLevel: 'low'),
  GeminiModel(kCoachFallbackModel, thinkingLevel: 'low'),
];

/// How long a model may stay silent, before its first word or between two,
/// until it counts as failed.
const Duration kCoachSilenceTimeout = Duration(seconds: 30);

/// How long a model may take to its first word while there is another to try.
/// In the eval every answer began within 6 seconds, so one this late is stuck.
const Duration kCoachFirstWordTimeout = Duration(seconds: 15);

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
  final List<GeminiModel> _models;
  final Duration _timeout;
  final Duration _firstWordTimeout;
  final String _systemPrompt;

  GeminiCoachClient({
    required this._keys,
    http.Client? httpClient,
    String baseUrl = kGeminiBaseUrl,
    this._models = kCoachModels,
    this._timeout = kCoachSilenceTimeout,
    this._firstWordTimeout = kCoachFirstWordTimeout,
    this._systemPrompt = kCoachSystemPrompt,
  }) : _http = httpClient ?? http.Client(),
       _baseUrl = baseUrl.replaceAll(RegExp(r'/+$'), '');

  @override
  Future<CoachClientResult> send(
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async {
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
      return _result(
        await _callWithFallback(key, request, onOutput: onOutput, abort: abort),
      );
    } catch (_) {
      // Nothing above throws on purpose; this keeps the contract if it does.
      return const CoachFailure(CoachFailureKind.unavailable);
    }
  }

  /// Calls the first model and, on a 429, 5xx, network error, or timeout,
  /// tries the next one. The last attempt decides the outcome. A rejected key
  /// or request never falls back: another model would be refused the same way.
  ///
  /// A request Google calls malformed is sent once more without the schema and
  /// thinking level, the two parts whose rules have changed before. The prompt
  /// describes the same answer and the validator checks it either way, so an
  /// installed app keeps working when they change again.
  Future<GeminiAttempt> _callWithFallback(
    String key,
    CoachRequest request, {
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async {
    var stopped = false;
    if (abort != null) unawaited(abort.whenComplete(() => stopped = true));
    late GeminiAttempt last;
    for (final model in _models) {
      last = await attempt(
        key,
        request,
        model,
        // Photos can take that long to upload.
        firstWord:
            identical(model, _models.last) || request.images.isNotEmpty
                ? null
                : _firstWordTimeout,
        onOutput: onOutput,
        abort: abort,
      );
      if (last.kind == GeminiAttemptKind.failed &&
          last.status == 400 &&
          !stopped) {
        last = await attempt(
          key,
          request,
          GeminiModel(model.name),
          plain: true,
          onOutput: onOutput,
          abort: abort,
        );
      }
      final another =
          last.kind == GeminiAttemptKind.rateLimited ||
          last.kind == GeminiAttemptKind.retryable ||
          last.kind == GeminiAttemptKind.offline;
      if (!another || stopped) break;
    }
    return last;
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
  /// without the fallback. [plain] leaves out the schema. One with no word
  /// after [firstWord] has failed.
  Future<GeminiAttempt> attempt(
    String key,
    CoachRequest request,
    GeminiModel model, {
    bool plain = false,
    Duration? firstWord,
    void Function(String output)? onOutput,
    Future<void>? abort,
  }) async {
    GeminiAttempt ended(GeminiAttemptKind kind, [int status = 0]) =>
        GeminiAttempt(kind: kind, model: model.name, status: status);

    // Either ends the request: the user, or this attempt running out of time.
    final cut = Completer<void>();
    void end() {
      if (!cut.isCompleted) cut.complete();
    }

    if (abort != null) unawaited(abort.whenComplete(end));
    var late = false;
    final waiting =
        firstWord == null
            ? null
            : Timer(firstWord, () {
              late = true;
              end();
            });
    onOutput?.call('');
    try {
      final call = http.AbortableRequest(
          'POST',
          Uri.parse(
            '$_baseUrl/models/${Uri.encodeComponent(model.name)}'
            ':streamGenerateContent?alt=sse',
          ),
          abortTrigger: cut.future,
        )
        ..headers.addAll({
          'Content-Type': 'application/json',
          // In a header, not the URL, so it can't end up in a log of
          // requested addresses.
          'x-goog-api-key': key,
        })
        ..body = jsonEncode(
          buildRequestBody(
            request,
            systemPrompt: _systemPrompt,
            thinkingLevel: model.thinkingLevel,
            schema: !plain,
          ),
        );
      final response = await _http.send(call).timeout(_timeout);
      final status = response.statusCode;
      if (status < 200 || status >= 300) {
        final body = await response.stream.bytesToString().timeout(_timeout);
        return ended(classifyFailure(status, body), status);
      }
      final answer = GeminiStreamReader();
      await for (final line in response.stream
          .timeout(_timeout)
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
        if (answer.add(line)) {
          waiting?.cancel();
          onOutput?.call(answer.output);
        }
      }
      answer.close();
      if (answer.errorStatus case final failed?) {
        return ended(classifyFailure(failed, ''), failed);
      }
      if (answer.output.trim().isEmpty) {
        return ended(GeminiAttemptKind.failed, status);
      }
      return GeminiAttempt(
        kind: GeminiAttemptKind.ok,
        model: model.name,
        status: status,
        output: answer.output,
        inputTokens: answer.inputTokens,
        outputTokens: answer.outputTokens,
      );
    } on TimeoutException {
      return ended(GeminiAttemptKind.retryable);
    } on SocketException {
      return ended(GeminiAttemptKind.offline);
    } on http.ClientException {
      return ended(
        late ? GeminiAttemptKind.retryable : GeminiAttemptKind.offline,
      );
    } finally {
      waiting?.cancel();
      end();
    }
  }

  /// The JSON body of one call: instructions and data as the system
  /// instruction, the conversation as contents, and the response schema, which
  /// Gemini enforces or answers with a 400.
  static Map<String, dynamic> buildRequestBody(
    CoachRequest request, {
    String systemPrompt = kCoachSystemPrompt,
    String? thinkingLevel,
    bool schema = true,
  }) {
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
              for (final image in turn.images)
                {
                  'inlineData': {
                    'mimeType': image.mimeType,
                    'data': base64Encode(image.bytes),
                  },
                },
              {'text': turn.text},
            ],
          },
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        if (schema) 'responseJsonSchema': coachResponseSchema,
        if (thinkingLevel != null)
          'thinkingConfig': {'thinkingLevel': thinkingLevel},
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

  /// Releases the HTTP client's connections.
  void close() => _http.close();
}

/// Collects a streamed answer from its server-sent events. Each one carries a
/// `generateContent` response with the next piece of the text.
class GeminiStreamReader {
  final StringBuffer _output = StringBuffer();
  final StringBuffer _event = StringBuffer();
  int inputTokens = 0;
  int outputTokens = 0;

  /// The status of an error Google reported after the answer had started.
  int? errorStatus;

  String get output => _output.toString();

  /// Reads one line. Returns whether the answer grew. An event ends at the
  /// blank line after it.
  bool add(String line) {
    if (line.startsWith('data:')) {
      _event.write(line.substring(5));
      return false;
    }
    return line.trim().isEmpty && close();
  }

  /// Reads the event collected so far, if any. Returns whether the answer
  /// grew. Anything this build doesn't understand is passed over.
  bool close() {
    if (_event.isEmpty) return false;
    final text = _event.toString();
    _event.clear();
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return false;
    }
    if (decoded is! Map) return false;
    if (decoded['error'] case final Map<dynamic, dynamic> error) {
      final code = error['code'];
      errorStatus = code is int ? code : 500;
      return false;
    }
    _count(decoded['usageMetadata']);
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) return false;
    final candidate = candidates.first;
    final content = candidate is Map ? candidate['content'] : null;
    final parts = content is Map ? content['parts'] : null;
    if (parts is! List) return false;
    var grew = false;
    for (final part in parts.whereType<Map<dynamic, dynamic>>()) {
      // Thinking models can return thought parts; they aren't the answer.
      final piece = part['text'];
      if (part['thought'] == true || piece is! String || piece.isEmpty) {
        continue;
      }
      _output.write(piece);
      grew = true;
    }
    return grew;
  }

  void _count(Object? usage) {
    if (usage is! Map) return;
    int count(String field) =>
        usage[field] is num ? (usage[field] as num).toInt() : 0;
    // Every event repeats the running totals.
    inputTokens = count('promptTokenCount');
    // Thinking tokens are billed as output.
    outputTokens = count('candidatesTokenCount') + count('thoughtsTokenCount');
  }
}
