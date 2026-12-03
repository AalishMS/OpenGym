import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A step an owner's data goes through once on this device.
enum OwnerStep {
  /// An account signed in here and adopted unowned data before
  /// (`AdoptLocalData`). Accounts only.
  adopted('adopted'),

  /// The split migration took its one safety copy of the plans and workouts
  /// (`HiveService.ensureSplitWorkspace`). Accounts only.
  splitScopeBackedUp('splitScopeBackedUp'),

  /// Bundled movements took the names this owner's plans gave them
  /// (`ExerciseNameAdoption`).
  exerciseNamesKept('exerciseNamesKept');

  const OwnerStep(this.field);

  /// The field in the owner's section of the record.
  final String field;
}

/// A phase journal an owner's recovery keeps while it runs.
enum OwnerJournal {
  /// Training normalization (`TrainingBlockMigration`): where its safety copy
  /// is and the last phase it reached.
  normalization('normalization'),

  /// A replacement in progress (`TrainingBlockRestore`): its owner, operation
  /// and safety copy, and the last phase it reached. Present until the
  /// replacement is complete, so startup rolls it forward.
  restore('restore');

  const OwnerJournal(this.field);

  /// The field in the owner's section of the record.
  final String field;
}

/// How far this device's migrations, adoptions and recoveries got: one
/// versioned record in SharedPreferences ([storageKey]), with a section for
/// the unowned cache and one per account that has been on this device.
///
/// It is bookkeeping only. What a recovery restores from stays where it was:
/// the safety copies and set-aside copies beside the Hive boxes
/// (`TrainingRecoverySnapshots`), the intents in the `training_operations`
/// box, and the split and id-key migrations' backups in SharedPreferences.
///
/// Before this record each path kept its own SharedPreferences keys. Any of
/// those keys still present is folded in before the record is read
/// ([_fold]) and then deleted. Nothing here writes them any more, so after the
/// first launch an old key means an app from before this record has run on
/// the device since: every one of them sets `idkey_migration_v1_done` again
/// when it starts and finds it missing. What that app could not see (a
/// replacement only this record knew of, a cache owner it never set) is then
/// out of date, and is dropped rather than acted on.
///
/// Every read and write is a whole-record read-modify-write with no await in
/// between, on the in-memory copy SharedPreferences keeps, so concurrent
/// callers never lose each other's changes.
abstract final class RecoveryLedger {
  static const String storageKey = 'recovery_ledger';
  static const int version = 1;

  static const String _idKeysField = 'idKeysMigrated';
  static const String _cacheOwnerField = 'cacheOwner';
  static const String _localSection = 'local';
  static const String _accountsSection = 'accounts';

  /// Whether `HiveService`'s one-shot id-key migration has run. Also how
  /// first-run screens tell an installation from before them.
  static Future<bool> idKeysMigrated() async =>
      _read(await _prefs())[_idKeysField] == true;

  static Future<void> markIdKeysMigrated() =>
      _update((record) => record[_idKeysField] = true);

  /// The account the cache belongs to, or null when nobody owns it
  /// (local-only use, an offline-only build, data from before accounts). A
  /// handover clears it last, so one the app stops in runs again.
  static Future<String?> cacheOwner() async =>
      _read(await _prefs())[_cacheOwnerField] as String?;

  static Future<void> setCacheOwner(String? userId) => _update((record) {
    if (userId == null) {
      record.remove(_cacheOwnerField);
    } else {
      record[_cacheOwnerField] = userId;
    }
  });

  /// Whether [owner] (null for the unowned cache) went through [step].
  static Future<bool> isDone(OwnerStep step, String? owner) async =>
      _section(_read(await _prefs()), owner)?[step.field] == true;

  static Future<void> markDone(OwnerStep step, String? owner) =>
      _changeSection(owner, (section) => section[step.field] = true);

  /// Whether [owner] has a [kind] journal, readable or not.
  static Future<bool> hasJournal(OwnerJournal kind, String? owner) async =>
      _section(_read(await _prefs()), owner)?.containsKey(kind.field) ?? false;

  /// [owner]'s [kind] journal, or null when there is none. Throws a
  /// [FormatException] for one that can't be read, which is kept as it was
  /// found rather than dropped: it means a recovery stopped part-way.
  static Future<Map<String, dynamic>?> journal(
    OwnerJournal kind,
    String? owner,
  ) async {
    final value = _section(_read(await _prefs()), owner)?[kind.field];
    if (value == null) return null;
    if (value is Map) return Map<String, dynamic>.from(value);
    throw FormatException('The ${kind.field} journal can\'t be read.', value);
  }

