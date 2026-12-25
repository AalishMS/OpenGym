import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/load_mode.dart';
import 'package:gymapp/services/workout_session_edits.dart';
import 'package:gymapp/services/workout_session_initializer.dart';

/// A load type says how a stored weight reads: help is negative, added load
/// positive. The two must never come apart.
void main() {
  LoadMode modeOf(Exercise e) => LoadMode.resolve(
    name: e.name,
    exerciseId: e.exerciseId,
    stored: e.loadMode,
    weights: e.sets.map((s) => s.weight),
  );

  WorkoutSession workout(Exercise exercise, {bool completed = true}) =>
      WorkoutSession(
        id: 'w1',
        planId: 'plan',
        planName: 'Pull',
        splitId: 's',
        trainingWeekId: 'week-1',
        date: DateTime(2026, 11, 2),
        updatedAt: DateTime(2026, 11, 2, 12),
        isCompleted: completed,
        exercises: [exercise],
      );

  Exercise pullUps(double kg, {String? mode, bool? done}) => Exercise(
    name: 'Pull-ups',
    exerciseId: 'builtin:pull-ups',
    loadMode: mode,
    sets: [gym.Set(weight: kg, reps: 5, done: done)],
  );

  group('replacing an assisted exercise', () {
    Exercise replacedWith(List<gym.Set> history) {
      final current = pullUps(-20, mode: 'assisted', done: false);
      return WorkoutSessionEdits.replace(
        workout(current, completed: false),
        0,
        replaced: current,
        name: 'Lat Pulldown',
        exerciseId: 'builtin:lat-pulldown',
        history: history,
      )!.session.exercises.single;
    }

    test('stores the new weights as weight', () {
      final fresh = replacedWith(const []);
      expect(modeOf(fresh), LoadMode.weight);
      expect(modeOf(fresh).toStored(55), 55);
      final known = replacedWith([gym.Set(weight: 50, reps: 10)]);
      expect(modeOf(known), LoadMode.weight);
      expect(known.sets.single.weight, 50);
    });
  });

  group('next week', () {
    Exercise next(
      Exercise logged, {
      required String? planned,
      bool planSavedSince = false,
    }) =>
        WorkoutSessionInitializer.initialize(
          plan: WorkoutPlan(
            id: 'plan',
            name: 'Pull',
            splitId: 's',
            updatedAt: DateTime(2026, planSavedSince ? 12 : 10),
            exercises: [
              ExerciseTemplate(
                name: 'Pull-ups',
                exerciseId: 'builtin:pull-ups',
                sets: 1,
                loadMode: planned,
                setTargets: [SetTemplate(reps: 5, weight: 10)],
              ),
            ],
          ),
          week: TrainingWeek(
            id: 'week-2',
            splitId: 's',
            blockId: 'b',
            number: 2,
            createdAt: DateTime(2026),
          ),
          previousSession: workout(logged),
          lastSession: workout(logged),
        ).exercises.single;

    test('keeps a type changed in the workout, with its numbers', () {
      final assisted = next(pullUps(-20, mode: 'assisted'), planned: 'added');
      expect(modeOf(assisted), LoadMode.assisted);
      expect(assisted.sets.single.weight, -20);
      expect(modeOf(assisted).toStored(15), -15);

      final added = next(pullUps(10, mode: 'added'), planned: 'assisted');
      expect(modeOf(added), LoadMode.added);
      expect(modeOf(added).toStored(15), 15);

      final plain = next(pullUps(10, mode: 'weight'), planned: 'added');
      expect(modeOf(plain), LoadMode.weight);
    });

    test('takes a type changed in the plan since, unless it would misread '
        'the numbers', () {
      final changed = next(
        pullUps(10, mode: 'weight'),
        planned: 'added',
        planSavedSince: true,
      );
      expect(modeOf(changed), LoadMode.added);

      final helped = next(
        pullUps(-20, mode: 'assisted'),
        planned: 'added',
        planSavedSince: true,
      );
      expect(modeOf(helped), LoadMode.assisted);

      final loaded = next(
        pullUps(10, mode: 'added'),
        planned: 'assisted',
        planSavedSince: true,
      );
      expect(modeOf(loaded), LoadMode.added);
    });

    test('follows the plan when the workout changed nothing', () {
      expect(
        modeOf(next(pullUps(10, mode: 'added'), planned: 'added')),
        LoadMode.added,
      );
      expect(modeOf(next(pullUps(0), planned: 'assisted')), LoadMode.assisted);
      expect(modeOf(next(pullUps(-20), planned: null)), LoadMode.assisted);
    });
  });
}
