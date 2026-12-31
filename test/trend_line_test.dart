import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/widgets/statistics/trend_line.dart';

void main() {
  test('chart axes round to readable figures that hold the data', () {
    for (final (value, ceiling) in [
      (0.0, 1.0),
      (14.4, 15.0),
      (20317.0, 25000.0),
      (31500.0, 40000.0),
    ]) {
      expect(niceAxisCeiling(value), ceiling, reason: '$value');
    }
    for (final (low, high, steps, floor, ceiling) in [
      (44.3, 82.3, null, 40.0, 90.0),
      (135.0, 165.0, null, 130.0, 170.0),
      // Holds round to the clock: 15 s, 30 s, whole minutes.
      (40.0, 100.0, AxisSteps.time, 30.0, 105.0),
      (200.0, 400.0, AxisSteps.time, 180.0, 420.0),
    ]) {
      final bounds =
          steps == null
              ? niceAxisBounds(low, high)
              : niceAxisBounds(low, high, steps: steps);
      expect(bounds, (floor: floor, ceiling: ceiling), reason: '$low–$high');
    }
    // Never below zero, never a flat axis, never a fraction of a rep.
    expect(niceAxisBounds(-3, 12).floor, 0);
    final flat = niceAxisBounds(100, 100);
    expect(flat.ceiling, greaterThan(flat.floor));
    expect(niceAxisStep(0.3, steps: AxisSteps.whole), 1);
  });

  test('a timeline spaces workouts by time but never below the tap width', () {
    final start = DateTime(2026, 10, 1, 18);
    List<double> centers(List<int> days) =>
        timeSpacedCenters(
          [for (final day in days) start.add(Duration(days: day))],
          viewport: 390,
          minGap: 48,
        ).centers;

    final spread = centers([0, 3, 17]);
    expect(
      (spread[2] - spread[1]) / (spread[1] - spread[0]),
      closeTo(14 / 3, 0.01),
    );
    final bunched = centers([0, 0, 7]);
    expect(bunched[1] - bunched[0], 48);
    expect(bunched[2] - bunched[1], greaterThan(48));
    expect(centers([0]), [195]);
    expect(centers([]), isEmpty);
  });
}
