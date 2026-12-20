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
            // Effort is its coloured `@7` sitting bare, like the other
            // figures: a resting cell has no ground and no edge.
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
            expect(ground.color!.a, 0);
            expect(
              contrastRatio(rpeColor(rpe, context), backgroundColor(context)),
              greaterThanOrEqualTo(4.5),
            );
            expect(ground.border, isNull);
            expect(tester.takeException(), isNull);
          }
        }
      }
    },
  );

  group('the live log', () {
    Widget log(
      List<SetEntry> entries, {
      void Function(int, bool)? onToggleDone,
      ValueChanged<int>? onEntered,
      Brightness brightness = Brightness.light,
    }) => MaterialApp(
      theme: buildTheme(const Color(0xFF00BCD4), brightness),
      home: Scaffold(
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: SetEntryTable(
            continuousLog: true,
            sets: entries,
            onChanged: (_, _, _) {},
            onRpeChanged: (_, _) {},
            onToggleDone: onToggleDone,
            onEntered: onEntered,
          ),
        ),
      ),
    );

    BoxDecoration groundOf(WidgetTester tester, Finder cell) =>
        tester
                .widget<AnimatedContainer>(
                  find
                      .descendant(
                        of: cell,
                        matching: find.byType(AnimatedContainer),
                      )
                      .first,
                )
                .decoration!
            as BoxDecoration;

    testWidgets('resting cells are bare; the cell in edit takes the wash', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        log(const [SetEntry(weight: 80, reps: 5, rpe: 8)]),
      );
      await tester.pumpAndSettle();
      for (final label in ['Set 1 Kg', 'Set 1 Reps', 'Set 1 RPE']) {
        final ground = groundOf(tester, find.bySemanticsLabel(label));
        expect(ground.color!.a, 0, reason: '$label rests on nothing');
        expect(ground.border, isNull);
      }
      await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
      await tester.pumpAndSettle();
      final kg = find.bySemanticsLabel('Set 1 Kg');
      expect(groundOf(tester, kg).color, accentMutedColor(tester.element(kg)));
      expect(groundOf(tester, find.bySemanticsLabel('Set 1 Reps')).color!.a, 0);
    });

    testWidgets('the set number is the tick: bare, in accent ink for the next '
        'set, and a check once done', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final toggled = <(int, bool)>[];
      await tester.pumpWidget(
        log(const [
          SetEntry(weight: 80, reps: 5),
          SetEntry(weight: 80, reps: 5, pending: true, next: true),
          SetEntry(weight: 80, reps: 5, pending: true),
        ], onToggleDone: (index, done) => toggled.add((index, done))),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final context = tester.element(find.byType(SetEntryTable));

      // A waiting number reads like the header. The next set's is in accent
      // ink and heavier, so colour is not the only thing that marks it.
      TextStyle number(String text) =>
          tester.widget<Text>(find.text(text)).style!;
      expect(number('3').color, textSecondaryColor(context));
      expect(number('3').fontWeight, FontWeight.w400);
      expect(number('2').color, accentColor(context));
      expect(number('2').fontWeight, FontWeight.w700);

      // Nothing is drawn round a number: no ring, disc or box.
      for (final index in [0, 1, 2]) {
        expect(
          find.descendant(
            of: find.byKey(ValueKey('set-done-$index')),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Container ||
                  widget is DecoratedBox ||
                  widget is AnimatedContainer,
            ),
          ),
          findsNothing,
        );
      }

      double check(int index) =>
          tester
              .widget<AnimatedScale>(
                find.ancestor(
                  of: find.byKey(ValueKey('set-tick-$index')),
                  matching: find.byType(AnimatedScale),
                ),
              )
              .scale;
      double shown(String text) =>
          tester
              .widget<AnimatedOpacity>(
                find.ancestor(
                  of: find.text(text),
                  matching: find.byType(AnimatedOpacity),
                ),
              )
              .opacity;
      // Done: an accent check where the number was.
      expect(
        tester.widget<Icon>(find.byKey(const ValueKey('set-tick-0'))).color,
        accentColor(context),
      );
      expect(check(0), 1);
      expect(shown('1'), 0);
      expect(check(1), 0);
      expect(shown('2'), 1);
      expect(check(2), 0);
      expect(shown('3'), 1);

      // A full tap target at the row's start that leaves the row's height,
      // and no column after the figures.
      final target = find.byKey(const ValueKey('set-done-1'));
      expect(tester.getSize(target), const Size(48, 48));
      expect(
        tester.getRect(target).left,
        closeTo(tester.getRect(find.byType(SetEntryTable)).left, 0.1),
      );
      expect(
        tester.getSize(find.byKey(const ValueKey('set_entry_row_1'))).height,
        tester.getSize(find.bySemanticsLabel('Set 2 Kg')).height,
      );
      expect(find.bySemanticsLabel('Set 2, next. Mark done'), findsOneWidget);
      expect(find.bySemanticsLabel('Set 1 done'), findsOneWidget);
      expect(find.bySemanticsLabel('Set 3. Mark done'), findsOneWidget);

      await tester.tap(target);
      await tester.tap(find.byKey(const ValueKey('set-done-0')));
      expect(toggled, [(1, true), (0, false)]);
    });

    testWidgets('a set whose figures change is entered once the keys leave '
        'it; rows passed through or copied into are not', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      final entered = <int>[];
      await tester.pumpWidget(
        log(
          const [
            SetEntry(weight: 80, reps: 5, pending: true, next: true),
            SetEntry(weight: 80, reps: 5, pending: true),
            SetEntry(weight: 80, reps: 5, pending: true),
          ],
          onToggleDone: (_, _) {},
          onEntered: entered.add,
        ),
      );
      await tester.pumpAndSettle();

      // Weight to reps is the same set; a change counts when the keys move
      // to the next one.
      await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
      await tester.pumpAndSettle();
      await tap(tester, 'Next');
      await tap(tester, '6');
      expect(entered, isEmpty);
      await tap(tester, 'Next');
      expect(entered, [0]);

      // Copying set 2 into set 3 is planning: neither is entered.
      await tap(tester, 'Copy to set 3');
      expect(entered, [0]);

      // Set 3 is changed, and entered when the keypad closes.
      await tap(tester, '+2.5');
      await tap(tester, 'Next');
      expect(entered, [0]);
      await tap(tester, 'Done');
      expect(find.byType(BottomSheet), findsNothing);
      expect(entered, [0, 2]);

      // Opening a set and closing again enters nothing.
      await tester.tap(find.bySemanticsLabel('Set 2 Reps'));
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(entered, [0, 2]);
      expect(tester.takeException(), isNull);
    });

    testWidgets('pending and done values share one style', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 800);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        log(const [
          SetEntry(weight: 80, reps: 5),
          SetEntry(weight: 90, reps: 3, pending: true),
        ], onToggleDone: (_, _) {}),
      );
      await tester.pumpAndSettle();
      final done = tester.widget<Text>(find.text('80')).style!;
      final pending = tester.widget<Text>(find.text('90')).style!;
      final context = tester.element(find.text('90'));
      expect(pending.color, done.color);
      expect(pending.color, textPrimaryColor(context));
      expect(pending.fontWeight, done.fontWeight);
      expect(pending.fontWeight, FontWeight.bold);
      expect(pending.fontSize, done.fontSize);
    });

    testWidgets('without a toggle there is no tick column', (tester) async {
      await tester.pumpWidget(
        log(const [SetEntry(weight: 80, reps: 5, pending: true)]),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('set-done-0')), findsNothing);
    });
  });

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
