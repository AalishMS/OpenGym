import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/widgets/sheet_kit.dart';

/// The length the open block form shows.
String blockWeeks(WidgetTester tester) =>
    tester.widget<SettingFigure>(find.byType(SettingFigure)).value;

/// Opens the block form's dock on its weeks.
Future<void> tuneBlockWeeks(WidgetTester tester) async {
  await tester.ensureVisible(find.byType(FigureCell));
  await tester.pumpAndSettle();
  await tester.tap(find.byType(FigureCell));
  await tester.pumpAndSettle();
}

/// Types [weeks] into the block form's dock, then closes it.
Future<void> enterBlockWeeks(WidgetTester tester, String weeks) async {
  await tuneBlockWeeks(tester);
  await tester.enterText(
    find.byKey(const ValueKey('block-weeks-field')),
    weeks,
  );
  await tester.tap(find.byTooltip('Done'));
  await tester.pumpAndSettle();
}
