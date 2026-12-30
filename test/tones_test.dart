import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/theme/tones.dart';

/// The colour solver on its own. What it produces for the app's accents is
/// checked in theme_contrast_test.dart.
void main() {
  const darkCard = Color(0xFF2F2F2E);

  test('colours survive the trip through OKLCh', () {
    for (final color in const [
      Color(0xFF000000),
      Color(0xFFFFFFFF),
      Color(0xFF808080),
      Color(0xFFFF0000),
      Color(0xFF00FF00),
      Color(0xFF0000FF),
      Color(0xFF8B5CF6),
    ]) {
      final o = oklchOf(color);
      final back = colorFromOklch(o.l, o.c, o.h);
      expect(back.r, closeTo(color.r, 0.005), reason: '$color red');
      expect(back.g, closeTo(color.g, 0.005), reason: '$color green');
      expect(back.b, closeTo(color.b, 0.005), reason: '$color blue');
    }
  });

  test('contrast spans 1:1 to 21:1, whichever colour comes first', () {
    const black = Color(0xFF000000);
    const white = Color(0xFFFFFFFF);
    expect(contrastRatio(black, white), closeTo(21, 0.01));
    expect(contrastRatio(white, black), closeTo(21, 0.01));
    expect(contrastRatio(darkCard, darkCard), closeTo(1, 0.0001));
  });

  test('black or white always reads on any ground', () {
    for (var i = 0; i <= 255; i++) {
      final grey = Color.fromARGB(255, i, i, i);
      expect(
        contrastRatio(bestForeground(grey), grey),
        greaterThanOrEqualTo(4.5),
        reason: 'grey $i',
      );
    }
  });

  test('a seed that already passes is kept; one that fails is moved without '
      'losing its hue', () {
    Color solve(Color seed, double target) => solveForContrast(
      seed: seed,
      against: darkCard,
      target: target,
      preferLighter: true,
      anchor: ToneAnchor.seed,
    );
    const cyan = Color(0xFF00CED1);
    expect(solve(cyan, 4.5), cyan);

    const steel = Color(0xFF7C8AA0);
    final lifted = solve(steel, 6);
    expect(contrastRatio(lifted, darkCard), greaterThanOrEqualTo(5.95));
    expect(oklchOf(lifted).h, closeTo(oklchOf(steel).h, 0.02));
  });
}
