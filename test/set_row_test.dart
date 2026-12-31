import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';

void main() {
  Widget host(
    List<SetEntry> entries,
    void Function(int, double?, int) onChanged, {
    void Function(int, int?)? onRpeChanged,
  }) => MaterialApp(
    theme: buildTheme(const Color(0xFF00BCD4), Brightness.light),
    home: Scaffold(
      appBar: AppBar(title: const Text('PUSH DAY')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: SetEntryTable(
          sets: entries,
          onChanged: onChanged,
          onRpeChanged: onRpeChanged,
        ),
      ),
    ),
  );

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.text(text).last);
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  group('the live log', () {
    Widget log(
      List<SetEntry> entries, {
      void Function(int, bool)? onToggleDone,
      ValueChanged<int>? onEntered,
    }) => MaterialApp(
      theme: buildTheme(const Color(0xFF00BCD4), Brightness.light),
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

    testWidgets('the set number says whether the set is done and changes it', (
      tester,
    ) async {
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
      expect(find.bySemanticsLabel('Set 2, next. Mark done'), findsOneWidget);
      expect(find.bySemanticsLabel('Set 1 done'), findsOneWidget);
      expect(find.bySemanticsLabel('Set 3. Mark done'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('set-done-1')));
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
    final changes = <double?>[];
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
    await tap(tester, '1');
    await tap(tester, '0');
    expect(changes, [1, 10]);
    await tap(tester, '9');
    expect(changes, [1, 10, 9]);
    expect(entries[0].weight, 70);
    expect(entries[0].reps, 8);
    await tester.tap(find.bySemanticsLabel('Delete digit'));
    await tester.pumpAndSettle();
    expect(changes, [1, 10, 9, null]);
    expect(find.bySemanticsLabel('Set 1 RPE'), findsOneWidget);
    await tap(tester, '0');
    expect(changes, [1, 10, 9, null]);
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

  testWidgets("the keys step by the exercise's own increment, and Next stops "
      'at RPE for someone who rates', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    final entries = [
      const SetEntry(weight: 80, reps: 8, rpe: 7),
      const SetEntry(weight: 80, reps: 8),
    ];
    Widget table(String unit) => MaterialApp(
      theme: buildTheme(const Color(0xFF00BCD4), Brightness.light),
      home: Scaffold(
        body: SetEntryTable(
          key: ValueKey(unit),
          continuousLog: true,
          weightUnit: unit,
          stepKg: 1.25,
          sets: entries,
          onChanged:
              (i, weight, reps) =>
                  entries[i] = SetEntry(
                    weight: weight,
                    reps: reps,
                    rpe: entries[i].rpe,
                  ),
          onRpeChanged:
              (i, rpe) =>
                  entries[i] = SetEntry(
                    weight: entries[i].weight,
                    reps: entries[i].reps,
                    rpe: rpe,
                  ),
        ),
      ),
    );
    await tester.pumpWidget(table('kg'));
    await tester.tap(find.bySemanticsLabel('Set 2 Kg'));
    await tester.pumpAndSettle();
    await tap(tester, '+1.25');
    expect(entries[1].weight, 81.25);

    // Across the set to RPE, where the first step takes the rating above.
    await tap(tester, 'Next');
    await tap(tester, '+1');
    expect(entries[1].reps, 9);
    await tap(tester, 'Next');
    await tap(tester, '+1');
    expect(entries[1].rpe, 7);
    await tap(tester, '+1');
    expect(entries[1].rpe, 8);
    await tap(tester, '10');
    expect(entries[1].rpe, 10);
    await tap(tester, 'Done');

    // 1.25 kg is no round figure in pounds, so pounds keep their own steps.
    await tester.pumpWidget(table('lbs'));
    await tester.tap(find.bySemanticsLabel('Set 1 Lbs'));
    await tester.pumpAndSettle();
    expect(find.text('+5'), findsOneWidget);
    expect(find.text('+2.5'), findsOneWidget);
  });
}
