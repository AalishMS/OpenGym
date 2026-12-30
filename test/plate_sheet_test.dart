import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/services/plate_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/plate_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixed_unit_settings.dart';
import 'support/test_fonts.dart';

void main() {
  setUpAll(loadTestFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Widget host(Widget child, {double textScale = 1}) => MaterialApp(
    theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
    builder:
        (context, app) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: app!,
        ),
    home: Scaffold(
      body: Align(alignment: Alignment.bottomCenter, child: child),
    ),
  );

  PlateSheet sheet({List<double> weights = const [60, 75, 75, 80]}) =>
      PlateSheet(
        exerciseName: 'Bench Press',
        exerciseId: 'builtin:bench-press',
        weights: weights,
        unit: 'kg',
        initialBar: 20,
      );

  String plates(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('plate-list'))).data!;

  String target(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('plate-target'))).data!;

  testWidgets('changing the bar reloads the plates and is remembered', (
    tester,
  ) async {
    await tester.pumpWidget(host(sheet()));
    await tester.tap(find.byKey(const ValueKey('plate-bar-10.0')));
    await tester.pumpAndSettle();
    expect(plates(tester), '25');
    expect(await PlatePreferences.barFor('builtin:bench-press', 'kg'), 10);
    expect(await PlatePreferences.barFor('builtin:squat', 'kg'), 20);

    await tester.tap(find.byKey(const ValueKey('plate-bar-0.0')));
    await tester.pumpAndSettle();
    expect(plates(tester), '25 · 5');
  });

  testWidgets('fits a 360dp phone at twice the text size', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(sheet(weights: [182.5, 60]), textScale: 2));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('opens as a sheet in the unit from Settings', (tester) async {
    SharedPreferences.setMockInitialValues({
      PlatePreferences.barsKey: '{"lbs|builtin:bench-press": 35}',
    });
    await tester.pumpWidget(
      ChangeNotifierProvider<SettingsProvider>.value(
        value: FixedUnitSettings('lbs'),
        child: host(
          Builder(
            builder:
                (context) => TextButton(
                  onPressed:
                      () => showPlateSheet(
                        context,
                        exerciseName: 'Bench Press',
                        exerciseId: 'builtin:bench-press',
                        weights: const [61.23496995],
                      ),
                  child: const Text('Open'),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(target(tester), '135 lbs');
    // The 35 lb bar chosen for this exercise before.
    expect(plates(tester), '45 · 5');
  });
}
