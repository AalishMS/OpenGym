import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/auth/training_data_gate.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  Future<void> signIn(String id) => SupabaseService.auth.setInitialSession(
    jsonEncode({
      'access_token': id,
      'refresh_token': id,
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': id,
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
        'app_metadata': <String, dynamic>{},
        'user_metadata': <String, dynamic>{},
      },
    }),
  );

  testWidgets('a recovery is offered only to the account it belongs to', (
    tester,
  ) async {
    addTearDown(() {
      TrainingBlockRestore.recoveryFailure.value = null;
      TrainingBlockRestore.recoveryOwnerId = null;
    });
    Future<void> openAs(String id) async {
      await tester.runAsync(() => signIn(id));
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(id),
          home: const TrainingDataGate(child: Text('Log workout')),
        ),
      );
      await tester.pumpAndSettle();
    }

    TrainingBlockRestore.recoveryOwnerId = 'account-a';
    TrainingBlockRestore.recoveryFailure.value = TrainingPreparationException(
      StateError('interrupted'),
    );

    await openAs('account-b');
    expect(find.text('Export safety copy'), findsNothing);
    expect(find.text('Log workout'), findsOneWidget);

    // It is still there for its owner.
    await openAs('account-a');
    expect(find.text('Export safety copy'), findsOneWidget);
    expect(find.text('Log workout'), findsNothing);
    SupabaseService.auth.stopAutoRefresh();
  });
}
