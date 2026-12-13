import '../models/exercise_template.dart';
import '../models/set_template.dart';
import '../models/training_block.dart';

enum WorkoutPresetGoal { hypertrophy, strength, hybrid }

class WorkoutPreset {
  final String id;
  final int version;
  final String name;
  final String installName;
  final WorkoutPresetGoal goal;
  final String splitStyle;
  final String bestFit;
  final String duration;
  final String summary;
  final String schedule;
  final List<int?> scheduleSlots;
  final List<WorkoutPresetPlan> plans;

  /// Intended length of the Block 1 the preset installs.
  final int blockWeeks;

  const WorkoutPreset({
    required this.id,
    required this.version,
    required this.name,
    required this.installName,
    required this.goal,
    required this.splitStyle,
    required this.bestFit,
    required this.duration,
    required this.summary,
    required this.schedule,
    required this.scheduleSlots,
    required this.plans,
    this.blockWeeks = kDefaultBlockWeeks,
  });

  int get days => plans.length;
}

class WorkoutPresetPlan {
  final String name;
  final int colorSlot;
  final List<WorkoutPresetExercise> exercises;

  const WorkoutPresetPlan({
    required this.name,
    required this.colorSlot,
    required this.exercises,
  });
}

class WorkoutPresetExercise {
  final String name;
  final String prescription;
  final List<int> seedReps;
  final String rir;
  final String rest;

  /// A program-specific cue, such as a superset pairing or an equipment
  /// variant. It takes precedence over the generic notes below.
  final String? cue;

  const WorkoutPresetExercise({
    required this.name,
    required this.prescription,
    required this.seedReps,
    required this.rir,
    required this.rest,
    this.cue,
  });

  String? get note {
    if (cue != null) return cue;
    if (seedReps.length == 3 &&
        seedReps[0] == 1 &&
        seedReps[1] == 3 &&
        seedReps[2] == 5) {
      return 'Heavy practice single—not a max. Reduce the load for 3 reps, '
          'then reduce it again for 5.';
    }
    if (name == 'Pull-ups' || name == 'Chin-ups' || name == 'Push-ups') {
      return 'Enter only added load; bodyweight is not included.';
    }
    return null;
  }

  List<String> get substitutions =>
      workoutPresetSubstitutions[name] ?? const <String>[];

  /// The plan exercise this installs as. The program's prescription, rep
  /// ranges (set by set, so `1 x 1 + 1 x 3 + 1 x 5` keeps its mix), effort,
  /// rest and cue all travel with it, so the editor and the workout can show
  /// them; [seedReps] stay the starting reps.
  ExerciseTemplate toTemplate({String? supersetGroup}) {
    final ranges = prescriptionRanges(prescription);
    return ExerciseTemplate(
      name: name,
      sets: seedReps.length,
      note: note,
      prescription: prescription,
      effort: rir.isEmpty ? null : 'RIR $rir',
      rest: rest.isEmpty ? null : rest,
      supersetGroup: supersetGroup,
      setTargets: [
        for (final (i, reps) in seedReps.indexed)
          SetTemplate(
            reps: reps,
            weight: 0,
            repsMin: i < ranges.length ? ranges[i].$1 : null,
            repsMax: i < ranges.length ? ranges[i].$2 : null,
          ),
      ],
    );
  }

  /// The exercise this one is paired with, from its cue
  /// (`Superset with Tricep Pushdown.`).
  String? get supersetPartner {
    final match = RegExp(r'Superset with ([^.]+)\.').firstMatch(cue ?? '');
    return match?.group(1)?.trim();
  }
}

/// Each set's rep range in a written prescription, in order: `3 x 8-12` is
/// three sets of (8, 12); `1 x 1 + 1 x 3` is (1, 1) then (3, 3). Unreadable
/// parts give nothing.
List<(int, int)> prescriptionRanges(String prescription) {
  final ranges = <(int, int)>[];
  for (final part in prescription.split('+')) {
    final match = RegExp(
      r'^\s*(\d+)\s*[x×]\s*(\d+)(?:\s*[-–]\s*(\d+))?',
    ).firstMatch(part);
    if (match == null) continue;
    final count = int.parse(match.group(1)!);
    final low = int.parse(match.group(2)!);
    final high = int.tryParse(match.group(3) ?? '') ?? low;
    for (var i = 0; i < count; i++) {
      ranges.add((low, high));
    }
  }
  return ranges;
}

