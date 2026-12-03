import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The clock synced edits are stamped with: this device's clock, moved by how
/// far it was from the server's clock when last measured.
///
/// Conflicts between devices are decided by which edit was made last, so every
/// device has to tell the time the same way. A phone whose clock runs an hour
/// fast would otherwise win every conflict for an hour, and one running slow
/// would have its edits silently replaced by older ones. Each sync measures
/// the offset from the server (`public.sync_clock()`), and every stamp that
/// takes part in a conflict (`updatedAt`, `deletedAt`, a block's duration
/// clock) comes from [now]. Times shown to the user or timed against the
/// device, such as a workout's date or its timer, keep the device's clock.
class SyncClock {
  SyncClock._();

  static const _offsetKey = 'sync_clock_offset_ms';

  /// A measurement this close to the offset in use changes nothing. Network
  /// delay makes every sample a little off, and an offset that moved on each
  /// sync could stamp an edit before the one it follows.
  static const tolerance = Duration(seconds: 2);

  /// A sample whose round trip took longer than this is too uncertain to use.
  static const maxRoundTrip = Duration(seconds: 5);

  /// How far a new stamp may fall behind the last one before it is let go.
  /// Smaller steps (an offset corrected by a few seconds, or the device clock
  /// nudged back) are held so this device's edits stay in order; a larger one
  /// is a clock being fixed, and the earlier stamps were the wrong ones.
  static const holdLimit = Duration(seconds: 10);

  static Duration _offset = Duration.zero;
  static DateTime? _last;

  /// The device's clock, which the measurement also reads. Tests replace it
  /// to model a phone whose clock is off.
  static DateTime Function() deviceNow = DateTime.now;

  /// How far the server's clock is ahead of this device's.
  static Duration get offset => _offset;

  /// The time to stamp a synced edit with.
  static DateTime now() {
    var value = deviceNow().add(_offset);
    final last = _last;
    if (last != null &&
        value.isBefore(last) &&
        last.difference(value) <= holdLimit) {
      // Keep the step at a whole millisecond: stamps are compared and sent to
      // the server at that grain, and Hive 2.2.3 stored only milliseconds.
      value = last.add(const Duration(milliseconds: 1));
    }
    _last = value;
    return value;
  }

  /// Loads the offset measured in an earlier run, so edits made before the
  /// first sync of this one are already corrected.
  static Future<void> restore() async {
    final stored = (await SharedPreferences.getInstance()).getInt(_offsetKey);
    if (stored != null) _offset = Duration(milliseconds: stored);
  }

  /// Takes one measurement: the server said [server] between [sentAt] and
  /// [receivedAt] on the device's clock. Returns whether the offset changed.
  static Future<bool> observe({
    required DateTime server,
    required DateTime sentAt,
    required DateTime receivedAt,
  }) async {
    final roundTrip = receivedAt.difference(sentAt);
    if (roundTrip.isNegative || roundTrip > maxRoundTrip) return false;
    final measured = server.difference(sentAt.add(roundTrip ~/ 2));
    if ((measured - _offset).abs() <= tolerance) return false;
    _offset = measured;
    await (await SharedPreferences.getInstance()).setInt(
      _offsetKey,
      measured.inMilliseconds,
    );
    return true;
  }

  @visibleForTesting
  static void reset({Duration offset = Duration.zero}) {
    _offset = offset;
    _last = null;
    deviceNow = DateTime.now;
  }
}
