import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/recovery_ledger.dart';
import '../services/tutorial_preferences.dart';
import '../utils/region_defaults.dart';
import '../utils/weight_units.dart';

/// A user-selectable accent, stored as a single **seed**.
///
/// There used to be a hand-picked `dark`/`light` pair here, and both were wrong
/// often enough to matter: the light hexes were only reachable through
/// `accentColorLight`, which one file read, so light mode drew the dark palette
/// (CYAN at 1.79:1), and four of the seven intended light values missed 4.5:1
/// anyway. A seed carries only hue and chroma; every *role* — the text accent,
/// the fill, its label, the two washes — is solved per brightness against the
/// real ground in `buildTheme`. There is no per-mode value left to get wrong.
class AppAccent {
  final String name;

  /// Hue and chroma. Its lightness is a starting point, not a promise: roles
  /// move it as far as legibility demands and no further.
  final Color seed;

  const AppAccent({required this.name, required this.seed});
}

class SettingsProvider with ChangeNotifier {
  /// What a new installation starts on: the phone's own appearance.
  static const ThemeMode defaultThemeMode = ThemeMode.system;

  /// What an installation from before [defaultThemeMode] became `system` keeps
  /// when its user never chose a theme. Those users have always seen light, so
  /// an update must not flip their appearance.
  static const ThemeMode legacyThemeMode = ThemeMode.light;

  static const int defaultAccentIndex = 4;

  /// What a new installation starts on: every workout in the app's accent,
  /// until the user turns *Plan colors in workouts* on.
  static const bool defaultPlanColorsInWorkouts = false;

  /// What an installation from before [defaultPlanColorsInWorkouts] became
  /// false keeps when its user never touched the switch. Its workouts have
  /// always worn their plans' colours, so an update must not recolour them.
  static const bool legacyPlanColorsInWorkouts = true;

  /// What an installation from before the unit and the week start followed
  /// the device's region keeps when its user never chose one. It has always
  /// shown these, and weights already typed were typed as kilograms.
  static const String legacyWeightUnit = kWeightUnitKg;
  static const int legacyWeekStart = DateTime.monday;

  static const String _themeKey = 'theme_mode';
  static const String _accentColorKey = 'accent_color';
  static const String _weightUnitKey = 'weight_unit';
  static const String _coachEnabledKey = 'coach_enabled';
  static const String _weekStartKey = 'week_starts_on';
  static const String _planColorsKey = 'plan_colors_in_workouts';

  /// The days a week can start on, as Settings offers them: Monday first,
  /// as the app always drew it, then the two other common starts.
  static const List<int> weekStartChoices = [
    DateTime.monday,
    DateTime.sunday,
    DateTime.saturday,
  ];

  /// **Order is persisted.** `_accentIndex` is stored as an integer, so indices
  /// Each index keeps its original color family so saved preferences survive
  /// palette refinements. Green remains at 7; cyan remains the default at 4.
  ///
  /// Every seed sits at OKLab lightness 0.72 — it is also the dark-mode accent
  /// — and is specified by hue and *vividness* (share of the sRGB chroma ceiling
  /// at that hue), not by absolute chroma. Vividness is what the roles carry
  /// into each mode, so matching it keeps the set evenly saturated: 0.64–0.85
  /// for the colours, lower for rose and violet, whose wide gamut reads as
  /// louder per unit, and 0.24 for slate.
  static const List<AppAccent> accents = [
    AppAccent(name: 'Blue', seed: Color(0xFF6AA9ED)), // h252 v.80
    AppAccent(name: 'Amber', seed: Color(0xFFDB9339)), // h68 v.85
    AppAccent(name: 'Coral', seed: Color(0xFFE98764)), // h40 v.72
    AppAccent(name: 'Rose', seed: Color(0xFFE282A4)), // h358 v.64
    AppAccent(name: 'Teal', seed: Color(0xFF41B9B9)), // h195 v.85
    AppAccent(name: 'Violet', seed: Color(0xFFA399E1)), // h290 v.66
    // Enough tint to stay distinct from disabled neutral text in light mode.
    AppAccent(name: 'Slate', seed: Color(0xFF96A6BB)), // h255 v.24
    AppAccent(name: 'Green', seed: Color(0xFF59BD79)), // h152 v.72
  ];

  ThemeMode _themeMode = defaultThemeMode;
  int _accentIndex = defaultAccentIndex;
  String _weightUnit = legacyWeightUnit;
  bool _coachEnabled = false;
  int _weekStartsOn = legacyWeekStart;
  bool _planColorsInWorkouts = defaultPlanColorsInWorkouts;

  ThemeMode get themeMode => _themeMode;
  int get accentIndex => _accentIndex;

  /// `kg` or `lbs`: how weights are shown and typed. Storage is always
  /// kilograms; see `utils/weight_units.dart`.
  String get weightUnit => _weightUnit;

