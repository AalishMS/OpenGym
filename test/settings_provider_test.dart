import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  // `flutter_test_config.dart` gives tests a device with no region.
  tearDown(() => SettingsProvider.deviceRegion = () => null);

  /// A provider that has finished reading what is stored.
  Future<SettingsProvider> loadSettings() async {
    final settings = SettingsProvider();
    final loaded = Completer<void>();
    settings.addListener(() {
      if (!loaded.isCompleted) loaded.complete();
    });
    await loaded.future;
    return settings;
  }

  test('a fresh install has its defaults, and changes persist', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await loadSettings();
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.accentIndex, SettingsProvider.defaultAccentIndex);
    expect(settings.weightUnit, 'kg');
    expect(settings.coachEnabled, isFalse);
    expect(settings.planColorsInWorkouts, isFalse);

    await settings.setWeightUnit('lbs');
    await settings.setCoachEnabled(true);
    await settings.setPlanColorsInWorkouts(true);
    final reloaded = await loadSettings();
    expect(reloaded.weightUnit, 'lbs');
    expect(reloaded.coachEnabled, isTrue);
    expect(reloaded.planColorsInWorkouts, isTrue);
  });

  test('settings read before the first frame are there from the start, '
      'once', () async {
    SharedPreferences.setMockInitialValues({
      'theme_mode': ThemeMode.dark.index,
      'accent_color': 2,
      'weight_unit': 'lbs',
    });
    await SettingsProvider.preload();

    final settings = SettingsProvider();
    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.accentIndex, 2);
    expect(settings.weightUnit, 'lbs');

    // Only the first provider takes them; a later one reads what is stored.
    SharedPreferences.setMockInitialValues({
      'theme_mode': ThemeMode.light.index,
    });
    expect((await loadSettings()).themeMode, ThemeMode.light);
  });

  test('a new install keeps its defaults after finishing the intro', () async {
    SharedPreferences.setMockInitialValues({});
    // The order `main` uses: record the intro flag, then settle the settings.
    expect(await TutorialPreferences.loadIntroPending(), isTrue);
    await SettingsProvider.preload();
    expect(SettingsProvider().planColorsInWorkouts, isFalse);

    // Finishing the intro makes the install look used; the stored answers
    // must win so the next launch does not treat it as an old one.
    await TutorialPreferences.finishIntro();
    final settings = await loadSettings();
    expect(settings.themeMode, ThemeMode.system);
    expect(settings.planColorsInWorkouts, isFalse);
  });

  test('an existing install that never chose stays light and keeps its plan '
      'colours', () async {
    for (final used in [
      // An update: the intro was finished long ago.
      {TutorialPreferences.introPendingKey: false},
      // From before the intro: only the Hive migration marker exists.
      {'idkey_migration_v1_done': true},
    ]) {
      SharedPreferences.setMockInitialValues(used);
      final settings = await loadSettings();
      expect(settings.themeMode, ThemeMode.light, reason: '$used');
      expect(settings.planColorsInWorkouts, isTrue, reason: '$used');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('theme_mode'), ThemeMode.light.index);
      expect(prefs.getBool('plan_colors_in_workouts'), isTrue);
    }
  });

  test('a new install takes its unit and week start from the region, and '
      'keeps them', () async {
    for (final (region, unit, weekStart) in [
      ('US', 'lbs', DateTime.sunday),
      ('GB', 'kg', DateTime.monday),
      ('CA', 'kg', DateTime.sunday),
      ('EG', 'kg', DateTime.saturday),
      (null, 'kg', DateTime.monday),
    ]) {
      SharedPreferences.setMockInitialValues({});
      SettingsProvider.deviceRegion = () => region;
      expect(await TutorialPreferences.loadIntroPending(), isTrue);
      await SettingsProvider.preload();
      final settings = SettingsProvider();
      expect(settings.weightUnit, unit, reason: '$region');
      expect(settings.weekStartsOn, weekStart, reason: '$region');

      // Neither finishing the intro nor travelling changes them.
      await TutorialPreferences.finishIntro();
      SettingsProvider.deviceRegion = () => region == 'US' ? 'GB' : 'US';
      final later = await loadSettings();
      expect(later.weightUnit, unit, reason: '$region, later');
      expect(later.weekStartsOn, weekStart, reason: '$region, later');
    }
  });

  test('an install in use keeps kilograms and Monday, or what it chose, '
      'wherever it is', () async {
    SettingsProvider.deviceRegion = () => 'US';
    for (final used in [
      {TutorialPreferences.introPendingKey: false},
      {'idkey_migration_v1_done': true},
    ]) {
      SharedPreferences.setMockInitialValues(used);
      final settings = await loadSettings();
      expect(settings.weightUnit, 'kg', reason: '$used');
      expect(settings.weekStartsOn, DateTime.monday, reason: '$used');
    }
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.introPendingKey: true,
      'weight_unit': 'kg',
      'week_starts_on': DateTime.saturday,
    });
    final chosen = await loadSettings();
    expect(chosen.weightUnit, 'kg');
    expect(chosen.weekStartsOn, DateTime.saturday);
  });

  test('saved choices win on new and existing installs', () async {
    for (final introPending in [true, false]) {
      for (final (theme, planColors) in [
        (ThemeMode.dark, true),
        (ThemeMode.system, false),
      ]) {
        SharedPreferences.setMockInitialValues({
          'theme_mode': theme.index,
          'accent_color': 0,
          'plan_colors_in_workouts': planColors,
          TutorialPreferences.introPendingKey: introPending,
        });
        final settings = await loadSettings();
        final reason = '$theme, intro pending $introPending';
        expect(settings.themeMode, theme, reason: reason);
        expect(settings.accentIndex, 0, reason: reason);
        expect(settings.planColorsInWorkouts, planColors, reason: reason);
      }
    }
  });

  test('a backup restores the plan colours choice, and may leave it out', () {
    TrainingBlockRestore.validateSettings({});
    TrainingBlockRestore.validateSettings({'planColorsInWorkouts': false});
    for (final bad in [0, 'false', null]) {
      expect(
        () => TrainingBlockRestore.validateSettings({
          'planColorsInWorkouts': bad,
        }),
        throwsFormatException,
        reason: '$bad',
      );
    }
  });

  test('a stored unit reads as kg or lbs and nothing else', () async {
    for (final (stored, expected) in [
      ('lbs', 'lbs'),
      ('lb', 'lbs'),
      ('kg', 'kg'),
      ('stone', 'kg'),
    ]) {
      SharedPreferences.setMockInitialValues({'weight_unit': stored});
      expect((await loadSettings()).weightUnit, expected, reason: stored);
    }
  });
}
