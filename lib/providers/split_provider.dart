import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import '../data/workout_presets.dart';
import '../models/coach_proposal.dart';
import '../models/split.dart';
import '../repositories/split_repository.dart';
import '../services/adopt_local_data.dart';
import '../services/coach/coach_applier.dart';
import '../services/split_install_target.dart';
import '../services/supabase_service.dart';
import '../services/sync_service.dart';
import '../services/workout_preset_installer.dart';

/// The splits on this device and which one is active. With no account
/// (local-only use, or the offline-only build) everything works the same:
/// the splits have no owner, and the active one is filed under
/// `kLocalPreferenceKey`.
class SplitProvider with ChangeNotifier {
  static const int maxSplits = kMaxSplits;
  static const Uuid _uuid = Uuid();

  final SplitRepository _repository;
  final String? Function() _userIdProvider;
  final WorkoutPresetInstaller _presetInstaller;
  final CoachApplier _coachApplier;
  final Future<void> Function() _onSplitDeleted;
  List<Split> _splits = [];
  String? _activeSplitId;
  late final StreamSubscription<void> _syncSubscription;

  SplitProvider({
    SplitRepository? repository,
    String? Function()? userIdProvider,
    WorkoutPresetInstaller? presetInstaller,
    CoachApplier? coachApplier,
    Future<void> Function()? onSplitDeleted,
  }) : _repository = repository ?? SplitRepository(),
       _onSplitDeleted =
           onSplitDeleted ?? AdoptLocalData.bringBackWaitingSplits,
       _presetInstaller = presetInstaller ?? const WorkoutPresetInstaller(),
       _coachApplier = coachApplier ?? const CoachApplier(),
       _userIdProvider =
           userIdProvider ?? (() => SupabaseService.currentUserId) {
    _syncSubscription = SyncService.instance.changes.listen(
      (_) => loadSplits(),
    );
    AdoptLocalData.waitingSplits.addListener(notifyListeners);
    loadSplits();
  }

  /// Splits from local-only use that didn't fit in the account and wait on
  /// this device for room, by name.
  List<String> get waitingSplitNames => AdoptLocalData.waitingSplits.value;

  List<Split> get splits => List.unmodifiable(_splits);
  String? get activeSplitId => _activeSplitId;
  Split? get activeSplit {
    for (final split in _splits) {
      if (split.id == _activeSplitId) return split;
    }
    return null;
  }

  bool get canCreate => _splits.length < maxSplits;

  String? get presetInstallBlockReason {
    final reusable = SplitInstallTarget.isUntouchedDefault(
      activeSplit,
      _userIdProvider(),
    );
    if (reusable || canCreate) return null;
    return 'You can have at most five splits. Delete one in Manage splits.';
  }

  SplitUsage usageFor(String splitId) => SplitUsage(
    plans: _repository.getPlanCount(splitId),
    sessions: _repository.getSessionCount(splitId),
  );

  String? nameError(String value, {String? exceptId}) {
    final name = value.trim();
    if (name.isEmpty) return 'Enter a split name.';
    if (name.length > 24) return 'Use 24 characters or fewer.';
    final normalized = name.toLowerCase();
    if (_splits.any(
      (split) => split.id != exceptId && split.name.toLowerCase() == normalized,
    )) {
      return 'A split with that name already exists.';
    }
    return null;
  }

  void loadSplits() {
    _splits = _repository.getSplits();
    final preferred =
        _repository.getPreference(_userIdProvider())?.activeSplitId;
    _activeSplitId =
        _splits.any((split) => split.id == preferred)
            ? preferred
            : (_splits.isEmpty ? null : _splits.first.id);
    notifyListeners();
  }

  Future<void> createSplit(String rawName) async {
    final userId = _userIdProvider();
    final name = rawName.trim();
    if (!canCreate) throw StateError('You can have at most five splits.');
    final validationError = nameError(rawName);
    if (validationError != null) throw ArgumentError(validationError);
    final now = SyncClock.now();
    final split = Split(
      id: _uuid.v4(),
      name: name,
      userId: userId,
      createdAt: now,
      updatedAt: now,
      dirty: true,
    );
    await _repository.upsertSplit(split);
    await _repository.setActive(userId, split.id);
    loadSplits();
    SyncService.instance.scheduleSync();
  }

  Future<void> renameSplit(String id, String rawName) async {
    final name = rawName.trim();
    final validationError = nameError(rawName, exceptId: id);
    if (validationError != null) throw ArgumentError(validationError);
    Split? current;
    for (final split in _splits) {
      if (split.id == id) current = split;
    }
    if (current == null) throw StateError('Split not found.');
    await _repository.upsertSplit(current.copyWith(name: name));
    loadSplits();
    SyncService.instance.scheduleSync();
  }

  Future<void> setActiveSplit(String id) async {
    await _repository.setActive(_userIdProvider(), id);
    loadSplits();
    SyncService.instance.scheduleSync();
  }

  Future<void> deleteSplit(String id, String replacementId) async {
    await _repository.deleteSplit(
      userId: _userIdProvider(),
      splitId: id,
      replacementSplitId: replacementId,
    );
    loadSplits();
    SyncService.instance.scheduleSync();
    // The room may be what a split from this device was waiting for.
    unawaited(_onSplitDeleted());
  }

  Future<PresetInstallResult> installPreset(WorkoutPreset preset) async {
    try {
      return await _presetInstaller.install(
        preset: preset,
        userId: _userIdProvider(),
        maxSplits: maxSplits,
      );
    } finally {
      loadSplits();
    }
  }

  /// Writes a Coach proposal, then reloads splits, which also reloads the
  /// plans of whichever split is now active. A stale proposal writes nothing.
  Future<CoachApplyOutcome> applyCoachProposal(
    ValidatedProposal proposal, {
    Map<String, String> startingWeekIds = const {},
  }) async {
    try {
      return await _coachApplier.apply(
        proposal,
        userId: _userIdProvider(),
        startingWeekIds: startingWeekIds,
      );
    } finally {
      loadSplits();
    }
  }

  @override
  void dispose() {
    _syncSubscription.cancel();
    AdoptLocalData.waitingSplits.removeListener(notifyListeners);
    super.dispose();
  }
}

class SplitUsage {
  final int plans;
  final int sessions;

  const SplitUsage({required this.plans, required this.sessions});
}
