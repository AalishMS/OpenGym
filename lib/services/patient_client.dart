import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Ends a request once the connection has gone quiet, so nothing that waits
/// for one waits for ever: neither [http.Client] nor the Supabase SDK sets a
/// limit of its own.
///
/// It limits silence, not the whole request. A large download over a slow
/// connection that keeps moving is left to finish, where a limit on its total
/// time would fail it on every try.
class PatientClient extends http.BaseClient {
  PatientClient([http.Client? inner]) : _inner = inner ?? http.Client();

  final http.Client _inner;

  /// How long the server may take to start answering, beyond the time
  /// [uploadBytesPerSecond] allows for sending the request.
  @visibleForTesting
  static Duration answerWithin = const Duration(seconds: 30);

  /// How long an answer that has started may pause.
  @visibleForTesting
  static Duration resumeWithin = const Duration(seconds: 20);

  /// The slowest upload worth waiting for.
  static const int uploadBytesPerSecond = 8 * 1024;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = request.finalize();
    // Completing this drops the connection of a request that was given up on.
    final dropped = Completer<void>();
    void drop() {
      if (!dropped.isCompleted) dropped.complete();
    }

    if (request case http.Abortable(:final abortTrigger?)) {
      unawaited(abortTrigger.whenComplete(drop));
    }
    final copy =
        http.AbortableStreamedRequest(
            request.method,
            request.url,
            abortTrigger: dropped.future,
          )
          ..headers.addAll(request.headers)
          ..contentLength = request.contentLength
          ..followRedirects = request.followRedirects
          ..maxRedirects = request.maxRedirects
          ..persistentConnection = request.persistentConnection;
    unawaited(
      copy.sink.addStream(body).then((_) => copy.sink.close(), onError: (_) {}),
    );

    final sending = Duration(
      seconds: (request.contentLength ?? 0) ~/ uploadBytesPerSecond,
    );
    final response = await _inner
        .send(copy)
        .timeout(
          answerWithin + sending,
          onTimeout: () {
            drop();
            throw TimeoutException('The server did not answer.');
          },
        );
    return http.StreamedResponse(
      response.stream.timeout(
        resumeWithin,
        onTimeout: (sink) {
          sink
            ..addError(TimeoutException('The answer stopped coming.'))
            ..close();
          drop();
        },
      ),
      response.statusCode,
      contentLength: response.contentLength,
      request: request,
      headers: response.headers,
      isRedirect: response.isRedirect,
      persistentConnection: response.persistentConnection,
      reasonPhrase: response.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}
