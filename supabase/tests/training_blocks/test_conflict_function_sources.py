"""Which migration holds the current definition of each conflict function,
checked against the named, isolated loopback database only (built from
scaffold.sql and every migration, as run_sql_tests.sh builds it).

Applied migrations are never edited, so changing one of these functions means
a new migration that re-creates it. AUTHORITY must then name that migration or
this suite fails, and the database must run exactly the body that migration
holds. The Dart mirrors of these rules (test/support/replica_api.dart, and the
client's own edit time in lib/services/sync_service.dart) are reviewed against
the file AUTHORITY names; ../conflict_cases.json runs on both sides."""
import os
import re
import unittest

import psycopg

# Keep in step with "Where the conflict rules live" in README.md.
AUTHORITY = {
    ('training_internal', 'keep_newest_row'): '20261203130000_server_clock_conflicts.sql',
    ('training_internal', 'keep_exercise_definition'): '20261203130000_server_clock_conflicts.sql',
    ('public', 'touch_server_seq'): '20261203130000_server_clock_conflicts.sql',
}

MIGRATIONS = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..', 'migrations')

# `create [or replace] function schema.name()`, its head, then the body between
# its dollar-quote tags. Lazy throughout, so each match ends at its own tag.
DEFINITION = re.compile(
    r'create\s+(?:or\s+replace\s+)?function\s+(?P<schema>\w+)\.(?P<name>\w+)\s*\(\s*\)'
    r'(?P<head>.*?)\bas\s+(?P<tag>\$\w*\$)(?P<body>.*?)(?P=tag)',
    re.IGNORECASE | re.DOTALL)


def definitions():
    """Every definition of a conflict function in the migrations, in the
    order they apply: (file, (schema, name), body)."""
    found = []
    for file in sorted(f for f in os.listdir(MIGRATIONS) if f.endswith('.sql')):
        # newline='' keeps the file's line endings, as psql sends them.
        with open(os.path.join(MIGRATIONS, file), encoding='utf-8', newline='') as source:
            text = source.read()
        for match in DEFINITION.finditer(text):
            key = (match['schema'].lower(), match['name'].lower())
            if key in AUTHORITY:
                found.append((file, key, match['body']))
    return found


def live_body(schema, name):
    with psycopg.connect(host='127.0.0.1', port=int(os.environ.get('OPENGYM_TEST_PG_PORT', '55439')),
                         dbname='opengym_training_blocks_test',
                         user=os.environ.get('OPENGYM_TEST_PG_USER', os.environ.get('USER', 'aalish')),
                         autocommit=True) as connection:
        rows = connection.execute(
            '''select p.prosrc from pg_catalog.pg_proc p
               join pg_catalog.pg_namespace n on n.oid = p.pronamespace
               where n.nspname = %s and p.proname = %s and p.pronargs = 0''',
            [schema, name]).fetchall()
    return [row[0] for row in rows]


class ConflictFunctionSourcesTest(unittest.TestCase):
    def test_the_named_migration_holds_the_last_definition(self):
        found = definitions()
        for key, authority in AUTHORITY.items():
            with self.subTest('.'.join(key)):
                files = [file for file, defined, _ in found if defined == key]
                self.assertTrue(files, f'no migration defines {".".join(key)}')
                self.assertEqual(files[-1], authority,
                                 f'{files[-1]} redefines {".".join(key)}: name it in AUTHORITY and README.md')

    def test_the_database_runs_that_body(self):
        found = definitions()
        for (schema, name), authority in AUTHORITY.items():
            with self.subTest(f'{schema}.{name}'):
                bodies = [body for file, key, body in found if key == (schema, name) and file == authority]
                self.assertTrue(bodies, f'{authority} does not define {schema}.{name}')
                self.assertEqual(live_body(schema, name), [bodies[-1]])


if __name__ == '__main__':
    unittest.main(verbosity=2)
