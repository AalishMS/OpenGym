import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The smallest step × 10ⁿ at or above [value], on a scale fine enough that
/// the tallest mark still fills most of the plot, so a chart's top guide
/// carries a round label instead of an arbitrary padded maximum.
double niceAxisCeiling(double value) {
  if (value <= 0 || !value.isFinite) return 1;
  final magnitude = math.pow(10, (math.log(value) / math.ln10).floor());
  for (final step in const [
    1.0,
    1.5,
    2.0,
    2.5,
    3.0,
    4.0,
    5.0,
    6.0,
    8.0,
    10.0,
  ]) {
    // A relative tolerance absorbs float error such as 3 × 0.1.
    if (step * magnitude >= value * (1 - 1e-9)) {
      return (step * magnitude).toDouble();
    }
  }
  return (10 * magnitude).toDouble();
}

/// How a plot's round bounds step: in decimal units (weights), whole units
/// (reps and sets, which never land on a fraction) or clock time (seconds,
/// which round to 15 s, 30 s and whole minutes rather than to 20 s or 50 s).
enum AxisSteps { decimal, whole, time }

/// The smallest round step at or above [target] for [steps].
double niceAxisStep(double target, {AxisSteps steps = AxisSteps.decimal}) {
  if (target <= 0 || !target.isFinite) {
    return steps == AxisSteps.decimal ? 0.1 : 1;
  }
  if (steps == AxisSteps.time) {
    for (final step in const [1.0, 2.0, 5.0, 10.0, 15.0, 30.0, 60.0, 120.0]) {
      if (step >= target * (1 - 1e-9)) return step;
    }
    for (final step in const [300.0, 600.0, 900.0, 1800.0, 3600.0]) {
      if (step >= target * (1 - 1e-9)) return step;
    }
    return (target / 3600).ceilToDouble() * 3600;
  }
  final magnitude =
      math.pow(10, (math.log(target) / math.ln10).floor()).toDouble();
  for (final multiple in const [1.0, 2.0, 5.0, 10.0]) {
    final step = multiple * magnitude;
    if (step >= target * (1 - 1e-9)) {
      return steps == AxisSteps.whole
          ? math.max(1, step.roundToDouble())
          : step;
    }
  }
  return 10 * magnitude;
}

/// Round bounds for a plot that need not start at zero, such as a lift's
/// trend: [low] rounded down and [high] rounded up to a multiple of one
/// round step, picked so the data spans most of the plot across about
/// [divisions] steps. The floor never goes below zero. Pass values in the
/// unit they are read in, so pounds get round figures too.
({double floor, double ceiling}) niceAxisBounds(
  double low,
  double high, {
  AxisSteps steps = AxisSteps.decimal,
  int divisions = 4,
}) {
  final step = niceAxisStep((high - low) / divisions, steps: steps);
  // A relative tolerance absorbs float error such as 3 × 0.1.
  final floor = math.max(0.0, (low / step + 1e-9).floorToDouble() * step);
  var ceiling = (high / step - 1e-9).ceilToDouble() * step;
  if (ceiling <= floor) ceiling = floor + step;
  return (floor: floor, ceiling: ceiling);
}