  /// The AI Coach is opt-in: off until the user turns it on in Settings.
  bool get coachEnabled => _coachEnabled;

  /// The weekday (`DateTime.monday` … `DateTime.sunday`) every week in the
  /// app starts on: Home's week strip and *Done* marks, and Stats' weeks.
  int get weekStartsOn => _weekStartsOn;

  /// Whether a workout and its summary wear their plan's colour (`PlanTheme`)
  /// or keep the app's accent whichever plan is open. Off unless the user
  /// turns it on ([defaultPlanColorsInWorkouts]).
  bool get planColorsInWorkouts => _planColorsInWorkouts;

  /// The active accent's seed — the *only* accent value that leaves this
  /// provider, and it exists for exactly one caller: `main.dart`, which hands it
  /// to `buildTheme` once per brightness.
  ///
  /// Widgets must not read this. A seed is not a colour you can paint: it has no
  /// mode and no guaranteed contrast. Use `accentColor(context)` (or
  /// `accentFillColor` / `accentMutedColor` / `accentDimColor`) from
  /// `theme/app_theme.dart`, which return tones already solved against the ground
  /// they will actually be drawn on. The getter this replaces returned the dark
  /// hex unconditionally, and twenty-six widgets read it — which is precisely how
  /// light mode ended up unthemed.
  Color get accentSeed => accents[_accentIndex].seed;

  /// Starts on the settings [preload] read, when it ran, so the first frame
  /// already has the user's theme and units. Otherwise they load and notify.
  SettingsProvider() {
    final prefs = _preloaded;
    _preloaded = null;
    if (prefs == null) {
      _loadSettings();
    } else {
      _read(prefs);
    }
  }

  static SharedPreferences? _preloaded;

  /// Settles what depends on whether the installation is new
  /// ([_settleDefaults]), and keeps the stored settings for the next
  /// provider made. `main` calls it before the first frame: loading them
  /// after it built the app twice, once in the default theme and once more,
  /// easing between the two, in the user's own.
  static Future<void> preload() async {
    await _settleDefaults();
    _preloaded = await SharedPreferences.getInstance();
  }

  static Future<void> _settleDefaults() async {
    await resolveStoredThemeMode();
    await resolveStoredPlanColors();
    await resolveStoredWeightUnit();
    await resolveStoredWeekStart();
  }

  /// The weight unit for [context], or kilograms where no provider is in
  /// scope (isolated widget tests, previews). [listen] as for `Provider.of`.
  static String unitOf(BuildContext context, {bool listen = true}) =>
      normalizeWeightUnit(
        Provider.of<SettingsProvider?>(context, listen: listen)?.weightUnit,
      );

  /// The first day of the week for [context], or Monday where no provider
  /// is in scope (isolated widget tests, previews). [listen] as for
  /// `Provider.of`.
  static int weekStartOf(BuildContext context, {bool listen = true}) =>
      Provider.of<SettingsProvider?>(context, listen: listen)?.weekStartsOn ??
      DateTime.monday;

  /// Whether workouts wear their plan's colour, for [context], or the
  /// default (off) where no provider is in scope (isolated widget tests,
  /// previews). Call it from a `build`: it rebuilds [context] only when this
  /// setting changes.
  static bool planColorsOf(BuildContext context) =>
      context.select<SettingsProvider?, bool>(
        (settings) =>
            settings?.planColorsInWorkouts ?? defaultPlanColorsInWorkouts,
      );

  /// Whether [value] is a weekday a week can start on, for stored and
  /// restored settings.
  static bool isWeekday(Object? value) =>
      value is int && value >= DateTime.monday && value <= DateTime.sunday;

  Future<void> reload() => _loadSettings();

