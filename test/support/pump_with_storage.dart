import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Allows real filesystem futures to finish between frames. Widget tests use
/// fake time, so pumpAndSettle alone cannot drain Hive's underlying I/O.
///
/// A write still on its way to disk schedules no frame, so one quiet round
/// doesn't mean the screen is done: it has to stay quiet for two. To wait for
/// something in particular, use [pumpUntil].
Future<void> pumpWithStorage(WidgetTester tester) async {
  final waited = Stopwatch()..start();
  for (var quiet = 0; quiet < 2;) {
    if (waited.elapsed > _patience) {
      fail('The screen did not settle after ${_patience.inSeconds}s.');
    }
    await _round(tester);
    quiet = tester.binding.hasScheduledFrame ? 0 : quiet + 1;
  }
}

/// How long a wait goes on, however slow the machine: it only ends a test that
/// would never finish.
const _patience = Duration(seconds: 60);

/// Pumps frames and real I/O until [done].
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  String? reason,
}) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > _patience) {
      fail(reason ?? 'Gave up waiting after ${waited.elapsed.inSeconds}s.');
    }
    await _round(tester);
  }
}

Future<void> _round(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 10)),
  );
  await tester.pump(const Duration(milliseconds: 100));
}

/// Hive queues retain the widget test zone that initiated a write. Drain and
/// close while that zone can still receive frames, before the next test starts.
Future<void> closeStorageWithFrames(
  WidgetTester tester,
  Future<void> Function() close,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  var closed = false;
  Object? failure;
  unawaited(
    close().then(
      (_) => closed = true,
      onError: (Object error) {
        failure = error;
        closed = true;
      },
    ),
  );
  await pumpUntil(
    tester,
    () => closed,
    reason: 'Close storage before leaving the test zone.',
  );
  if (failure != null) throw failure!;
}
