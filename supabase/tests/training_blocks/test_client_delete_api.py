"""A signed-in client cannot hard-delete plans or sessions through PostgREST.

Runs against the named loopback test database (the one test_api.py uses) and
its PostgREST, which must have been built with 20261203120000 applied. Seeds
two accounts' rows through SQL, then checks that DELETE is refused and every
row survives, while the tombstone update the app uses still works.

    OPENGYM_TEST_PG_PORT / OPENGYM_TEST_API_PORT   default 55439 / 55440
    OPENGYM_TEST_PG_USER                           default $USER
"""
import base64
import hashlib
import hmac
import json
import os
import time
import unittest
import urllib.error
import urllib.request

import psycopg

OWNER = '00000000-0000-4000-8000-0000000000e1'
OTHER = '00000000-0000-4000-8000-0000000000e2'
SPLIT = '00000000-0000-4000-8000-0000000000f1'
PLAN = '00000000-0000-4000-8000-0000000000f2'
SESSION = '00000000-0000-4000-8000-0000000000f3'
SECRET = 'opengym-training-blocks-isolated-test-secret-32-characters'
BASE = f"http://127.0.0.1:{os.environ.get('OPENGYM_TEST_API_PORT', '55440')}"
DB = dict(host='127.0.0.1', port=int(os.environ.get('OPENGYM_TEST_PG_PORT', '55439')),
          dbname='opengym_training_blocks_test', user=os.environ.get('OPENGYM_TEST_PG_USER', os.environ.get('USER', 'aalish')),
          autocommit=True)


def token(owner):
    def encode(value):
        return base64.urlsafe_b64encode(json.dumps(value, separators=(',', ':')).encode()).decode().rstrip('=')
    body = encode({'alg': 'HS256', 'typ': 'JWT'}) + '.' + encode({'sub': owner, 'role': 'authenticated', 'exp': int(time.time()) + 3600})
    sig = base64.urlsafe_b64encode(hmac.new(SECRET.encode(), body.encode(), hashlib.sha256).digest()).decode().rstrip('=')
    return body + '.' + sig


def api(path, method, owner, body=None):
    request = urllib.request.Request(
        BASE + '/' + path, method=method, data=None if body is None else json.dumps(body).encode(),
        headers={'Authorization': 'Bearer ' + token(owner), 'Content-Type': 'application/json', 'Prefer': 'return=representation'})
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            value = response.read()
            return response.status, json.loads(value) if value else None
    except urllib.error.HTTPError as error:
        with error:
            return error.code, json.loads(error.read())


class ClientDeleteTest(unittest.TestCase):
    def setUp(self):
        with psycopg.connect(**DB) as c:
            c.execute('truncate auth.users cascade')
            c.execute('insert into auth.users values (%s),(%s)', (OWNER, OTHER))
            c.execute("insert into public.splits(id,user_id,name) values (%s,%s,'A')", (SPLIT, OWNER))
            c.execute("insert into public.workout_plans(id,user_id,name,data,split_id) values (%s,%s,'Push','{}',%s)", (PLAN, OWNER, SPLIT))
            c.execute("insert into public.workout_sessions(id,user_id,plan_id,plan_name,date,data,split_id) values (%s,%s,%s,'Push',now(),'{}',%s)",
                      (SESSION, OWNER, PLAN, SPLIT))

    def rows(self):
        with psycopg.connect(**DB) as c:
            return c.execute('select (select count(*) from workout_plans), (select count(*) from workout_sessions)').fetchone()

    def test_delete_is_refused_for_the_owner_and_for_anyone_else(self):
        for owner in (OWNER, OTHER):
            for path in (f'workout_plans?id=eq.{PLAN}', f'workout_plans?user_id=eq.{owner}', f'workout_sessions?id=eq.{SESSION}', f'workout_sessions?user_id=eq.{owner}'):
                status, body = api(path, 'DELETE', owner)
                self.assertEqual((status, body['code']), (403, '42501'), (owner, path, body))
        self.assertEqual(self.rows(), (1, 1))

    def test_the_tombstone_update_the_app_sends_still_works(self):
        stamp = '2026-12-03T12:00:00Z'
        status, body = api(f'workout_plans?id=eq.{PLAN}', 'PATCH', OWNER, {'deleted_at': stamp, 'updated_at': stamp})
        self.assertEqual((status, len(body)), (200, 1), body)
        status, body = api(f'workout_sessions?id=eq.{SESSION}', 'PATCH', OWNER, {'deleted_at': stamp, 'updated_at': stamp})
        self.assertEqual((status, len(body)), (200, 1), body)
        self.assertEqual(self.rows(), (1, 1), 'tombstoned rows are kept for other devices to pull')


if __name__ == '__main__':
    unittest.main(verbosity=2)
