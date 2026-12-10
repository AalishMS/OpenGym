/// Which plates load a barbell to a given weight.
///
/// Everything here is in the **display unit** (`kg` or `lbs`), because a gym's
/// bars and plates are made in one unit: a 45 lb plate is not a 20.41 kg one.
/// Callers convert a stored weight with [shownLoadTarget] first.
///
/// Weights are compared as whole hundredths, so `2 × 1.25` is exactly `2.5`
/// and a weight is never "almost" loadable.
library;

import 'weight_units.dart';

/// The heaviest weight the calculator steps to, the keypad's own ceiling.
const double kMaxPlateLoad = 999;

/// The bars offered in [unit], heaviest first. `0` is no bar: a plate-loaded
/// machine, where the plates are the whole load.
List<double> barsFor(String unit) =>
    isPounds(unit) ? const [45, 35, 15, 0] : const [20, 15, 10, 0];

/// The bar an exercise starts on until another is chosen for it.
double defaultBar(String unit) => barsFor(unit).first;

/// The plates a gym in [unit] stocks, heaviest first.
List<double> platesFor(String unit) =>
    isPounds(unit)
        ? const [45, 35, 25, 10, 5, 2.5]
        : const [25, 20, 15, 10, 5, 2.5, 1.25];

/// A stored weight as the figure the set table shows for it in [unit], which
/// is the weight someone is trying to load.
double shownLoadTarget(double kilograms, String unit) =>
    roundShownWeight(kilogramsToUnit(kilograms, unit), unit);

int _hundredths(double value) => (value * 100).round();

/// One way to load a bar: the plates for each side and what they add up to.
class PlateLoad {
  /// The weight asked for.
  final double target;

  /// The bar's own weight, `0` for none.
  final double bar;

  /// The plates on one side, heaviest first, so the order they go on.
  final List<double> perSide;

  /// The bar with [perSide] on both ends: [target] when it can be made, the
  /// closest lighter load when it cannot, and the bar alone under [bar].
  final double loaded;

  const PlateLoad({
    required this.target,
    required this.bar,
    required this.perSide,
    required this.loaded,
  });

  /// The plates make [target] exactly.
  bool get exact => _hundredths(loaded) == _hundredths(target);

  /// [target] is lighter than the bar with nothing on it.
  bool get belowBar => _hundredths(target) < _hundredths(bar);

  /// The plates on one side, added up.
  double get sideWeight => (loaded - bar) / 2;

  /// [perSide] as `(plate, how many)` in loading order.
  List<(double, int)> get grouped {
    final groups = <(double, int)>[];
    for (final plate in perSide) {
      if (groups.isNotEmpty && groups.last.$1 == plate) {
        groups[groups.length - 1] = (plate, groups.last.$2 + 1);
      } else {
        groups.add((plate, 1));
      }
    }
    return groups;
  }
}

/// The plates that load [bar] to [target], both in [unit].
///
/// The heaviest plate that still fits goes on first, the way a bar is loaded
/// in practice. With the standard sets every weight the smallest pair can
/// reach is made exactly; anything in between comes out as the closest
/// lighter load, with [PlateLoad.exact] false.
PlateLoad plateLoad(
  double target, {
  required double bar,
  required String unit,
}) {
  final barWeight = _hundredths(bar);
  var remaining = (_hundredths(target) - barWeight) ~/ 2;
  final perSide = <double>[];
  if (remaining > 0) {
    for (final plate in platesFor(unit)) {
      final weight = _hundredths(plate);
      while (remaining >= weight) {
        perSide.add(plate);
        remaining -= weight;
      }
    }
  }
  final side = perSide.fold<int>(0, (sum, plate) => sum + _hundredths(plate));
  return PlateLoad(
    target: target,
    bar: bar,
    perSide: perSide,
    loaded: (barWeight + 2 * side) / 100,
  );
}

/// The next weight above ([up]) or below [from] that [bar] can be loaded to
/// exactly, or null at either end: nothing is lighter than the bar, and
/// nothing goes past [kMaxPlateLoad].
double? nextPlateLoad(
  double from, {
  required double bar,
  required String unit,
  required bool up,
}) {
  final barWeight = _hundredths(bar);
  final step = 2 * _hundredths(platesFor(unit).last);
  final over = _hundredths(from) - barWeight;
  final int next;
  if (up) {
    next = over < 0 ? barWeight : barWeight + (over ~/ step + 1) * step;
  } else {
    if (over <= 0) return null;
    next = barWeight + ((over - 1) ~/ step) * step;
  }
  if (next > _hundredths(kMaxPlateLoad)) return null;
  return next / 100;
}
