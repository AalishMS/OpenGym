import 'package:hive_ce/hive.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_progress.dart';

extension HiveRegistrar on HiveInterface {
  void registerAdapters() {
    registerAdapter(ExerciseTemplateAdapter());
    registerAdapter(TrainingWeekAdapter());
    registerAdapter(WorkoutSessionAdapter());
    registerAdapter(ExerciseAdapter());
    registerAdapter(WorkoutPlanAdapter());
    registerAdapter(SplitPreferenceAdapter());
    registerAdapter(TrainingBlockAdapter());
    registerAdapter(SetAdapter());
    registerAdapter(SetTemplateAdapter());
    registerAdapter(SplitAdapter());
    registerAdapter(WorkoutProgressAdapter());
  }
}
