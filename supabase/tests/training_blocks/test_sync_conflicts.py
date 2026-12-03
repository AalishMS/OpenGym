"""Sync conflict checks (20261203130000) against the named, isolated loopback
database only. Needs the same PostgreSQL/PostgREST setup as test_api.py; see
README.md. Every case asserts on stored state.

CONFLICTS comes from ../conflict_cases.json, which test/sync_conflict_test.dart
runs too, so the SQL rules and the client's cannot drift apart. Times there are
minutes on one timeline: the first write is stored as it would be had it
arrived at its time (every trigger off), and the second is sent now, through
the rules. The other tests here stamp each write `skew - age` seconds from the
moment it is sent: skew is how far the writer's clock is off, age is how long
before sending the edit was made (an offline edit is old by the time it
arrives)."""
import datetime
import json
import os
import time
import unittest
import urllib.parse
import uuid

import psycopg

import test_api
from test_api import OWNER, PLAN, SPLIT, api, session_row, sql

HOUR = 3600
PG_PORT = int(test_api.os.environ.get('OPENGYM_TEST_PG_PORT', '55439'))

CASES = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'conflict_cases.json')
with open(CASES, encoding='utf-8') as cases_file:
    CONFLICTS = json.load(cases_file)['cases']


def utc_now():
    return datetime.datetime.now(datetime.timezone.utc)


def iso(moment):
    return moment.isoformat().replace('+00:00', 'Z')


def when(value):
    return datetime.datetime.fromisoformat(value.replace('Z', '+00:00'))


def stamp(skew=0, age=0, **_):
    return iso(utc_now() + datetime.timedelta(seconds=skew - age))


def case_stamp(write, origin):
    """The edit time a shared case's write sends: a current app stamps on the
    server's clock, an older one with its own, clockSkew off."""
    skew = write.get('clockSkew', 0) if write.get('app', 'current') == 'older' else 0
    return origin + datetime.timedelta(minutes=write['madeAt'] + skew)


def case_arrival(write, origin):
    return origin + datetime.timedelta(minutes=write.get('arrivesAt', write['madeAt']))


def raw_update(table, row_id, **columns):
    """Sets columns with every trigger off: how a row stored before
    20261203130000 looks (no acceptance times, an older server_seq)."""
    assignments = ', '.join(f'{column} = %s' for column in columns)
    with psycopg.connect(host='127.0.0.1', port=PG_PORT, dbname='opengym_training_blocks_test',
                         user=test_api.os.environ.get('USER', 'aalish'), autocommit=True) as connection:
        connection.execute('set session_replication_role = replica')
        connection.execute(f'update public.{table} set {assignments} where id = %s', [*columns.values(), row_id])


def upload_copy(row):
    """A stored row as a client uploads it, without the server's own columns."""
    return {k: v for k, v in row.items() if k not in ('server_seq', 'accepted_at', 'planned_week_count_accepted_at')}


def plan_row(name, updated, deleted=False, **data):
    body = {'id': PLAN, 'splitId': SPLIT, 'name': name, 'exercises': [], **data}
    return {'id': PLAN, 'user_id': OWNER, 'split_id': SPLIT, 'name': name, 'data': body,
            'updated_at': updated, 'deleted_at': updated if deleted else None}


