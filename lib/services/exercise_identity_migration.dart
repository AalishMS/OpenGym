import '../data/exercise_library.dart';
import '../models/exercise_definition.dart';
import '../models/workout_plan.dart';
import '../models/workout_session.dart';
import 'exercise_catalog.dart';
import 'training_block_graph.dart';
import 'training_row_rules.dart';

/// Pure and repeatable: migration/import never consults another account's live
/// catalog, and never changes weights, repetitions, order, names, or timestamps.
class ExerciseIdentityMigration {
  static TrainingBlockGraph prepare(TrainingBlockGraph graph) {
    final definitions = {
      for (final d in ExerciseLibrary.definitions) d.id: d,
      for (final d in graph.exerciseDefinitions) d.id: d,
    };
    final stored = {for (final d in graph.exerciseDefinitions) d.id: d};
    // Only a row without an exercise ID is looked up by name, and once an
    // account is migrated there is none, so the index is built on first use.
    Map<String, Set<String>>? index;
    void addTo(Map<String, Set<String>> names, ExerciseDefinition d) {
      for (final name in [d.name, ...d.aliases]) {
        names.putIfAbsent(ExerciseCatalog.normalize(name), () => {}).add(d.id);
      }
    }

    Map<String, Set<String>> buildIndex() {
      final names = <String, Set<String>>{};
      for (final d in definitions.values) {
        addTo(names, d);
      }
      return names;
    }

    String resolve(String name, String? id) {
      if (id == null) {
        final names = index ??= buildIndex();
        final matches = names[ExerciseCatalog.normalize(name)];
        if (matches?.length == 1) id = matches!.single;
      }
      id ??= ExerciseCatalog.legacyId(name);
      // An ID the catalog can't store stays a name in its plan or workout.
      if (!definitions.containsKey(id) && TrainingRowRules.storableId(id)) {
        final d = ExerciseDefinition(
          id: id,
          name: name.trim(),
          userId: graph.ownerId,
          updatedAt: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
          dirty: true,
        );
        definitions[id] = d;
        stored[id] = d;
        if (index case final names?) addTo(names, d);
      }
      return id;
    }

    // A row whose exercises all have an ID is passed through as it is, not
    // copied: callers compare by identity to tell what this changed.
    WorkoutPlan plan(WorkoutPlan p) {
      final ids = [for (final e in p.exercises) resolve(e.name, e.exerciseId)];
      if (p.exercises.every((e) => e.exerciseId != null)) return p;
      return p.copyWith(
        dirty: true,
        exercises: [
          for (final (i, e) in p.exercises.indexed)
            e.copyWith(exerciseId: ids[i]),
        ],
      );
    }

    WorkoutSession session(WorkoutSession s) {
      final ids = [for (final e in s.exercises) resolve(e.name, e.exerciseId)];
      if (s.exercises.every((e) => e.exerciseId != null)) return s;
      return s.copyWith(
        dirty: true,
        exercises: [
          for (final (i, e) in s.exercises.indexed)
            e.copyWith(exerciseId: ids[i]),
        ],
      );
    }

    final plans = graph.plans.map(plan).toList();
    final sessions = graph.sessions.map(session).toList();
    return graph.copyWith(
      plans: plans,
      sessions: sessions,
      exerciseDefinitions: stored.values.toList(),
    );
  }
}
