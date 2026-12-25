import 'package:uuid/uuid.dart';

import '../models/completion_transition.dart';
import '../models/exercise_definition.dart';
import '../models/split.dart';
import '../models/training_block.dart';
import '../models/training_week.dart';
import '../models/workout_plan.dart';
import '../models/workout_progress.dart';
import '../models/workout_session.dart';
import '../utils/training_block_identity.dart';
import 'sync_service.dart';
import 'training_row_rules.dart';
import 'training_week_choices.dart';
import 'workout_today.dart';

/// A validated value used by normalization, backup and replacement recovery.
/// It has no storage, cache, or notification responsibilities.
class TrainingBlockGraph {
  final List<ExerciseDefinition> exerciseDefinitions;
  final String? ownerId;
  final String? activeSplitId;
  final List<Split> splits;
  final List<WorkoutPlan> plans;
  final List<WorkoutSession> sessions;
  final List<TrainingBlock> blocks;
  final List<TrainingWeek> weeks;
  final List<WorkoutProgress> progress;
  static const _uuid = Uuid();

  const TrainingBlockGraph({
    required this.ownerId,
    this.exerciseDefinitions = const [],
    this.activeSplitId,
    required this.splits,
    required this.plans,
    required this.sessions,
    this.blocks = const [],
    this.weeks = const [],
    this.progress = const [],
  });

  TrainingBlockGraph copyWith({
    Object? ownerId = _unset,
    List<ExerciseDefinition>? exerciseDefinitions,
    String? activeSplitId,
    List<Split>? splits,
    List<WorkoutPlan>? plans,
    List<WorkoutSession>? sessions,
    List<TrainingBlock>? blocks,
    List<TrainingWeek>? weeks,
    List<WorkoutProgress>? progress,
  }) => TrainingBlockGraph(
    ownerId: identical(ownerId, _unset) ? this.ownerId : ownerId as String?,
    exerciseDefinitions: exerciseDefinitions ?? this.exerciseDefinitions,
    activeSplitId: activeSplitId ?? this.activeSplitId,
    splits: splits ?? this.splits,
    plans: plans ?? this.plans,
    sessions: sessions ?? this.sessions,
    blocks: blocks ?? this.blocks,
    weeks: weeks ?? this.weeks,
    progress: progress ?? this.progress,
  );

  /// New explicit structure uses random IDs; legacy normalization alone owns
  /// deterministic block/week identities. A new `Block 1` is [weekCount]
  /// weeks long, [kDefaultBlockWeeks] unless the caller knows better.
  TrainingBlockGraph ensureNewStructure(
    String splitId, {
    int weekCount = kDefaultBlockWeeks,
  }) {
    if (blocks.any((b) => b.splitId == splitId && b.deletedAt == null)) {
      return this;
    }
    final now = SyncClock.now();
    final block = TrainingBlock(
      id: _uuid.v4(),
      splitId: splitId,
      name: 'Block 1',
      plannedWeekCount: weekCount,
      plannedWeekCountUpdatedAt: SyncService.instance.durationClockFor(
        ownerId,
        now,
      ),
      position: 0,
      createdAt: now,
      updatedAt: now,
      userId: ownerId,
      dirty: true,
    );
    return copyWith(
      blocks: [...blocks, block],
      weeks: [
        ...weeks,
        TrainingWeek(
          id: _uuid.v4(),
          splitId: splitId,
          blockId: block.id,
          number: 1,
          createdAt: now,
          updatedAt: now,
          userId: ownerId,
          dirty: true,
        ),
      ],
    );
  }

  /// Whether [splitId] is still as its workspace bootstrap left it: no plan,
  /// session or progress (tombstones included), and one block whose length
  /// nobody has chosen (no duration clock) and whose edit stamp is the
  /// neutral bootstrap one. The legacy bootstrap of an empty split derives a
  /// one-week Block 1; the split's first plan raises it to
  /// [kDefaultBlockWeeks] with [withInitialBlockLength].
  bool hasUntouchedBootstrapBlock(String splitId) {
    if (plans.any((p) => p.splitId == splitId) ||
        sessions.any((s) => s.splitId == splitId) ||
        progress.any((p) => p.splitId == splitId)) {
      return false;
    }
    final own = blocks.where((b) => b.splitId == splitId).toList();
    return own.length == 1 &&
        own.single.deletedAt == null &&
        own.single.plannedWeekCountUpdatedAt == null &&
        isNeutralBootstrapStamp(own.single.updatedAt);
  }

