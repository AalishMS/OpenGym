"""Array upserts, as the app's batched sync sends them, against the named,
isolated loopback database only. Needs the same PostgreSQL/PostgREST setup as
test_api.py; see README.md.

The app uploads each table's changed rows in batches: one POST with a JSON
array, `resolution=merge-duplicates`, and `columns` set to the union of the
rows' keys (what postgrest-dart sends for a list). These cases pin the server
behaviour that relies on:

- the conflict triggers run per row, so each row of a batch is resolved as it
  would be alone, and the response carries every row as stored (a row that
  lost comes back as the stored one), so the app can match answers by id;
- one row refused by a trigger fails the whole statement and stores none of
  the batch, which is why the app halves a refused batch to find the row;
- two rows can fail together where each alone would not (a trigger on one
  updating the other), which is why the app halves on any error that is not
  about the request itself;
- a column in `columns` that a row lacks is sent as null, which is why the
  app never mixes blocks that send their length with blocks that leave it
  out."""
import datetime
import time
import unittest
import urllib.parse
import uuid

import test_api
from test_api import OWNER, SPLIT, api


def stamp(age=0):
    moment = datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(seconds=age)
    return moment.isoformat().replace('+00:00', 'Z')


def when(value):
    return datetime.datetime.fromisoformat(value.replace('Z', '+00:00'))


def session_row(number=1, session_id=None):
    # As the app uploads it: every column, deleted_at included.
    return {**test_api.session_row(number, session_id), 'training_week_id': None, 'deleted_at': None}


def columns(rows):
    keys = []
    for row in rows:
        for key in row:
            if key not in keys:
                keys.append(key)
    return 'columns=' + urllib.parse.quote(','.join(f'"{k}"' for k in keys))


