import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../utils/plates.dart';
import '../utils/weight_units.dart';

/// The bar each exercise is loaded on, remembered on this device.
///
/// A curl bar, a squat bar and a plate-loaded machine differ, so the choice is
/// kept per exercise and per unit (a 45 lb bar is no kilogram bar). It
/// describes the gym someone trains in, not their training, so it is neither
/// synced nor backed up.
class PlatePreferences {
  static const String barsKey = 'plate_bars_v1';

  static String _entry(String unit, String exerciseId) =>
      '${normalizeWeightUnit(unit)}|$exerciseId';

  /// The bar last chosen for [exerciseId] in [unit], or that unit's standard
  /// bar. A stored bar the unit no longer offers reads as the standard one.
  static Future<double> barFor(String exerciseId, String unit) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final stored =
          _decode(prefs.getString(barsKey))[_entry(unit, exerciseId)];
      if (stored != null && barsFor(unit).contains(stored)) return stored;
    } catch (error) {
      debugPrint('Could not read the bar preference: $error');
    }
    return defaultBar(unit);
  }

  static Future<void> setBar(String exerciseId, String unit, double bar) async {
    final prefs = await SharedPreferences.getInstance();
    final bars = _decode(prefs.getString(barsKey));
    // The standard bar is the fallback, so it is not worth an entry.
    if (bar == defaultBar(unit)) {
      bars.remove(_entry(unit, exerciseId));
    } else {
      bars[_entry(unit, exerciseId)] = bar;
    }
    await prefs.setString(barsKey, jsonEncode(bars));
  }

  static Map<String, double> _decode(String? stored) {
    if (stored == null) return {};
    final decoded = jsonDecode(stored);
    if (decoded is! Map) return {};
    return {
      for (final entry in decoded.entries)
        if (entry.key is String && entry.value is num)
          entry.key as String: (entry.value as num).toDouble(),
    };
  }
}
