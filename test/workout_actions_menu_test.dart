import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/menu_action_label.dart';
import 'package:gymapp/widgets/workout/workout_header_actions.dart';

import 'support/test_fonts.dart';

void main() {
  setUpAll(loadTestFonts);

  Future<void> open(
    WidgetTester tester, {
    required bool logged,
    bool canDelete = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(const Color(0xFF41B9B9), Brightness.light),
        home: Scaffold(
          appBar: AppBar(
            actions: [
              WorkoutActionsMenu(
                logged: logged,
                canDelete: canDelete,
                onDiscard: () {},
                onEditTime: () {},
                onDelete: () {},
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('Workout actions'));
    await tester.pumpAndSettle();
  }

  Icon iconOf(WidgetTester tester, String label) => tester.widget<Icon>(
    find.descendant(
      of: find.ancestor(
        of: find.text(label),
        matching: find.byType(MenuActionLabel),
      ),
      matching: find.byType(Icon),
    ),
  );

  testWidgets('a logged workout rules Delete off from Edit', (tester) async {
    await open(tester, logged: true);
    final context = tester.element(find.text('Edit date and duration'));

    expect(
      iconOf(tester, 'Edit date and duration').color,
      accentColor(context),
    );
    expect(iconOf(tester, 'Edit date and duration').size, 18);
    expect(iconOf(tester, 'Delete workout').color, errorColor(context));
    expect(
      tester.widget<Text>(find.text('Delete workout')).style?.color,
      errorColor(context),
    );
    final rule = tester.getTopLeft(find.byType(PopupMenuDivider)).dy;
    expect(
      rule,
      greaterThan(tester.getTopLeft(find.text('Edit date and duration')).dy),
    );
    expect(rule, lessThan(tester.getTopLeft(find.text('Delete workout')).dy));
    for (final label in ['Edit date and duration', 'Delete workout']) {
      final row = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((w) => w is PopupMenuItem),
      );
      expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
    }
  });

  testWidgets('without Delete there is nothing to rule off', (tester) async {
    await open(tester, logged: true, canDelete: false);
    expect(find.text('Delete workout'), findsNothing);
    expect(find.byType(PopupMenuDivider), findsNothing);
  });

  testWidgets('a draft offers Discard alone, in the error colour', (
    tester,
  ) async {
    await open(tester, logged: false);
    final context = tester.element(find.text('Discard workout'));
    expect(iconOf(tester, 'Discard workout').color, errorColor(context));
    expect(find.byType(PopupMenuDivider), findsNothing);
  });
}