  /// Local bootstrap has no edit stamp; SQL represents the same absence as
  /// epoch. Genuine structural changes receive a current mutation timestamp.
  static bool isNeutralBootstrapStamp(DateTime? stamp) =>
      stamp == null || stamp.microsecondsSinceEpoch == 0;

  /// Raises the intended length of [splitId]'s only live block to
  /// [weekCount], as a length changed on this device: a fresh duration clock
  /// and edit stamp, so sync sends it. Grow-only, like every block length: a
  /// block already at least that long is left as it is.
  TrainingBlockGraph withInitialBlockLength(String splitId, int weekCount) {
    final block = blocks.singleWhere(
      (b) => b.splitId == splitId && b.deletedAt == null,
    );
    if ((block.plannedWeekCount ?? 1) >= weekCount) return this;
    final raisedAt = SyncClock.now();
    return copyWith(
      blocks: [
        for (final b in blocks)
          if (b.id == block.id)
            b.copyWith(
              plannedWeekCount: weekCount,
              plannedWeekCountUpdatedAt: SyncService.instance.durationClockFor(
                ownerId,
                raisedAt,
              ),
              updatedAt: raisedAt,
              dirty: true,
            )
          else
            b,
      ],
    );
  }

  /// Initializes a new plan at its chosen slot, replacing the bootstrap start.
  TrainingBlockGraph withStartingWeek(String planId, String weekId) {
    final plan =
        plans.where((p) => p.id == planId && p.deletedAt == null).single;
    TrainingWeek? selected;
    for (final block in blocks.where(
      (b) => b.splitId == plan.splitId && b.deletedAt == null,
    )) {
      selected =
          plannedTrainingWeeks(block, weeks)
              .where(
                (w) =>
                    w.id == weekId ||
                    lazyTrainingWeekId(block.splitId, block.id, w.number) ==
                        weekId,
              )
              .firstOrNull;
      if (selected != null) break;
    }
    if (selected == null ||
        weeks.any((w) => w.id == selected!.id && w.deletedAt != null)) {
      throw StateError('The starting week is unavailable.');
    }
    final week = selected;
    final allocated = weeks.any((w) => w.id == week.id);
    final now = SyncClock.now();
    return copyWith(
      weeks: [
        ...weeks,
        if (!allocated)
          week.copyWith(createdAt: now, updatedAt: now, dirty: true),
      ],
      progress: [
        for (final p in progress)
          if (p.planId == planId)
            p.copyWith(
              activeWeekId: week.id,
              state: WorkoutProgressState.ready,
              availableWeekIds: [week.id],
            )
          else
            p,
      ],
    );
  }

  TrainingBlockGraph explicitPlanRevisions(Set<String> newPlanIds) {
    final now = SyncClock.now();
    return copyWith(
      progress: [
        for (final p in progress)
          if (newPlanIds.contains(p.planId))
            p.copyWith(revision: _uuid.v4(), updatedAt: now, dirty: true)
          else
            p,
      ],
    );
  }

