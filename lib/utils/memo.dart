import 'package:flutter/foundation.dart';

/// One derived value, kept until its inputs change.
///
/// Inputs compare with `==`, which for lists and maps is identity: pass the
/// provider's list itself, not a copy, to key on "the data changed".
class Memo<T> {
  List<Object?>? _inputs;
  late T _value;

  /// How many times [compute] ran. A test counts it.
  @visibleForTesting
  int computations = 0;

  T call(List<Object?> inputs, T Function() compute) {
    final previous = _inputs;
    if (previous != null && listEquals(previous, inputs)) return _value;
    computations++;
    _value = compute();
    _inputs = inputs;
    return _value;
  }
}
