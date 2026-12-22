import 'package:flutter/services.dart';

/// Haptics named for what happened, so the same moment always feels the same.
///
/// The keypad keeps its own key clicks. The system's haptic setting still
/// decides whether any of these play.
class Haptics {
  Haptics._();

  /// A choice moved: another main tab selected, the workout changing plan,
  /// a plan dropped into a new place in the order, the workout opened from
  /// Home, a set added. The
  /// lightest tick, for a change the eye also sees.
  static void selection() => HapticFeedback.selectionClick();

  /// A card picked up to be dragged into a new place.
  static void lift() => HapticFeedback.lightImpact();

  /// The workout clock started.
  static void confirm() => HapticFeedback.mediumImpact();

  /// A set entered as a new record, or a workout logged.
  static void celebrate() => HapticFeedback.heavyImpact();
}
