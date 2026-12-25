"""Size limits on a synced row and on an account. Runs against the named,
isolated loopback database only, with the same setup as test_api.py."""
import random
import unittest
import uuid

import test_api
from test_api import OTHER, OWNER, PLAN, SPLIT, api, session_row, sql
from test_batch_upsert import columns

MB = 1024 * 1024
NOW = '2026-12-25T12:00:00Z'
LATER = '2026-12-25T13:00:00Z'


def workout(note='', updated=NOW, session_id=None):
    row = session_row(1, session_id, updated_at=updated)
    row['data'] = {**row['data'], 'note': note, 'updatedAt': updated, 'deletedAt': None}
    return row


def without_triggers(statements):
    """Rows as they may be from before the limits."""
    sql(f"set session_replication_role = replica; {statements}; set session_replication_role = default; select 1")


class StorageLimitsTest(unittest.TestCase):
    def setUp(self):
        test_api.TrainingBlocksApiTest.setUp(self)
        for owner in (OWNER, OTHER):
            status, body = api('rpc/activate_training_schema', 'POST', {}, owner=owner, schema=5)
            self.assertEqual((status, body), (200, 5), body)

    def save(self, table, rows, owner=OWNER):
        if isinstance(rows, dict):
            return api(table, 'POST', rows, owner=owner, schema=5)
        return api(f'{table}?{columns(rows)}', 'POST', rows, owner=owner, schema=5)

    def assertSaved(self, answer):
        self.assertLess(answer[0], 300, answer[1])

    def assertRefused(self, answer, message):
        self.assertEqual((answer[0], answer[1]['code'], answer[1]['message']), (400, '23514', message))

    def count(self, table='workout_sessions'):
        return int(sql(f"select count(*) from {table} where user_id='{OWNER}'"))

    def used(self, owner=OWNER):
        return int(sql(f"select training_internal.storage_used('{owner}')"))

    TOO_LARGE = 'This row is too large to sync'
    FULL = 'This account has no room for more training data'

    def fill(self, rows=75):
        """An account past the limit already. Hex digits don't compress away."""
        without_triggers(f"""
            create temp table noise as select string_agg(md5(random()::text),'') as value from generate_series(1,30000);
            insert into public.workout_sessions(id,user_id,split_id,plan_id,plan_name,week_number,training_week_id,date,updated_at,data)
            select gen_random_uuid(),'{OWNER}','{SPLIT}','{PLAN}','Push',1,
                   (select id from public.training_weeks where split_id='{SPLIT}' limit 1),'2026-01-01','2026-01-01',
                   jsonb_build_object('note',n||value) from generate_series(1,{rows}) n, noise""")
        self.assertGreater(self.used(), 64 * MB)

    def test_a_real_training_log_is_nowhere_near_the_limits(self):
        sets = [{'reps': 8, 'weight': 62.5, 'rpe': 8, 'note': 'Felt good, slower on the way down'}] * 6
        exercises = [{'name': f'Exercise {n}', 'exerciseId': str(uuid.uuid4()), 'sets': sets, 'note': 'x' * 200}
                     for n in range(12)]
        rows = [workout() for _ in range(100)]
        for row in rows:
            row['data']['exercises'] = exercises
        self.assertSaved(self.save('workout_sessions', rows))
        self.assertLess(int(sql('select max(training_internal.row_size(to_jsonb(s))) from workout_sessions s')), MB / 50)
        self.assertLess(self.used(), MB)

    def test_a_row_may_hold_a_megabyte(self):
        fits = workout('x' * (MB - 2000))
        self.assertSaved(self.save('workout_sessions', fits))
        self.assertRefused(self.save('workout_sessions', workout('x' * MB)), self.TOO_LARGE)
        self.assertRefused(self.save('workout_sessions', {**workout(), 'plan_name': 'x' * MB}), self.TOO_LARGE)
        plan = {'id': PLAN, 'user_id': OWNER, 'split_id': SPLIT, 'name': 'Push', 'updated_at': '2030-01-01T00:00:00Z',
                'data': {'id': PLAN, 'splitId': SPLIT, 'name': 'Push', 'exercises': []}}
        self.assertRefused(self.save('workout_plans', {**plan, 'name': 'x' * MB}), self.TOO_LARGE)
        exercise = {'id': 'e', 'name': 'x' * MB, 'aliases': [], 'category': 'Custom', 'builtIn': False}
        self.assertRefused(self.save('exercise_definitions', {'id': 'e', 'user_id': OWNER, 'updated_at': NOW, 'data': exercise}),
                           self.TOO_LARGE)
        self.assertEqual(self.count(), 1)
        self.assertEqual(sql(f"select name from workout_plans where id='{PLAN}'"), 'Push')

    def test_an_edit_cannot_make_a_row_too_large_whichever_way_it_is_sent(self):
        row = workout('short')
        self.assertSaved(self.save('workout_sessions', row))
        larger = workout('x' * MB, LATER, row['id'])
        self.assertRefused(self.save('workout_sessions', larger), self.TOO_LARGE)
        self.assertRefused(api(f"workout_sessions?id=eq.{row['id']}", 'PATCH', {'data': larger['data'], 'updated_at': LATER}, schema=5),
                           self.TOO_LARGE)
        moved = str(uuid.uuid4())
        self.assertRefused(api(f"workout_sessions?id=eq.{row['id']}", 'PATCH',
                               {'id': moved, 'data': {**larger['data'], 'id': moved}, 'updated_at': LATER}, schema=5), self.TOO_LARGE)
        self.assertEqual(sql(f"select data->>'note' from workout_sessions where id='{row['id']}'"), 'short')

    def test_a_stamp_counts_past_the_length_of_one(self):
        row = workout('short')
        self.assertSaved(self.save('workout_sessions', row))
        for stamp in ('updatedAt', 'deletedAt'):
            filled = workout('short', LATER)
            filled['data'][stamp] = 'x' * MB
            self.assertRefused(self.save('workout_sessions', filled), self.TOO_LARGE)
            self.assertRefused(self.save('workout_sessions', {**filled, 'id': row['id'], 'data': {**filled['data'], 'id': row['id']}}),
                               self.TOO_LARGE)

    def test_one_large_row_does_not_stop_the_others(self):
        rows = [workout() for _ in range(4)]
        rows[2] = workout('x' * MB)
        self.assertRefused(self.save('workout_sessions', rows), self.TOO_LARGE)
        self.assertEqual(self.count(), 0)  # A batch is one statement; the app then sends its rows apart.
        self.assertSaved(self.save('workout_sessions', rows[:2] + rows[3:]))
        self.assertEqual(self.count(), 3)

    def test_a_row_that_was_already_larger_still_syncs(self):
        old = workout('x' * (2 * MB), '2026-01-01T00:00:00Z')
        limits = "alter table workout_sessions {0} trigger z_storage_limits_insert; alter table workout_sessions {0} trigger z_storage_limits_update"
        sql(limits.format('disable'))
        try:
            self.assertSaved(self.save('workout_sessions', old))
        finally:
            sql(limits.format('enable'))
        same = workout('x' * (2 * MB), NOW, old['id'])
        self.assertSaved(self.save('workout_sessions', same))
        self.assertSaved(self.save('workout_sessions', workout('x' * (2 * MB - 1), '2026-12-25T12:30:00Z', old['id'])))
        self.assertRefused(self.save('workout_sessions', workout('x' * (2 * MB + 500), LATER, old['id'])), self.TOO_LARGE)
        self.assertRefused(self.save('workout_sessions', {**workout('x' * (2 * MB + 5000), LATER, old['id']), 'deleted_at': LATER}),
                           self.TOO_LARGE)
        deleted = {**same, 'updated_at': LATER, 'deleted_at': LATER, 'data': {**same['data'], 'deletedAt': LATER, 'updatedAt': LATER}}
        self.assertSaved(self.save('workout_sessions', deleted))
        self.assertEqual(sql(f"select deleted_at is not null from workout_sessions where id='{old['id']}'"), 'True')

    def test_a_full_account_keeps_what_it_has_and_can_edit_and_delete(self):
        mine = workout('mine')
        self.assertSaved(self.save('workout_sessions', mine))
        self.fill()
        before = self.count()
        self.assertRefused(self.save('workout_sessions', workout('new')), self.FULL)
        self.assertRefused(self.save('workout_sessions', workout('mine, longer', LATER, mine['id'])), self.FULL)
        self.assertRefused(self.save('exercise_definitions', {'id': 'e', 'user_id': OWNER, 'updated_at': NOW, 'data': {
            'id': 'e', 'name': 'Sled', 'aliases': [], 'category': 'Custom', 'builtIn': False}}), self.FULL)
        self.assertEqual(self.count(), before)
        self.assertSaved(self.save('workout_sessions', workout('mint', LATER, mine['id'])))
        gone = {**workout('mint', '2026-12-25T14:00:00Z', mine['id']), 'deleted_at': '2026-12-25T14:00:00Z'}
        gone['data']['deletedAt'] = gone['deleted_at']
        self.assertSaved(self.save('workout_sessions', gone))
        # A split takes everything in it along.
        self.assertSaved(api(f'splits?id=eq.{SPLIT}', 'PATCH', {'deleted_at': LATER, 'updated_at': LATER}, schema=5))
        self.assertEqual(sql(f"select count(*) from workout_plans where split_id='{SPLIT}' and deleted_at is null"), '0')
        self.assertEqual(api('workout_sessions?select=id&limit=1', schema=5)[0], 200)

    def test_a_full_account_is_judged_by_what_an_edit_stores(self):
        mine = workout('x' * 200000)
        self.assertSaved(self.save('workout_sessions', mine))
        self.fill()
        words = ''.join(random.Random(1).choices('0123456789abcdef', k=200000))
        same_length = workout(words, LATER, mine['id'])
        self.assertRefused(self.save('workout_sessions', same_length), self.FULL)
        self.assertRefused(self.save('workout_sessions', {**same_length, 'deleted_at': LATER}), self.FULL)
        # An ordinary edit can take a few bytes more and still be no longer.
        few = workout('x' * 199900 + words[:100], LATER, mine['id'])
        self.assertSaved(self.save('workout_sessions', few))
        # Not without end.
        self.fill(80)
        self.assertGreater(self.used(), 128 * MB)
        more = workout('x' * 199700 + words[:300], '2026-12-25T14:00:00Z', mine['id'])
        self.assertRefused(self.save('workout_sessions', more), self.FULL)
        gone = {**few, 'updated_at': '2026-12-25T14:00:00Z', 'deleted_at': '2026-12-25T14:00:00Z'}
        self.assertSaved(self.save('workout_sessions', gone))

    def test_one_full_account_does_not_hold_another_back(self):
        self.fill()
        self.assertLess(self.used(OTHER), MB)
        self.assertSaved(self.save('splits', {'id': str(uuid.uuid4()), 'user_id': OTHER, 'name': 'Mine', 'created_at': NOW,
                                              'updated_at': NOW}, owner=OTHER))

    def test_clients_cannot_call_the_functions(self):
        for name in ('row_size', 'storage_used', 'enforce_storage_limits'):
            self.assertEqual(api(f'rpc/{name}', 'POST', {}, schema=5)[0], 404)
            for role in ('anon', 'authenticated'):
                self.assertEqual(sql(f"""select bool_or(has_function_privilege('{role}', p.oid, 'execute')) from pg_proc p
                    join pg_namespace n on n.oid=p.pronamespace where n.nspname='training_internal' and p.proname='{name}'"""), 'False')

    def test_installing_it_again_changes_nothing(self):
        path = test_api.__file__.replace('tests/training_blocks/test_api.py', 'migrations/20261225120000_storage_limits.sql')
        with open(path) as migration:
            sql(migration.read())
        self.assertRefused(self.save('workout_sessions', workout('x' * MB)), self.TOO_LARGE)
        self.assertSaved(self.save('workout_sessions', workout('fine')))


if __name__ == '__main__':
    unittest.main(verbosity=2)