  static Future<void> writeJournal(
    OwnerJournal kind,
    String? owner,
    Map<String, dynamic> value,
  ) => _changeSection(owner, (section) => section[kind.field] = value);

  /// Removes [owner]'s journals of [kinds], every kind by default.
  static Future<void> clearJournals(
    String? owner, [
    Iterable<OwnerJournal> kinds = OwnerJournal.values,
  ]) => _changeSection(owner, (section) {
    for (final kind in kinds) {
      section.remove(kind.field);
    }
  });

  /// Keeps a damaged record under `recovery_ledger_unreadable_<ms>` and
  /// starts a new one, so the app can open again. Returns the key it is kept
  /// under. Only for a record [UnreadableLedgerException] says is damaged: one
  /// a newer OpenGym wrote is not damaged, and only that version reads it.
  ///
  /// The new record says the id-key migration has run. A record exists only
  /// on an install this OpenGym has started on, and every start runs that
  /// migration before the app opens, so the boxes are keyed by id already;
  /// running it again would only mark every plan and workout for upload.
  /// Everything else starts over: the cache counts as unowned and an account
  /// signing in adopts again, which only marks its rows for upload.
  static Future<String> setAsideUnreadable({DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      _read(prefs);
      throw StateError('The recovery ledger can be read.');
    } on UnreadableLedgerException catch (error) {
      if (error.newerVersion != null) {
        throw StateError('A newer OpenGym wrote the recovery ledger.');
      }
    }
    final raw = prefs.get(storageKey);
    final kept =
        '${storageKey}_unreadable_'
        '${(now ?? DateTime.now()).toUtc().millisecondsSinceEpoch}';
    if (!await prefs.setString(kept, raw is String ? raw : jsonEncode(raw))) {
      throw StateError('Could not keep the unreadable recovery ledger.');
    }
    if (!await prefs.setString(
      storageKey,
      jsonEncode({'version': version, _idKeysField: true}),
    )) {
      throw StateError('Could not start a new recovery ledger.');
    }
    return kept;
  }

  // ---------------------------------------------------------------------------
  // The record
  // ---------------------------------------------------------------------------

  static Future<void>? _folding;

  static Future<SharedPreferences> _prefs() async {
    final prefs = await SharedPreferences.getInstance();
    // One fold at a time: a caller arriving mid-fold waits for it rather than
    // folding the same keys over a record that has moved on since.
    while (_legacyKeys(prefs).isNotEmpty || _foldUnfinished(prefs)) {
      await (_folding ??= _fold(prefs).whenComplete(() => _folding = null));
    }
    return prefs;
  }

  /// Whether a fold the app stopped in left its marker behind.
  static bool _foldUnfinished(SharedPreferences prefs) {
    final raw = prefs.get(storageKey);
    return raw is String &&
        raw.contains('"$_foldingField"') &&
        _read(prefs).containsKey(_foldingField);
  }

