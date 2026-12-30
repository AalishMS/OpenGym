import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Future<void> waitForSettingsLoad(SettingsProvider settings) async {
    final loaded = Completer<void>();
    settings.addListener(() {
      if (!loaded.isCompleted) loaded.complete();
    });
    await loaded.future;
  }

  test('fresh installs follow the system appearance and use cyan', () async {
    SharedPreferences.setMockInitialValues({});

    final settings = SettingsProvider();

    expect(settings.themeMode, ThemeMode.system);
    expect(settings.accentIndex, SettingsProvider.defaultAccentIndex);
    expect(settings.accentSeed, const Color(0xFF41B9B9));

    await waitForSettingsLoad(settings);

    expect(settings.themeMode, ThemeMode.system);
    expect(settings.accentIndex, SettingsProvider.defaultAccentIndex);
    expect(settings.accentSeed, const Color(0xFF41B9B9));
  });

  test(
    'settings read before the first frame are there from the start, once',
    () async {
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
      final later = SettingsProvider();
      await waitForSettingsLoad(later);
      expect(later.themeMode, ThemeMode.light);
    },
  );

  test('a new install still in the intro starts on system and keeps it '
      'after finishing the intro', () async {
    SharedPreferences.setMockInitialValues({});
    // The order `main` uses: record the intro flag, then settle the theme.
    expect(await TutorialPreferences.loadIntroPending(), isTrue);
    expect(await SettingsProvider.resolveStoredThemeMode(), ThemeMode.system);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('theme_mode'), ThemeMode.system.index);

    // Finishing the intro makes the install look used; the stored choice
    // must win so the next launch does not fall back to light.
    await TutorialPreferences.finishIntro();
    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);
    expect(settings.themeMode, ThemeMode.system);
  });

  test('an existing install that never chose a theme stays light', () async {
    // An update: the intro was finished long ago, no theme was ever saved.
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.introPendingKey: false,
      'idkey_migration_v1_done': true,
    });

    expect(await SettingsProvider.resolveStoredThemeMode(), ThemeMode.light);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('theme_mode'), ThemeMode.light.index);

    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);
    expect(settings.themeMode, ThemeMode.light);
  });

  test('an install from before the intro flag stays light', () async {
    // Only the Hive migration marker exists; the intro flag was never set.
    SharedPreferences.setMockInitialValues({'idkey_migration_v1_done': true});

    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);

    expect(settings.themeMode, ThemeMode.light);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt('theme_mode'), ThemeMode.light.index);
  });

  test('saved appearance choices override first-run defaults', () async {
    SharedPreferences.setMockInitialValues({
      'theme_mode': ThemeMode.dark.index,
      'accent_color': 0,
      TutorialPreferences.introPendingKey: true,
    });

    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);

    expect(settings.themeMode, ThemeMode.dark);
    expect(settings.accentIndex, 0);
    expect(settings.accentSeed, const Color(0xFF6AA9ED));
  });

  test('a saved system choice survives on an existing install', () async {
    SharedPreferences.setMockInitialValues({
      'theme_mode': ThemeMode.system.index,
      TutorialPreferences.introPendingKey: false,
    });

    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);

    expect(settings.themeMode, ThemeMode.system);
  });

  test('the Coach is off until the user turns it on', () async {
    SharedPreferences.setMockInitialValues({});

    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);
    expect(settings.coachEnabled, isFalse);

    await settings.setCoachEnabled(true);
    final reloaded = SettingsProvider();
    await waitForSettingsLoad(reloaded);
    expect(reloaded.coachEnabled, isTrue);
  });

  test('workouts keep the accent until plan colours are turned on, and that '
      'persists', () async {
    SharedPreferences.setMockInitialValues({});

    final settings = SettingsProvider();
    expect(settings.planColorsInWorkouts, isFalse);
    await waitForSettingsLoad(settings);
    expect(settings.planColorsInWorkouts, isFalse);

    await settings.setPlanColorsInWorkouts(true);
    final reloaded = SettingsProvider();
    await waitForSettingsLoad(reloaded);
    expect(reloaded.planColorsInWorkouts, isTrue);
  });

  test('a new install still in the intro starts with plan colours off and '
      'keeps that after finishing the intro', () async {
    SharedPreferences.setMockInitialValues({});
    // The order `main` uses: record the intro flag, then settle the settings.
    expect(await TutorialPreferences.loadIntroPending(), isTrue);
    await SettingsProvider.preload();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('plan_colors_in_workouts'), isFalse);
    expect(SettingsProvider().planColorsInWorkouts, isFalse);

    // Finishing the intro makes the install look used; the stored answer
    // must win so the next launch does not turn plan colours on.
    await TutorialPreferences.finishIntro();
    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);
    expect(settings.planColorsInWorkouts, isFalse);
  });

  test('an existing install that never touched the switch keeps its plan '
      'colours', () async {
    for (final used in [
      // An update: the intro was finished long ago.
      {TutorialPreferences.introPendingKey: false},
      // From before the intro: only the Hive migration marker exists.
      {'idkey_migration_v1_done': true},
    ]) {
      SharedPreferences.setMockInitialValues(used);

      expect(await SettingsProvider.resolveStoredPlanColors(), isTrue);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('plan_colors_in_workouts'), isTrue, reason: '$used');

      final settings = SettingsProvider();
      await waitForSettingsLoad(settings);
      expect(settings.planColorsInWorkouts, isTrue, reason: '$used');
    }
  });

  test('a stored plan colours choice wins on any install', () async {
    for (final stored in [true, false]) {
      for (final introPending in [true, false]) {
        SharedPreferences.setMockInitialValues({
          'plan_colors_in_workouts': stored,
          TutorialPreferences.introPendingKey: introPending,
        });

        expect(await SettingsProvider.resolveStoredPlanColors(), stored);
        final settings = SettingsProvider();
        await waitForSettingsLoad(settings);
        expect(
          settings.planColorsInWorkouts,
          stored,
          reason: 'stored $stored, intro pending $introPending',
        );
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

  test('weights default to kilograms and a pounds choice persists', () async {
    SharedPreferences.setMockInitialValues({});

    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);
    expect(settings.weightUnit, 'kg');

    await settings.setWeightUnit('lbs');
    final reloaded = SettingsProvider();
    await waitForSettingsLoad(reloaded);
    expect(reloaded.weightUnit, 'lbs');
  });

  test('a stored unit reads as kg or lbs and nothing else', () async {
    for (final (stored, expected) in [
      ('lbs', 'lbs'),
      ('lb', 'lbs'),
      ('kg', 'kg'),
      ('stone', 'kg'),
    ]) {
      SharedPreferences.setMockInitialValues({'weight_unit': stored});
      final settings = SettingsProvider();
      await waitForSettingsLoad(settings);
      expect(settings.weightUnit, expected, reason: stored);
    }

    SharedPreferences.setMockInitialValues({});
    final settings = SettingsProvider();
    await waitForSettingsLoad(settings);
    await settings.setWeightUnit('lb');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('weight_unit'), 'lbs');
  });
}
