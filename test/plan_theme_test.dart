import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/data/plan_colors.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/tones.dart';
import 'package:gymapp/widgets/plan_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/plan_color_settings.dart';

/// Solved tones land on their target and are then rounded to 8 bits a
/// channel, which can cost a hundredth of a ratio.
const double _aa = 4.49;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Widget app(
    ThemeData theme,
    int planColor,
    ValueChanged<BuildContext> onBuild,
  ) => MaterialApp(
    theme: theme,
    home: PlanTheme(
      planColor: planColor,
      child: Builder(
        builder: (context) {
          onBuild(context);
          return const SizedBox();
        },
      ),
    ),
  );

  testWidgets('text stays readable in every plan colour, in both modes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      final theme = buildTheme(const Color(0xFF41B9B9), brightness);
      for (final (slot, stored) in kPlanColors.indexed) {
        late BuildContext worn;
        await pumpWearingPlanColors(
          tester,
          app(theme, stored, (context) => worn = context),
        );
        // A colour that changes eases to the new one; read it once settled.
        await tester.pumpAndSettle();
        final reason = '${kPlanColorNames[slot]} $brightness';
        final fill = accentFillColor(worn);
        expect(
          fill,
          deriveColorScheme(planSeed(slot), brightness).accentFill,
          reason: reason,
        );
        for (final (ink, ground) in [
          (onAccentColor(worn), fill),
          (onAccentSoftColor(worn), fill),
          (accentColor(worn), backgroundColor(worn)),
          (accentColor(worn), surfaceColor(worn)),
          (accentColor(worn), controlFillColor(worn)),
          (accentOnMutedColor(worn), accentMutedColor(worn)),
        ]) {
          expect(
            contrastRatio(ink, ground),
            greaterThanOrEqualTo(_aa),
            reason: '$reason: $ink on $ground',
          );
        }
      }
    }
  });

  testWidgets('workouts keep the accent until plan colours are turned on', (
    tester,
  ) async {
    // A new install, which has stored nothing.
    await SettingsProvider.preload();
    final settings = SettingsProvider();
    addTearDown(settings.dispose);
    final theme = buildTheme(settings.accentSeed, Brightness.dark);
    late BuildContext worn;
    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: settings,
        child: app(theme, kPlanColors[0], (context) {
          worn = context;
          Theme.of(context);
        }),
      ),
    );
    expect(accentColor(worn), theme.colorScheme.primary);

    // Turning it on dresses what is already on screen.
    await tester.runAsync(() => settings.setPlanColorsInWorkouts(true));
    await tester.pumpAndSettle();
    expect(
      accentColor(worn),
      deriveColorScheme(planSeed(0), Brightness.dark).accent,
    );
  });
}
