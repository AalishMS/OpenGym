/// What the user told the Coach about themselves, so every answer fits them.
/// Kept on this device only (see `CoachProfileStore`): never synced, and not
/// in a backup.
class CoachProfile {
  static const int maxTextLength = 200;
  static const int maxNotes = 20;
  static const int maxNoteLength = 160;

  static const List<String> goals = [
    'Build muscle',
    'Get stronger',
    'Lose fat',
    'Stay fit',
  ];
  static const List<String> levels = [
    'New to lifting',
    'A year or two',
    'Years',
  ];
  static const List<String> equipmentChoices = [
    'Full gym',
    'Home gym',
    'Dumbbells only',
    'Bodyweight only',
  ];

  final String? goal;
  final String? level;

  /// Days a week the user can train.
  final int? days;

  /// Minutes a workout can take.
  final int? minutes;
  final String? equipment;

  /// Injuries and movements to work around, in the user's words.
  final String? limits;

  /// Facts the Coach picked up in a chat, newest last. The user can delete
  /// any of them.
  final List<String> notes;

  const CoachProfile({
    this.goal,
    this.level,
    this.days,
    this.minutes,
    this.equipment,
    this.limits,
    this.notes = const [],
  });

  static const CoachProfile empty = CoachProfile();

  /// Nothing the Coach could use yet.
  bool get isBlank =>
      goal == null &&
      level == null &&
      days == null &&
      minutes == null &&
      equipment == null &&
      limits == null &&
      notes.isEmpty;

  CoachProfile copyWith({
    Object? goal = _keep,
    Object? level = _keep,
    Object? days = _keep,
    Object? minutes = _keep,
    Object? equipment = _keep,
    Object? limits = _keep,
    List<String>? notes,
  }) => CoachProfile(
    goal: identical(goal, _keep) ? this.goal : goal as String?,
    level: identical(level, _keep) ? this.level : level as String?,
    days: identical(days, _keep) ? this.days : days as int?,
    minutes: identical(minutes, _keep) ? this.minutes : minutes as int?,
    equipment:
        identical(equipment, _keep) ? this.equipment : equipment as String?,
    limits: identical(limits, _keep) ? this.limits : limits as String?,
    notes: notes ?? this.notes,
  );

  /// With [facts] added, skipping what is already there. The oldest go once
  /// there are more than [maxNotes].
  CoachProfile remembering(Iterable<String> facts) {
    final kept = [...notes];
    final known = {for (final note in notes) note.toLowerCase()};
    for (final fact in facts) {
      final text = clean(fact, maxNoteLength);
      if (text != null && known.add(text.toLowerCase())) kept.add(text);
    }
    return copyWith(
      notes:
          kept.length > maxNotes ? kept.sublist(kept.length - maxNotes) : kept,
    );
  }

  CoachProfile forgetting(Iterable<String> facts) {
    final gone = facts.toSet();
    return copyWith(
      notes: [
        for (final note in notes)
          if (!gone.contains(note)) note,
      ],
    );
  }

  /// Trimmed, on one line, at most [length] characters; blank is null.
  static String? clean(String? text, int length) {
    final line = text?.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (line == null || line.isEmpty) return null;
    return line.length > length ? line.substring(0, length).trimRight() : line;
  }

  /// What the model reads. Only what the user filled in.
  Map<String, dynamic> toContext() => {
    if (goal != null) 'goal': goal,
    if (level != null) 'experience': level,
    if (days != null) 'daysPerWeek': days,
    if (minutes != null) 'minutesPerWorkout': minutes,
    if (equipment != null) 'equipment': equipment,
    if (limits != null) 'injuriesAndLimits': limits,
    if (notes.isNotEmpty) 'remembered': notes,
  };

  Map<String, dynamic> toJson() => {
    'goal': goal,
    'level': level,
    'days': days,
    'minutes': minutes,
    'equipment': equipment,
    'limits': limits,
    'notes': notes,
  };

  /// Lenient: a field of the wrong type is dropped, never thrown on.
  factory CoachProfile.fromJson(Map<String, dynamic> json) {
    T? read<T>(String key) => json[key] is T ? json[key] as T : null;
    return CoachProfile(
      goal: read('goal'),
      level: read('level'),
      days: read('days'),
      minutes: read('minutes'),
      equipment: read('equipment'),
      limits: read('limits'),
      notes: [
        for (final note in read<List<dynamic>>('notes') ?? const [])
          if (note is String) note,
      ],
    );
  }
}

const Object _keep = Object();
