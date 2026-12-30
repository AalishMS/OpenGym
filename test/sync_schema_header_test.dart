import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const String _header = 'x-opengym-training-schema';

/// A real [SupabaseClient], created the way the app creates it (the schema
/// header defaults to 3), over a transport that records what leaves the
/// device.
(SupabaseClient, List<http.Request>) _client() {
  final sent = <http.Request>[];
  final client = SupabaseClient(
    'https://example.supabase.co',
    'publishable',
    headers: const {_header: '3'},
    authOptions: const AuthClientOptions(autoRefreshToken: false),
    httpClient: MockClient((request) async {
      sent.add(request);
      return http.Response(
        request.url.path.contains('/rpc/') ? 'null' : '[]',
        200,
        // The SDK reads the request back off the response.
        request: request,
        headers: {'content-type': 'application/json'},
      );
    }),
  );
  return (client, sent);
}

void main() {
  test('every request carries the last level asked for, next to the headers '
      'it had', () async {
    final (client, sent) = _client();
    addTearDown(client.dispose);

    SyncService.applySchemaHeader(client, 4);
    await client.rpc('activate_training_schema');
    await client.from('splits').select();
    SyncService.applySchemaHeader(client, 3);
    await client.rpc('activate_training_schema');
    await client.from('workout_sessions').upsert({'id': 'a'});

    expect(
      [for (final request in sent) request.headers[_header]],
      ['4', '4', '3', '3'],
    );
    expect(sent.last.headers['apikey'], 'publishable');
    expect(sent.last.headers['Authorization'], 'Bearer publishable');
  });
}
