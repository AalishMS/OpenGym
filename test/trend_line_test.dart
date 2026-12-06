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
}
