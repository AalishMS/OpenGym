import '../../utils/weight_units.dart';

/// The weights worth proposing for a lift. They are worked out here so the
/// same log always gives the same figures, and ones a gym can load: left to
/// itself the model proposed a 48.5 kg press.
///
/// Every figure is in the user's unit.
abstract final class CoachLoads {
  /// Days without a workout before the first ones back are lighter.
  static const int comebackDays = 14;

  /// One small step up from [weight]: about 2.5 kg, less on light weights and
  /// more on heavy ones.
  static double next(double weight, String unit) =>
      _onStep(weight, unit) + _stepUp(weight, unit);

  /// About a tenth less than [weight].
  static double deload(double weight, String unit) =>
      _lighter(weight, 0.9, unit);

  /// Where to start again [days] after the last workout, or null when that is
  /// too short to matter.
  static double? comeback(double weight, int days, String unit) {
    if (days < comebackDays) return null;
    final share =
        days < 28
            ? 0.9
            : days < 56
            ? 0.85
            : 0.8;
    return _lighter(weight, share, unit);
  }

  static double _lighter(double weight, double share, String unit) {
    final step = _step(weight, unit);
    final target = (weight * share / step).round() * step;
    // Rounding a light weight can land back on it.
    final lighter = target < weight ? target : target - step;
    return lighter > 0 ? lighter : weight;
  }

  static double _onStep(double weight, String unit) {
    final step = _step(weight, unit);
    return (weight / step).round() * step;
  }

  /// What weights near [weight] come in.
  static double _step(double weight, String unit) {
    final (:large, :small) = weightSteps(unit);
    return weight < large * 8 ? small : large;
  }

  static double _stepUp(double weight, String unit) {
    final step = _step(weight, unit);
    return weight >= weightSteps(unit).large * 40 ? step * 2 : step;
  }
}