class SyncConflictTest(unittest.TestCase):
    setUp = test_api.TrainingBlocksApiTest.setUp

    def activate(self, schema=4):
        status, body = api('rpc/activate_training_schema', 'POST', {}, schema=schema)
        self.assertEqual((status, body), (200, schema), body)

    def post(self, table, body, schema=4):
        status, result = api(table, 'POST', body, schema=schema)
        self.assertLess(status, 300, result)
        return result[0]

    def get(self, path, schema=4):
        status, rows = api(path, schema=schema)
        self.assertEqual(status, 200, rows)
        return rows

    def stored_plan(self):
        return self.get(f'workout_plans?id=eq.{PLAN}')[0]

    def test_conflict_table(self):
        self.assertTrue(CONFLICTS)
        for case in CONFLICTS:
            with self.subTest(case['name']):
                self.setUp()
                self.activate()
                first, second = case['first'], case['second']
                # The second write arrives now; the case's times count from an
                # origin placed so.
                origin = utc_now() - datetime.timedelta(minutes=second.get('arrivesAt', second['madeAt']))
                stored = plan_row('First', iso(case_stamp(first, origin)), first.get('deletes', False))
                accepted = iso(case_arrival(first, origin))
                raw_update('workout_plans', PLAN, name=stored['name'], data=json.dumps(stored['data']),
                           updated_at=stored['updated_at'], deleted_at=stored['deleted_at'],
                           accepted_at=accepted, server_seq=accepted)
                self.post('workout_plans', plan_row('Second', iso(case_stamp(second, origin)),
                                                    second.get('deletes', False)))
                stored = self.stored_plan()
                winner = case[case['winner']]
                self.assertEqual(stored['name'], case['winner'].capitalize(), case['name'])
                self.assertEqual(stored['deleted_at'] is not None, winner.get('deletes', False), case['name'])

    def test_an_old_client_with_a_fast_clock_reads_back_its_own_stamp(self):
        # 1.0.27 marks a row synced only when the stored row matches what it
        # sent. A clamped stamp would make it upload the row again every sync.
        self.activate()
        sent = plan_row('Fast', stamp(skew=HOUR))
        saved = self.post('workout_plans', sent)
        self.assertEqual(when(saved['updated_at']), when(sent['updated_at']))
        self.assertLess(when(saved['server_seq']), when(sent['updated_at']))
        # Uploading the same row again changes nothing it can see.
        again = self.post('workout_plans', sent)
        self.assertEqual((again['name'], when(again['updated_at'])), ('Fast', when(sent['updated_at'])))

    def test_a_future_duration_clock_does_not_win_forever(self):
        self.activate()
        block = self.get(f'training_blocks?split_id=eq.{SPLIT}')[0]
        far = stamp(skew=HOUR)
        self.post('training_blocks', {**block, 'planned_week_count': 8, 'planned_week_count_updated_at': far,
                                      'updated_at': far})
        time.sleep(0.05)
        now = stamp()
        self.post('training_blocks', {**block, 'planned_week_count': 3, 'planned_week_count_updated_at': now,
                                      'updated_at': now})
        self.assertEqual(self.get(f"training_blocks?id=eq.{block['id']}")[0]['planned_week_count'], 3)
        # A writer that leaves the clock out (an older app) still ties and keeps
        # the larger count, as before.
        stored = self.get(f"training_blocks?id=eq.{block['id']}")[0]
        legacy = {k: v for k, v in stored.items() if k not in ('planned_week_count_updated_at', 'server_seq')}
        self.post('training_blocks', {**legacy, 'planned_week_count': 5, 'updated_at': stamp()})
        self.assertEqual(self.get(f"training_blocks?id=eq.{block['id']}")[0]['planned_week_count'], 5)

    def test_a_row_pushed_late_with_an_older_stamp_is_still_pulled_by_cursor(self):
        self.activate()
        first = self.post('workout_sessions', session_row(1, updated_at=stamp()))
        cursor = max(r['server_seq'] for r in self.get('workout_sessions'))
        # A week-old offline edit arrives after another device's pull.
        late = self.post('workout_sessions', session_row(1, updated_at=stamp(age=7 * 24 * HOUR)))
        self.assertLess(when(late['updated_at']), when(first['updated_at']))
        pulled = self.get(f'workout_sessions?server_seq=gte.{urllib.parse.quote(cursor)}')
        self.assertIn(late['id'], [r['id'] for r in pulled])

    def test_server_seq_follows_the_write_not_the_start_of_its_transaction(self):
        # A transaction that began before another write committed, but wrote
        # after it, must not get an earlier server_seq: a reader whose cursor
        # reached the other write would never see it.
        self.activate()
        connection = psycopg.connect(host='127.0.0.1', port=PG_PORT,
                                     dbname='opengym_training_blocks_test',
                                     user=test_api.os.environ.get('USER', 'aalish'))
        try:
            connection.execute('begin')
            started = connection.execute('select now()').fetchone()[0]
            time.sleep(0.05)
            other = self.post('workout_sessions', session_row(2, updated_at=stamp()))
            mine = str(uuid.uuid4())
            row = session_row(2, session_id=mine)
            connection.execute(
                '''insert into public.workout_sessions(id,user_id,split_id,plan_id,plan_name,week_number,date,data,updated_at)
                   values(%s,%s,%s,%s,'Push',2,%s,%s::jsonb,%s)''',
                (mine, OWNER, SPLIT, PLAN, row['date'], json.dumps(row['data']), row['updated_at']))
            connection.execute('commit')
        finally:
            connection.close()
        stored = self.get(f'workout_sessions?id=eq.{mine}')[0]
        self.assertLess(started, when(other['server_seq']))
        self.assertGreater(when(stored['server_seq']), when(other['server_seq']))

    def test_newer_fields_survive_an_upload_from_an_older_app(self):
        self.activate()
        week = self.get(f'training_weeks?split_id=eq.{SPLIT}&number=eq.1')
        row = session_row(1, updated_at=stamp(age=60))
        row['data']['planExerciseIds'] = ['press', 'row']
        self.post('workout_sessions', row)
        # 1.0.22-1.0.25 upload the whole row without the field they do not know.
        older = session_row(1, session_id=row['id'], updated_at=stamp())
        older['data']['isCompleted'] = False
        self.assertNotIn('planExerciseIds', older['data'])
        saved = self.post('workout_sessions', older)
        self.assertEqual(saved['data']['planExerciseIds'], ['press', 'row'])
        self.assertIs(saved['data']['isCompleted'], False)
        self.assertEqual(len(week), 1)
        # A current app clears a field by sending it as null.
        cleared = session_row(1, session_id=row['id'], updated_at=stamp())
        cleared['data']['planExerciseIds'] = None
        self.assertIsNone(self.post('workout_sessions', cleared)['data']['planExerciseIds'])
        # An upload that loses keeps the stored row exactly.
        stale = session_row(1, session_id=row['id'], updated_at=stamp(age=HOUR))
        stale['data']['planExerciseIds'] = ['stale']
        self.assertIsNone(self.post('workout_sessions', stale)['data']['planExerciseIds'])

    def test_plan_and_exercise_rows_keep_unknown_keys_too(self):
        self.activate()
        self.post('workout_plans', plan_row('Push', stamp(), futureField={'kept': True}))
        time.sleep(0.05)
        saved = self.post('workout_plans', plan_row('Renamed', stamp()))
        self.assertEqual((saved['name'], saved['data']['futureField']), ('Renamed', {'kept': True}))
        definition = {'id': 'custom-press', 'name': 'Press', 'aliases': [], 'category': 'Custom',
                      'builtIn': False, 'mergedIntoId': None}
        self.post('exercise_definitions', {'user_id': OWNER, 'id': 'custom-press', 'updated_at': stamp(age=60),
                                           'data': {**definition, 'futureField': 1}})
        saved = self.post('exercise_definitions', {'user_id': OWNER, 'id': 'custom-press', 'updated_at': stamp(),
                                                   'data': {**definition, 'name': 'Bench'}})
        self.assertEqual((saved['data']['name'], saved['data']['futureField']), ('Bench', 1))
        # The exercise clock is judged like every other row's.
        far = self.post('exercise_definitions', {'user_id': OWNER, 'id': 'custom-press',
                                                 'updated_at': stamp(skew=HOUR),
                                                 'data': {**definition, 'name': 'Fast'}})
        self.assertEqual(far['data']['name'], 'Fast')
        time.sleep(0.05)
        later = self.post('exercise_definitions', {'user_id': OWNER, 'id': 'custom-press', 'updated_at': stamp(),
                                                   'data': {**definition, 'name': 'Later'}})
        self.assertEqual(later['data']['name'], 'Later')

    def test_preferences_follow_the_same_edit_times(self):
        self.activate()
        self.post('split_preferences', {'user_id': OWNER, 'active_split_id': test_api.SECOND,
                                        'updated_at': stamp(skew=HOUR)})
        time.sleep(0.05)
        saved = self.post('split_preferences', {'user_id': OWNER, 'active_split_id': SPLIT, 'updated_at': stamp()})
        self.assertEqual(saved['active_split_id'], SPLIT)

    def test_sync_clock_reports_the_server_clock(self):
        self.activate()
        before = utc_now()
        status, value = api('rpc/sync_clock', 'GET', schema=4)
        after = utc_now()
        self.assertEqual(status, 200, value)
        self.assertLessEqual(before - datetime.timedelta(seconds=1), when(value))
        self.assertLessEqual(when(value), after + datetime.timedelta(seconds=1))
        # The account's schema fence applies to it like to every request.
        self.assertEqual(api('rpc/sync_clock', 'GET', schema=3)[0], 426)
        status, _ = api('rpc/sync_clock', 'GET', owner=test_api.OTHER, schema=1)
        self.assertEqual(status, 200)

    def test_a_rejected_row_reports_a_row_level_code(self):
        # The client sets aside a row the server rejects with SQLSTATE class 22
        # or 23 and uploads the rest; anything else stops the sync.
        self.activate()
        status, body = api('workout_sessions', 'POST', {**session_row(1), 'week_number': 0}, schema=4)
        self.assertEqual(status, 400)
        self.assertTrue(body['code'].startswith(('22', '23')), body)
        self.assertEqual(self.post('workout_plans', plan_row('Still fine', stamp()))['name'], 'Still fine')

    def test_a_reader_cursor_never_skips_a_write_that_commits_later(self):
        # A transaction starts before a reader pulls, but writes and commits
        # after it. The reader's cursor reached everything committed at the
        # time; the late write must still sort after that cursor, or the next
        # incremental pull (server_seq > cursor) never returns it. With
        # server_seq = now() (the transaction's start) it sorts before.
        self.activate()
        writer = psycopg.connect(host='127.0.0.1', port=PG_PORT, dbname='opengym_training_blocks_test',
                                 user=test_api.os.environ.get('USER', 'aalish'))
        try:
            writer.execute('begin')
            writer.execute('select now()')
            time.sleep(0.05)
            self.post('workout_sessions', session_row(2, updated_at=stamp()))
            # The reader pulls and advances its cursor to the newest row it saw.
            cursor = max(r['server_seq'] for r in self.get('workout_sessions'))
            late = str(uuid.uuid4())
            row = session_row(2, session_id=late)
            writer.execute(
                '''insert into public.workout_sessions(id,user_id,split_id,plan_id,plan_name,week_number,date,data,updated_at)
                   values(%s,%s,%s,%s,'Push',2,%s,%s::jsonb,%s)''',
                (late, OWNER, SPLIT, PLAN, row['date'], json.dumps(row['data']), row['updated_at']))
            writer.execute('commit')
        finally:
            writer.close()
        pulled = self.get(f'workout_sessions?server_seq=gt.{urllib.parse.quote(cursor)}')
        self.assertEqual([r['id'] for r in pulled], [late])

    def test_an_upload_that_loses_or_changes_nothing_keeps_the_acceptance_time(self):
        self.activate()
        saved = self.post('workout_plans', plan_row('Push', stamp()))
        accepted = saved['accepted_at']
        self.assertIsNotNone(accepted)
        time.sleep(0.05)
        stale = self.post('workout_plans', plan_row('Stale', stamp(age=HOUR)))
        self.assertEqual((stale['name'], stale['accepted_at']), ('Push', accepted))
        # Nothing changed, so nothing moved: other devices do not pull it again.
        self.assertEqual(stale['server_seq'], saved['server_seq'])
        time.sleep(0.05)
        again = self.post('workout_plans', {**plan_row('Push', saved['updated_at'])})
        self.assertEqual((again['accepted_at'], again['server_seq']), (accepted, saved['server_seq']))
        # The server owns the column: an upload cannot set it.
        forged = self.post('workout_plans', {**plan_row('Forged', stamp()), 'accepted_at': '2099-01-01T00:00:00Z'})
        self.assertEqual(forged['name'], 'Forged')
        self.assertLess(when(forged['accepted_at']), when('2099-01-01T00:00:00Z'))

    def test_a_fast_stamp_is_judged_at_its_acceptance_not_at_later_writes(self):
        # A phone an hour fast edits the plan. A later upload that loses must
        # not move the time the fast edit counts as made, or an edit made in
        # between would lose.
        self.activate()
        self.post('workout_plans', plan_row('Fast', stamp(skew=HOUR)))
        time.sleep(0.2)
        between = stamp()
        time.sleep(0.2)
        self.post('workout_plans', plan_row('Stale', stamp(age=HOUR)))
        self.assertEqual(self.post('workout_plans', plan_row('Between', between))['name'], 'Between')

    def test_a_row_stored_before_the_migration_is_judged_at_its_last_change(self):
        # 1.0.27 on a phone an hour fast saved the plan before the migration:
        # its stamp is an hour ahead and it has no acceptance time, so its edit
        # counts as made at its server_seq. An upload that loses must not move
        # that, or B's edit, made after it, would lose when it arrives.
        self.activate()
        started = utc_now()
        raw_update('workout_plans', PLAN, name='Fast', updated_at=iso(started + datetime.timedelta(hours=1)),
                   server_seq=iso(started), accepted_at=None)
        time.sleep(0.2)
        made_by_b = stamp()
        time.sleep(0.2)
        stale = self.post('workout_plans', plan_row('Stale', stamp(age=HOUR)))
        self.assertEqual(stale['name'], 'Fast')
        self.assertEqual(when(stale['server_seq']), started)
        self.assertIsNone(stale['accepted_at'])
        self.assertEqual(self.post('workout_plans', plan_row('B', made_by_b))['name'], 'B')

    def test_a_length_stored_before_the_migration_keeps_its_time_through_a_rename(self):
        # A set 8 weeks before the migration with a clock an hour ahead. B
        # shortens offline after that; A then renames the block, which wins and
        # changes the row. The length's acceptance time is pinned to when it was
        # last changed, so B's shorter length still wins when it arrives.
        self.activate()
        block = self.get(f'training_blocks?split_id=eq.{SPLIT}')[0]
        started = utc_now()
        ahead = iso(started + datetime.timedelta(hours=1))
        raw_update('training_blocks', block['id'], planned_week_count=8, planned_week_count_updated_at=ahead,
                   updated_at=ahead, server_seq=iso(started), accepted_at=None,
                   planned_week_count_accepted_at=None)
        time.sleep(0.2)
        made_by_b = stamp()
        time.sleep(0.2)
        stored = upload_copy(self.get(f"training_blocks?id=eq.{block['id']}")[0])
        renamed = self.post('training_blocks', {**stored, 'name': 'Renamed', 'updated_at': stamp(skew=HOUR)})
        self.assertEqual((renamed['name'], renamed['planned_week_count']), ('Renamed', 8))
        self.assertEqual(when(renamed['planned_week_count_accepted_at']), started)
        self.post('training_blocks', {**upload_copy(renamed), 'planned_week_count': 4,
                                      'planned_week_count_updated_at': made_by_b, 'updated_at': made_by_b})
        self.assertEqual(self.get(f"training_blocks?id=eq.{block['id']}")[0]['planned_week_count'], 4)

    def test_a_rename_does_not_move_the_length_clock_acceptance(self):
        # A (an hour fast) sets the length, then renames the block, echoing its
        # length clock. B's length change, made between the two, arrives after
        # the rename: it is the newer length and must win.
        self.activate()
        block = self.get(f'training_blocks?split_id=eq.{SPLIT}')[0]
        fast = stamp(skew=HOUR)
        self.post('training_blocks', {**block, 'planned_week_count': 8, 'planned_week_count_updated_at': fast,
                                      'updated_at': fast})
        time.sleep(0.2)
        made_by_b = stamp()
        time.sleep(0.2)
        renamed = self.post('training_blocks', {**block, 'name': 'Renamed', 'planned_week_count': 8,
                                                'planned_week_count_updated_at': fast, 'updated_at': stamp(skew=HOUR)})
        self.assertEqual(renamed['name'], 'Renamed')
        stored = self.get(f"training_blocks?id=eq.{block['id']}")[0]
        legacy = {k: v for k, v in stored.items()
                  if k not in ('server_seq', 'accepted_at', 'planned_week_count_accepted_at')}
        self.post('training_blocks', {**legacy, 'planned_week_count': 3,
                                      'planned_week_count_updated_at': made_by_b, 'updated_at': made_by_b})
        self.assertEqual(self.get(f"training_blocks?id=eq.{block['id']}")[0]['planned_week_count'], 3)


if __name__ == '__main__':
    unittest.main(verbosity=2)