/// Where each of [dates] (oldest first) sits along a timeline: the space
/// between two workouts is in proportion to the time between them, so a
/// slope means the same thing wherever it is drawn. No two centres are
/// closer than [minGap], so every point keeps a target that wide; two
/// workouts on one day sit [minGap] apart, in date order.
///
/// When everything fits [viewport] at that floor, the timeline fills it
/// exactly. When it doesn't, the plot widens and scrolls: the usual gap
/// between workouts takes [minGap] and the rest scale from it, with no
/// single break wider than the viewport, so a long layoff still reads as
/// long without a screen of empty line to scroll through. Without any time
/// between the dates (one workout, or one day) the points share the width
/// evenly. The first and last centres sit half of [minGap] in from the ends.
({List<double> centers, double width}) timeSpacedCenters(
  List<DateTime> dates, {
  required double viewport,
  required double minGap,
}) {
  final count = dates.length;
  if (count == 0) return (centers: const <double>[], width: viewport);
  final days = [
    for (var i = 1; i < count; i++)
      math.max(0.0, dates[i].difference(dates[i - 1]).inMinutes / 1440),
  ];
  final positive = days.where((d) => d > 0).toList()..sort();
  if (positive.isEmpty) {
    final pitch = math.max(minGap, viewport / count);
    return (
      centers: [for (var i = 0; i < count; i++) pitch * (i + 0.5)],
      width: math.max(viewport, count * pitch),
    );
  }
  // Room between the first and last centres.
  final room = viewport - minGap;
  double span(double perDay, double cap) => days.fold(
    0.0,
    (sum, d) => sum + (perDay * d).clamp(minGap, cap).toDouble(),
  );
  late final double perDay;
  late final double cap;
  if ((count - 1) * minGap <= room) {
    cap = double.infinity;
    // The scale at which the gaps, each at least minGap, fill the room.
    var low = 0.0;
    var high = room / positive.first;
    for (var step = 0; step < 60; step++) {
      final middle = (low + high) / 2;
      if (span(middle, cap) > room) {
        high = middle;
      } else {
        low = middle;
      }
    }
    perDay = low;
  } else {
    cap = math.max(minGap, viewport - minGap);
    perDay = minGap / positive[positive.length ~/ 2];
  }
  final centers = <double>[minGap / 2];
  for (final d in days) {
    centers.add(centers.last + (perDay * d).clamp(minGap, cap).toDouble());
  }
  return (
    centers: centers,
    width: math.max(viewport, centers.last + minGap / 2),
  );
}

/// The shared line, wash and selection marker of the Lifts and Blocks trends.
/// [points] are already laid out in the painter's coordinate space.
class TrendLinePainter extends CustomPainter {
  final List<Offset> points;
  final int selected;
  final Color ink;
  final Color wash;
  final Color ground;
  final Color guide;

  const TrendLinePainter({
    required this.points,
    required this.selected,
    required this.ink,
    required this.wash,
    required this.ground,
    required this.guide,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (var i = 0; i < 3; i++) {
      final y = size.height * i / 2;
      canvas.drawLine(
        Offset(0, y),
        Offset(size.width, y),
        Paint()..color = guide,
      );
    }
    if (points.isEmpty) return;
    if (points.length > 1) {
      final line = Path()..moveTo(points.first.dx, points.first.dy);
      for (final point in points.skip(1)) {
        line.lineTo(point.dx, point.dy);
      }
      final area =
          Path.from(line)
            ..lineTo(points.last.dx, size.height)
            ..lineTo(points.first.dx, size.height)
            ..close();
      canvas.drawPath(
        area,
        Paint()
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [wash, ground],
          ).createShader(Offset.zero & size),
      );
      canvas.drawPath(
        line,
        Paint()
          ..color = ink
          ..strokeWidth = 2.5
          ..style = PaintingStyle.stroke
          ..strokeJoin = StrokeJoin.round
          ..strokeCap = StrokeCap.round,
      );
    }
    final marker = points[selected.clamp(0, points.length - 1)];
    canvas.drawLine(
      Offset(marker.dx, marker.dy + 8),
      Offset(marker.dx, size.height),
      Paint()..color = guide,
    );
    for (final point in points) {
      canvas.drawCircle(point, 2.5, Paint()..color = ink);
    }
    canvas.drawCircle(marker, 7, Paint()..color = ground);
    canvas.drawCircle(marker, 5, Paint()..color = ink);
    canvas.drawCircle(marker, 2, Paint()..color = ground);
  }

  @override
  bool shouldRepaint(TrendLinePainter old) =>
      !listEquals(old.points, points) ||
      old.selected != selected ||
      old.ink != ink ||
      old.wash != wash ||
      old.ground != ground ||
      old.guide != guide;
}