  /// Settle the theme for an installation that has never stored one, and
  /// persist the answer so it never has to be guessed again.
  ///
  /// `main` calls this before the first frame, so an existing installation is
  /// never drawn in the new default for a frame. The provider also calls it on
  /// load, where it is a no-op once a theme is stored.
  static Future<ThemeMode> resolveStoredThemeMode() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getInt(_themeKey);
    if (stored != null && stored >= 0 && stored < ThemeMode.values.length) {
      return ThemeMode.values[stored];
    }
    final mode = await _usedBefore(prefs) ? legacyThemeMode : defaultThemeMode;
    await prefs.setInt(_themeKey, mode.index);
    return mode;
  }

  /// Settle *Plan colors in workouts* for an installation that has never
  /// stored it, and persist the answer, as [resolveStoredThemeMode] does for
  /// the theme: once the intro is finished a new installation looks like an
  /// old one, so the answer has to be recorded at the first launch.
  ///
  /// A stored choice always wins. Without one, an installation that was in
  /// use before the default became off keeps its plan colours
  /// ([legacyPlanColorsInWorkouts]); a new one starts on the default.
  static Future<bool> resolveStoredPlanColors() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getBool(_planColorsKey);
    if (stored != null) return stored;
    final wears =
        await _usedBefore(prefs)
            ? legacyPlanColorsInWorkouts
            : defaultPlanColorsInWorkouts;
    await prefs.setBool(_planColorsKey, wears);
    return wears;
  }

  /// The region the device is set up for (`US`), or null when it names none.
  /// Replaceable so a test doesn't depend on the machine's.
  @visibleForTesting
  static String? Function() deviceRegion = _deviceRegion;

  static String? _deviceRegion() {
    for (final locale in WidgetsBinding.instance.platformDispatcher.locales) {
      final region = locale.countryCode;
      if (region != null && region.isNotEmpty) return region;
    }
    return null;
  }

  /// Settle the weight unit for an installation that has never stored one,
  /// and persist the answer, as [resolveStoredPlanColors] does: a new one
  /// takes what people weigh in where the device is, and one already in use
  /// keeps the kilograms it has shown all along ([legacyWeightUnit]).
  static Future<String> resolveStoredWeightUnit() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_weightUnitKey);
    if (stored != null) return normalizeWeightUnit(stored);
    final unit =
        await _usedBefore(prefs)
            ? legacyWeightUnit
            : weightUnitForRegion(deviceRegion());
    await prefs.setString(_weightUnitKey, unit);
    return unit;
  }

  /// Settle the first day of the week in the same way: the device's region
  /// for a new installation, Monday ([legacyWeekStart]) for one in use.
  static Future<int> resolveStoredWeekStart() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getInt(_weekStartKey);
    if (isWeekday(stored)) return stored!;
    final weekday =
        await _usedBefore(prefs)
            ? legacyWeekStart
            : weekStartForRegion(deviceRegion());
    await prefs.setInt(_weekStartKey, weekday);
    return weekday;
  }

  /// Whether this installation was in use before a default changed (the
  /// theme's, then plan colours in workouts, then the unit and week start).
  ///
  /// The first-run intro flag is the signal: `main` records it before any
  /// other startup work, `false` once the intro is finished or for an install
  /// that predates the intro. If it has not been recorded yet, fall back to
  /// the marker the intro uses to recognise an old install: `HiveService.init`
  /// has run its id-key migration on every installation since 1.0.1.
  static Future<bool> _usedBefore(SharedPreferences prefs) async {
    final introPending = prefs.getBool(TutorialPreferences.introPendingKey);
    if (introPending != null) return !introPending;
    return RecoveryLedger.idKeysMigrated();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();

    await _settleDefaults();
    _read(prefs);
    notifyListeners();
  }

  /// Takes every setting from [prefs], once [_settleDefaults] has run. The
  /// fallbacks apply only when a preference has never been written, so
  /// existing users keep their chosen theme and accent.
  void _read(SharedPreferences prefs) {
    final mode = prefs.getInt(_themeKey);
    if (mode != null && mode >= 0 && mode < ThemeMode.values.length) {
      _themeMode = ThemeMode.values[mode];
    }

    final accentColorIndex =
        prefs.getInt(_accentColorKey) ?? SettingsProvider.defaultAccentIndex;
    if (accentColorIndex >= 0 && accentColorIndex < accents.length) {
      _accentIndex = accentColorIndex;
    }

    _weightUnit = normalizeWeightUnit(prefs.getString(_weightUnitKey));
    _coachEnabled = prefs.getBool(_coachEnabledKey) ?? false;
    final weekStart = prefs.getInt(_weekStartKey);
    _weekStartsOn = isWeekday(weekStart) ? weekStart! : legacyWeekStart;
    _planColorsInWorkouts =
        prefs.getBool(_planColorsKey) ?? defaultPlanColorsInWorkouts;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    _themeMode = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_themeKey, mode.index);
    notifyListeners();
  }

  Future<void> setAccentColor(int index) async {
    if (index >= 0 && index < accents.length) {
      _accentIndex = index;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_accentColorKey, index);
      notifyListeners();
    }
  }

  Future<void> setWeightUnit(String unit) async {
    _weightUnit = normalizeWeightUnit(unit);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_weightUnitKey, _weightUnit);
    notifyListeners();
  }

  Future<void> setWeekStartsOn(int weekday) async {
    if (!isWeekday(weekday)) return;
    _weekStartsOn = weekday;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_weekStartKey, weekday);
    notifyListeners();
  }

  Future<void> setPlanColorsInWorkouts(bool value) async {
    _planColorsInWorkouts = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_planColorsKey, value);
    notifyListeners();
  }

  Future<void> setCoachEnabled(bool value) async {
    _coachEnabled = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_coachEnabledKey, value);
    notifyListeners();
  }
}
