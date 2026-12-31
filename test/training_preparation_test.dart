import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/auth/data_preparation_failure.dart';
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

  testWidgets('pending replacement failure hides pushed workout content', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: TrainingDataGate(child: Text('Log workout'))),
    );
    expect(find.text('Log workout'), findsOneWidget);
    TrainingBlockRestore.recoveryFailure.value = TrainingPreparationException(
      StateError('interrupted'),
    );
    await tester.pumpAndSettle();
    expect(find.text('Log workout'), findsNothing);
    expect(find.text('Export safety copy'), findsOneWidget);
    TrainingBlockRestore.recoveryFailure.value = null;
    await tester.pumpAndSettle();
    expect(find.text('Log workout'), findsOneWidget);
  });

  testWidgets('a recovery is offered only to the account it belongs to', (
    tester,
  ) async {
    addTearDown(() async {
      TrainingBlockRestore.recoveryFailure.value = null;
      TrainingBlockRestore.recoveryOwnerId = null;
      await SupabaseService.signOut();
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

  testWidgets(
    'failed preparation offers retry and safety export without exposing logger',
    (tester) async {
      var retries = 0;
      var exports = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: DataPreparationFailure(
            onRetry: () async {
              retries++;
            },
            onExport: () async {
              exports++;
            },
          ),
        ),
      );
      expect(find.text('Your training data needs recovery'), findsOneWidget);
      expect(find.text('Log workout'), findsNothing);
      await tester.tap(find.text('Export safety copy'));
      await tester.pumpAndSettle();
      expect(exports, 1);
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(retries, 1);
    },
  );
}
