import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/workout_session_edits.dart';

/// The workout screen's edits to a workout's exercises and sets.
void main() {
  const bench = 'builtin:bench-press';
  const squat = 'builtin:squat';
  const row = 'builtin:barbell-row';

  Exercise lift(String name, String id, List<Set> sets, {String? note}) =>
      Exercise(name: name, exerciseId: id, sets: sets, note: note);

  WorkoutSession workout(List<Exercise> exercises, {bool completed = false}) =>
      WorkoutSession(
        id: 'w',
        planName: 'Push',
        date: DateTime(2026, 3, 1),
        isCompleted: completed,
        exercises: exercises,
      );

  final session = workout([
    lift('Bench Press', bench, [Set(weight: 100, reps: 5, rpe: 8)]),
    lift('Squat', squat, [], note: 'Low bar'),
  ]);

  List<String?> ids(WorkoutSession s) => [
    for (final e in s.exercises) e.exerciseId,
  ];

  test('adds a movement once, after the others', () {
    final added = WorkoutSessionEdits.addExercise(session, 'Row', row)!;
    expect(ids(added), [bench, squat, row]);
    expect(added.exercises.last.sets, isEmpty);
    expect(WorkoutSessionEdits.addExercise(added, 'Row', row), isNull);
    expect(ids(session), [bench, squat]);
  });

  test('removes a movement by identity or by place', () {
    expect(ids(WorkoutSessionEdits.removeExercise(session, bench)), [squat]);
    expect(ids(WorkoutSessionEdits.removeExerciseAt(session, 1)), [bench]);
  });

  test('a note changes only its exercise', () {
    final noted = WorkoutSessionEdits.withNote(session, 0, 'Pause reps');
    expect(noted.exercises[0].note, 'Pause reps');
    expect(noted.exercises[0].sets.single.weight, 100);
    expect(noted.exercises[1].note, 'Low bar');
  });

  test('a new set copies the last one, or starts from the last logged', () {
    var asked = 0;
    Set? logged() {
      asked++;
      return Set(weight: 60, reps: 10);
    }

    final copied = WorkoutSessionEdits.addSet(session, 0, lastLogged: logged);
    final second = copied.exercises[0].sets[1];
    expect((second.weight, second.reps, second.rpe), (100.0, 5, 8));
    expect(asked, 0, reason: 'history is read only for an empty exercise');

    final started = WorkoutSessionEdits.addSet(session, 1, lastLogged: logged);
    final first = started.exercises[1].sets.single;
    expect((first.weight, first.reps), (60.0, 10));
    expect(started.exercises[1].note, 'Low bar');

    final fresh = WorkoutSessionEdits.addSet(
      session,
      1,
      lastLogged: () => null,
    );
    final blank = fresh.exercises[1].sets.single;
    expect((blank.weight, blank.reps), (0.0, 8));
  });

  test('set values and RPE change separately', () {
    final noted = workout([
      lift('Bench Press', bench, [
        Set(weight: 100, reps: 5, rpe: 8, note: 'x'),
      ]),
    ]);
    final values = WorkoutSessionEdits.withSetValues(noted, 0, 0, 105, 4);
    final set = values.exercises[0].sets.single;
    expect((set.weight, set.reps, set.rpe, set.note), (105.0, 4, 8, 'x'));

    final rpe = WorkoutSessionEdits.withSetRpe(noted, 0, 0, null);
    final rated = rpe.exercises[0].sets.single;
    expect(
      (rated.weight, rated.reps, rated.rpe, rated.note),
      (100.0, 5, null, 'x'),
    );
  });

  test('deletes one set', () {
    final two = WorkoutSessionEdits.addSet(session, 0, lastLogged: () => null);
    expect(
      WorkoutSessionEdits.deleteSet(two, 0, 1).exercises[0].sets,
      hasLength(1),
    );
  });

  test('reorders, ignoring moves that change nothing or fall outside', () {
    final three = WorkoutSessionEdits.addExercise(session, 'Row', row)!;
    // Move down passes the slot after the next exercise.
    expect(ids(WorkoutSessionEdits.reorder(three, 0, 1)!), [squat, bench, row]);
    expect(ids(WorkoutSessionEdits.reorder(three, 2, 0)!), [row, bench, squat]);
    // The drop slot after the last exercise is the end of the list.
    expect(ids(WorkoutSessionEdits.reorder(three, 0, 3)!), [squat, row, bench]);
    expect(WorkoutSessionEdits.reorder(three, 1, 1), isNull);
    expect(WorkoutSessionEdits.reorder(three, -1, 1), isNull);
    expect(WorkoutSessionEdits.reorder(three, 0, 4), isNull);
  });

  test('replacing keeps the set count and offers the swap to the plan', () {
    final twice = workout([
      lift('Squat', squat, [Set(weight: 80, reps: 5, done: false)]),
      lift('Bench Press', bench, [Set(weight: 100, reps: 5, done: false)]),
      lift('Squat', squat, [
        Set(weight: 70, reps: 8, rpe: 9, done: false),
        Set(weight: 70, reps: 6, done: false),
      ]),
    ]);

    final (:session, :offer) =
        WorkoutSessionEdits.replace(
          twice,
          2,
          replaced: twice.exercises[2],
          name: 'Row',
          exerciseId: row,
          history: [Set(weight: 50, reps: 12)],
        )!;

    final swapped = session.exercises[2];
    expect(swapped.exerciseId, row);
    expect(
      [for (final s in swapped.sets) (s.weight, s.reps, s.rpe)],
      [(50.0, 12, null), (50.0, 12, null)],
    );
    expect(offer.from, squat);
    expect(offer.to, row);
    expect(offer.toName, 'Row');
    expect(offer.occurrence, 1, reason: 'the second listing of Squat');
  });

  test('a replacement with no history starts from empty rows', () {
    final squats = lift('Squat', squat, [
      Set(weight: 80, reps: 5, done: false),
    ]);
    final (:session, offer: _) =
        WorkoutSessionEdits.replace(
          workout([squats]),
          0,
          replaced: squats,
          name: 'Row',
          exerciseId: row,
          history: const [],
        )!;
    final set = session.exercises.single.sets.single;
    expect((set.weight, set.reps), (0.0, 0));
  });

  test('replacing an exercise with a set done changes nothing', () {
    final squats = lift('Squat', squat, [
      Set(weight: 80, reps: 5, done: true),
      Set(weight: 80, reps: 5, done: false),
    ]);
    expect(
      WorkoutSessionEdits.replace(
        workout([squats]),
        0,
        replaced: squats,
        name: 'Row',
        exerciseId: row,
        history: const [],
      ),
      isNull,
    );
  });

  test('has and stillHas', () {
    expect(WorkoutSessionEdits.has(session, bench), isTrue);
    expect(WorkoutSessionEdits.has(session, row), isFalse);
    expect(WorkoutSessionEdits.stillHas(session, 1, squat), isTrue);
    expect(WorkoutSessionEdits.stillHas(session, 1, bench), isFalse);
    expect(WorkoutSessionEdits.stillHas(session, 5, squat), isFalse);
    expect(
      WorkoutSessionEdits.stillHas(
        workout(session.exercises, completed: true),
        1,
        squat,
      ),
      isFalse,
    );
  });
}