  /// The record. One that can't be read throws [UnreadableLedgerException]
  /// rather than starting over: starting over would forget an interrupted
  /// recovery.
  static Map<String, dynamic> _read(SharedPreferences prefs) {
    final raw = prefs.get(storageKey);
    if (raw == null) return {'version': version};
    Object? decoded;
    try {
      decoded = raw is String ? jsonDecode(raw) : null;
    } on FormatException {
      decoded = null;
    }
    if (decoded case {'version': final int found} when found > version) {
      throw UnreadableLedgerException(newerVersion: found);
    }
    if (decoded is! Map || decoded['version'] != version) {
      throw const UnreadableLedgerException();
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// Changes the record and saves it. Nothing is awaited between the read
  /// and the write, which updates SharedPreferences' copy at once.
  static Future<void> _update(
    void Function(Map<String, dynamic> record) change,
  ) async {
    final prefs = await _prefs();
    final record = _read(prefs);
    change(record);
    final encoded = jsonEncode(record);
    if (encoded == prefs.getString(storageKey)) return;
    await prefs.setString(storageKey, encoded);
  }

  static Map<String, dynamic>? _section(
    Map<String, dynamic> record,
    String? owner,
  ) {
    final Object? value =
        owner == null
            ? record[_localSection]
            : (record[_accountsSection] as Map?)?[owner];
    return value == null ? null : Map<String, dynamic>.from(value as Map);
  }

  /// Puts [section] back into [record], or removes it when it is empty.
  static void _putSection(
    Map<String, dynamic> record,
    String? owner,
    Map<String, dynamic> section,
  ) {
    if (owner == null) {
      if (section.isEmpty) {
        record.remove(_localSection);
      } else {
        record[_localSection] = section;
      }
      return;
    }
    final accounts = Map<String, dynamic>.from(
      record[_accountsSection] as Map? ?? const {},
    );
    if (section.isEmpty) {
      accounts.remove(owner);
    } else {
      accounts[owner] = section;
    }
    if (accounts.isEmpty) {
      record.remove(_accountsSection);
    } else {
      record[_accountsSection] = accounts;
    }
  }

  /// Changes [owner]'s section and saves the record.
  static Future<void> _changeSection(
    String? owner,
    void Function(Map<String, dynamic> section) change,
  ) => _update((record) {
    final section = _section(record, owner) ?? <String, dynamic>{};
    change(section);
    _putSection(record, owner, section);
  });

  // ---------------------------------------------------------------------------
  // The keys each path kept before this record. Read only by [_fold].
  // ---------------------------------------------------------------------------

  /// `HiveService`'s id-key migration, since 1.0.1.
  static const String _legacyIdKeys = 'idkey_migration_v1_done';

  /// The cache owner, since 1.0.1.
  static const String _legacyCacheOwner = 'lastUserId';

  /// Per owner, by key prefix: what the rest of the key says about the
  /// owner, and how its value lands in the owner's section.
  static final Map<String, _LegacyOwnerKey> _legacyOwnerKeys = {
    // AdoptLocalData, since 1.0.1: `adopted_<userId>`.
    'adopted_': _LegacyOwnerKey.flag(OwnerStep.adopted, _accountSuffix),
    // HiveService.ensureSplitWorkspace, since 1.0.5:
    // `split_scope_migration_<userId>`.
    'split_scope_migration_': _LegacyOwnerKey.flag(
      OwnerStep.splitScopeBackedUp,
      _accountSuffix,
    ),
    // ExerciseNameAdoption, since 1.0.26:
    // `exercise_names_adopted_<userId or local>`.
    'exercise_names_adopted_': _LegacyOwnerKey.flag(
      OwnerStep.exerciseNamesKept,
      (suffix) => suffix == 'local' ? null : suffix,
    ),
    // TrainingBlockMigration, since 1.0.14:
    // `training_migration_<URI-encoded userId or offline>`.
    'training_migration_': _LegacyOwnerKey.journal(
      OwnerJournal.normalization,
      _encodedSuffix,
    ),
    // TrainingBlockRestore, since 1.0.14:
    // `training_restore_pending_<URI-encoded userId or offline>`.
    'training_restore_pending_': _LegacyOwnerKey.journal(
      OwnerJournal.restore,
      _encodedSuffix,
    ),
  };

  static String? _accountSuffix(String suffix) => suffix;

  static String? _encodedSuffix(String suffix) =>
      suffix == 'offline' ? null : Uri.decodeComponent(suffix);

  static List<String> _legacyKeys(SharedPreferences prefs) => [
    for (final key in prefs.getKeys())
      if (key == _legacyIdKeys ||
          key == _legacyCacheOwner ||
          _legacyOwnerKeys.keys.any(
            (prefix) => key.startsWith(prefix) && key.length > prefix.length,
          ))
        key,
  ];

  /// Where a fold keeps the old keys it is deleting, as `[key, value]` pairs
  /// in the order it deletes them, until the last one is gone.
  static const String _foldingField = 'folding';

  /// The order old keys are deleted in. The id-key flag goes first: every
  /// older app sets it again at start when it is missing, so after a crash
  /// mid-fold, finding it back while later keys are gone shows that an older
  /// app ran. Replacement journals go last, so a crash leaves an older app
  /// every unfinished replacement it could still roll forward itself.
  static int _deletionRank(String key) {
    if (key == _legacyIdKeys) return 0;
    if (key == _legacyCacheOwner) return 1;
    if (key.startsWith('training_restore_pending_')) return 4;
    if (key.startsWith('training_migration_')) return 3;
    return 2;
  }

  /// Called once the marker is saved (with 0) and after each old key is
  /// deleted (with how many are gone). Tests stop a fold with it.
  @visibleForTesting
  static Future<void> Function(int deleted)? debugFoldStep;

  /// Moves every old key into the record, then deletes them.
  ///
  /// The record, with the keys it is about to delete ([_foldingField]), is
  /// saved before any key goes, and the marker is removed once all have, so
  /// a fold the app stops in is finished at the next read. It is that fold,
  /// and not an older app, only when the keys left are exactly the tail of
  /// the marker's list, values included: deletions happen in that order.
  ///
  /// Otherwise, when the record already existed, an older app has run on this
  /// cache since it was written ([_merge]).
  static Future<void> _fold(SharedPreferences prefs) async {
    final keys = _legacyKeys(prefs)..sort((a, b) {
      final rank = _deletionRank(a).compareTo(_deletionRank(b));
      return rank == 0 ? a.compareTo(b) : rank;
    });
    final found = [
      for (final key in keys) [key, prefs.get(key)],
    ];
    final existed = prefs.get(storageKey) != null;
    final record = _read(prefs);
    final marker = record[_foldingField] as List?;
    if (found.isEmpty && marker == null) return;
    final unfinished =
        marker != null &&
        found.length <= marker.length &&
        jsonEncode(found) ==
            jsonEncode(marker.sublist(marker.length - found.length));
    if (!unfinished && found.isNotEmpty) {
      _merge(record, found, olderAppRan: existed);
      record[_foldingField] = found;
      if (!await prefs.setString(storageKey, jsonEncode(record))) {
        throw StateError('Could not save the recovery ledger.');
      }
      await debugFoldStep?.call(0);
    }
    var deleted = 0;
    for (final [key as String, _] in found) {
      await prefs.remove(key);
      await debugFoldStep?.call(++deleted);
    }
    record.remove(_foldingField);
    if (!await prefs.setString(storageKey, jsonEncode(record))) {
      throw StateError('Could not save the recovery ledger.');
    }
  }

  /// Folds [found], the old keys and their values, into [record].
  ///
  /// With [olderAppRan] the old keys are what an older app last left, on a
  /// cache this record already described. That app knew only its keys, so:
  /// - the cache owner is what `lastUserId` says, and none without it;
  /// - a replacement journal with no key is one it could not see, or one it
  ///   finished. Either way the data has moved on since, and rolling it
  ///   forward would replace what was done there, so it is dropped (its
  ///   safety copy stays on disk until the owner's next handover);
  /// - steps only add up: no app undoes an adoption or a migration;
  /// - a normalization journal with no key stays: it only decides when a new
  ///   safety copy is taken, as an older app leaving it alone always did.
  ///
  /// A key present always wins: an older app wrote it after this record.
  static void _merge(
    Map<String, dynamic> record,
    List<List<Object?>> found, {
    required bool olderAppRan,
  }) {
    if (olderAppRan) {
      record.remove(_cacheOwnerField);
      for (final owner in [
        null,
        ...(record[_accountsSection] as Map? ?? const {}).keys.cast<String>(),
      ]) {
        final section = _section(record, owner);
        if (section == null) continue;
        section.remove(OwnerJournal.restore.field);
        _putSection(record, owner, section);
      }
    }
    for (final [key as String, value] in found) {
      if (key == _legacyIdKeys) {
        if (value == true) record[_idKeysField] = true;
        continue;
      }
      if (key == _legacyCacheOwner) {
        if (value is String) {
          record[_cacheOwnerField] = value;
        } else {
          record.remove(_cacheOwnerField);
        }
        continue;
      }
      final prefix = _legacyOwnerKeys.keys.firstWhere(key.startsWith);
      final kind = _legacyOwnerKeys[prefix]!;
      final owner = kind.owner(key.substring(prefix.length));
      final section = _section(record, owner) ?? <String, dynamic>{};
      if (kind.step case final step?) {
        if (value == true) section[step.field] = true;
      } else {
        // A journal that does not read as one is kept as it was, so the
        // recovery that reads it fails as it did before.
        Object? journal = value;
        if (value is String) {
          try {
            final decoded = jsonDecode(value);
            if (decoded is Map) journal = decoded;
          } on FormatException {
            // Kept as the string.
          }
        }
        section[kind.journal!.field] = journal;
      }
      _putSection(record, owner, section);
    }
  }
}

/// The [RecoveryLedger] record can't be read: it is not a record, or a newer
/// OpenGym wrote it ([newerVersion]). Startup stops on it rather than start
/// the record over, which would forget an interrupted recovery.
class UnreadableLedgerException extends FormatException {
  const UnreadableLedgerException({this.newerVersion})
    : super('The recovery ledger can\'t be read.');

  /// The version a newer OpenGym wrote, or null for a record that is damaged.
  final int? newerVersion;
}

class _LegacyOwnerKey {
  _LegacyOwnerKey.flag(OwnerStep this.step, this.owner) : journal = null;
  _LegacyOwnerKey.journal(OwnerJournal this.journal, this.owner) : step = null;

  final OwnerStep? step;
  final OwnerJournal? journal;

  /// The owner the rest of the key names, null for the unowned cache.
  final String? Function(String suffix) owner;
}
