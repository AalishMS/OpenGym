import '../models/exercise_definition.dart';
import 'exercise_search_names.dart';

/// How a built-in exercise is measured.
enum ExerciseKind {
  /// Weight × reps. Also the kind of every custom or unknown exercise.
  weighted,

  /// Normally done without added load. Statistics still decide bodyweight
  /// from the data (a set at weight 0), so this is a hint for the catalog.
  bodyweight,

  /// A hold. Its sets store seconds in `Set.reps`.
  timed,
}

/// One built-in exercise and how it is measured.
class LibraryExercise {
  final String name;
  final ExerciseKind kind;

  const LibraryExercise(this.name) : kind = ExerciseKind.weighted;
  const LibraryExercise.bodyweight(this.name) : kind = ExerciseKind.bodyweight;
  const LibraryExercise.timed(this.name) : kind = ExerciseKind.timed;
}

class ExerciseLibrary {
  // These IDs are permanent. Renaming a label must never change its ID.
  static const idsByName = <String, String>{
    'Bench Press': 'builtin:bench-press',
    'Incline Bench Press': 'builtin:incline-bench-press',
    'Decline Bench Press': 'builtin:decline-bench-press',
    'Dumbbell Press': 'builtin:dumbbell-press',
    'Incline Dumbbell Press': 'builtin:incline-dumbbell-press',
    'Dumbbell Fly': 'builtin:dumbbell-fly',
    'Cable Fly': 'builtin:cable-fly',
    'Machine Chest Press': 'builtin:machine-chest-press',
    'Machine Incline Chest Press': 'builtin:machine-incline-chest-press',
    'Machine Chest Fly': 'builtin:machine-chest-fly',
    'Push-ups': 'builtin:push-ups',
    'Chest Dips': 'builtin:chest-dips',
    'Cable Crossover': 'builtin:cable-crossover',
    'Low-to-High Cable Fly': 'builtin:low-to-high-cable-fly',
    'High-to-Low Cable Fly': 'builtin:high-to-low-cable-fly',
    'Standing Cable Chest Press': 'builtin:standing-cable-chest-press',
    'Smith Machine Bench Press': 'builtin:smith-machine-bench-press',
    'Smith Machine Incline Bench Press':
        'builtin:smith-machine-incline-bench-press',
    'Deadlift': 'builtin:deadlift',
    'Barbell Row': 'builtin:barbell-row',
    'Dumbbell Row': 'builtin:dumbbell-row',
    'Lat Pulldown': 'builtin:lat-pulldown',
    'Pull-ups': 'builtin:pull-ups',
    'Chin-ups': 'builtin:chin-ups',
    'Seated Cable Row': 'builtin:seated-cable-row',
    'T-Bar Row': 'builtin:t-bar-row',
    'Face Pull': 'builtin:face-pull',
    'Single Arm Row': 'builtin:single-arm-row',
    'Chest-Supported Machine Row': 'builtin:chest-supported-machine-row',
    'Single Arm Cable Row': 'builtin:single-arm-cable-row',
    'Neutral Grip Lat Pulldown': 'builtin:neutral-grip-lat-pulldown',
    'Straight Arm Cable Pulldown': 'builtin:straight-arm-cable-pulldown',
    'Overhead Press': 'builtin:overhead-press',
    'Dumbbell Shoulder Press': 'builtin:dumbbell-shoulder-press',
    'Machine Shoulder Press': 'builtin:machine-shoulder-press',
    'Lateral Raise': 'builtin:lateral-raise',
    'Front Raise': 'builtin:front-raise',
    'Rear Delt Fly': 'builtin:rear-delt-fly',
    'Arnold Press': 'builtin:arnold-press',
    'Shrugs': 'builtin:shrugs',
    'Upright Row': 'builtin:upright-row',
    'Cable Lateral Raise': 'builtin:cable-lateral-raise',
    'Reverse Fly': 'builtin:reverse-fly',
    'Machine Lateral Raise': 'builtin:machine-lateral-raise',
    'Reverse Pec Deck': 'builtin:reverse-pec-deck',
    'Cable Rear Delt Fly': 'builtin:cable-rear-delt-fly',
    'Cable Front Raise': 'builtin:cable-front-raise',
    'Bicep Curl': 'builtin:bicep-curl',
    'Hammer Curl': 'builtin:hammer-curl',
    'Preacher Curl': 'builtin:preacher-curl',
    'Concentration Curl': 'builtin:concentration-curl',
    'Cable Curl': 'builtin:cable-curl',
    'Bayesian Curl': 'builtin:bayesian-curl',
    'Tricep Pushdown': 'builtin:tricep-pushdown',
    'Skull Crusher': 'builtin:skull-crusher',
    'Tricep Dips': 'builtin:tricep-dips',
    'Overhead Tricep Extension': 'builtin:overhead-tricep-extension',
    'Close Grip Bench Press': 'builtin:close-grip-bench-press',
    'Cable Hammer Curl': 'builtin:cable-hammer-curl',
    'Machine Preacher Curl': 'builtin:machine-preacher-curl',
    'Rope Tricep Pushdown': 'builtin:rope-tricep-pushdown',
    'Single Arm Cable Pushdown': 'builtin:single-arm-cable-pushdown',
    'Overhead Cable Tricep Extension':
        'builtin:overhead-cable-tricep-extension',
    'Squat': 'builtin:squat',
    'Front Squat': 'builtin:front-squat',
    'Leg Press': 'builtin:leg-press',
    'Hack Squat': 'builtin:hack-squat',
    'Lunges': 'builtin:lunges',
    'Bulgarian Split Squat': 'builtin:bulgarian-split-squat',
    'Leg Extension': 'builtin:leg-extension',
    'Leg Curl': 'builtin:leg-curl',
    'Romanian Deadlift': 'builtin:romanian-deadlift',
    'Calf Raise': 'builtin:calf-raise',
    'Seated Calf Raise': 'builtin:seated-calf-raise',
    'Hip Thrust': 'builtin:hip-thrust',
    'Glute Bridge': 'builtin:glute-bridge',
    'Seated Leg Curl': 'builtin:seated-leg-curl',
    'Lying Leg Curl': 'builtin:lying-leg-curl',
    'Single Leg Press': 'builtin:single-leg-press',
    'Smith Machine Squat': 'builtin:smith-machine-squat',
    'Hip Abduction Machine': 'builtin:hip-abduction-machine',
    'Hip Adduction Machine': 'builtin:hip-adduction-machine',
    'Hip Thrust Machine': 'builtin:hip-thrust-machine',
    'Cable Glute Kickback': 'builtin:cable-glute-kickback',
    'Cable Pull-Through': 'builtin:cable-pull-through',
    'Plank': 'builtin:plank',
    'Crunches': 'builtin:crunches',
    'Russian Twist': 'builtin:russian-twist',
    'Leg Raise': 'builtin:leg-raise',
    'Hanging Leg Raise': 'builtin:hanging-leg-raise',
    'Cable Ab Crunch': 'builtin:cable-ab-crunch',
    'Machine Ab Crunch': 'builtin:machine-ab-crunch',
    'Cable Wood Chop': 'builtin:cable-wood-chop',
    'Cable Pallof Press': 'builtin:cable-pallof-press',
    'Bicycle Crunches': 'builtin:bicycle-crunches',
    'Mountain Climbers': 'builtin:mountain-climbers',
    'Ab Wheel Rollout': 'builtin:ab-wheel-rollout',
    'Dead Bug': 'builtin:dead-bug',
    'Bird Dog': 'builtin:bird-dog',
    'Side Plank': 'builtin:side-plank',
  };

