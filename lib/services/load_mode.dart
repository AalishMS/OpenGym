import '../data/exercise_library.dart';
import '../utils/weight_units.dart';
import 'exercise_catalog.dart';

/// How an exercise's weight column reads. Storage never changes: weights are
/// kilograms, and assistance is stored as a negative weight (an assisted
/// pull-up with 20 kg of help is `-20`), which is the convention statistics
/// and records already read. Only entry and display differ.
enum LoadMode {
  /// Plain load on a bar, machine or dumbbell.
  weight(null),

  /// Bodyweight plus any added load: the column holds only what is added,
  /// and 0 reads as bodyweight.
  added('added'),

  /// A counterweight or band helps: the column holds how much help, entered
  /// and shown as a positive number, stored negative.
  assisted('assisted');

  final String? stored;
  const LoadMode(this.stored);

  static LoadMode parse(String? stored) => switch (stored) {
    'added' => LoadMode.added,
    'assisted' => LoadMode.assisted,
    _ => LoadMode.weight,
  };

  /// The mode an exercise reads in: the one chosen for it, else assisted when
  /// its rows already carry assistance or its name says so, added load for a
  /// bodyweight movement, and plain weight otherwise.
  static LoadMode resolve({
    required String name,
    String? exerciseId,
    String? stored,
    Iterable<double> weights = const [],
  }) {
    if (stored != null) return parse(stored);
    if (weights.any((w) => w < 0) ||
        ExerciseCatalog.label(
          name,
          exerciseId,
        ).toLowerCase().contains('assisted')) {
      return LoadMode.assisted;
    }
    if (ExerciseCatalog.kindOf(name, exerciseId) == ExerciseKind.bodyweight) {
      return LoadMode.added;
    }
    return LoadMode.weight;
  }

  /// The menu's name for the mode.
  String get label => switch (this) {
    LoadMode.weight => 'Weight',
    LoadMode.added => 'Bodyweight + added load',
    LoadMode.assisted => 'Assisted',
  };

  /// The weight column's heading, or null for the plain unit.
  String? columnLabel(String unit) => switch (this) {
    LoadMode.weight => null,
    LoadMode.added => '+${weightColumnLabel(unit)}',
    LoadMode.assisted => 'Assist',
  };

  /// The stored kilograms as the column shows them: assistance as a positive
  /// amount of help.
  double shown(double kilograms) =>
      this == LoadMode.assisted ? kilograms.abs() : kilograms;

  /// The kilograms to store for [entered] in the column.
  double toStored(double entered) =>
      this == LoadMode.assisted ? -entered.abs() : entered;

  /// A stored weight in words with its unit: `20 kg assist`, `BW + 10 kg`,
  /// `BW`, `60 kg`.
  String describe(double kilograms, String unit) {
    final shown = formatWeightWithUnit(kilograms.abs(), unit);
    if (kilograms < 0) return '$shown assist';
    if (this == LoadMode.added || this == LoadMode.assisted) {
      return kilograms == 0 ? 'BW' : 'BW + $shown';
    }
    return formatWeightWithUnit(kilograms, unit);
  }
}
