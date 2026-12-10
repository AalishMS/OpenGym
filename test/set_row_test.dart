import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:gymapp/providers/settings_provider.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/theme/semantic_colors.dart';
import 'package:gymapp/theme/tones.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Widget host(
    List<SetEntry> entries,
    void Function(int, double, int) onChanged, {
    Brightness brightness = Brightness.light,
    double scale = 1,
    bool showDetails = false,
    void Function(int, int?)? onRpeChanged,
    Color accentSeed = const Color(0xFF00BCD4),
  }) => MaterialApp(
    theme: buildTheme(accentSeed, brightness),
    builder:
        (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
    home: Scaffold(
      appBar: AppBar(title: const Text('PUSH DAY')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: SetEntryTable(
          sets: entries,
          onChanged: onChanged,
          onRpeChanged: onRpeChanged,
          onDetails: showDetails ? (_) {} : null,
        ),
      ),
    ),
  );

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  testWidgets('four columns align and entry fits compact and scaled screens', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final width in [320.0, 360.0, 412.0]) {
      for (final scale in [1.0, 2.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpWidget(
          host(
            const [SetEntry(weight: 137.5, reps: 12, previous: '135 × 10')],
            (_, _, _) {},
            scale: scale,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (scale == 1) {
          expect(tester.getSize(find.bySemanticsLabel('Set 1 Kg')).height, 48);
          expect(
            tester.widget<Text>(find.text('135 × 10')).style!.fontSize,
            16,
          );
        }
        for (final pair in {'Kg': 'Set 1 Kg', 'Reps': 'Set 1 Reps'}.entries) {
          expect(
            tester.getCenter(find.text(pair.key, findRichText: true)).dx,
            closeTo(
              tester.getCenter(find.bySemanticsLabel(pair.value)).dx,
              0.1,
            ),
          );
          expect(
            tester.getSize(find.bySemanticsLabel(pair.value)).height,
            greaterThanOrEqualTo(48),
          );
        }
        await tester.ensureVisible(find.bySemanticsLabel('Set 1 Kg'));
        await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(EditableText), findsNothing);
        expect(tester.testTextInput.isVisible, isFalse);
        final next = find.widgetWithText(TextButton, 'Next');
        final save = find.descendant(
          of: find.bySemanticsLabel('Hide keypad'),
          matching: find.byType(TextButton),
        );
        expect(
          tester.getTopLeft(next).dy,
          lessThan(tester.getTopLeft(save).dy),
        );
        expect(tester.getCenter(next).dx, tester.getCenter(save).dx);
        expect(
          tester.widget<TextButton>(next).style?.backgroundColor?.resolve({}),
          isNot(
            tester.widget<TextButton>(save).style?.backgroundColor?.resolve({}),
          ),
        );
        await tester.ensureVisible(save);
        await tester.tap(save);
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('RPE 10 stays readable inside a minimum 48dp details action', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    for (final width in [320.0, 360.0]) {
      for (final scale in [1.0, 2.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpWidget(
          host(
            const [SetEntry(weight: 100, reps: 10, rpe: 10)],
            (_, _, _) {},
            scale: scale,
            showDetails: true,
          ),
        );
        await tester.pumpAndSettle();

        final effort = find.text('@10');
        final effortText = tester.widget<Text>(effort);
        final action = find.ancestor(
          of: effort,
          matching: find.byType(IconButton),
        );

        expect(effortText.maxLines, 1);
        expect(effortText.softWrap, isFalse);
        expect(tester.getSize(action).width, greaterThanOrEqualTo(48));
        expect(tester.getSize(action).height, greaterThanOrEqualTo(48));
        expect(
          tester.getRect(action).contains(tester.getRect(effort).center),
          isTrue,
        );
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets(
    'workout rows show a readable RPE input for every value, accent, and theme',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 800);
      addTearDown(tester.view.reset);

      for (final brightness in Brightness.values) {
        for (final accent in SettingsProvider.accents) {
          for (var rpe = 1; rpe <= 10; rpe++) {
            await tester.pumpWidget(
              host(
                [SetEntry(weight: 137.5, reps: 12, rpe: rpe)],
                (_, _, _) {},
                brightness: brightness,
                accentSeed: accent.seed,
                onRpeChanged: (_, _) {},
              ),
            );
            await tester.pumpAndSettle();

            final reps = find.bySemanticsLabel('Set 1 Reps');
            final effort = find.bySemanticsLabel('Set 1 RPE');
            // Effort is its coloured `@7` on the control fill, like the
            // other cells that open the keypad, with no edge drawn round it.
            final effortText = find.descendant(
              of: effort,
              matching: find.text('@$rpe'),
            );
            final context = tester.element(effortText);

            expect(
              tester.getSize(reps).width,
              lessThan(tester.getSize(find.bySemanticsLabel('Set 1 Kg')).width),
            );
            expect(
              tester.widget<Text>(effortText).style!.color,
              rpeColor(rpe, context),
            );
            final ground =
                tester
                        .widget<Container>(
                          find
                              .descendant(
                                of: effort,
                                matching: find.byWidgetPredicate(
                                  (widget) =>
                                      widget is Container &&
                                      widget.decoration is BoxDecoration,
                                ),
                              )
                              .first,
                        )
                        .decoration!
                    as BoxDecoration;
            expect(ground.color, controlFillColor(context));
            expect(
              contrastRatio(rpeColor(rpe, context), ground.color!),
              greaterThanOrEqualTo(4.5),
            );
            expect(ground.border, isNull);
            expect(tester.takeException(), isNull);
          }
        }
      }
    },
  );

  testWidgets(
    'replacement, decimals, delete, adjustment and next preserve each set',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final entries = [
        const SetEntry(weight: 70, reps: 8, previous: '65 × 8'),
        const SetEntry(weight: 60, reps: 10),
      ];
      await tester.pumpWidget(
        host(entries, (i, weight, reps) {
          entries[i] = SetEntry(
            weight: weight,
            reps: reps,
            previous: entries[i].previous,
          );
        }),
      );
      await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
      await tester.pumpAndSettle();
      final adjustment = tester.getSize(
        find.widgetWithText(TextButton, '+2.5'),
      );
      final digit = tester.getSize(find.widgetWithText(TextButton, '1'));
      expect(adjustment.width, digit.width);
      expect(digit.width, greaterThanOrEqualTo(48));
      for (final key in ['5', '0', '.', '2', '5']) {
        await tap(tester, key);
      }
      expect(entries[0].weight, 50.25);
      await tap(tester, '.');
      expect(entries[0].weight, 50.25);
      await tester.tap(find.bySemanticsLabel('Delete digit'));
      await tester.pumpAndSettle();
      expect(entries[0].weight, 50.2);
      await tap(tester, '+2.5');
      expect(entries[0].weight, 52.7);
      await tap(tester, '−2.5');
      expect(entries[0].weight, 50.2);
      await tap(tester, '+1');
      expect(entries[0].weight, 51.2);
      await tap(tester, '−1');
      expect(entries[0].weight, 50.2);
      await tap(tester, 'Next');
      expect(
        tester
            .widget<Semantics>(find.bySemanticsLabel('Set 1 Reps').last)
            .properties
            .selected,
        isTrue,
      );
      final decimal = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '.'),
      );
      expect(decimal.onPressed, isNull);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '+2.5'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '+1'))
            .onPressed,
        isNotNull,
      );
      await tap(tester, '1');
      await tap(tester, '2');
      expect(entries[0].reps, 12);
      await tap(tester, '+1');
      expect(entries[0].reps, 13);
      await tap(tester, '−1');
      expect(entries[0].reps, 12);
      await tap(tester, 'Next');
      expect(
        tester
            .widget<Semantics>(find.bySemanticsLabel('Set 2 Kg').last)
            .properties
            .selected,
        isTrue,
      );
      await tap(tester, '8');
      await tap(tester, '0');
      await tap(tester, 'Next');
      await tap(tester, '6');
      // The last field turns Next into Done, which closes the keypad.
      expect(find.widgetWithText(TextButton, 'Next'), findsNothing);
      await tap(tester, 'Done');
      expect(entries[1].weight, 80);
      expect(entries[1].reps, 6);
      expect(entries[0].previous, '65 × 8');
      expect(find.byType(BottomSheet), findsNothing);
    },
  );

  testWidgets('save and back preserve edits without changing untouched sets', (
    tester,
  ) async {
    final changes = <double>[];
    await tester.pumpWidget(
      host(const [SetEntry(weight: 1, reps: 0)], (_, w, _) => changes.add(w)),
    );
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();
    await tap(tester, '−2.5');
    expect(changes.last, 0);
    await tap(tester, '9');
    await tap(tester, '9');
    await tap(tester, '9');
    await tap(tester, '9');
    expect(changes.last, 999);
    await tester.tap(find.bySemanticsLabel('Delete digit'));
    await tester.pumpAndSettle();
    expect(changes.last, 99);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(changes.last, 99);
  });

  testWidgets('workout keypad edits and clears RPE without changing values', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    addTearDown(tester.view.reset);
    final entries = [
      const SetEntry(weight: 70, reps: 8, previous: '65 × 8', rpe: 7),
      const SetEntry(weight: 72.5, reps: 6, previous: '70 × 6'),
    ];
    final changes = <int?>[];
    await tester.pumpWidget(
      host(
        entries,
        (_, _, _) {},
        onRpeChanged: (index, rpe) {
          entries[index] = SetEntry(
            weight: entries[index].weight,
            reps: entries[index].reps,
            previous: entries[index].previous,
            rpe: rpe,
          );
          changes.add(rpe);
        },
      ),
    );
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();
    expect(find.text('RPE'), findsNWidgets(2));
    await tester.tap(find.text('RPE').last);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('RPE 8'), findsNothing);
    expect(
      tester.widget<TextButton>(find.widgetWithText(TextButton, '.')).onPressed,
      isNull,
    );
    for (final label in ['+2.5', '−2.5', '+1', '−1']) {
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, label))
            .onPressed,
        isNull,
      );
    }
    await tap(tester, '1');
    await tap(tester, '0');
    expect(changes, [1, 10]);
    await tap(tester, '9');
    expect(changes, [1, 10]);
    expect(entries[0].weight, 70);
    expect(entries[0].reps, 8);
    await tester.tap(find.bySemanticsLabel('Delete digit'));
    await tester.pumpAndSettle();
    expect(changes, [1, 10, 1]);
    await tester.tap(find.bySemanticsLabel('Delete digit'));
    await tester.pumpAndSettle();
    expect(changes, [1, 10, 1, null]);
    expect(find.bySemanticsLabel('Set 1 RPE'), findsOneWidget);
    await tap(tester, '0');
    expect(changes, [1, 10, 1, null]);
    await tap(tester, 'Next');
    expect(
      tester
          .widget<Semantics>(find.bySemanticsLabel('Set 2 Kg').last)
          .properties
          .selected,
      isTrue,
    );
    expect(entries[1].weight, 72.5);
    expect(entries[1].reps, 6);
  });
}