  /// Other names for the same movement. They decide which exercise a name is
  /// (`ExerciseCatalog.identity`), so a name that only helps search goes in
  /// `exercise_search_names.dart` instead.
  static const aliasesByName = <String, List<String>>{
    'Dumbbell Press': [
      'Dumbbell Bench Press',
      'DB Bench Press',
      'Dumbbell Chest Press',
    ],
    'Incline Dumbbell Press': [
      'Incline DB Press',
      'Incline Dumbbell Bench Press',
    ],
    'Machine Chest Fly': ['Pec Deck', 'Pec Deck Fly'],
    'Chest-Supported Machine Row': ['Chest Supported Machine Row'],
    'Straight Arm Cable Pulldown': ['Straight Arm Pulldown', 'Cable Pullover'],
    'Reverse Pec Deck': ['Machine Rear Delt Fly', 'Reverse Machine Fly'],
    'Cable Rear Delt Fly': ['Reverse Cable Fly'],
    'Cable Hammer Curl': ['Rope Hammer Curl'],
    'Rope Tricep Pushdown': ['Rope Pushdown', 'Rope Triceps Pushdown'],
    'Overhead Cable Tricep Extension': ['Overhead Cable Triceps Extension'],
    'Lying Leg Curl': ['Prone Leg Curl'],
    'Hip Abduction Machine': ['Hip Abductor Machine'],
    'Hip Adduction Machine': ['Hip Adductor Machine'],
    'Cable Pull-Through': ['Cable Pull Through'],
    'Cable Wood Chop': ['Cable Woodchop'],
    'Cable Pallof Press': ['Pallof Press'],
    'Dumbbell Shoulder Press': ['DB Shoulder Press'],
    'Dumbbell Row': ['DB Row'],
    'Romanian Deadlift': ['RDL'],
    'Push-ups': ['Pushups', 'Push ups'],
    'Pull-ups': ['Pullups', 'Pull ups'],
    'Chin-ups': ['Chinups', 'Chin ups'],
  };

