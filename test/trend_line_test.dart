import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/widgets/statistics/trend_line.dart';

void main() {
  test('axis ceilings round up to a readable figure', () {
    expect(niceAxisCeiling(0), 1);
    expect(niceAxisCeiling(-5), 1);
    expect(niceAxisCeiling(1), 1);
    expect(niceAxisCeiling(14.4), 15);
    expect(niceAxisCeiling(20317), 25000);
    expect(niceAxisCeiling(31500), 40000);
    expect(niceAxisCeiling(0.3), closeTo(0.3, 1e-12));
    expect(niceAxisCeiling(8100), 10000);
    for (final value in [0.7, 3.3, 47.0, 999.0, 123456.0]) {
      final ceiling = niceAxisCeiling(value);
      expect(ceiling, greaterThanOrEqualTo(value));
      // The tallest mark keeps at least two thirds of the plot.
      expect(value / ceiling, greaterThan(0.66));
    }
  });

  test('axis bounds round both ends to one step', () {
    // A lift's e1RM between 50.7 and 76 kg, padded as the Lifts chart does.
    expect(niceAxisBounds(44.3, 82.3), (floor: 40.0, ceiling: 90.0));
    // The raw maximum used to label the top: 159.43 kg.
    final lift = niceAxisBounds(135, 165);
    expect(lift, (floor: 130.0, ceiling: 170.0));
    // The floor never goes below zero.
    expect(niceAxisBounds(-3, 12).floor, 0);
    // Flat data still gets a span.
    final flat = niceAxisBounds(100, 100);
    expect(flat.ceiling, greaterThan(flat.floor));
    // Reps and sets never land on a fraction.
    final reps = niceAxisBounds(7.7, 10.3, steps: AxisSteps.whole);
    expect(reps.floor, reps.floor.roundToDouble());
    expect(reps.ceiling, reps.ceiling.roundToDouble());
    expect(reps.floor, lessThanOrEqualTo(7.7));
    expect(reps.ceiling, greaterThanOrEqualTo(10.3));
    // Holds round to the clock: 15 s, 30 s, whole minutes.
    expect(niceAxisBounds(40, 100, steps: AxisSteps.time), (
      floor: 30.0,
      ceiling: 105.0,
    ));
    expect(niceAxisBounds(200, 400, steps: AxisSteps.time), (
      floor: 180.0,
      ceiling: 420.0,
    ));
    expect(niceAxisStep(7, steps: AxisSteps.time), 10);
    expect(niceAxisStep(20, steps: AxisSteps.time), 30);
    expect(niceAxisStep(0.3, steps: AxisSteps.whole), 1);
    expect(niceAxisStep(0.3), closeTo(0.5, 1e-12));
    for (final (low, high) in [(0.5, 3.0), (61.0, 62.0), (980.0, 1430.0)]) {
      final bounds = niceAxisBounds(low, high);
      expect(bounds.floor, lessThanOrEqualTo(low));
      expect(bounds.ceiling, greaterThanOrEqualTo(high));
      // The data keeps most of the plot.
      expect(
        (high - low) / (bounds.ceiling - bounds.floor),
        greaterThan(0.4),
        reason: '$low–$high',
      );
    }
  });

  group('a timeline spaced by time', () {
    final start = DateTime(2026, 10, 1, 18);
    DateTime day(num days) =>
        start.add(Duration(minutes: (days * 1440).round()));

    test('gaps follow the time between workouts and fill the width', () {
      final layout = timeSpacedCenters(
        [day(0), day(3), day(17)],
        viewport: 390,
        minGap: 48,
      );
      final c = layout.centers;
      expect(layout.width, 390);
      expect(c.first, 24);
      expect(c.last, closeTo(366, 0.01));
      // Two weeks draws as far as three days, times 14/3.
      expect((c[2] - c[1]) / (c[1] - c[0]), closeTo(14 / 3, 0.01));
    });

    test('bunched workouts keep a full gap, in date order', () {
      final layout = timeSpacedCenters(
        [day(0), day(0), day(1 / 12), day(7)],
        viewport: 390,
        minGap: 48,
      );
      final c = layout.centers;
      expect(c[1] - c[0], 48);
      expect(c[2] - c[1], 48);
      expect(c[3] - c[2], greaterThan(48));
      expect(layout.width, 390);
    });

    test('a long history widens the plot and scales from the usual gap', () {
      final dates = [for (var i = 0; i < 20; i++) day(i * 2)];
      final even = timeSpacedCenters(dates, viewport: 390, minGap: 48);
      expect(even.width, 20 * 48);
      for (var i = 1; i < 20; i++) {
        expect(even.centers[i] - even.centers[i - 1], closeTo(48, 1e-9));
      }
      // A week off reads as three and a half usual gaps; a long layoff is
      // held to the viewport rather than a screen of empty line.
      final gapped = timeSpacedCenters(
        [...dates, dates.last.add(const Duration(days: 7)), day(200)],
        viewport: 390,
        minGap: 48,
      );
      final c = gapped.centers;
      expect(c[20] - c[19], closeTo(48 * 3.5, 1e-9));
      expect(c[21] - c[20], 342);
    });

    test('one workout, or one day, shares the width evenly', () {
      expect(timeSpacedCenters([day(0)], viewport: 390, minGap: 48).centers, [
        195,
      ]);
      expect(
        timeSpacedCenters([day(0), day(0)], viewport: 390, minGap: 48).centers,
        [97.5, 292.5],
      );
      expect(
        timeSpacedCenters(const [], viewport: 390, minGap: 48).centers,
        isEmpty,
      );
    });

    test('every gap holds the floor at any width and scale', () {
      final dates = [
        day(0),
        day(0.1),
        day(5),
        day(5),
        day(6),
        day(40),
        day(41),
      ];
      for (final viewport in [200.0, 390.0, 1280.0]) {
        for (final gap in [48.0, 96.0]) {
          final c =
              timeSpacedCenters(dates, viewport: viewport, minGap: gap).centers;
          for (var i = 1; i < c.length; i++) {
            expect(c[i] - c[i - 1], greaterThanOrEqualTo(gap - 1e-9));
          }
        }
      }
    });
  });
}
