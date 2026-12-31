import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/exercise_picker_sheet.dart';

import 'support/test_fonts.dart';

/// Every paragraph on screen that cut its text short.
Iterable<String> _clippedText(WidgetTester tester) => tester.allRenderObjects
    .whereType<RenderParagraph>()
    .where((paragraph) => paragraph.didExceedMaxLines)
    .map((paragraph) => paragraph.text.toPlainText());

class _PickerHarness extends StatefulWidget {
  final List<String> initialNames;

  const _PickerHarness({this.initialNames = const []});

  @override
  State<_PickerHarness> createState() => _PickerHarnessState();
}

class _PickerHarnessState extends State<_PickerHarness> {
  late final List<String> names = List<String>.from(widget.initialNames);

  void _showPicker() {
    showExercisePickerSheet(
      context,
      selectedExerciseNames: names,
      onAdd: (name) => setState(() => names.add(name)),
      onRemove:
          (name) => setState(
            () => names.removeWhere(
              (selected) => selected.toLowerCase() == name.toLowerCase(),
            ),
          ),
      selectionOwner: 'test workout',
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: FilledButton(
          onPressed: _showPicker,
          child: const Text('Open picker'),
        ),
      ),
    );
  }
}

void main() {
  // What clips depends on the production glyphs, not test squares.
  setUpAll(loadBundledFonts);

  Future<void> pumpPicker(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double textScale = 1,
    List<String> initialNames = const [],
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
        builder:
            (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
        home: _PickerHarness(initialNames: initialNames),
      ),
    );
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
  }

  testWidgets('system Back steps out of categories and selected exercises', (
    tester,
  ) async {
    await pumpPicker(tester, initialNames: const ['Bench Press']);
    await tester.tap(find.text('Chest'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Muscle groups'), findsOneWidget);
    expect(find.text('Selected (1)'), findsOneWidget);
    await tester.tap(find.text('Selected (1)'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Muscle groups'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Add exercises'), findsNothing);
  });

  testWidgets('a search with no match offers the closest exercise to pick', (
    tester,
  ) async {
    await pumpPicker(tester);
    await tester.enterText(find.byType(TextField), 'dumbell pres');
    await tester.pumpAndSettle();
    expect(find.text('Create “dumbell pres”'), findsOneWidget);
    await tester.tap(find.text('Dumbbell Press'));
    await tester.pumpAndSettle();
    expect(find.text('Selected (1)'), findsOneWidget);
  });

  testWidgets('Done closes the picker from any page with the selection', (
    tester,
  ) async {
    List<String> names() =>
        tester.state<_PickerHarnessState>(find.byType(_PickerHarness)).names;

    // From a muscle group: one tap on Done, not two.
    await pumpPicker(tester, initialNames: const ['Bench Press']);
    await tester.tap(find.text('Chest'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dumbbell Fly'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Add exercises'), findsNothing);
    expect(names(), ['Bench Press', 'Dumbbell Fly']);

    // From the selected list.
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Selected (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Add exercises'), findsNothing);
    expect(names(), ['Bench Press', 'Dumbbell Fly']);

    // From an alternate name in search results.
    await tester.tap(find.text('Open picker'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Prone Leg Curl');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lying Leg Curl'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Add exercises'), findsNothing);
    expect(names(), ['Bench Press', 'Dumbbell Fly', 'Lying Leg Curl']);
  });

  testWidgets('a small screen at large text clips nothing', (tester) async {
    await pumpPicker(
      tester,
      size: const Size(320, 700),
      textScale: 1.5,
      initialNames: const ['Bench Press', 'Incline Bench Press'],
    );
    expect(tester.takeException(), isNull);
    expect(_clippedText(tester), isEmpty);
  });
}