  static final Map<String, List<String>> _searchNamesById = {
    for (final MapEntry(key: name, value: names) in exerciseSearchNames.entries)
      idsByName[name]!: names,
  };

  /// The names only search knows the built-in exercise with permanent [id]
  /// by. None for a custom exercise.
  static List<String> searchNamesOf(String id) =>
      _searchNamesById[id] ?? const [];

  static List<ExerciseDefinition> get definitions => [
    for (final category in exercisesByCategory.entries)
      for (final name in category.value)
        ExerciseDefinition(
          id: idsByName[name]!,
          name: name,
          category: category.key,
          aliases: aliasesByName[name] ?? const [],
          builtIn: true,
        ),
  ];

  /// The catalog, by category, in picker order.
  static const Map<String, List<LibraryExercise>> catalog = {
    'Chest': [
      LibraryExercise('Bench Press'),
      LibraryExercise('Incline Bench Press'),
      LibraryExercise('Decline Bench Press'),
      LibraryExercise('Dumbbell Press'),
      LibraryExercise('Incline Dumbbell Press'),
      LibraryExercise('Dumbbell Fly'),
      LibraryExercise('Cable Fly'),
      LibraryExercise('Machine Chest Press'),
      LibraryExercise('Machine Incline Chest Press'),
      LibraryExercise('Machine Chest Fly'),
      LibraryExercise.bodyweight('Push-ups'),
      LibraryExercise.bodyweight('Chest Dips'),
      LibraryExercise('Cable Crossover'),
      LibraryExercise('Low-to-High Cable Fly'),
      LibraryExercise('High-to-Low Cable Fly'),
      LibraryExercise('Standing Cable Chest Press'),
      LibraryExercise('Smith Machine Bench Press'),
      LibraryExercise('Smith Machine Incline Bench Press'),
    ],
    'Back': [
      LibraryExercise('Deadlift'),
      LibraryExercise('Barbell Row'),
      LibraryExercise('Dumbbell Row'),
      LibraryExercise('Lat Pulldown'),
      LibraryExercise.bodyweight('Pull-ups'),
      LibraryExercise.bodyweight('Chin-ups'),
      LibraryExercise('Seated Cable Row'),
      LibraryExercise('T-Bar Row'),
      LibraryExercise('Face Pull'),
      LibraryExercise('Single Arm Row'),
      LibraryExercise('Chest-Supported Machine Row'),
      LibraryExercise('Single Arm Cable Row'),
      LibraryExercise('Neutral Grip Lat Pulldown'),
      LibraryExercise('Straight Arm Cable Pulldown'),
    ],
    'Shoulders': [
      LibraryExercise('Overhead Press'),
      LibraryExercise('Dumbbell Shoulder Press'),
      LibraryExercise('Machine Shoulder Press'),
      LibraryExercise('Lateral Raise'),
      LibraryExercise('Front Raise'),
      LibraryExercise('Rear Delt Fly'),
      LibraryExercise('Arnold Press'),
      LibraryExercise('Shrugs'),
      LibraryExercise('Upright Row'),
      LibraryExercise('Cable Lateral Raise'),
      LibraryExercise('Reverse Fly'),
      LibraryExercise('Machine Lateral Raise'),
      LibraryExercise('Reverse Pec Deck'),
      LibraryExercise('Cable Rear Delt Fly'),
      LibraryExercise('Cable Front Raise'),
    ],
    'Arms': [
      LibraryExercise('Bicep Curl'),
      LibraryExercise('Hammer Curl'),
      LibraryExercise('Preacher Curl'),
      LibraryExercise('Concentration Curl'),
      LibraryExercise('Cable Curl'),
      LibraryExercise('Bayesian Curl'),
      LibraryExercise('Tricep Pushdown'),
      LibraryExercise('Skull Crusher'),
      LibraryExercise.bodyweight('Tricep Dips'),
      LibraryExercise('Overhead Tricep Extension'),
      LibraryExercise('Close Grip Bench Press'),
      LibraryExercise('Cable Hammer Curl'),
      LibraryExercise('Machine Preacher Curl'),
      LibraryExercise('Rope Tricep Pushdown'),
      LibraryExercise('Single Arm Cable Pushdown'),
      LibraryExercise('Overhead Cable Tricep Extension'),
    ],
    'Legs': [
      LibraryExercise('Squat'),
      LibraryExercise('Front Squat'),
      LibraryExercise('Leg Press'),
      LibraryExercise('Hack Squat'),
      LibraryExercise('Lunges'),
      LibraryExercise('Bulgarian Split Squat'),
      LibraryExercise('Leg Extension'),
      LibraryExercise('Leg Curl'),
      LibraryExercise('Romanian Deadlift'),
      LibraryExercise('Calf Raise'),
      LibraryExercise('Seated Calf Raise'),
      LibraryExercise('Hip Thrust'),
      LibraryExercise.bodyweight('Glute Bridge'),
      LibraryExercise('Seated Leg Curl'),
      LibraryExercise('Lying Leg Curl'),
      LibraryExercise('Single Leg Press'),
      LibraryExercise('Smith Machine Squat'),
      LibraryExercise('Hip Abduction Machine'),
      LibraryExercise('Hip Adduction Machine'),
      LibraryExercise('Hip Thrust Machine'),
      LibraryExercise('Cable Glute Kickback'),
      LibraryExercise('Cable Pull-Through'),
    ],
    'Core': [
      LibraryExercise.timed('Plank'),
      LibraryExercise.bodyweight('Crunches'),
      LibraryExercise.bodyweight('Russian Twist'),
      LibraryExercise.bodyweight('Leg Raise'),
      LibraryExercise.bodyweight('Hanging Leg Raise'),
      LibraryExercise('Cable Ab Crunch'),
      LibraryExercise('Machine Ab Crunch'),
      LibraryExercise('Cable Wood Chop'),
      LibraryExercise('Cable Pallof Press'),
      LibraryExercise.bodyweight('Bicycle Crunches'),
      LibraryExercise.bodyweight('Mountain Climbers'),
      LibraryExercise.bodyweight('Ab Wheel Rollout'),
      LibraryExercise.bodyweight('Dead Bug'),
      LibraryExercise.bodyweight('Bird Dog'),
      LibraryExercise.timed('Side Plank'),
    ],
  };

