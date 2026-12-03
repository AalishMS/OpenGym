import 'package:gymapp/services/coach/coach_key_store.dart';

/// A valid-looking key for tests. Never a real one.
const String kTestCoachKey = 'AIzaSyTestKeyNotReal0000000000000000000';

/// A [CoachKeyStore] in memory, with a switch to make storage fail.
class MemoryCoachKeyStore implements CoachKeyStore {
  String? value;
  bool failing = false;
  int reads = 0;

  MemoryCoachKeyStore([this.value]);

  @override
  Future<String?> read() async {
    reads++;
    if (failing) throw StateError('storage unavailable');
    return value;
  }

  @override
  Future<void> write(String key) async {
    if (failing) throw StateError('storage unavailable');
    value = key;
  }

  @override
  Future<void> delete() async {
    if (failing) throw StateError('storage unavailable');
    value = null;
  }
}
