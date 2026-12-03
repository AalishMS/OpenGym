import 'dart:async';
import 'dart:convert';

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
/// ([_fold]): its value replaces the record's and the key is deleted. Nothing
/// writes them any more, so after the first launch there is nothing to fold;
/// a launch stopped part-way through folds again.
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

  // ---------------------------------------------------------------------------
  // The record
  // ---------------------------------------------------------------------------

  static Future<void>? _folding;

  static Future<SharedPreferences> _prefs() async {
    final prefs = await SharedPreferences.getInstance();
    // One fold at a time: a caller arriving mid-fold waits for it rather than
    // folding the same keys over a record that has moved on since.
    while (_legacyKeys(prefs).isNotEmpty) {
      await (_folding ??= _fold(prefs).whenComplete(() => _folding = null));
    }
    return prefs;
  }

  /// The record. One that can't be read throws rather than starting over:
  /// starting over would forget an interrupted recovery.
  static Map<String, dynamic> _read(SharedPreferences prefs) {
    final raw = prefs.get(storageKey);
    if (raw == null) return {'version': version};
    final Object? decoded;
    try {
      decoded = raw is String ? jsonDecode(raw) : null;
    } on FormatException {
      throw const FormatException('The recovery ledger can\'t be read.');
    }
    if (decoded is! Map || decoded['version'] != version) {
      throw const FormatException('The recovery ledger can\'t be read.');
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

  /// Moves every old key into the record. An old key's value replaces the
  /// record's: only an older app writes one, after anything this record
  /// holds. The record is saved before any old key goes, so a fold the app
  /// stops in leaves both, and the next one gives the same record.
  static Future<void> _fold(SharedPreferences prefs) async {
    final keys = _legacyKeys(prefs);
    if (keys.isEmpty) return;
    final record = _read(prefs);
    for (final key in keys) {
      final value = prefs.get(key);
      if (key == _legacyIdKeys) {
        if (value == true) {
          record[_idKeysField] = true;
        } else {
          record.remove(_idKeysField);
        }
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
        if (value == true) {
          section[step.field] = true;
        } else {
          section.remove(step.field);
        }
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
    if (!await prefs.setString(storageKey, jsonEncode(record))) {
      throw StateError('Could not save the recovery ledger.');
    }
    for (final key in keys) {
      await prefs.remove(key);
    }
  }
}

class _LegacyOwnerKey {
  _LegacyOwnerKey.flag(OwnerStep this.step, this.owner) : journal = null;
  _LegacyOwnerKey.journal(OwnerJournal this.journal, this.owner) : step = null;

  final OwnerStep? step;
  final OwnerJournal? journal;

  /// The owner the rest of the key names, null for the unowned cache.
  final String? Function(String suffix) owner;
}
