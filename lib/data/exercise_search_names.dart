/// Everyday names a bundled exercise is found by, by its library name.
///
/// For search and suggestions only. They never say which exercise a name
/// *is*: `ExerciseLibrary.aliasesByName` does that, so a workout logged as
/// `Military Press` before exercises had IDs stays its own movement. One name
/// may point to several exercises here (`Hamstring Curl`), which an alias
/// can't.
///
/// Spelling needs no entry: spaces, hyphens, plurals, word order and the
/// short words in `ExerciseSearch` are ignored already.
const Map<String, List<String>> exerciseSearchNames = {
  // Chest
  'Bench Press': ['Flat Bench Press', 'Barbell Bench Press'],
  'Incline Bench Press': ['Incline Barbell Bench Press'],
  'Decline Bench Press': ['Decline Barbell Bench Press'],
  'Dumbbell Press': ['Flat Dumbbell Press'],
  'Dumbbell Fly': ['Dumbbell Chest Fly', 'Pec Fly'],
  'Cable Fly': ['Cable Chest Fly', 'Cable Pec Fly'],
  'Machine Chest Press': ['Seated Chest Press'],
  'Machine Chest Fly': ['Butterfly', 'Machine Pec Fly'],
  'Push-ups': ['Press-ups'],
  'Chest Dips': ['Parallel Bar Dips'],
  // Back
  'Deadlift': ['Conventional Deadlift', 'Barbell Deadlift'],
  'Barbell Row': ['Bent Over Row'],
  'Lat Pulldown': ['Wide Grip Pulldown', 'Cable Pulldown'],
  'Seated Cable Row': ['Low Row'],
  'T-Bar Row': ['Landmine Row'],
  'Single Arm Row': ['Single Arm Dumbbell Row'],
  'Straight Arm Cable Pulldown': ['Stiff Arm Pulldown'],
  // Shoulders
  'Overhead Press': [
    'OHP',
    'Military Press',
    'Shoulder Press',
    'Strict Press',
    'Barbell Shoulder Press',
  ],
  'Lateral Raise': ['Side Raise', 'Dumbbell Lateral Raise'],
  'Front Raise': ['Dumbbell Front Raise'],
  'Rear Delt Fly': ['Rear Delt Raise', 'Rear Lateral Raise'],
  'Shrugs': ['Barbell Shrug', 'Dumbbell Shrug', 'Trap Shrug'],
  'Reverse Fly': ['Bent Over Fly'],
  // Arms
  'Bicep Curl': ['Barbell Curl', 'Dumbbell Curl', 'Arm Curl', 'EZ Bar Curl'],
  'Preacher Curl': ['Scott Curl'],
  'Tricep Pushdown': ['Tricep Pressdown', 'Cable Tricep Extension'],
  'Skull Crusher': ['Lying Tricep Extension', 'French Press'],
  'Tricep Dips': ['Bench Dips'],
  'Overhead Tricep Extension': ['Dumbbell Tricep Extension'],
  'Close Grip Bench Press': ['CGBP'],
  // Legs
  'Squat': ['Back Squat', 'Barbell Squat'],
  'Leg Press': ['Sled Press'],
  'Lunges': ['Walking Lunge', 'Dumbbell Lunge'],
  'Bulgarian Split Squat': ['Rear Foot Elevated Split Squat'],
  'Leg Extension': ['Quad Extension', 'Knee Extension'],
  'Leg Curl': ['Hamstring Curl'],
  'Seated Leg Curl': ['Seated Hamstring Curl'],
  'Lying Leg Curl': ['Lying Hamstring Curl'],
  'Romanian Deadlift': ['Stiff Leg Deadlift'],
  'Calf Raise': ['Standing Calf Raise', 'Heel Raise'],
  'Hip Thrust': ['Barbell Hip Thrust'],
  'Glute Bridge': ['Hip Bridge'],
  'Hip Abduction Machine': ['Outer Thigh Machine'],
  'Hip Adduction Machine': ['Inner Thigh Machine'],
  // Core
  'Plank': ['Front Plank'],
  'Leg Raise': ['Lying Leg Raise'],
  'Hanging Leg Raise': ['Hanging Knee Raise'],
  'Cable Ab Crunch': ['Kneeling Cable Crunch'],
  'Ab Wheel Rollout': ['Ab Roller'],
};