/// [plan]'s exercises as plan templates, with each superset the program
/// names paired under one group letter.
List<ExerciseTemplate> presetTemplates(WorkoutPresetPlan plan) {
  final groups = <int, String>{};
  var letter = 0;
  for (final (i, exercise) in plan.exercises.indexed) {
    final partner = exercise.supersetPartner;
    if (partner == null) continue;
    final j = plan.exercises.indexWhere((e) => e.name == partner);
    if (j < 0) continue;
    final group =
        groups[i] ??
        groups[j] ??
        String.fromCharCode('A'.codeUnitAt(0) + letter++);
    groups[i] = group;
    groups[j] = group;
  }
  return [
    for (final (i, exercise) in plan.exercises.indexed)
      exercise.toTemplate(supersetGroup: groups[i]),
  ];
}

const Map<String, List<String>> workoutPresetSubstitutions = {
  'Bench Press': ['Dumbbell Press', 'Incline Bench Press', 'Push-ups'],
  'Overhead Press': ['Dumbbell Shoulder Press', 'Arnold Press'],
  'Pull-ups': ['Chin-ups', 'Lat Pulldown'],
  'Barbell Row': ['Seated Cable Row', 'T-Bar Row', 'Dumbbell Row'],
  'Squat': ['Front Squat', 'Hack Squat', 'Leg Press'],
  'Romanian Deadlift': ['Deadlift', 'Hip Thrust', 'Glute Bridge'],
  'Bulgarian Split Squat': ['Lunges', 'Leg Press'],
  'Leg Curl': ['Romanian Deadlift'],
  'Cable Fly': ['Dumbbell Fly', 'Cable Crossover'],
  'Rear Delt Fly': ['Reverse Fly', 'Face Pull'],
  'Bicep Curl': ['Cable Curl', 'Hammer Curl', 'Preacher Curl'],
  'Tricep Pushdown': ['Overhead Tricep Extension', 'Skull Crusher'],
};

const List<String> workoutPresetGuidance = [
  'Warm up before heavy compound lifts',
  'Add reps first, then increase load',
  'Leave 1–2 reps in reserve on most sets',
  'Stop sets before form breaks down',
  'Stick with a split for 6–8 weeks',
];