  TrainingBlockGraph clearWorkouts({String? splitId}) {
    if (splitId != null &&
        !splits.any((s) => s.id == splitId && s.deletedAt == null)) {
      throw StateError('The split is unavailable.');
    }
    bool selected(String? id) => splitId == null || id == splitId;
    final now = SyncClock.now();
    final blocks = [
      for (final b in this.blocks)
        if (selected(b.splitId) && b.deletedAt == null)
          b.copyWith(deletedAt: now, updatedAt: now, dirty: true)
        else
          b,
    ];
    final weeks = [
      for (final w in this.weeks)
        if (selected(w.splitId) && w.deletedAt == null)
          w.copyWith(deletedAt: now, updatedAt: now, dirty: true)
        else
          w,
    ];
    for (final split in splits.where(
      (s) => s.deletedAt == null && selected(s.id),
    )) {
      final block = TrainingBlock(
        id: _uuid.v4(),
        splitId: split.id,
        name: 'Block 1',
        position: 0,
        createdAt: now,
        updatedAt: now,
        userId: ownerId,
        dirty: true,
      );
      blocks.add(block);
      weeks.add(
        TrainingWeek(
          id: _uuid.v4(),
          splitId: split.id,
          blockId: block.id,
          number: 1,
          createdAt: now,
          updatedAt: now,
          userId: ownerId,
          dirty: true,
        ),
      );
    }
    return copyWith(
      blocks: blocks,
      weeks: weeks,
      plans: [
        for (final p in plans)
          if (selected(p.splitId) && p.deletedAt == null)
            p.copyWith(deletedAt: now, updatedAt: now, dirty: true)
          else
            p,
      ],
      sessions: [
        for (final s in sessions)
          if (selected(s.splitId) && s.deletedAt == null)
            s.copyWith(deletedAt: now, updatedAt: now, dirty: true)
          else
            s,
      ],
      progress: [
        for (final p in progress)
          if (selected(p.splitId) && p.deletedAt == null)
            p.copyWith(deletedAt: now, updatedAt: now, dirty: true)
          else
            p,
      ],
    );
  }

