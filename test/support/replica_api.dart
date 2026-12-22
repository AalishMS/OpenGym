import 'dart:convert';

import 'package:gymapp/utils/training_block_identity.dart';
import 'package:http/http.dart' as http;

/// The OpenGym account the replica serves, and the split and plan the sync
/// tests start from.
const owner = '00000000-0000-4000-8000-000000000001';
const splitId = '00000000-0000-4000-8000-000000000002';
const planId = '00000000-0000-4000-8000-000000000003';
final stamp = DateTime.utc(2026, 1, 1);

class ReplicaApi {
  final requests = <http.Request>[];

  /// How many rows each table's GETs have returned, by table.
  final served = <String, int>{};
  final tables = <String, List<Map<String, dynamic>>>{};
  Future<http.Response?> Function(http.Request)? intercept;
  String userId = owner;

  /// 3 models a server without the block lifecycle migration: activation
  /// refuses header 4 and block rows have no duration clock column. 4 models
  /// the server with it, and 5 one that can also fence off apps which would
  /// erase the settings nested in exercises.
  int serverSchema = 3;

  /// The account's `minimum_training_schema`; null until it is first activated.
  int? accountSchema;

  int headerSchema(http.Request request) =>
      int.tryParse(request.headers['x-opengym-training-schema'] ?? '') ?? 0;

  http.Response failure(int status, String code, String message, [String? d]) =>
      http.Response(
        jsonEncode({'code': code, 'message': message, 'details': d}),
        status,
      );

  /// The PT426 fence every request passes through on the real server.
  http.Response? guard(http.Request request) {
    final minimum = accountSchema;
    if (request.url.path.startsWith('/rest/') &&
        minimum != null &&
        headerSchema(request) < minimum) {
      return failure(426, 'PT426', 'Update OpenGym to sync this account');
    }
    return null;
  }

  http.Response rpc(http.Request request) {
    final name = request.url.pathSegments.last;
    if (name == 'activate_training_schema') {
      final header = headerSchema(request);
      if (header < 1 || header > serverSchema) {
        return failure(426, 'PT426', 'Update OpenGym to prepare training data');
      }
      accountSchema = header > (accountSchema ?? 0) ? header : accountSchema;
      return http.Response('$header', 200);
    }
    if (name == 'delete_training_block') return deleteBlock(request);
    if (name == 'sync_clock') {
      return judgesEditTimes
          ? http.Response(
            jsonEncode(
              (clockAfterWrites
                      ? serverNow().toUtc().add(
                        Duration(microseconds: _writes + 1),
                      )
                      : serverNow())
                  .toIso8601String(),
            ),
            200,
          )
          : failure(404, 'PGRST202', 'Could not find public.sync_clock');
    }
    return http.Response('null', 200);
  }

  /// Whether `sync_clock` reads later than every `server_seq` stamped so far,
  /// as the real one does: it is read under the account lock every write
  /// holds until it commits. Off, it answers [serverNow] exactly, which the
  /// clock-offset tests measure against; every `server_seq` is then a little
  /// later, so a full pull's cursor (capped at the clock) is read again.
  bool clockAfterWrites = false;

  /// What `now()` is inside the server's procedures.
  DateTime Function() serverNow = () => DateTime.utc(2026, 11, 16, 12);

  /// Models `20261203130000_server_clock_conflicts.sql`: `sync_clock` answers
  /// with [serverNow]; every write is stamped `server_seq` from it; a row's
  /// `accepted_at` (and a block's `planned_week_count_accepted_at`) is set
  /// only when an edit (or length) is accepted; an edit's time is the earlier
  /// of its stamp and that acceptance (for an upload, [serverNow]); exercise
  /// definitions follow their own trigger; and the `data` keys an upload
  /// leaves out are kept. Off, the replica is the server before that
  /// migration.
  bool judgesEditTimes = false;
  int _writes = 0;

  /// One write's `server_seq`: later than every earlier one, in the fixed
  /// width PostgREST prints, so string order is time order.
  String nextSequence() {
    final at = serverNow().toUtc().add(Duration(microseconds: ++_writes));
    final whole = at.toIso8601String().substring(0, 19);
    final micros = (at.millisecond * 1000 + at.microsecond).toString();
    return '$whole.${micros.padLeft(6, '0')}+00:00';
  }

