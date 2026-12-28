// Starts the eval under the Flutter test runner. Use run.sh.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'run.dart';

void main() {
  test('coach eval', () async {
    final args = Platform.environment['COACH_EVAL_ARGS'] ?? '';
    await runEval(args.split(' ').where((arg) => arg.isNotEmpty).toList());
  }, timeout: Timeout.none);
}