  /// Checks the graph is whole. [enforceUniqueNames] also refuses two live
  /// splits of one name, as a backup must. The cache itself may hold them for
  /// a while (local splits adopted beside an account's own, or splits made
  /// offline on two devices): sync renames a clashing split it pulled beside
  /// one made here. More than five live splits are never refused: the server
  /// is what keeps an account to five, sync sets the extra one aside until a
  /// split is deleted, and a backup made meanwhile must restore. A sync
  /// stopped in between must
  /// never leave a cache that fails its own preparation. [incoming] also
  /// refuses IDs and lengths too large to keep, which a cache that already
  /// holds them is opened with.
  void validate({
    bool allowLegacyLinks = false,
    bool allowLiveChildrenOfDeletedParents = false,
    bool allowUnowned = false,
    bool enforceUniqueNames = false,
    bool incoming = false,
  }) {
    void storable(Iterable<String?> ids, String label) {
      if (incoming &&
          ids.any((id) => id != null && !TrainingRowRules.storableId(id))) {
        throw FormatException('The file has $label ID that is too long.');
      }
    }

    void unique(Iterable<String?> ids, String label) {
      final values = ids.toList();
      if (values.any((id) => id == null || id.isEmpty) ||
          values.toSet().length != values.length) {
        throw FormatException('Invalid or duplicate $label IDs.');
      }
      storable(values, label == 'exercise' ? 'an exercise' : 'a $label');
    }

    // A merge target may arrive in a later catalog page or sync cycle. Its
    // metadata is not a prerequisite for using the saved training graph.
    // Definition shape and ownership still fail closed.
    unique(exerciseDefinitions.map((d) => d.id), 'exercise');
    for (final d in exerciseDefinitions) {
      ExerciseDefinition.fromJson(d.toJson());
      if (!TrainingRowRules.exerciseOrigin(d.id, builtIn: d.builtIn) ||
          (!allowUnowned && d.userId != ownerId)) {
        throw const FormatException('Invalid exercise owner.');
      }
    }
    unique(splits.map((r) => r.id), 'split');
    unique(plans.map((r) => r.id), 'plan');
    unique(sessions.map((r) => r.id), 'session');
    unique(blocks.map((r) => r.id), 'block');
    unique(weeks.map((r) => r.id), 'week');
    unique(progress.map((r) => r.id), 'progress');
    final splitMap = {for (final r in splits) r.id: r};
    final planMap = {for (final r in plans) r.id: r};
    final blockMap = {for (final r in blocks) r.id: r};
    final weekMap = {for (final r in weeks) r.id: r};
    final liveSplits = splits.where((r) => r.deletedAt == null).toList();
    if ((enforceUniqueNames &&
            liveSplits.map((s) => s.name.toLowerCase()).toSet().length !=
                liveSplits.length) ||
        splits.any((s) => !TrainingRowRules.splitName(s.name))) {
      throw const FormatException('Invalid split names.');
    }
    if (activeSplitId != null &&
        (splitMap[activeSplitId] == null ||
            splitMap[activeSplitId]!.deletedAt != null)) {
      throw const FormatException('The active split is missing.');
    }
    bool deletedConflict(DateTime? child, DateTime? parent) =>
        !allowLiveChildrenOfDeletedParents && child == null && parent != null;
    void owner(String? value) {
      if (value != ownerId && !(allowUnowned && value == null)) {
        throw const FormatException(
          'The graph contains data from another owner.',
        );
      }
    }

    for (final s in splits) {
      owner(s.userId);
    }
    for (final p in plans) {
      owner(p.userId);
      final split = splitMap[p.splitId];
      if (split == null || deletedConflict(p.deletedAt, split.deletedAt)) {
        throw const FormatException('Conflicting plan split.');
      }
    }
    for (final b in blocks) {
      owner(b.userId);
      final split = splitMap[b.splitId];
      if (split == null ||
          deletedConflict(b.deletedAt, split.deletedAt) ||
          !TrainingRowRules.blockName(b.name) ||
          (b.plannedWeekCount != null && b.plannedWeekCount! < 1)) {
        throw const FormatException('Conflicting training block.');
      }
      if (incoming && !TrainingRowRules.blockLength(b.plannedWeekCount)) {
        throw const FormatException(
          'The file has a training block longer than '
          '$kMaxStoredBlockWeeks weeks.',
        );
      }
    }
    for (final w in weeks) {
      owner(w.userId);
      final block = blockMap[w.blockId];
      if (w.number < 1 ||
          block == null ||
          block.splitId != w.splitId ||
          deletedConflict(w.deletedAt, block.deletedAt)) {
        throw const FormatException('Conflicting training week.');
      }
      if (incoming && !TrainingRowRules.weekNumber(w.number)) {
        throw const FormatException(
          'The file has a week number above $kMaxStoredBlockWeeks.',
        );
      }
    }
    for (final exercises in [
      for (final p in plans) p.exercises.map((e) => e.exerciseId),
      for (final s in sessions) s.exercises.map((e) => e.exerciseId),
    ]) {
      storable(exercises, 'an exercise');
    }
    for (final s in sessions) {
      owner(s.userId);
      final split = splitMap[s.splitId];
      final plan = planMap[s.planId];
      if (split == null ||
          s.weekNumber < 1 ||
          deletedConflict(s.deletedAt, split.deletedAt) ||
          (plan != null && plan.splitId != s.splitId)) {
        throw const FormatException('Conflicting session split or plan.');
      }
      final week = weekMap[s.trainingWeekId];
      if (s.trainingWeekId == null) {
        if (!allowLegacyLinks) {
          throw const FormatException('Session has no training week.');
        }
      } else if (week == null ||
          week.splitId != s.splitId ||
          week.number != s.weekNumber ||
          deletedConflict(s.deletedAt, week.deletedAt)) {
        throw const FormatException('Conflicting session training week.');
      }
      if (s.completionTransition case final map?) {
        final transition = CompletionTransition.fromJson(map);
        final target = weekMap[transition.nextWeekId];
        if (!s.isCompleted ||
            transition.resultRevision != s.id ||
            transition.sourceWeekId != s.trainingWeekId ||
            week == null ||
            (transition.nextWeekId != null &&
                (target == null ||
                    target.blockId != week.blockId ||
                    target.splitId != week.splitId ||
                    target.id == week.id))) {
          throw const FormatException('Conflicting completion evidence.');
        }
      }
    }
    final liveProgressPlans = <String>{};
    for (final p in progress) {
      owner(p.userId);
      final plan = planMap[p.planId];
      final week = weekMap[p.activeWeekId];
      if (plan == null ||
          week == null ||
          plan.splitId != p.splitId ||
          week.splitId != p.splitId ||
          deletedConflict(p.deletedAt, plan.deletedAt) ||
          deletedConflict(p.deletedAt, week.deletedAt) ||
          ![
            WorkoutProgressState.ready,
            WorkoutProgressState.awaitingBoundary,
          ].contains(p.state)) {
        throw const FormatException('Conflicting workout progress.');
      }
      final available = p.availableWeekIds;
      if (available != null &&
          (!available.contains(p.activeWeekId) ||
              available.toSet().length != available.length ||
              available.any((id) => weekMap[id]?.splitId != p.splitId))) {
        throw const FormatException('Conflicting available training weeks.');
      }
      if (p.revision.isEmpty) {
        throw const FormatException('Missing progress revision.');
      }
      if (p.deletedAt == null && !liveProgressPlans.add(p.planId)) {
        throw const FormatException('Duplicate live workout progress.');
      }
    }
    if (!allowLegacyLinks) {
      if (plans.any(
        (p) => p.deletedAt == null && !liveProgressPlans.contains(p.id),
      )) {
        throw const FormatException('A live plan has no workout progress.');
      }
      final slots = <String>{};
      for (final week in weeks.where((w) => w.deletedAt == null)) {
        if (!slots.add('${week.blockId}:${week.number}')) {
          throw const FormatException('Duplicate live week number.');
        }
      }
      for (final split in liveSplits) {
        if (!blocks.any((b) => b.splitId == split.id && b.deletedAt == null)) {
          throw const FormatException('A split has no training block.');
        }
      }
      for (final block in blocks.where((b) => b.deletedAt == null)) {
        if (!weeks.any((w) => w.blockId == block.id && w.deletedAt == null)) {
          throw const FormatException('A training block has no weeks.');
        }
      }
    }
  }