  /// When the edit in [row] was made, as the server judges it. [stored] is
  /// the stored row, [incoming] an upload. Without [judgesEditTimes] it is
  /// the stamp as sent.
  DateTime? editTime(
    Map<String, dynamic> row, {
    required bool incoming,
    String column = 'updated_at',
    String accepted = 'accepted_at',
  }) {
    final stamp = ts(row[column]);
    if (!judgesEditTimes || stamp == null) return stamp;
    final limit =
        incoming ? serverNow() : ts(row[accepted]) ?? ts(row['server_seq']);
    return limit != null && limit.isBefore(stamp) ? limit : stamp;
  }

  /// Whether [row] differs from [old] in anything but the server's columns.
  bool edits(Map<String, dynamic> row, Map<String, dynamic> old) {
    const own = {'server_seq', 'accepted_at', 'planned_week_count_accepted_at'};
    Map<String, dynamic> strip(Map<String, dynamic> r) => {
      for (final e in r.entries)
        if (!own.contains(e.key)) e.key: e.value,
    };
    return jsonEncode(strip(row)) != jsonEncode(strip(old));
  }

  bool olderEdit(Map<String, dynamic> row, Map<String, dynamic> old) =>
      editTime(row, incoming: true)!.isBefore(editTime(old, incoming: false)!);

  /// `keep_exercise_definition`: an explicit merge is sticky, a new merge
  /// wins, and otherwise the newer edit wins.
  ({Map<String, dynamic> row, bool kept}) keepDefinition(
    Map<String, dynamic> old,
    Map<String, dynamic> row,
  ) {
    final oldMerged = (old['data'] as Map)['mergedIntoId'] != null;
    final newMerged = (row['data'] as Map)['mergedIntoId'] != null;
    if (oldMerged && !newMerged) return (row: old, kept: true);
    if (!oldMerged && newMerged) return (row: row, kept: false);
    return olderEdit(row, old)
        ? (row: old, kept: true)
        : (row: row, kept: false);
  }

  DateTime? ts(Object? value) =>
      value == null ? null : DateTime.parse(value as String).toUtc();
  Map<String, dynamic>? byId(String table, Object? id) =>
      (tables[table] ?? const <Map<String, dynamic>>[])
          .where((r) => r['id'] == id)
          .firstOrNull;

  http.Response deleteBlock(http.Request request) {
    if ((accountSchema ?? 0) < 4) {
      return failure(426, 'PT426', 'Update OpenGym to delete training blocks');
    }
    final target = (jsonDecode(request.body) as Map)['target'];
    final blocks = tables.putIfAbsent('training_blocks', () => []);
    final weeks = tables.putIfAbsent('training_weeks', () => []);
    final found =
        blocks
            .where((b) => b['id'] == target && b['user_id'] == userId)
            .firstOrNull;
    if (found == null) return http.Response('null', 200);
    final mine =
        weeks
            .where((w) => w['block_id'] == target && w['user_id'] == userId)
            .toList();
    if (found['deleted_at'] == null) {
      final split = (tables['splits'] ?? []).where(
        (r) => r['id'] == found['split_id'] && r['user_id'] == userId,
      );
      if (split.any((r) => r['deleted_at'] != null)) {
        return failure(409, 'PT409', 'unavailable', 'split_deleted');
      }
      if (!blocks.any(
        (b) =>
            b['split_id'] == found['split_id'] &&
            b['user_id'] == userId &&
            b['deleted_at'] == null &&
            b['id'] != target,
      )) {
        return failure(409, 'PT409', 'keeps one block', 'last_block');
      }
      final ids = mine.map((w) => w['id']).toSet();
      final used =
          (tables['workout_sessions'] ?? []).any(
            (r) =>
                r['user_id'] == userId &&
                r['deleted_at'] == null &&
                ids.contains(r['training_week_id']),
          ) ||
          (tables['workout_progress'] ?? []).any(
            (r) =>
                r['user_id'] == userId &&
                r['deleted_at'] == null &&
                ids.contains(r['active_week_id']),
          );
      if (used) return failure(409, 'PT409', 'in use', 'in_use');
      // deleted_at = stamp, updated_at = greatest(updated_at, stamp)
      final stamp = serverNow();
      for (final row in [
        found,
        ...mine.where((w) => w['deleted_at'] == null),
      ]) {
        final before = ts(row['updated_at']);
        row['deleted_at'] = stamp.toIso8601String();
        row['updated_at'] =
            (before != null && before.isAfter(stamp) ? before : stamp)
                .toIso8601String();
        row['server_seq'] = '${DateTime.utc(2026, 11, 16, 12, 0, 1)}'
            .replaceFirst(' ', 'T');
      }
    }
    return http.Response(
      jsonEncode({
        'block': found,
        'weeks': [...mine]
          ..sort((a, b) => (a['number'] as int) - (b['number'] as int)),
      }),
      200,
    );
  }

