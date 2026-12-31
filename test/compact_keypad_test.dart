import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/widgets/workout/set_entry_table.dart';

void main() {
  testWidgets('the keypad never covers the set being edited', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 640);
    tester.view.padding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.reset);
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final table = SetEntryTable(
      key: const ValueKey('exercise'),
      continuousLog: true,
      showPrevious: false,
      sets: const [
        SetEntry(weight: 70, reps: 8, previous: '60 × 8'),
        SetEntry(weight: 70, reps: 8),
        SetEntry(weight: 70, reps: 8),
      ],
      onChanged: (_, _, _) {},
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            controller: controller,
            child: Column(
              children: [
                const SizedBox(height: 400),
                table,
                ValueListenableBuilder<double>(
                  valueListenable: SetEntryTable.keyboardHeight,
                  builder: (_, height, _) => SizedBox(height: height),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();

    void expectVisible(String label) {
      final field = tester.getRect(find.bySemanticsLabel(label));
      final keyboard = tester.getRect(find.byType(BottomSheet));
      expect(field.bottom, lessThanOrEqualTo(keyboard.top - 12));
      expect(field.top, greaterThanOrEqualTo(0));
    }

    expectVisible('Set 1 Kg');
    await tester.tap(find.widgetWithText(TextButton, 'Next'));
    await tester.pumpAndSettle();
    expectVisible('Set 1 Reps');
    await tester.tap(find.widgetWithText(TextButton, 'Next'));
    await tester.pumpAndSettle();
    expectVisible('Set 2 Kg');
    await tester.tap(find.text('Copy to set 3'));
    await tester.pumpAndSettle();
    expectVisible('Set 3 Kg');
    await tester.tap(find.bySemanticsLabel('Hide keypad'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(SetEntryTable.keyboardHeight.value, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('copying a set fills the next one and keeps its note', (
    tester,
  ) async {
    final entries = [
      const SetEntry(weight: 70, reps: 8, rpe: 7),
      const SetEntry(
        weight: 60,
        reps: 6,
        previous: '55 × 6',
        annotation: 'Keep note',
      ),
    ];
    void change(int i, {double? weight, int? reps, int? rpe}) {
      final old = entries[i];
      entries[i] = SetEntry(
        weight: weight ?? old.weight,
        reps: reps ?? old.reps,
        rpe: rpe ?? old.rpe,
        previous: old.previous,
        annotation: old.annotation,
      );
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SetEntryTable(
            continuousLog: true,
            sets: entries,
            onChanged: (i, w, r) => change(i, weight: w, reps: r),
            onRpeChanged: (i, rpe) => change(i, rpe: rpe),
          ),
        ),
      ),
    );
    await tester.tap(find.bySemanticsLabel('Set 1 Kg'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, '5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy to set 2'));
    await tester.pumpAndSettle();
    expect((entries[1].weight, entries[1].reps, entries[1].rpe), (5, 8, 7));
    expect(entries[1].previous, '55 × 6');
    expect(entries[1].annotation, 'Keep note');
    await tester.tap(find.bySemanticsLabel('Hide keypad'));
    await tester.pumpAndSettle();
  });

  testWidgets(
    'moving to another exercise types into that one, and each is finished',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 900);
      addTearDown(tester.view.reset);
      var first = const SetEntry(weight: 70, reps: 10);
      var second = const SetEntry(weight: 60, reps: 8);
      var finishes = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder:
                  (context, update) => ListView(
                    children: [
                      SetEntryTable(
                        continuousLog: true,
                        hostReservesSpace: true,
                        sets: [first],
                        onChanged:
                            (_, weight, reps) => update(
                              () =>
                                  first = SetEntry(weight: weight, reps: reps),
                            ),
                        onEntryFinished: () => finishes++,
                      ),
                      SetEntryTable(
                        continuousLog: true,
                        hostReservesSpace: true,
                        sets: [second],
                        onChanged:
                            (_, weight, reps) => update(
                              () =>
                                  second = SetEntry(weight: weight, reps: reps),
                            ),
                        onEntryFinished: () => finishes++,
                      ),
                    ],
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Set 1 Kg').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '5'));
      await tester.pumpAndSettle();
      Future<void> switchTo(Finder field) async {
        await tester.tap(field);
        await tester.pumpAndSettle();
      }

      await switchTo(find.bySemanticsLabel('Set 1 Reps').last);
      expect(finishes, 1);
      await tester.tap(find.widgetWithText(TextButton, '4'));
      await tester.pumpAndSettle();
      expect(first.weight, 5);
      expect(first.reps, 10);
      expect(second.weight, 60);
      expect(second.reps, 4);

      await switchTo(find.bySemanticsLabel('Set 1 Kg').first);
      expect(finishes, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit9);
      await tester.pumpAndSettle();
      expect(first.weight, 9);
      expect(second.reps, 4);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(SetEntryTable.keyboardHeight.value, 0);
      expect(finishes, 3);
      expect(tester.takeException(), isNull);
    },
  );
}