  /// Exercise names by category, in picker order.
  static final Map<String, List<String>> exercisesByCategory = Map.unmodifiable(
    {
      for (final MapEntry(key: category, value: exercises) in catalog.entries)
        category: List<String>.unmodifiable([
          for (final exercise in exercises) exercise.name,
        ]),
    },
  );

  static List<String> get allExercises {
    final all = <String>[];
    for (var exercises in exercisesByCategory.values) {
      all.addAll(exercises);
    }
    all.sort();
    return all;
  }

  static Map<String, List<String>> get categories => exercisesByCategory;

  static List<String> get categoryNames => exercisesByCategory.keys.toList();

  static final Map<String, (String, LibraryExercise)> _index = {
    for (final MapEntry(key: category, value: exercises) in catalog.entries)
      for (final exercise in exercises)
        _key(exercise.name): (category, exercise),
  };

  /// Exercise identity: trimmed, case-insensitive, repeated spaces ignored.
  static String _key(String name) =>
      name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  static final Map<String, ExerciseKind> _kindById = {
    for (final exercises in catalog.values)
      for (final exercise in exercises)
        idsByName[exercise.name]!: exercise.kind,
  };

  /// How the built-in label [name] is measured. Custom and unknown names are
  /// weighted. Prefer `ExerciseCatalog.kindOf`, which follows an occurrence's
  /// stable ID, so a renamed or merged hold keeps storing seconds.
  static ExerciseKind kindOf(String name) =>
      _index[_key(name)]?.$2.kind ?? ExerciseKind.weighted;

  /// How the built-in exercise with permanent [id] is measured. Custom IDs
  /// are weighted.
  static ExerciseKind kindOfId(String id) =>
      _kindById[id] ?? ExerciseKind.weighted;

  /// Whether the built-in label [name] is a hold whose sets store seconds.
  static bool isTimed(String name) => kindOf(name) == ExerciseKind.timed;

  /// The catalog category of [name], or null for a custom exercise.
  static String? categoryOf(String name) => _index[_key(name)]?.$1;
}