class BatchUpsertTest(unittest.TestCase):
    setUp = test_api.TrainingBlocksApiTest.setUp

    def activate(self, schema=4):
        status, body = api('rpc/activate_training_schema', 'POST', {}, schema=schema)
        self.assertEqual((status, body), (200, schema), body)

    def post(self, table, rows, schema=4):
        return api(f'{table}?{columns(rows)}', 'POST', rows, schema=schema)

    def stored(self, table, ids, schema=4):
        status, rows = api(f"{table}?id=in.({','.join(ids)})", schema=schema)
        self.assertEqual(status, 200, rows)
        return {row['id']: row for row in rows}

    def test_a_refused_row_fails_the_whole_batch_and_stores_none_of_it(self):
        self.activate()
        rows = [session_row(1) for _ in range(5)]
        rows[2] = session_row(0, session_id=rows[2]['id'])  # Invalid legacy training week
        status, body = self.post('workout_sessions', rows)
        self.assertEqual(status, 400, body)
        self.assertEqual(body['code'], '23514')
        self.assertEqual(self.stored('workout_sessions', [r['id'] for r in rows]), {})
        # Without it, the rest upload in one statement.
        good = rows[:2] + rows[3:]
        status, body = self.post('workout_sessions', good)
        self.assertLess(status, 300, body)
        self.assertEqual({r['id'] for r in body}, {r['id'] for r in good})
        self.assertEqual(len(self.stored('workout_sessions', [r['id'] for r in good])), 4)

    def test_a_malformed_id_fails_the_whole_batch_as_invalid_input(self):
        self.activate()
        rows = [session_row(1) for _ in range(3)]
        rows[1] = {**rows[1], 'id': 'not-a-uuid', 'data': {**rows[1]['data'], 'id': 'not-a-uuid'}}
        status, body = self.post('workout_sessions', rows)
        self.assertEqual(status, 400, body)
        self.assertTrue(body['code'].startswith('22'), body)
        self.assertEqual(self.stored('workout_sessions', [rows[0]['id'], rows[2]['id']]), {})

    def test_each_row_of_a_batch_is_resolved_on_its_own_and_answered(self):
        self.activate()
        first = [session_row(1) for _ in range(3)]
        status, body = self.post('workout_sessions', [{**r, 'updated_at': stamp()} for r in first])
        self.assertLess(status, 300, body)
        time.sleep(0.05)
        tombstoned = {**first[2], 'updated_at': stamp(), 'deleted_at': stamp()}
        self.assertLess(self.post('workout_sessions', [tombstoned])[0], 300)
        time.sleep(0.05)
        new = session_row(1)
        batch = [
            # An edit older than the stored one: loses, answered as stored.
            {**first[0], 'plan_name': 'Stale', 'data': {**first[0]['data'], 'planName': 'Stale'},
             'updated_at': stamp(age=3600)},
            # A newer edit: wins.
            {**first[1], 'plan_name': 'Newer', 'data': {**first[1]['data'], 'planName': 'Newer'},
             'updated_at': stamp()},
            # A live copy of a tombstone: the tombstone stays.
            {**first[2], 'updated_at': stamp()},
            new,
        ]
        status, body = self.post('workout_sessions', batch)
        self.assertLess(status, 300, body)
        answered = {row['id']: row for row in body}
        self.assertEqual(set(answered), {r['id'] for r in batch})
        stored = self.stored('workout_sessions', list(answered))
        self.assertEqual(stored[first[0]['id']]['plan_name'], 'Push')
        self.assertEqual(answered[first[0]['id']]['plan_name'], 'Push')
        self.assertEqual(stored[first[1]['id']]['plan_name'], 'Newer')
        self.assertIsNotNone(stored[first[2]['id']]['deleted_at'])
        self.assertIsNotNone(answered[first[2]['id']]['deleted_at'])
        self.assertIn(new['id'], stored)
        for row_id, row in answered.items():
            self.assertEqual(when(row['updated_at']), when(stored[row_id]['updated_at']))

    def test_a_legacy_week_renumbering_a_later_row_of_its_batch_fails_only_together(self):
        # reserve_week_label (BEFORE INSERT) moves a random-id week off the
        # number a legacy week takes, with an UPDATE. When that week is a
        # later row of the same statement, Postgres refuses the statement for
        # touching one row twice. Neither row is wrong: the app splits a batch
        # that fails this way, and alone each goes through.
        self.activate()
        block = api(f'training_blocks?split_id=eq.{SPLIT}', schema=4)[1][0]
        self.assertEqual(block['id'], test_api.BLOCK)
        random = {'id': str(uuid.uuid4()), 'user_id': OWNER, 'split_id': SPLIT, 'block_id': block['id'],
                  'number': 2, 'created_at': stamp(), 'updated_at': stamp(), 'deleted_at': None}
        self.assertLess(self.post('training_weeks', [random])[0], 300)
        legacy = {**random, 'id': str(uuid.uuid5(uuid.UUID(test_api.BLOCK), '2')), 'updated_at': stamp()}
        edited = {**random, 'updated_at': stamp()}
        status, body = self.post('training_weeks', [legacy, edited])
        self.assertGreaterEqual(status, 400, body)
        self.assertIn(body['code'], ('21000', '27000'), body)
        stored = self.stored('training_weeks', [legacy['id'], random['id']])
        self.assertEqual(set(stored), {random['id']})
        self.assertEqual(stored[random['id']]['number'], 2)
        # Alone, in the same order, both go through.
        status, body = self.post('training_weeks', [legacy])
        self.assertLess(status, 300, body)
        status, body = self.post('training_weeks', [{**edited, 'number': 3}])
        self.assertLess(status, 300, body)
        stored = self.stored('training_weeks', [legacy['id'], random['id']])
        self.assertEqual(stored[legacy['id']]['number'], 2)
        self.assertEqual(stored[random['id']]['number'], 3)

    def test_parents_earlier_in_the_same_statement_are_visible_to_later_rows(self):
        # Not relied on (the app uploads parents in an earlier request), but a
        # batch of weeks under a block uploaded just before must link.
        self.activate()
        block = {'id': str(uuid.uuid4()), 'user_id': OWNER, 'split_id': SPLIT, 'name': 'Two',
                 'position': 1, 'planned_week_count': 4, 'created_at': stamp(), 'updated_at': stamp()}
        self.assertLess(self.post('training_blocks', [block])[0], 300)
        weeks = [{'id': str(uuid.uuid4()), 'user_id': OWNER, 'split_id': SPLIT, 'block_id': block['id'],
                  'number': n, 'created_at': stamp(), 'updated_at': stamp()} for n in (1, 2, 3)]
        status, body = self.post('training_weeks', weeks)
        self.assertLess(status, 300, body)
        self.assertEqual(len(body), 3)

    def test_a_column_a_row_lacks_goes_as_null_and_a_null_length_keeps_the_stored_one(self):
        # In one batch a block that leaves its length out is sent with null
        # for it. The length trigger reads a null count as "keep the stored
        # length and clock", so even a mixed batch keeps it. The app still
        # batches such blocks apart, so each batch sends exactly what its
        # rows would send alone.
        self.activate()
        status, rows = api(f'training_blocks?split_id=eq.{SPLIT}', schema=4)
        self.assertEqual(status, 200, rows)
        block = rows[0]
        clocked = stamp()
        self.assertLess(self.post('training_blocks', [{
            **{k: v for k, v in block.items() if k not in ('server_seq', 'accepted_at', 'planned_week_count_accepted_at')},
            'planned_week_count': 6, 'planned_week_count_updated_at': clocked, 'updated_at': clocked}])[0], 300)
        stored = api(f"training_blocks?id=eq.{block['id']}", schema=4)[1][0]
        self.assertEqual(stored['planned_week_count'], 6)
        other = {'id': str(uuid.uuid4()), 'user_id': OWNER, 'split_id': SPLIT, 'name': 'Other',
                 'position': 5, 'planned_week_count': 2, 'planned_week_count_updated_at': stamp(),
                 'created_at': stamp(), 'updated_at': stamp()}
        rename = {'id': block['id'], 'user_id': OWNER, 'split_id': SPLIT, 'name': 'Renamed',
                  'position': block['position'], 'created_at': block['created_at'], 'updated_at': stamp()}
        status, body = self.post('training_blocks', [rename, other])
        self.assertLess(status, 300, body)
        after = api(f"training_blocks?id=eq.{block['id']}", schema=4)[1][0]
        self.assertEqual(after['name'], 'Renamed')
        self.assertEqual(after['planned_week_count'], 6)
        self.assertEqual(when(after['planned_week_count_updated_at']), when(clocked))


if __name__ == '__main__':
    unittest.main(verbosity=2)
