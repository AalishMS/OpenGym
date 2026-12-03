"""A database built from supabase/migrations alone, and the no-client-DELETE rule.

Builds two throwaway databases on the loopback PostgreSQL instance:

  fresh    scaffold.sql (the roles/auth schema Supabase provides) + every
           migration, in order. No base_schema.sql fixture.
  fixture  base_schema.sql + the migrations after it (20261009120000 onward,
           including 20261203120000), the other suites' usual database.

and proves the first matches the second (so the baseline migration really does
reproduce what production had), that the baseline is harmless on a database that
already has the tables, and that signed-in users cannot hard-delete plans or
sessions. Drops only the two databases it created. See README.md.

    OPENGYM_TEST_PG_PORT   default 55439
    OPENGYM_TEST_PG_USER   default $USER (set PGPASSWORD for a password)
"""
import json
import os
import unittest
import uuid
from pathlib import Path

import psycopg
from psycopg import sql

ROOT = Path(__file__).resolve().parents[3]
MIGRATIONS = sorted((ROOT / 'supabase/migrations').glob('*.sql'))
BASELINE = '20260904000000_baseline_workout_tables.sql'
CONNECTION = dict(
    host='127.0.0.1',
    port=int(os.environ.get('OPENGYM_TEST_PG_PORT', '55439')),
    user=os.environ.get('OPENGYM_TEST_PG_USER', os.environ.get('USER', 'aalish')),
)
SUFFIX = f'{os.getpid()}'
FRESH = f'opengym_fresh_build_test_{SUFFIX}'
FIXTURE = f'opengym_fixture_build_test_{SUFFIX}'

OWNER = '00000000-0000-4000-8000-0000000000a1'
OTHER = '00000000-0000-4000-8000-0000000000a2'
SPLIT = '00000000-0000-4000-8000-0000000000b1'
SPLIT_2 = '00000000-0000-4000-8000-0000000000b2'
PLAN = '00000000-0000-4000-8000-0000000000c1'
SESSION = '00000000-0000-4000-8000-0000000000d1'


def connect(db):
    return psycopg.connect(**CONNECTION, dbname=db, autocommit=True)


def run_file(connection, path):
    connection.execute(Path(path).read_text(), prepare=False)


def build_fresh():
    with connect(FRESH) as c:
        run_file(c, ROOT / 'supabase/tests/training_blocks/scaffold.sql')
        for migration in MIGRATIONS:
            run_file(c, migration)


def build_fixture():
    with connect(FIXTURE) as c:
        fixture = (ROOT / 'supabase/tests/training_blocks/base_schema.sql').read_text()
        # Roles are cluster-wide and already exist by the time the second
        # database is built, so the fixture's create-role lines are dropped.
        c.execute('\n'.join(l for l in fixture.splitlines() if not l.startswith('create role ')), prepare=False)
        for migration in MIGRATIONS:
            # The fixture holds the split migrations (up to 20260904061315);
            # coach_usage and everything after it are applied on top.
            if migration.name >= '20261009120000':
                run_file(c, migration)


def snapshot(connection):
    """Everything about public/training_internal that a migration can change."""
    def rows(query):
        return [list(r) for r in connection.execute(query).fetchall()]
    return {
        'columns': rows('''select table_schema, table_name, column_name, ordinal_position, data_type,
            is_nullable, column_default from information_schema.columns
            where table_schema in ('public','training_internal') order by 1,2,4'''),
        'constraints': rows('''select n.nspname, c.relname, k.conname, pg_get_constraintdef(k.oid)
            from pg_constraint k join pg_class c on c.oid=k.conrelid join pg_namespace n on n.oid=c.relnamespace
            where n.nspname in ('public','training_internal') order by 1,2,3'''),
        'indexes': rows('''select schemaname, tablename, indexname, indexdef from pg_indexes
            where schemaname in ('public','training_internal') order by 1,2,3'''),
        'triggers': rows('''select n.nspname, c.relname, t.tgname, pg_get_triggerdef(t.oid)
            from pg_trigger t join pg_class c on c.oid=t.tgrelid join pg_namespace n on n.oid=c.relnamespace
            where not t.tgisinternal and n.nspname in ('public','training_internal') order by 1,2,3'''),
        'policies': rows('''select schemaname, tablename, policyname, cmd, roles::text, qual, with_check
            from pg_policies where schemaname in ('public','training_internal') order by 1,2,3'''),
        'rls': rows('''select n.nspname, c.relname, c.relrowsecurity from pg_class c
            join pg_namespace n on n.oid=c.relnamespace
            where c.relkind='r' and n.nspname in ('public','training_internal') order by 1,2'''),
        # service_role is left out: base_schema.sql did not capture its grants
        # (the split migration gives it split_preferences), and a Supabase
        # project supplies the rest through default privileges.
        'table_grants': rows('''select table_schema, table_name, grantee, privilege_type
            from information_schema.role_table_grants
            where table_schema in ('public','training_internal')
              and grantee in ('anon','authenticated','public') order by 1,2,3,4'''),
        'functions': rows('''select n.nspname, p.proname, pg_get_function_identity_arguments(p.oid),
            p.prosecdef, p.proconfig::text, md5(p.prosrc), p.proacl::text
            from pg_proc p join pg_namespace n on n.oid=p.pronamespace
            where n.nspname in ('public','training_internal') order by 1,2,3'''),
    }


