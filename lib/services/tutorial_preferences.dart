import 'package:shared_preferences/shared_preferences.dart';

import 'recovery_ledger.dart';

/// Installation-local tutorial choices, separate from exported app settings.
class TutorialPreferences {
  static const String introPendingKey = 'intro_pending_v1';
  static const String tourPendingKey = 'guided_tour_pending_v1';
  static const String exerciseReorderTipKey = 'exercise_reorder_tip_v1';
  static const String workoutGesturesHintKey = 'workout_gestures_hint_v1';
  static const String setDoneGuideKey = 'set_done_guide_v1';

  /// Called before Hive migration so existing installations stay opted out:
  /// an installation that ran the id-key migration predates the intro.
  static Future<bool> loadIntroPending() async {
    final prefs = await SharedPreferences.getInstance();
    final pending =
        prefs.getBool(introPendingKey) ??
        !await RecoveryLedger.idKeysMigrated();
    if (!prefs.containsKey(tourPendingKey)) {
      await _save(prefs, tourPendingKey, pending);
    }
    await _save(prefs, introPendingKey, pending);
    return pending;
  }

  static Future<void> finishIntro({bool skipTutorial = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (skipTutorial) {
      await _save(prefs, tourPendingKey, false);
      await _save(prefs, workoutGesturesHintKey, true);
    }
    await _save(prefs, introPendingKey, false);
  }

  static Future<bool> isTourPending() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(tourPendingKey) ?? false;
  }

  /// Consume before showing: Skip, Back, or closing the app all count as seen.
  /// The tour, finished or skipped, leaves the workout's gestures hint to come.
  static Future<void> markTourSeen() async {
    final prefs = await SharedPreferences.getInstance();
    await _save(prefs, tourPendingKey, false);
    await _save(prefs, workoutGesturesHintKey, true);
  }

  /// Whether the workout log should show, once, the interactions nobody can
  /// guess (tap a number, hold a set, hold an exercise name). Off unless the
  /// tour has run, so installs that predate it are left alone.
  static Future<bool> isWorkoutGesturesHintPending() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(workoutGesturesHintKey) ?? false;
  }

  /// Settings → Replay tutorial shows the hint again.
  static Future<void> requestWorkoutGesturesHint() async {
    final prefs = await SharedPreferences.getInstance();
    await _save(prefs, workoutGesturesHintKey, true);
  }

  /// Got it: the hint is not shown again.
  static Future<void> dismissWorkoutGesturesHint() async {
    final prefs = await SharedPreferences.getInstance();
    await _save(prefs, workoutGesturesHintKey, false);
  }

  /// Whether the workout should show, once, how a set is marked done. On for
  /// every installation, old ones included: marking sets arrived after them.
  static Future<bool> isSetDoneGuidePending() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(setDoneGuideKey) ?? true;
  }

  /// Got it: the guide is not shown again.
  static Future<void> dismissSetDoneGuide() async {
    final prefs = await SharedPreferences.getInstance();
    await _save(prefs, setDoneGuideKey, false);
  }

  /// Whether to mention that an exercise can be held and dragged, recording
  /// it as mentioned. It is said once, the first time an exercise is moved
  /// from its menu, the moment someone is looking for a way to reorder.
  static Future<bool> takeExerciseReorderTip() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(exerciseReorderTipKey) ?? false) return false;
    await _save(prefs, exerciseReorderTipKey, true);
    return true;
  }

  /// Someone who has dragged an exercise needs no tip about it.
  static Future<void> markExerciseReorderLearned() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(exerciseReorderTipKey) ?? false) return;
    await _save(prefs, exerciseReorderTipKey, true);
  }

  static Future<void> _save(
    SharedPreferences prefs,
    String key,
    bool value,
  ) async {
    if (!await prefs.setBool(key, value)) {
      throw StateError('Could not save tutorial preference.');
    }
  }
}