const List<WorkoutPreset> workoutPresets = [
  WorkoutPreset(
    id: "HYP-FB-3",
    version: 1,
    name: "Full-body hypertrophy",
    installName: "Full body hypertrophy",
    goal: WorkoutPresetGoal.hypertrophy,
    splitStyle: "Full body",
    bestFit: "New or busy lifters",
    duration: "55–75 min",
    summary:
        "Three balanced sessions for building muscle without living in the gym.",
    schedule:
        "Monday A, Wednesday B, Friday C, or any three nonconsecutive days.",
    scheduleSlots: [0, null, 1, null, 2, null, null],
    plans: [
      WorkoutPresetPlan(
        name: "Full body A",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Full body B",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Rear Delt Fly",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Full body C",
        colorSlot: 9,
        exercises: [
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYP-UL-4",
    version: 1,
    name: "Upper/lower hypertrophy",
    installName: "Upper/lower hypertrophy",
    goal: WorkoutPresetGoal.hypertrophy,
    splitStyle: "Upper/lower",
    bestFit: "Most lifters",
    duration: "60–80 min",
    summary:
        "Four focused sessions that distribute weekly muscle-building volume.",
    schedule:
        "Monday upper A, Tuesday lower A, Thursday upper B, Friday lower B.",
    scheduleSlots: [0, 1, null, 2, 3, null, null],
    plans: [
      WorkoutPresetPlan(
        name: "Upper A",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower A",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "2 x 8-15",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Upper B",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Shoulder Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Fly",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Rear Delt Fly",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower B",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Raise",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYP-PPL-6",
    version: 1,
    name: "Push/pull/legs hypertrophy",
    installName: "PPL hypertrophy",
    goal: WorkoutPresetGoal.hypertrophy,
    splitStyle: "Push/pull/legs",
    bestFit: "Shorter, frequent sessions",
    duration: "50–70 min",
    summary:
        "Higher-frequency push, pull, and leg sessions on an eight-day rhythm.",
    schedule:
        "push A, pull A, legs A, rest, push B, pull B, legs B, rest. This is an eight-day rotation rather than a rigid calendar week. Users who need a seven-day calendar can train Monday through Saturday and rest Sunday.",
    scheduleSlots: [0, 1, 2, null, 3, 4, 5, null],
    plans: [
      WorkoutPresetPlan(
        name: "Push A",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Shoulder Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Fly",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Pull A",
        colorSlot: 6,
        exercises: [
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Rear Delt Fly",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs A",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "4 x 10-15",
            seedReps: [12, 12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "2 x 8-15",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Push B",
        colorSlot: 1,
        exercises: [
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Chest Dips",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Pull B",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "T-Bar Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Single Arm Row",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Face Pull",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Preacher Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Curl",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs B",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Extension",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "4 x 12-20",
            seedReps: [15, 15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYP-ARNOLD-6",
    version: 1,
    name: "Arnold-style hypertrophy",
    installName: "Arnold hypertrophy",
    goal: WorkoutPresetGoal.hypertrophy,
    splitStyle: "Arnold split",
    bestFit: "Experienced lifters after bigger arms and shoulders",
    duration: "55–75 min",
    summary: "Chest and back pairings with dedicated shoulder and arm work.",
    schedule:
        "chest/back A, shoulders/arms A, legs A, rest, chest/back B, shoulders/arms B, legs B, rest. Pairing opposing muscles can keep the session moving, but users should still take the listed rest before repeating work for the same muscle.",
    scheduleSlots: [0, 1, 2, null, 3, 4, 5, null],
    plans: [
      WorkoutPresetPlan(
        name: "Chest and back A",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Fly",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Shoulders and arms A",
        colorSlot: 9,
        exercises: [
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Rear Delt Fly",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Skull Crusher",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs A",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "4 x 10-15",
            seedReps: [12, 12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "2 x 8-15",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Chest and back B",
        colorSlot: 6,
        exercises: [
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Bench Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Single Arm Row",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Crossover",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Shoulders and arms B",
        colorSlot: 8,
        exercises: [
          WorkoutPresetExercise(
            name: "Arnold Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Face Pull",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Preacher Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Curl",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 12-20",
            seedReps: [15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs B",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Extension",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "4 x 12-20",
            seedReps: [15, 15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "STR-FB-3",
    version: 1,
    name: "Full-body strength",
    installName: "Full body strength",
    goal: WorkoutPresetGoal.strength,
    splitStyle: "Full body",
    bestFit: "New strength trainees",
    duration: "60–80 min",
    summary: "Three nonconsecutive sessions for broad strength practice.",
    schedule:
        "Monday A, Wednesday B, Friday C, or any three nonconsecutive days.",
    scheduleSlots: [0, null, 1, null, 2, null, null],
    plans: [
      WorkoutPresetPlan(
        name: "Strength A",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "2 x 5",
            seedReps: [5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Strength B",
        colorSlot: 6,
        exercises: [
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "2 x 3",
            seedReps: [3, 3],
            rir: "2-3",
            rest: "4-5 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Face Pull",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Strength C",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Close Grip Bench Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "2 x 5-8",
            seedReps: [6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "STR-UL-4",
    version: 1,
    name: "Upper/lower strength",
    installName: "Upper/lower strength",
    goal: WorkoutPresetGoal.strength,
    splitStyle: "Upper/lower",
    bestFit: "Intermediate lifters building strength",
    duration: "65–85 min",
    summary: "Four sessions balancing heavy lift practice and recovery.",
    schedule:
        "Monday upper A, Tuesday lower A, Thursday upper B, Friday lower B.",
    scheduleSlots: [0, 1, null, 2, 3, null, null],
    plans: [
      WorkoutPresetPlan(
        name: "Upper strength A",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower strength A",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "2 x 6-8",
            seedReps: [6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Upper strength B",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Close Grip Bench Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "T-Bar Row",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Chin-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower strength B",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "4-5 min",
          ),
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "STR-SBD-5",
    version: 1,
    name: "Squat, bench, and deadlift practice",
    installName: "SBD lift practice",
    goal: WorkoutPresetGoal.strength,
    splitStyle: "Lift-practice split",
    bestFit: "Experienced lifters focused on squat, bench and deadlift",
    duration: "50–75 min",
    summary:
        "Five days centered on frequent squat, bench, and deadlift practice.",
    schedule:
        "Monday squat, Tuesday bench, Wednesday rest, Thursday deadlift, Friday bench/upper, Saturday squat/lower, Sunday rest. This plan suits users who already tolerate five training days.",
    scheduleSlots: [0, 1, null, 2, 3, 4, null],
    plans: [
      WorkoutPresetPlan(
        name: "Squat strength",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Bench strength",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Close Grip Bench Press",
            prescription: "2 x 5-8",
            seedReps: [6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Face Pull",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Deadlift strength",
        colorSlot: 6,
        exercises: [
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "4-5 min",
          ),
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Bench and upper practice",
        colorSlot: 1,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Shoulder Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Squat and lower practice",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "2 x 6-8",
            seedReps: [6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYB-UL-4",
    version: 1,
    name: "Powerbuilding upper/lower",
    installName: "Powerbuilding UL",
    goal: WorkoutPresetGoal.hybrid,
    splitStyle: "Powerbuilding upper/lower",
    bestFit: "Lifters who want both strength and size",
    duration: "65–85 min",
    summary: "Heavy upper and lower work followed by muscle-building sessions.",
    schedule:
        "Monday upper strength, Tuesday lower strength, Thursday upper hypertrophy, Friday lower hypertrophy.",
    scheduleSlots: [0, 1, null, 2, 3, null, null],
    plans: [
      WorkoutPresetPlan(
        name: "Upper strength",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "2 x 8-12",
            seedReps: [10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower strength",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "3 x 3",
            seedReps: [3, 3, 3],
            rir: "2-3",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "2 x 3",
            seedReps: [3, 3],
            rir: "2-3",
            rest: "4-5 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "2 x 8-15",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Upper hypertrophy",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower hypertrophy",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Raise",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYB-PPLUL-5",
    version: 1,
    name: "Push/pull/legs + upper/lower",
    installName: "Powerbuilding PPLUL",
    goal: WorkoutPresetGoal.hybrid,
    splitStyle: "PPL + upper/lower",
    bestFit: "Experienced lifters training five days",
    duration: "60–80 min",
    summary: "Three strength-led days followed by upper and lower hypertrophy.",
    schedule:
        "Monday push, Tuesday pull, Wednesday legs, Thursday rest, Friday upper, Saturday lower, Sunday rest. The first three days emphasize strength; the last two distribute hypertrophy work.",
    scheduleSlots: [0, 1, 2, null, 3, 4, null],
    plans: [
      WorkoutPresetPlan(
        name: "Push strength",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Pull strength",
        colorSlot: 6,
        exercises: [
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "4-5 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Face Pull",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs strength",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Upper hypertrophy",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Incline Bench Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Shoulder Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Fly",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Lower hypertrophy",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "4 x 12-20",
            seedReps: [15, 15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Ab Wheel Rollout",
            prescription: "2 x 8-15",
            seedReps: [10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYB-PPL-6",
    version: 1,
    name: "Heavy/light push/pull/legs",
    installName: "Heavy/light PPL",
    goal: WorkoutPresetGoal.hybrid,
    splitStyle: "Heavy/light PPL",
    bestFit: "Experienced lifters who train often",
    duration: "55–75 min",
    summary:
        "Alternating strength and hypertrophy work across an eight-day rhythm.",
    schedule:
        "push strength, pull strength, legs strength, rest, push hypertrophy, pull hypertrophy, legs hypertrophy, rest. This eight-day rotation controls fatigue better than forcing six consecutive sessions.",
    scheduleSlots: [0, 1, 2, null, 3, 4, 5, null],
    plans: [
      WorkoutPresetPlan(
        name: "Push strength",
        colorSlot: 0,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Press",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 6-10",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Pull strength",
        colorSlot: 6,
        exercises: [
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "4-5 min",
          ),
          WorkoutPresetExercise(
            name: "Barbell Row",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "3 x 5-8",
            seedReps: [6, 6, 6],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Face Pull",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Bicep Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs strength",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "1 x 1 + 1 x 3 + 1 x 5",
            seedReps: [1, 3, 5],
            rir: "3 / 2-3 / 2",
            rest: "3-5 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 5",
            seedReps: [5, 5, 5],
            rir: "2-3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Push hypertrophy",
        colorSlot: 1,
        exercises: [
          WorkoutPresetExercise(
            name: "Incline Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Shoulder Press",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Fly",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Pull hypertrophy",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Single Arm Row",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Rear Delt Fly",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Preacher Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "2 x 10-15",
            seedReps: [12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Legs hypertrophy",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Front Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Bulgarian Split Squat",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Extension",
            prescription: "3 x 12-20",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-15",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Calf Raise",
            prescription: "4 x 12-20",
            seedReps: [15, 15, 15, 15],
            rir: "1-2",
            rest: "1-2 min",
          ),
        ],
      ),
    ],
  ),
  WorkoutPreset(
    id: "HYB-FB-5-AALISH",
    version: 1,
    name: "Aalish's Full body",
    installName: "Aalish's Full body",
    goal: WorkoutPresetGoal.hybrid,
    splitStyle: "Full body",
    bestFit: "Intermediate lifters training five days",
    duration: "70–85 min",
    summary:
        "Squat and bench twice a week, one heavy and one volume day each, with deadlift and RDL once and every muscle trained two to four times.",
    schedule:
        "Sunday, Monday, Tuesday, Thursday and Friday. Rest Wednesday and Saturday. Heavy squat and deadlift sit two days apart, and the two bench days three days apart.",
    scheduleSlots: [1, 2, null, 3, 4, null, 0],
    plans: [
      WorkoutPresetPlan(
        name: "Heavy squat + upper",
        colorSlot: 1,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "1 x 1 + 4 x 4",
            seedReps: [1, 4, 4, 4, 4],
            rir: "2 / 2-3",
            rest: "3-5 min",
            cue:
                "Top set at RPE 8, not a max. Reduce the load for the back-off sets.",
          ),
          WorkoutPresetExercise(
            name: "Machine Incline Chest Press",
            prescription: "3 x 8-10",
            seedReps: [9, 9, 9],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "T-Bar Row",
            prescription: "4 x 8",
            seedReps: [8, 8, 8, 8],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Curl",
            prescription: "3 x 10-12",
            seedReps: [11, 11, 11],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 12-15",
            seedReps: [13, 13, 13],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Hanging Leg Raise",
            prescription: "3 x 10",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Heavy bench + back",
        colorSlot: 3,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "1 x 1 + 4 x 4",
            seedReps: [1, 4, 4, 4, 4],
            rir: "2 / 2-3",
            rest: "3-5 min",
            cue:
                "Top set at RPE 8, not a max. Reduce the load for the back-off sets.",
          ),
          WorkoutPresetExercise(
            name: "Incline Bench Press",
            prescription: "3 x 6-8",
            seedReps: [7, 7, 7],
            rir: "2",
            rest: "2-3 min",
            cue: "Smith machine or barbell.",
          ),
          WorkoutPresetExercise(
            name: "Lat Pulldown",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Seated Cable Row",
            prescription: "3 x 10",
            seedReps: [10, 10, 10],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Rear Delt Fly",
            prescription: "3 x 12-15",
            seedReps: [13, 13, 13],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Bayesian Curl",
            prescription: "3 x 10-12",
            seedReps: [11, 11, 11],
            rir: "1-2",
            rest: "1 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Deadlift + overhead",
        colorSlot: 7,
        exercises: [
          WorkoutPresetExercise(
            name: "Deadlift",
            prescription: "1 x 3 + 2 x 5",
            seedReps: [3, 5, 5],
            rir: "2 / 2-3",
            rest: "3-5 min",
            cue:
                "Top set at RPE 8, not a max. Reduce the load for the back-off sets.",
          ),
          WorkoutPresetExercise(
            name: "Pull-ups",
            prescription: "4 x 6-8",
            seedReps: [7, 7, 7, 7],
            rir: "1-2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Shoulder Press",
            prescription: "3 x 8-10",
            seedReps: [9, 9, 9],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Press",
            prescription: "3 x 10-12",
            seedReps: [11, 11, 11],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Overhead Tricep Extension",
            prescription: "3 x 10-12",
            seedReps: [11, 11, 11],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Preacher Curl",
            prescription: "3 x 8-10",
            seedReps: [9, 9, 9],
            rir: "1-2",
            rest: "1 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Bench volume + pump",
        colorSlot: 8,
        exercises: [
          WorkoutPresetExercise(
            name: "Bench Press",
            prescription: "4 x 8",
            seedReps: [8, 8, 8, 8],
            rir: "2-3",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Dumbbell Row",
            prescription: "3 x 10-12",
            seedReps: [11, 11, 11],
            rir: "2",
            rest: "2 min",
            cue: "Chest-supported on an incline bench.",
          ),
          WorkoutPresetExercise(
            name: "Hip Thrust",
            prescription: "3 x 8-10",
            seedReps: [9, 9, 9],
            rir: "2",
            rest: "2 min",
          ),
          WorkoutPresetExercise(
            name: "Machine Chest Fly",
            prescription: "3 x 12-15",
            seedReps: [13, 13, 13],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Lateral Raise",
            prescription: "3 x 15-20",
            seedReps: [17, 17, 17],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Hammer Curl",
            prescription: "3 x 12",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "None, superset",
            cue: "Superset with Tricep Pushdown.",
          ),
          WorkoutPresetExercise(
            name: "Tricep Pushdown",
            prescription: "3 x 12",
            seedReps: [12, 12, 12],
            rir: "1-2",
            rest: "1 min",
          ),
        ],
      ),
      WorkoutPresetPlan(
        name: "Squat volume + RDL",
        colorSlot: 4,
        exercises: [
          WorkoutPresetExercise(
            name: "Squat",
            prescription: "4 x 6",
            seedReps: [6, 6, 6, 6],
            rir: "3",
            rest: "3 min",
          ),
          WorkoutPresetExercise(
            name: "Romanian Deadlift",
            prescription: "3 x 8",
            seedReps: [8, 8, 8],
            rir: "2",
            rest: "2-3 min",
          ),
          WorkoutPresetExercise(
            name: "Leg Extension",
            prescription: "3 x 12-15",
            seedReps: [13, 13, 13],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Tricep Dips",
            prescription: "3 x 8-12",
            seedReps: [10, 10, 10],
            rir: "1-2",
            rest: "1-2 min",
          ),
          WorkoutPresetExercise(
            name: "Cable Lateral Raise",
            prescription: "3 x 15",
            seedReps: [15, 15, 15],
            rir: "1-2",
            rest: "1 min",
          ),
          WorkoutPresetExercise(
            name: "Calf Raise",
            prescription: "4 x 12-15",
            seedReps: [13, 13, 13, 13],
            rir: "1-2",
            rest: "1 min",
          ),
        ],
      ),
    ],
  ),
];