  /// `keep_newest_row` for blocks: the duration resolves on its own clock at
  /// schema 4 and by the larger count before it. Returns the row to store.
  /// An omitted clock column is the stored clock, so it ties. `kept` says the
  /// stored row won; the row returned is then a copy of it carrying the merged
  /// duration the real trigger writes onto it, so the caller must compare it
  /// with the stored row to know whether anything changed.
  ({Map<String, dynamic> row, bool kept}) mergeBlock(
    Map<String, dynamic> old,
    Map<String, dynamic> incoming,
  ) {
    final row = Map<String, dynamic>.from(incoming);
    // The tombstone is sticky and returns before the duration is merged.
    if (old['deleted_at'] != null && row['deleted_at'] == null) {
      return (row: old, kept: true);
    }
    final oldCount = old['planned_week_count'] as int?;
    final newCount = row['planned_week_count'] as int?;
    if (serverSchema >= 4) {
      if (!row.containsKey('planned_week_count_updated_at')) {
        row['planned_week_count_updated_at'] =
            old['planned_week_count_updated_at'];
      }
      final past = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      DateTime clock(Map<String, dynamic> r, {required bool incoming}) =>
          editTime(
            r,
            incoming: incoming,
            column: 'planned_week_count_updated_at',
            accepted: 'planned_week_count_accepted_at',
          ) ??
          past.subtract(const Duration(days: 365000));
      final oldClock = clock(old, incoming: false);
      // A clock left as stored (an older app omits it) ties with it.
      final newClock =
          row['planned_week_count_updated_at'] ==
                  old['planned_week_count_updated_at']
              ? oldClock
              : clock(row, incoming: true);
      if (newCount == null ||
          (oldCount != null && oldClock.isAfter(newClock))) {
        row['planned_week_count'] = oldCount;
        row['planned_week_count_updated_at'] =
            old['planned_week_count_updated_at'];
        row['planned_week_count_accepted_at'] =
            old['planned_week_count_accepted_at'];
      } else if (oldCount != null && oldClock == newClock) {
        row['planned_week_count'] = oldCount > newCount ? oldCount : newCount;
        row['planned_week_count_accepted_at'] =
            old['planned_week_count_accepted_at'];
      } else if (judgesEditTimes &&
          row['planned_week_count_updated_at'] !=
              old['planned_week_count_updated_at']) {
        row['planned_week_count_accepted_at'] = nextSequence();
      } else {
        row['planned_week_count_accepted_at'] =
            old['planned_week_count_accepted_at'];
      }
    } else {
      // greatest() ignores nulls.
      row['planned_week_count'] =
          oldCount == null
              ? newCount
              : newCount == null
              ? oldCount
              : (oldCount > newCount ? oldCount : newCount);
    }
    final kept =
        !(old['deleted_at'] == null && row['deleted_at'] != null) &&
        olderEdit(row, old);
    final result = kept ? Map<String, dynamic>.from(old) : row;
    // The stored row carries the merged duration too when it is the row kept.
    result['planned_week_count'] = row['planned_week_count'];
    if (serverSchema >= 4) {
      result['planned_week_count_updated_at'] =
          row['planned_week_count_updated_at'];
      if (row.containsKey('planned_week_count_accepted_at')) {
        result['planned_week_count_accepted_at'] =
            row['planned_week_count_accepted_at'];
      }
    }
    return (row: result, kept: kept);
  }