def as_user(connection, user_id, role='authenticated'):
    connection.execute(sql.SQL('set role {}').format(sql.Identifier(role)))
    connection.execute("select set_config('request.jwt.claims', %s, false)", (json.dumps({'sub': user_id}),))
    # No x-opengym-training-schema header and no activated account: the plain
    # table API an unmigrated client used.
    connection.execute("select set_config('request.method', 'DELETE', false)")


def reset_role(connection):
    connection.execute('reset role')


def refused(testcase, connection, statement, params=None):
    """The statement fails with 'permission denied' (42501) and changes nothing."""
    with testcase.assertRaises(psycopg.errors.InsufficientPrivilege, msg=statement):
        with connection.transaction():
            connection.execute(statement, params)


class FreshDatabaseTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with connect('postgres') as admin:
            for db in (FRESH, FIXTURE):
                admin.execute(sql.SQL('create database {}').format(sql.Identifier(db)))
        build_fresh()
        build_fixture()
        cls.fresh = connect(FRESH)
        cls.fixture = connect(FIXTURE)

    @classmethod
    def tearDownClass(cls):
        for connection in (cls.fresh, cls.fixture):
            connection.close()
        with connect('postgres') as admin:
            for db in (FRESH, FIXTURE):
                admin.execute(sql.SQL('drop database if exists {} with (force)').format(sql.Identifier(db)))

    # --- the baseline reproduces production -------------------------------

    def test_migrations_alone_match_the_production_fixture(self):
        fresh, fixture = snapshot(self.fresh), snapshot(self.fixture)
        for key in fresh:
            self.assertEqual(fresh[key], fixture[key], f'{key} differs between the migrations-only build and the fixture build')

    def test_workout_tables_are_what_the_split_migrations_need(self):
        columns = self.fresh.execute('''select column_name from information_schema.columns
            where table_schema='public' and table_name='workout_sessions' order by ordinal_position''').fetchall()
        self.assertEqual([c[0] for c in columns][:12], [
            'id', 'user_id', 'plan_id', 'plan_name', 'week_number', 'date', 'data',
            'created_at', 'updated_at', 'server_seq', 'deleted_at', 'split_id'])

    def test_baseline_is_harmless_on_a_database_that_already_has_the_tables(self):
        baseline = ROOT / 'supabase/migrations' / BASELINE
        for connection in (self.fresh, self.fixture):
            before = snapshot(connection)
            run_file(connection, baseline)
            run_file(connection, baseline)
            self.assertEqual(snapshot(connection), before)

    def test_baseline_keeps_a_tightened_database_tightened(self):
        # Re-running the baseline must not hand DELETE back (see above test),
        # and must not create a second table, policy or trigger.
        privileges = self.fresh.execute('''select privilege_type from information_schema.role_table_grants
            where table_schema='public' and table_name in ('workout_plans','workout_sessions')
              and grantee='authenticated' order by 1''').fetchall()
        self.assertNotIn(('DELETE',), privileges)
        self.assertEqual(self.fresh.execute('''select count(*) from pg_policies
            where schemaname='public' and cmd='DELETE' and tablename in ('workout_plans','workout_sessions')''').fetchone()[0], 0)

    # --- no hard deletes from a client -------------------------------------

    def seed(self):
        connection = self.fresh
        reset_role(connection)
        connection.execute('truncate auth.users cascade')
        connection.execute('insert into auth.users values (%s),(%s)', (OWNER, OTHER))
        connection.execute("insert into public.splits(id,user_id,name) values (%s,%s,'A'),(%s,%s,'B')",
                           (SPLIT, OWNER, SPLIT_2, OWNER))
        connection.execute('insert into public.split_preferences(user_id,active_split_id) values (%s,%s)', (OWNER, SPLIT))
        connection.execute('''insert into public.workout_plans(id,user_id,name,data,split_id)
            values (%s,%s,'Push','{}',%s)''', (PLAN, OWNER, SPLIT_2))
        connection.execute('''insert into public.workout_sessions(id,user_id,plan_id,plan_name,date,data,split_id)
            values (%s,%s,%s,'Push',now(),'{}',%s)''', (SESSION, OWNER, PLAN, SPLIT_2))

    def count(self, table):
        reset_role(self.fresh)
        return self.fresh.execute(sql.SQL('select count(*) from public.{}').format(sql.Identifier(table))).fetchone()[0]

    def test_a_signed_in_user_cannot_hard_delete_plans_or_sessions(self):
        self.seed()
        for user in (OWNER, OTHER):
            as_user(self.fresh, user)
            refused(self, self.fresh, 'delete from public.workout_plans')
            refused(self, self.fresh, 'delete from public.workout_sessions')
            refused(self, self.fresh, 'delete from public.workout_plans where id = %s', (PLAN,))
            refused(self, self.fresh, 'truncate public.workout_plans')
        as_user(self.fresh, OWNER, role='anon')
        refused(self, self.fresh, 'delete from public.workout_plans')
        self.assertEqual((self.count('workout_plans'), self.count('workout_sessions')), (1, 1))

    def test_syncing_still_works_without_delete(self):
        self.seed()
        as_user(self.fresh, OWNER)
        self.fresh.execute('select count(*) from public.workout_plans')
        self.fresh.execute('''insert into public.workout_plans(id,user_id,name,data,split_id)
            values (%s,%s,'Pull','{}',%s)''', (str(uuid.uuid4()), OWNER, SPLIT_2))
        # The app's delete: a tombstone written by update.
        self.fresh.execute("update public.workout_plans set deleted_at = now() where id = %s", (PLAN,))
        self.fresh.execute("update public.workout_sessions set deleted_at = now() where id = %s", (SESSION,))
        reset_role(self.fresh)
        self.assertEqual(self.fresh.execute('select count(*) from public.workout_plans where deleted_at is not null').fetchone()[0], 1)

    def test_server_side_cleanup_does_not_need_the_client_privilege(self):
        # A split tombstone cascades to its plans and sessions by trigger.
        self.seed()
        as_user(self.fresh, OWNER)
        self.fresh.execute('update public.split_preferences set active_split_id = %s where user_id = %s', (SPLIT, OWNER))
        self.fresh.execute('update public.splits set deleted_at = now() where id = %s', (SPLIT_2,))
        reset_role(self.fresh)
        self.assertEqual(self.fresh.execute('''select count(*) from public.workout_plans
            where split_id = %s and deleted_at is not null''', (SPLIT_2,)).fetchone()[0], 1)
        self.assertEqual(self.fresh.execute('''select count(*) from public.workout_sessions
            where split_id = %s and deleted_at is not null''', (SPLIT_2,)).fetchone()[0], 1)

    def test_account_erasure_cascades_without_the_client_privilege(self):
        # Deleting an auth user removes their rows through foreign keys, which
        # run as the table owner. A role holding no privilege on the workout
        # tables at all must still be able to erase an account.
        self.seed()
        reset_role(self.fresh)
        self.fresh.execute('drop role if exists eraser')
        self.fresh.execute('create role eraser nologin')
        self.fresh.execute('grant usage on schema auth, public to eraser')
        self.fresh.execute('grant select, delete on auth.users to eraser')
        try:
            self.fresh.execute('set role eraser')
            self.fresh.execute('delete from auth.users where id = %s', (OWNER,))
            reset_role(self.fresh)
            self.assertEqual((self.count('workout_plans'), self.count('workout_sessions'), self.count('splits')), (0, 0, 0))
        finally:
            reset_role(self.fresh)
            self.fresh.execute('drop owned by eraser')
            self.fresh.execute('drop role eraser')


if __name__ == '__main__':
    unittest.main(verbosity=2)
