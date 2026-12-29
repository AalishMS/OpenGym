import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/widgets/coach/coach_rich_text.dart';

void main() {
  Future<void> show(WidgetTester tester, String text) => tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(const Color(0xFF00A2FF), Brightness.light),
      home: Scaffold(body: CoachRichText(text)),
    ),
  );

  List<String> lines(WidgetTester tester) => [
    for (final text in tester.widgetList<RichText>(find.byType(RichText)))
      text.text.toPlainText(),
  ];

  testWidgets('bold is drawn, and its marks never are', (tester) async {
    await show(tester, 'Your bench is at **80 kg** now.');
    expect(lines(tester), ['Your bench is at 80\u00A0kg now.']);
    final text = tester.widget<Text>(find.byType(Text)).textSpan! as TextSpan;
    final bold = text.children!.cast<TextSpan>().singleWhere(
      (span) => span.style?.fontWeight == FontWeight.w700,
    );
    expect(bold.text, '80\u00A0kg');
  });

  testWidgets('bullets and steps are lists, headings lose their marks', (
    tester,
  ) async {
    await show(
      tester,
      '## Today\n- Bench **80 kg**\n* Rows\n\nThen:\n1. Rest\n2) Eat',
    );
    expect(lines(tester), [
      'Today',
      '•',
      'Bench 80\u00A0kg',
      '•',
      'Rows',
      'Then:',
      '1.',
      'Rest',
      '2.',
      'Eat',
    ]);
  });

  testWidgets('a bullet run on from a sentence gets its own line', (
    tester,
  ) async {
    await show(tester, 'Back is at 10 sets.- Your **rows** are up.');
    expect(lines(tester), ['Back is at 10 sets.', '•', 'Your rows are up.']);
  });

  testWidgets('a range or a minus sign is not a bullet', (tester) async {
    await show(tester, 'Do 8 - 12 reps at -20 kg.');
    expect(lines(tester), ['Do 8 - 12 reps at -20\u00A0kg.']);
  });

  testWidgets('a reply still being written shows no loose marks', (
    tester,
  ) async {
    const whole = 'Up to **82.5 kg**.\n- Rest **3 min**\n- Eat';
    for (var end = 1; end <= whole.length; end++) {
      await show(tester, whole.substring(0, end));
      for (final line in lines(tester)) {
        expect(line, isNot(contains('**')), reason: whole.substring(0, end));
        expect(line, isNot(endsWith('\n-')));
      }
    }
  });
}