  /// `keep_newest_row` for every other table: a stored tombstone is sticky, a
  /// tombstone wins over a live row, then the newer `updated_at` wins and
  /// progress adds its revision rules. Returns the row to store, which is
  /// [old] itself when the incoming write loses.
  ({Map<String, dynamic> row, bool kept}) keepNewest(
    String table,
    Map<String, dynamic> old,
    Map<String, dynamic> row,
  ) {
    if (table == 'split_preferences') {
      final loses = olderEdit(row, old);
      return (row: loses ? old : row, kept: loses);
    }
    if (old['deleted_at'] != null && row['deleted_at'] == null) {
      return (row: old, kept: true);
    }
    if (old['deleted_at'] == null && row['deleted_at'] != null) {
      return (row: row, kept: false);
    }
    if (olderEdit(row, old)) return (row: old, kept: true);
    if (table == 'workout_progress') {
      Map<String, dynamic> without(Map<String, dynamic> r) => {
        for (final e in r.entries)
          if (e.key != 'available_week_ids' && e.key != 'server_seq')
            e.key: e.value,
      };
      if (old['available_week_ids'] == null &&
          row['available_week_ids'] != null &&
          jsonEncode(without(row)) == jsonEncode(without(old))) {
        return (row: row, kept: false);
      }
      if (row['revision'] ==
          initialProgressRevision(
            row['split_id'] as String,
            row['plan_id'] as String,
          )) {
        return (row: old, kept: true);
      }
      if (editTime(row, incoming: true) == editTime(old, incoming: false) &&
          (row['revision'] as String).compareTo(old['revision'] as String) <
              0) {
        return (row: old, kept: true);
      }
    }
    return (row: row, kept: false);
  }

  /// The `split_id` foreign key of plans and sessions (and the training
  /// tables' own check), which the real tables have. Off by default, as most
  /// tests seed children without their split.
  bool enforceSplitForeignKey = false;

  /// `enforce_split_limit`: an account keeps at most five live splits. The
  /// first version of the trigger raises it as P0001.
  String? splitLimitViolation(
    Map<String, dynamic>? old,
    Map<String, dynamic> row,
  ) {
    if (row['deleted_at'] != null) return null;
    if (old != null && old['deleted_at'] == null) return null;
    final live =
        (tables['splits'] ?? const <Map<String, dynamic>>[])
            .where(
              (r) =>
                  r['user_id'] == row['user_id'] &&
                  r['deleted_at'] == null &&
                  r['id'] != row['id'],
            )
            .length;
    return live >= 5 ? 'A user can have at most 5 active splits' : null;
  }

  /// A rejected write the way PostgREST reports a raised check_violation.
  http.Response checkViolation(String message) =>
      failure(400, '23514', message);

  /// `check_training_parent`: live children cannot sit under deleted parents,
  /// and every parent must exist and belong to the same account and split.
  String? parentViolation(String table, Map<String, dynamic> row) {
    if (table != 'training_blocks' &&
        table != 'training_weeks' &&
        table != 'workout_progress') {
      return null;
    }
    final live = row['deleted_at'] == null;
    final split = byId('splits', row['split_id']);
    if (split == null ||
        split['user_id'] != row['user_id'] ||
        (live && split['deleted_at'] != null)) {
      return 'Training split is unavailable';
    }
    if (table == 'training_weeks') {
      final block = byId('training_blocks', row['block_id']);
      if (block == null ||
          block['user_id'] != row['user_id'] ||
          block['split_id'] != row['split_id'] ||
          (live && block['deleted_at'] != null)) {
        return 'Training block is unavailable';
      }
    } else if (table == 'workout_progress') {
      final plan = byId('workout_plans', row['plan_id']);
      if (plan == null ||
          plan['user_id'] != row['user_id'] ||
          plan['split_id'] != row['split_id'] ||
          (live && plan['deleted_at'] != null)) {
        return 'Progress plan is unavailable';
      }
      final week = byId('training_weeks', row['active_week_id']);
      if (week == null ||
          week['user_id'] != row['user_id'] ||
          week['split_id'] != row['split_id'] ||
          (live && week['deleted_at'] != null)) {
        return 'Progress week is unavailable';
      }
    }
    return null;
  }

