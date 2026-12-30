import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/sync_service.dart';

void main() {
  test('the pull cursor is the latest server_seq, in any order', () {
    const earlier = '2026-09-07T10:22:15.935657+00:00';
    const later = '2026-09-12T03:51:55.094932+00:00';
    for (final (current, candidate, latest) in [
      (null, null, null),
      (null, earlier, earlier),
      (earlier, null, earlier),
      (earlier, later, later),
      (later, earlier, later),
      // One instant in two time zones: the cursor stays.
      (
        '2026-09-07T10:00:00+00:00',
        '2026-09-07T12:00:00+02:00',
        '2026-09-07T10:00:00+00:00',
      ),
      // Numbers, not text.
      ('2', '10', '10'),
      ('10', '2', '10'),
    ]) {
      expect(SyncService.maxSequence(current, candidate), latest);
    }
  });
}
