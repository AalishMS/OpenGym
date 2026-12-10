import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/services/plate_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/segment_track.dart';
import 'package:gymapp/widgets/workout/exercise_card.dart';
import 'package:gymapp/widgets/workout/plate_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fixed_unit_settings.dart';
import 'support/test_fonts.dart';

void main() {
  setUpAll(loadTestFonts);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Widget host(
    Widget child, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
    bool reduceMotion = false,
  }) => MaterialApp(
    theme: buildTheme(const Color(0xFF41B9B9), brightness),
    builder:
        (context, app) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            disableAnimations: reduceMotion,
          ),
          child: app!,
        ),
    home: Scaffold(
      body: Align(alignment: Alignment.bottomCenter, child: child),
    ),
  );

  PlateSheet sheet({
    List<double> weights = const [60, 75, 75, 80],
    String unit = 'kg',
    double bar = 20,
  }) => PlateSheet(
    exerciseName: 'Bench Press',
    exerciseId: 'builtin:bench-press',
    weights: weights,
    unit: unit,
    initialBar: bar,
  );

  String plates(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('plate-list'))).data!;

  String target(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const ValueKey('plate-target'))).data!;

  testWidgets('opens on the first set weight with its plates for each side', (
    tester,
  ) async {
    await tester.pumpWidget(host(sheet()));
    expect(find.text('Plate calculator'), findsOneWidget);
    expect(find.text('Bench Press'), findsOneWidget);
    expect(target(tester), '60 kg');
    expect(find.text('Each side'), findsOneWidget);
    expect(plates(tester), '20');
    expect(find.byKey(const ValueKey('plate-notice')), findsNothing);
  });

  testWidgets('offers each distinct set weight once, in set order', (
    tester,
  ) async {
    await tester.pumpWidget(host(sheet()));
    expect(find.byKey(const ValueKey('plate-weight-60')), findsOneWidget);
    expect(find.byKey(const ValueKey('plate-weight-75')), findsOneWidget);
    expect(find.byKey(const ValueKey('plate-weight-80')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('plate-weight-75')));
    await tester.pumpAndSettle();
    expect(target(tester), '75 kg');
    expect(plates(tester), '25 · 2.5');
  });

  testWidgets('one set weight needs no chips', (tester) async {
    await tester.pumpWidget(host(sheet(weights: [100, 100, 100])));
    expect(target(tester), '100 kg');
    expect(find.byKey(const ValueKey('plate-weight-100')), findsNothing);
    expect(plates(tester), '25 · 15');
  });

  testWidgets('Heavier and Lighter step by the smallest pair of plates', (
    tester,
  ) async {
    await tester.pumpWidget(host(sheet()));
    await tester.tap(find.byTooltip('Heavier'));
    await tester.pumpAndSettle();
    expect(target(tester), '62.5 kg');
    expect(plates(tester), '20 · 1.25');

    await tester.tap(find.byTooltip('Lighter'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Lighter'));
    await tester.pumpAndSettle();
    expect(target(tester), '57.5 kg');
    expect(plates(tester), '15 · 2.5 · 1.25');
  });

  testWidgets('an exercise with no weight yet starts on the bar alone', (
    tester,
  ) async {
    await tester.pumpWidget(host(sheet(weights: [0, 0])));
    expect(target(tester), '20 kg');
    expect(find.text('The bar alone'), findsOneWidget);
    expect(find.byKey(const ValueKey('plate-list')), findsNothing);
    expect(
      tester.widget<IconButton>(find.byType(IconButton).first).onPressed,
      isNull,
      reason: 'nothing is lighter than the bar',
    );
  });

  testWidgets('a weight the plates cannot make says what is shown instead', (
    tester,
  ) async {
    await tester.pumpWidget(host(sheet(weights: [76])));
    expect(plates(tester), '25 · 2.5');
    expect(
      find.text('76 kg can\'t be made with these plates. Showing 75 kg.'),
      findsOneWidget,
    );

    // The steps snap to what can be loaded.
    await tester.tap(find.byTooltip('Heavier'));
    await tester.pumpAndSettle();
    expect(target(tester), '77.5 kg');
    expect(find.byKey(const ValueKey('plate-notice')), findsNothing);
  });

  testWidgets('a weight under the bar says so', (tester) async {
    await tester.pumpWidget(host(sheet(weights: [12.5])));
    expect(find.text('12.5 kg is lighter than the 20 kg bar.'), findsOneWidget);
    expect(find.byKey(const ValueKey('plate-list')), findsNothing);
  });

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

  testWidgets('pounds show pound bars and plates for the shown figure', (
    tester,
  ) async {
    // 102.0582832 kg is the 225 lbs the set table shows.
    await tester.pumpWidget(
      host(sheet(weights: [102.0582832], unit: 'lbs', bar: 45)),
    );
    expect(target(tester), '225 lbs');
    expect(plates(tester), '45 · 45');
    expect(find.text('45 lbs'), findsOneWidget);
    expect(find.text('No bar'), findsOneWidget);
    expect(find.byKey(const ValueKey('plate-notice')), findsNothing);
  });

  testWidgets('the plates are read as counts, and the drawing is not', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(host(sheet(weights: [182.5])));
    expect(
      find.bySemanticsLabel(
        RegExp(
          r'Each side\s+3 × 25 kilograms, 1 × 5 kilograms, '
          r'1 × 1\.25 kilograms',
        ),
      ),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('182.5 kilograms'), findsOneWidget);
    expect(find.bySemanticsLabel('20 kilograms bar'), findsOneWidget);
    handle.dispose();
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'meets tap target and contrast guidelines in ${brightness.name}',
      (tester) async {
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(host(sheet(), brightness: brightness));
        await tester.pumpAndSettle();
        await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        handle.dispose();
      },
    );
  }

  testWidgets('fits a 360dp phone at twice the text size', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      host(sheet(weights: [182.5, 60], unit: 'kg'), textScale: 2),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(SegmentTrack<double>)).width,
      lessThanOrEqualTo(360),
    );
  });

  testWidgets('a heavy load keeps every plate inside the sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(sheet(weights: [420])));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(plates(tester), '25 · 25 · 25 · 25 · 25 · 25 · 25 · 25');
  });

  testWidgets('a timed exercise has no plates to offer', (tester) async {
    Widget card(String name) => host(
      ExerciseCard(
        exercise: Exercise(name: name, sets: [gym.Set(weight: 0, reps: 30)]),
        exerciseIndex: 0,
        accent: const Color(0xFF41B9B9),
        onSetRpeChanged: (_, _, _) {},
        onAddSet: (_) {},
        onDeleteSet: (_, _) {},
        onAddNote: (_) {},
        onRename: (_) {},
        onDeleteExercise: (_) {},
      ),
    );
    await tester.pumpWidget(card('Plank'));
    await tester.tap(find.byTooltip('Exercise actions for Plank'));
    await tester.pumpAndSettle();
    expect(find.text('Exercise note'), findsOneWidget);
    expect(find.text('Plate calculator'), findsNothing);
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
          reduceMotion: true,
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