  /// `check_available_weeks`.
  String? availableViolation(Map<String, dynamic> row) {
    final ids = (row['available_week_ids'] as List?)?.cast<String?>();
    if (ids == null) return null;
    if (ids.contains(null) ||
        ids.length != ids.toSet().length ||
        !ids.contains(row['active_week_id'])) {
      return 'Invalid available training weeks';
    }
    for (final id in ids) {
      final week = byId('training_weeks', id);
      if (week == null ||
          week['split_id'] != row['split_id'] ||
          week['user_id'] != row['user_id']) {
        return 'Available weeks belong to another split or account';
      }
    }
    return null;
  }

  /// `link_session`. At schema 4 as amended: a tombstone is pinned to the
  /// stored link; when a live session moves out of a tombstoned week its
  /// incoming completion evidence replaces the stored one, but only if it is
  /// the stored evidence pointed at the new week; in every other update the
  /// stored evidence is kept. An unmigrated server (schema 3) runs the original
  /// trigger of migration 20261028072415: no pin, the stored evidence always
  /// replaces the incoming one, and the link is validated against that.
  /// [storedForInsert] is the stored row the BEFORE INSERT pass looks up
  /// by id. Returns the row to store, or the reason it is rejected.
  (Map<String, dynamic>?, String?) linkSession(
    Map<String, dynamic>? old,
    Map<String, dynamic> row, {
    Map<String, dynamic>? storedForInsert,
  }) {
    if (accountSchema == null) return (row, null);
    String bad(String message) => message;
    row = Map<String, dynamic>.from(row);
    // A tombstone never moves a session: when a stored row already has a link
    // and the tombstone names another week (in the column or in its data), it
    // is pinned to the stored link, week number and evidence, in the BEFORE
    // INSERT pass of an upsert too, which looks the stored row up by id.
    final stored = old ?? storedForInsert;
    if (serverSchema >= 4 &&
        stored != null &&
        row['deleted_at'] != null &&
        stored['training_week_id'] != null) {
      final incomingData = row['data'] as Map;
      if (row['training_week_id'] != stored['training_week_id'] ||
          (incomingData['trainingWeekId'] != null &&
              incomingData['trainingWeekId'] != stored['training_week_id'])) {
        final storedData = stored['data'] as Map;
        final pinned = Map<String, dynamic>.from(incomingData);
        row['training_week_id'] = stored['training_week_id'];
        row['week_number'] = stored['week_number'];
        pinned['trainingWeekId'] = stored['training_week_id'];
        pinned['weekNumber'] = stored['week_number'];
        if (!storedData.containsKey('completionTransition')) {
          pinned.remove('completionTransition');
        } else {
          pinned['completionTransition'] = storedData['completionTransition'];
        }
        row['data'] = pinned;
      }
    }
    if ((row['week_number'] as int) < 1) {
      return (null, bad('Invalid legacy training week'));
    }
    final data = Map<String, dynamic>.from(row['data'] as Map);
    if ((data['trainingSchemaVersion'] ?? '1').toString() != '1') {
      return (null, bad('Unsupported training schema version'));
    }
    if (data['splitId'] != null && data['splitId'] != row['split_id']) {
      return (null, bad('Conflicting session split'));
    }
    if (data['planId'] != null && data['planId'] != row['plan_id']) {
      return (null, bad('Conflicting session plan'));
    }
    if (data['trainingWeekId'] != null) {
      if (row['training_week_id'] != null &&
          row['training_week_id'] != data['trainingWeekId']) {
        return (null, bad('Conflicting session week'));
      }
      row['training_week_id'] = data['trainingWeekId'];
    }
    final parent = byId('training_weeks', row['training_week_id']);
    if (parent == null) return (null, bad('No data found'));
    if (parent['user_id'] != row['user_id'] ||
        parent['split_id'] != row['split_id'] ||
        parent['number'] != row['week_number'] ||
        (row['deleted_at'] == null && parent['deleted_at'] != null)) {
      return (null, bad('Conflicting or deleted session week'));
    }
    if (row['plan_id'] != null) {
      final plan = byId('workout_plans', row['plan_id']);
      if (plan != null &&
          (plan['user_id'] != row['user_id'] ||
              plan['split_id'] != row['split_id'])) {
        return (null, bad('Conflicting session plan owner or split'));
      }
    }
    data['trainingSchemaVersion'] = 1;
    data['trainingWeekId'] = row['training_week_id'];
    data['splitId'] = row['split_id'];
    data['planId'] = row['plan_id'];
    if (old != null) {
      final oldData = old['data'] as Map?;
      final oldEvidence = oldData?['completionTransition'];
      final movedOutOfDeletedWeek =
          serverSchema >= 4 &&
          old['training_week_id'] != row['training_week_id'] &&
          byId('training_weeks', old['training_week_id'])?['deleted_at'] !=
              null;
      if (oldEvidence != null) {
        if (movedOutOfDeletedWeek && oldEvidence is Map) {
          // A rescue: the incoming evidence is kept, but only when it is the
          // stored evidence pointed at the new week.
          Object? weekless(Object? e) =>
              e is! Map
                  ? null
                  : jsonEncode(
                    Map.fromEntries(
                      e.entries
                          .where(
                            (x) =>
                                x.key != 'sourceWeekId' &&
                                x.key != 'nextWeekId',
                          )
                          .toList()
                        ..sort((a, b) => '${a.key}'.compareTo('${b.key}')),
                    ),
                  );
          final incoming = data['completionTransition'];
          if (incoming is! Map || weekless(incoming) != weekless(oldEvidence)) {
            return (null, bad('Invalid completion evidence'));
          }
        } else {
          data['completionTransition'] = oldEvidence;
        }
      }
    }
    final evidence = data['completionTransition'];
    if (evidence != null) {
      if (evidence is! Map ||
          evidence['sourceWeekId'] != row['training_week_id'] ||
          evidence['resultRevision'] != row['id'] ||
          evidence['expectedRevision'] == null ||
          evidence['committedAt'] == null ||
          (data['isCompleted'] ?? true) != true) {
        return (null, bad('Invalid completion evidence'));
      }
      if (evidence['nextWeekId'] != null) {
        final target = byId('training_weeks', evidence['nextWeekId']);
        if (target == null) return (null, bad('No data found'));
        if (target['block_id'] != parent['block_id'] ||
            target['split_id'] != parent['split_id'] ||
            target['id'] == parent['id']) {
          return (null, bad('Invalid completion target'));
        }
      }
    }
    return ({...row, 'data': data}, null);
  }

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    if (request.url.path.endsWith('/user')) {
      return http.Response(
        jsonEncode({
          'id': userId,
          'aud': 'authenticated',
          'role': 'authenticated',
          'email': 'a@example.com',
          'created_at': stamp.toIso8601String(),
          'app_metadata': {},
          'user_metadata': {},
        }),
        200,
      );
    }
    final override = await intercept?.call(request);
    if (override != null) return override;
    final fenced = guard(request);
    if (fenced != null) return fenced;
    if (request.url.path.contains('/rpc/')) return rpc(request);
    final table = request.url.pathSegments.last;
    final rows = tables.putIfAbsent(table, () => []);
    if (request.method == 'GET') {
      final q = request.url.queryParameters;
      // The column arrives with 20261203130000.
      if (!judgesEditTimes &&
          (q['select'] ?? '').split(',').contains('accepted_at')) {
        return failure(400, '42703', 'column accepted_at does not exist');
      }
      var result = rows.where((r) => r['user_id'] == userId).toList();
      for (final key in ['id', 'user_id', 'block_id', 'server_seq']) {
        final filter = q[key];
        if (filter == null) continue;
        final dot = filter.indexOf('.');
        final op = filter.substring(0, dot);
        final value = filter.substring(dot + 1);
        if (op == 'in') {
          final ids =
              value
                  .substring(1, value.length - 1)
                  .split(',')
                  .map((v) => v.replaceAll('"', ''))
                  .toSet();
          result = result.where((r) => ids.contains('${r[key]}')).toList();
          continue;
        }
        result =
            result.where((r) {
              final cmp = '${r[key]}'.compareTo(value);
              return op == 'eq'
                  ? cmp == 0
                  : op == 'gt'
                  ? cmp > 0
                  : cmp >= 0;
            }).toList();
      }
      final or = q['or'];
      if (or != null) {
        final seq = RegExp(r'server_seq.gt.([^,]+)').firstMatch(or)?.group(1);
        final id = RegExp(r'id.gt.([^),]+)').firstMatch(or)?.group(1);
        if (seq != null && id != null) {
          result =
              result
                  .where(
                    (r) =>
                        '${r['server_seq']}'.compareTo(seq) > 0 ||
                        ('${r['server_seq']}' == seq &&
                            '${r['id']}'.compareTo(id) > 0),
                  )
                  .toList();
        }
      }
      final sort = q['order'] ?? 'id.asc';
      result.sort((a, b) {
        if (sort.startsWith('server_seq')) {
          final cmp = '${a['server_seq']}'.compareTo('${b['server_seq']}');
          if (cmp != 0) return sort.contains('server_seq.desc') ? -cmp : cmp;
        }
        final cmp = '${a['id'] ?? a['user_id']}'.compareTo(
          '${b['id'] ?? b['user_id']}',
        );
        return sort.contains('id.desc') || sort.contains('user_id.desc')
            ? -cmp
            : cmp;
      });
      final count = int.tryParse(q['limit'] ?? '') ?? 1000;
      served.update(
        table,
        (n) => n + result.take(count).length,
        ifAbsent: () => result.take(count).length,
      );
      return http.Response(
        jsonEncode([
          for (final row in result.take(count)) project(row, q['select']),
        ]),
        200,
      );
    }
    if (request.method == 'POST') {
      final value = jsonDecode(request.body);
      final incoming = value is List ? value : [value];
      // One statement: a row refused anywhere in an array stores none of it.
      final before = List.of(rows);
      final response = upsert(request, table, rows, incoming);
      if (response.statusCode >= 300) {
        rows
          ..clear()
          ..addAll(before);
      }
      return response;
    }
    return http.Response('[]', 200);
  }

  /// PostgREST's `select`: the columns named, `*` for all, and `col::text`
  /// for a column cast to text (JSON as its text, under the column's name).
  Map<String, dynamic> project(Map<String, dynamic> row, String? select) {
    if (select == null || select == '*') return row;
    return {
      for (final column in select.split(','))
        if (column.endsWith('::text'))
          column.substring(0, column.length - 6): switch (row[column.substring(
            0,
            column.length - 6,
          )]) {
            null => null,
            final String text => text,
            final other => jsonEncode(other),
          }
        else
          column: row[column],
    };
  }

  /// The upsert of [incoming] into [rows], row by row as the triggers run.
  /// An array is sent with the `columns` PostgREST's client adds: the union
  /// of its rows' keys, a key a row lacks taken as null. Without it, rows
  /// must all have the same keys.
  http.Response upsert(
    http.Request request,
    String table,
    List<Map<String, dynamic>> rows,
    List<dynamic> incoming,
  ) {
    final columns =
        request.url.queryParameters['columns']
            ?.split(',')
            .map((c) => c.replaceAll('"', ''))
            .toList();
    if (incoming.length > 1 && columns == null) {
      final keys = (incoming.first as Map).keys.toSet();
      if (incoming.any(
        (r) =>
            (r as Map).keys.toSet().length != keys.length ||
            !r.keys.toSet().containsAll(keys),
      )) {
        return failure(400, 'PGRST102', 'All object keys must match');
      }
    }
    {
      final saved = <Map<String, dynamic>>[];
      for (final item in incoming) {
        final row = {
          for (final column in columns ?? const <String>[]) column: null,
          ...Map<String, dynamic>.from(item as Map),
        };
        final key = table == 'split_preferences' ? 'user_id' : 'id';
        if (table == 'training_blocks' &&
            serverSchema < 4 &&
            row.containsKey('planned_week_count_updated_at')) {
          return failure(
            400,
            'PGRST204',
            "Could not find the 'planned_week_count_updated_at' column",
          );
        }
        final old = rows.where((r) => r[key] == row[key]).firstOrNull;
        // BEFORE INSERT: the incoming row is validated first, even when it
        // then loses last-write-wins or hits a conflict.
        var incoming = row;
        if (table == 'workout_sessions') {
          final (linked, reason) = linkSession(null, row, storedForInsert: old);
          if (reason != null) return checkViolation(reason);
          incoming = linked!;
        }
        if (table == 'splits') {
          final limit = splitLimitViolation(old, incoming);
          if (limit != null) return failure(400, 'P0001', limit);
        }
        if (enforceSplitForeignKey &&
            (table == 'workout_plans' || table == 'workout_sessions') &&
            byId('splits', incoming['split_id']) == null) {
          return failure(
            409,
            '23503',
            'insert or update on table "$table" violates foreign key '
                'constraint "${table}_split_id_fkey"',
          );
        }
        final insertViolation =
            parentViolation(table, incoming) ??
            (table == 'workout_progress' ? availableViolation(incoming) : null);
        if (insertViolation != null) return checkViolation(insertViolation);
        if ((request.headers['Prefer'] ?? '').contains(
              'resolution=ignore-duplicates',
            ) &&
            old != null) {
          continue;
        }
        var stored = incoming;
        var changed = true;
        var kept = false;
        if (old != null) {
          // BEFORE UPDATE: a_training_lww first. At schema 4 a write which
          // loses is a silent no-op, and the parents are not checked again
          // unless the trigger's merged duration changed the stored row. An
          // unmigrated server returns the stored row from the trigger and the
          // link and parent checks still run on it, so they can raise.
          // exercise_definitions has no such trigger and is overwritten.
          final result =
              table == 'training_blocks'
                  ? mergeBlock(old, incoming)
                  : table == 'exercise_definitions'
                  ? (judgesEditTimes
                      ? keepDefinition(old, incoming)
                      : (row: incoming, kept: false))
                  : keepNewest(table, old, incoming);
          stored = result.row;
          kept = result.kept;
          // Keys of `data` the upload leaves out are kept from the stored row.
          if (judgesEditTimes &&
              !result.kept &&
              stored['data'] is Map &&
              old['data'] is Map) {
            stored = {
              ...stored,
              'data': {...old['data'] as Map, ...stored['data'] as Map},
            };
          }
          changed = !result.kept || jsonEncode(stored) != jsonEncode(old);
          if (!changed && serverSchema >= 4) {
            saved.add(stored);
            continue;
          }
          // b_link_training_week, b_training_parent, c_available_weeks.
          if (table == 'workout_sessions') {
            final (linked, reason) = linkSession(old, stored);
            if (reason != null) return checkViolation(reason);
            stored = linked!;
          }
          final violation =
              parentViolation(table, stored) ??
              (table == 'workout_progress' ? availableViolation(stored) : null);
          if (violation != null) return checkViolation(violation);
        }
        stored = Map<String, dynamic>.from(stored);
        if (!judgesEditTimes) {
          stored['server_seq'] =
              stamp.add(const Duration(days: 1)).toIso8601String();
        } else if (old == null) {
          // a_accept_insert.
          stored['accepted_at'] = nextSequence();
          if (table == 'training_blocks' &&
              stored['planned_week_count_updated_at'] != null) {
            stored['planned_week_count_accepted_at'] = stored['accepted_at'];
          }
          stored['server_seq'] = nextSequence();
        } else {
          // keep_newest_row stamps an accepted edit; the server owns the
          // column, so anything else keeps the stored value.
          stored['accepted_at'] =
              !kept && edits(stored, old) ? nextSequence() : old['accepted_at'];
          // touch_server_seq: a write that changes nothing moves nothing.
          if (!edits(stored, old)) {
            saved.add(old);
            continue;
          }
          // A row stored before the migration is pinned to its last change
          // before server_seq moves.
          stored['accepted_at'] ??= old['server_seq'];
          if (table == 'training_blocks' &&
              stored['planned_week_count_accepted_at'] == null &&
              stored['planned_week_count_updated_at'] != null) {
            stored['planned_week_count_accepted_at'] = old['server_seq'];
          }
          stored['server_seq'] = nextSequence();
        }
        rows.removeWhere((r) => r[key] == row[key]);
        rows.add(stored);
        saved.add(stored);
      }
      return http.Response(jsonEncode(saved), 201);
    }
  }
}
