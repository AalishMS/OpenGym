import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/services/coach/coach_loads.dart';

void main() {
  test('the next step is small, and one a gym can load', () {
    expect(CoachLoads.next(80, 'kg'), 82.5);
    expect(CoachLoads.next(45, 'kg'), 47.5);
    expect(CoachLoads.next(140, 'kg'), 145);
    expect(CoachLoads.next(8, 'kg'), 9);
    expect(CoachLoads.next(100, 'lbs'), 105);
    expect(CoachLoads.next(225, 'lbs'), 235);
    expect(CoachLoads.next(20, 'lbs'), 22.5);
    // Logged in kilograms, read in pounds.
    expect(CoachLoads.next(99.25, 'lbs'), 105);
  });

  test('a deload takes about a tenth off', () {
    expect(CoachLoads.deload(80, 'kg'), 72.5);
    expect(CoachLoads.deload(110, 'kg'), 100);
    expect(CoachLoads.deload(225, 'lbs'), 205);
    expect(CoachLoads.deload(8, 'kg'), 7);
    expect(CoachLoads.deload(3, 'kg'), 2);
    // Nothing lighter to load.
    expect(CoachLoads.deload(1, 'kg'), 1);
  });

  test('a comeback is lighter the longer the time away', () {
    expect(CoachLoads.comeback(100, 13, 'kg'), isNull);
    expect(CoachLoads.comeback(100, 14, 'kg'), 90);
    expect(CoachLoads.comeback(100, 30, 'kg'), 85);
    expect(CoachLoads.comeback(100, 90, 'kg'), 80);
  });

  test('every step up is up, and every lighter weight is lighter', () {
    for (final unit in ['kg', 'lbs']) {
      for (var weight = 2.0; weight < 400; weight += 0.25) {
        expect(CoachLoads.next(weight, unit), greaterThan(weight));
        expect(CoachLoads.next(weight, unit), lessThanOrEqualTo(weight * 2.5));
        if (weight > 5) {
          expect(CoachLoads.deload(weight, unit), lessThan(weight));
          expect(
            CoachLoads.comeback(weight, 60, unit),
            inInclusiveRange(weight * 0.6, weight),
          );
        }
      }
    }
  });
}