  /// Snapshot metadata is explicit: the ordinary plan/session JSON intentionally
  /// omits owner and dirty flags, but recovery must preserve both.
  Map<String, dynamic> toJson() => {
    'ownerId': ownerId,
    'exerciseDefinitions': exerciseDefinitions.map((d) => d.toJson()).toList(),
    'activeSplitId': activeSplitId,
    'splits': [
      for (final r in splits)
        {...r.toJson(), 'userId': r.userId, 'dirty': r.dirty},
    ],
    'plans': [
      for (final r in plans)
        {...r.toJson(), 'userId': r.userId, 'dirty': r.dirty},
    ],
    'sessions': [
      for (final r in sessions)
        {...r.toJson(), 'userId': r.userId, 'dirty': r.dirty},
    ],
    'blocks': [
      for (final r in blocks) {...r.toJson(), 'dirty': r.dirty},
    ],
    'weeks': [
      for (final r in weeks) {...r.toJson(), 'dirty': r.dirty},
    ],
    'progress': [
      for (final r in progress) {...r.toJson(), 'dirty': r.dirty},
    ],
  };

  factory TrainingBlockGraph.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> rows(String key) =>
        (json[key] as List? ?? [])
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
    return TrainingBlockGraph(
      ownerId: json['ownerId'] as String?,
      exerciseDefinitions:
          rows('exerciseDefinitions').map(ExerciseDefinition.fromJson).toList(),
      activeSplitId: json['activeSplitId'] as String?,
      splits: [
        for (final r in rows('splits'))
          Split.fromJson(r)
            ..userId = (r['userId'] as String?)
            ..dirty = r['dirty'] as bool?,
      ],
      plans: [
        for (final r in rows('plans'))
          WorkoutPlan.fromJson(r)
            ..userId = (r['userId'] as String?)
            ..dirty = r['dirty'] as bool?,
      ],
      sessions: [
        for (final r in rows('sessions'))
          WorkoutSession.fromJson(r)
            ..userId = (r['userId'] as String?)
            ..dirty = r['dirty'] as bool?,
      ],
      blocks: [
        for (final r in rows('blocks'))
          TrainingBlock.fromJson(r).copyWith(dirty: r['dirty'] as bool?),
      ],
      weeks: [
        for (final r in rows('weeks'))
          TrainingWeek.fromJson(r).copyWith(dirty: r['dirty'] as bool?),
      ],
      progress: [
        for (final r in rows('progress'))
          WorkoutProgress.fromJson(r).copyWith(dirty: r['dirty'] as bool?),
      ],
    );
  }

  /// Whether every row already belongs to [ownerId].
  bool get isOwned =>
      exerciseDefinitions.every((r) => r.userId == ownerId) &&
      splits.every((r) => r.userId == ownerId) &&
      plans.every((r) => r.userId == ownerId) &&
      sessions.every((r) => r.userId == ownerId) &&
      blocks.every((r) => r.userId == ownerId) &&
      weeks.every((r) => r.userId == ownerId) &&
      progress.every((r) => r.userId == ownerId);

  TrainingBlockGraph ownedBy(String? owner) => copyWith(
    ownerId: owner,
    exerciseDefinitions: [
      for (final d in exerciseDefinitions)
        ExerciseDefinition.fromJson({...d.toJson(), 'userId': owner}),
    ],
    splits: [for (final r in splits) r.copyWith()..userId = owner],
    plans: [for (final r in plans) r.copyWith()..userId = owner],
    sessions: [for (final r in sessions) r.copyWith(userId: owner)],
    blocks: [for (final r in blocks) r.copyWith(userId: owner)],
    weeks: [for (final r in weeks) r.copyWith(userId: owner)],
    progress: [for (final r in progress) r.copyWith(userId: owner)],
  );

  /// Copies training structure to fresh identities. Account-wide exercises
  /// stay stable for structural restores. Foreign/unknown-provenance imports
  /// explicitly copy catalog identities too, including pending merge targets.
  /// Historical dangling plan references remain dangling.
  ///
  /// References nested in plan and session data follow too: a plan's
  /// `blockPrograms` keys and each program's `repeatOf` (block IDs), and the
  /// exercise a today-only swap stands in for (`swappedFrom`). A block they
  /// name that is not in the graph gets a fresh ID of its own, like a dangling
  /// plan, so it can never come to name a real block.
  TrainingBlockGraph remap({
    required String? ownerId,
    required bool remapExerciseIds,
  }) {
    final exerciseReferences = {
      for (final d in exerciseDefinitions) ...[
        d.id,
        if (d.mergedIntoId != null) d.mergedIntoId!,
      ],
      for (final p in plans)
        for (final e in p.exercises)
          if (e.exerciseId != null) e.exerciseId!,
      for (final s in sessions) ...[
        for (final e in s.exercises) ..._exerciseReferences(e.toJson()),
        ...?s.planExerciseIds,
      ],
    };
    final exerciseIds = {
      for (final id in exerciseReferences)
        id: !remapExerciseIds || id.startsWith('builtin:') ? id : _uuid.v4(),
    };
    String? exerciseReference(String? id) =>
        id == null ? null : exerciseIds[id] ?? id;
    final splitIds = {for (final r in splits) r.id: _uuid.v4()};
    final planIds = {for (final r in plans) r.id!: _uuid.v4()};
    final sessionIds = {for (final r in sessions) r.id!: _uuid.v4()};
    final blockIds = {for (final r in blocks) r.id: _uuid.v4()};
    final weekIds = {for (final r in weeks) r.id: _uuid.v4()};
    final revisions = <String, String>{...sessionIds};
    for (final plan in plans) {
      revisions[initialProgressRevision(
        plan.splitId!,
        plan.id!,
      )] = initialProgressRevision(splitIds[plan.splitId]!, planIds[plan.id]!);
    }
    String revision(String value) =>
        revisions.putIfAbsent(value, () => _uuid.v4());
    String? planReference(String? id) =>
        id == null ? null : planIds.putIfAbsent(id, () => _uuid.v4());
    String blockReference(String id) =>
        blockIds.putIfAbsent(id, () => _uuid.v4());
    final copied = copyWith(
      ownerId: ownerId,
      exerciseDefinitions: [
        for (final d in exerciseDefinitions)
          ExerciseDefinition.fromJson({
            ...d.toJson(),
            'id': exerciseIds[d.id],
            'mergedIntoId': exerciseReference(d.mergedIntoId),
            'userId': ownerId,
            'dirty': true,
          }),
      ],
      activeSplitId: activeSplitId == null ? null : splitIds[activeSplitId],
      splits: [
        for (final r in splits)
          r.copyWith(id: splitIds[r.id])..userId = ownerId,
      ],
      plans: [
        for (final r in plans)
          r.copyWith(
            id: planIds[r.id],
            splitId: splitIds[r.splitId],
            exercises: [
              for (final e in r.exercises)
                e.copyWith(exerciseId: exerciseReference(e.exerciseId)),
            ],
            blockPrograms: _remapBlockPrograms(r.blockPrograms, blockReference),
          )..userId = ownerId,
      ],
      blocks: [
        for (final r in blocks)
          r.copyWith(
            id: blockIds[r.id],
            splitId: splitIds[r.splitId],
            userId: ownerId,
          ),
      ],
      weeks: [
        for (final r in weeks)
          r.copyWith(
            id: weekIds[r.id],
            splitId: splitIds[r.splitId],
            blockId: blockIds[r.blockId],
            userId: ownerId,
          ),
      ],
      sessions: [
        for (final r in sessions)
          r.copyWith(
            id: sessionIds[r.id],
            exercises: [
              for (final e in r.exercises)
                e.copyWith(
                  exerciseId: exerciseReference(e.exerciseId),
                  adjustments: _remapAdjustments(
                    e.adjustments,
                    exerciseReference,
                  ),
                ),
            ],
            planExerciseIds:
                r.planExerciseIds == null
                    ? null
                    : List<String>.unmodifiable(
                      r.planExerciseIds!.map((id) => exerciseIds[id] ?? id),
                    ),
            splitId: splitIds[r.splitId],
            planId: planReference(r.planId),
            trainingWeekId: weekIds[r.trainingWeekId],
            userId: ownerId,
            completionTransition:
                r.completionTransition == null
                    ? null
                    : _remapTransition(
                      CompletionTransition.fromJson(r.completionTransition!),
                      sessionIds[r.id]!,
                      weekIds,
                      revision,
                    ).toJson(),
          ),
      ],
      progress: [
        for (final r in progress)
          r.copyWith(
            id: workoutProgressId(splitIds[r.splitId]!, planIds[r.planId]!),
            splitId: splitIds[r.splitId],
            planId: planIds[r.planId],
            activeWeekId: weekIds[r.activeWeekId],
            availableWeekIds:
                r.availableWeekIds?.map((id) => weekIds[id]!).toList(),
            revision: revision(r.revision),
            userId: ownerId,
          ),
      ],
    );
    return TrainingBlockGraph.fromJson(copied.toJson());
  }

  /// Every exercise ID in an exercise's JSON, including the one its
  /// today-only swap replaced.
  static Iterable<String> _exerciseReferences(Map<String, dynamic> json) sync* {
    if (json['exerciseId'] case final String id) yield id;
    final adjustments = json['adjustments'];
    if (adjustments is Map) {
      final original = adjustments[TodayAdjustments.swappedFrom];
      if (original is Map) {
        yield* _exerciseReferences(Map<String, dynamic>.from(original));
      }
    }
  }

  static Map<String, dynamic>? _remapAdjustments(
    Map<String, dynamic>? adjustments,
    String? Function(String?) exercise,
  ) {
    final original = adjustments?[TodayAdjustments.swappedFrom];
    if (original is! Map) return adjustments;
    return {
      ...adjustments!,
      TodayAdjustments.swappedFrom: _remapExerciseJson(original, exercise),
    };
  }

  static Map<String, dynamic> _remapExerciseJson(
    Map json,
    String? Function(String?) exercise,
  ) {
    final copy = Map<String, dynamic>.from(json);
    if (copy['exerciseId'] is String) {
      copy['exerciseId'] = exercise(copy['exerciseId'] as String);
    }
    if (copy['adjustments'] case final Map adjustments) {
      copy['adjustments'] = _remapAdjustments(
        Map<String, dynamic>.from(adjustments),
        exercise,
      );
    }
    return copy;
  }

  static Map<String, dynamic>? _remapBlockPrograms(
    Map<String, dynamic>? programs,
    String Function(String) block,
  ) {
    if (programs == null) return null;
    return {
      for (final entry in programs.entries)
        block(entry.key): switch (entry.value) {
          final Map program => {
            ...Map<String, dynamic>.from(program),
            if (program['repeatOf'] case final String of) 'repeatOf': block(of),
          },
          final other => other,
        },
    };
  }

  CompletionTransition _remapTransition(
    CompletionTransition value,
    String sessionId,
    Map<String, String> weeks,
    String Function(String) revision,
  ) => CompletionTransition(
    expectedRevision: revision(value.expectedRevision),
    sourceWeekId: weeks[value.sourceWeekId]!,
    nextWeekId: value.nextWeekId == null ? null : weeks[value.nextWeekId]!,
    resultRevision: sessionId,
    committedAt: value.committedAt,
  );
}

const _unset = Object();
