import 'package:flutter_test/flutter_test.dart';

import 'package:gymapp/data/exercise_library.dart';

void main() {
  test('every built-in name and alias identifies one movement', () {
    final definitions = ExerciseLibrary.definitions;
    expect(definitions.map((d) => d.id).toSet(), hasLength(definitions.length));
    final labels = <String>{};
    for (final exercise in definitions) {
      for (final name in [exercise.name, ...exercise.aliases]) {
        expect(labels.add(name.toLowerCase()), isTrue, reason: name);
      }
    }
  });

  test('kinds and categories look up by trimmed, case-insensitive name', () {
    expect(ExerciseLibrary.kindOf('Plank'), ExerciseKind.timed);
    for (final name in ['Push-ups', 'pull-ups', 'Tricep Dips']) {
      expect(
        ExerciseLibrary.kindOf(name),
        ExerciseKind.bodyweight,
        reason: name,
      );
    }
    expect(ExerciseLibrary.kindOf('Bench Press'), ExerciseKind.weighted);
    expect(ExerciseLibrary.kindOf('My custom lift'), ExerciseKind.weighted);
    expect(ExerciseLibrary.categoryOf(' bench press'), 'Chest');
    expect(ExerciseLibrary.categoryOf('My custom lift'), isNull);
  });
}
