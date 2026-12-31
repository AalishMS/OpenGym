import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/patient_client.dart';

/// Against a real local server, so the connection is really dropped.
void main() {
  late HttpServer server;
  late PatientClient client;
  late void Function(HttpRequest) handle;
  final answerWithin = PatientClient.answerWithin;
  final resumeWithin = PatientClient.resumeWithin;

  setUp(() async {
    PatientClient.answerWithin = const Duration(milliseconds: 300);
    PatientClient.resumeWithin = const Duration(milliseconds: 300);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => handle(request));
    client = PatientClient();
  });
  tearDown(() async {
    client.close();
    await server.close(force: true);
    PatientClient.answerWithin = answerWithin;
    PatientClient.resumeWithin = resumeWithin;
  });
  Uri url() => Uri.parse('http://127.0.0.1:${server.port}/');

  test('a server that never answers ends the request', () async {
    // A bare socket, which sees the other side hang up.
    final silent = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(silent.close);
    final gone = Completer<void>();
    silent.listen((socket) {
      void over([Object? _]) => gone.isCompleted ? null : gone.complete();
      socket.listen((_) {}, onDone: over, onError: over);
    });
    await expectLater(
      client.get(Uri.parse('http://127.0.0.1:${silent.port}/')),
      throwsA(isA<TimeoutException>()),
    );
    // Given up on, not left running in the background.
    await gone.future;
  });

  test('an answer that stops half way ends the request', () async {
    handle = (request) async {
      request.response
        ..bufferOutput = false
        ..contentLength = 100
        ..write('half');
      await request.response.flush();
    };
    await expectLater(client.get(url()), throwsA(isA<TimeoutException>()));
  });

  test('a slow answer that keeps coming is left to finish', () async {
    // The whole answer takes longer than either limit; no pause comes near one.
    PatientClient.answerWithin = const Duration(seconds: 1);
    PatientClient.resumeWithin = const Duration(seconds: 1);
    handle = (request) async {
      request.response.bufferOutput = false;
      for (var i = 0; i < 5; i++) {
        request.response.write('part $i;');
        await request.response.flush();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      await request.response.close();
    };
    final response = await client.get(url());
    expect(response.body, endsWith('part 4;'));
  });
}
