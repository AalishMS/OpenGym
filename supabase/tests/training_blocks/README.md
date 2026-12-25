# Isolated training-block compatibility proof

The base schema fixture was reconstructed from read-only catalog queries on the
OpenGym database on 2026-10-28 (PostgreSQL 17.6.1.155), before training-block changes.
It contains schema metadata only; JWT helpers and roles are local test scaffolding.

Inventory findings:

- Plans/sessions have UUID primary keys, owner FKs to `auth.users`, and composite
  `(split_id,user_id)` FKs to splits with hard-delete cascades for account erasure.
- Sessions have nullable `plan_id`, **without a plan FK**. Dangling historical plan
  IDs can be retained. No session-slot unique constraint exists.
- `server_seq` is `timestamptz`, populated by `touch_server_seq()` using `now()`.
  It is neither a sequence nor a commit-order guarantee.
- The four workout tables have owner RLS. Authenticated grants permit read/insert/
  update; plans/sessions also permit direct DELETE. Anonymous access is revoked.
- Existing helpers are invokers with empty search paths and execution revoked
  from PUBLIC/anon/authenticated. The only public security-definer routines are
  Coach usage helpers callable by service_role, not app users.
- Neither authenticator role settings nor database-role settings contain a
  `pgrst.db_pre_request` override. Deployment configuration still needs a live
  API check; a catalog inventory cannot prove an external configuration value.
- Supabase CLI 2.122.0 and installed Dart supabase 2.14.0 were inspected. The SDK
  accepts initialization headers and forwards them to PostgREST.

No remote schema change or account activation was performed for this inventory.

## Running the SQL tests with one command

`supabase/tests/run_sql_tests.sh` does the whole setup below and runs every
Python suite. CI runs the same script (`.github/workflows/ci.yml`, job `sql`).
It needs Docker, curl, xz, and Python 3 with `venv`.

```bash
supabase/tests/run_sql_tests.sh
OPENGYM_TEST_PG_PORT=55443 OPENGYM_TEST_API_PORT=55444 supabase/tests/run_sql_tests.sh
```

It starts a disposable Supabase Postgres container (bound to `127.0.0.1`) with a
superuser named after `$USER`, creates `opengym_training_blocks_test`, builds it
from `scaffold.sql` and every migration in order (as a new project would be
built, with no fixture), starts PostgREST connected as `authenticator` (so the
`pgrst.db_pre_request` role setting applies), waits until the API answers, runs
the suites in a cached venv with `psycopg[binary]`, and removes the container on
exit. Overridable variables: `OPENGYM_TEST_PG_IMAGE`, `OPENGYM_TEST_PG_PORT`
(default 55439), `OPENGYM_TEST_API_PORT` (default 55440),
`OPENGYM_TEST_POSTGREST_VERSION` (default `v16.5`), `OPENGYM_TEST_CONTAINER`,
`OPENGYM_TEST_CACHE_DIR`, `OPENGYM_TEST_POSTGREST_SHA256`. The Python tests read
the same two port variables and `PGPASSWORD`. Which files make up the schema is
decided in `load_schema_files()` inside the script (and in the loop in
`test_exercise_identity.py`).

## Running the isolated checks

To do it manually instead, use PostgreSQL 17.6 and PostgREST 16.5, listening only on `127.0.0.1:55439` and
`127.0.0.1:55440` (or the ports named by `OPENGYM_TEST_PG_PORT` / `OPENGYM_TEST_API_PORT`). Create the database `opengym_training_blocks_test` owned by your
local OS user, load `base_schema.sql`, then every migration from
`20261028072415` onward, in order (the training-block schema, lazy independent
weeks, the exercise identity catalog, the block lifecycle, the server clock
for conflicts, and the nested exercise settings gate). The fixture already contains the earlier split
migrations. Do not
load this fixture into a Supabase project. The Python tests truncate **only this
named loopback test database** before every case.

PostgREST configuration:

```ini
db-uri = "postgresql://<local-user>@127.0.0.1:55439/opengym_training_blocks_test"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "opengym-training-blocks-isolated-test-secret-32-characters"
server-host = "127.0.0.1"
server-port = 55440
```

Install `psycopg[binary]` in an isolated Python environment, then run:

```bash
python3 supabase/tests/training_blocks/test_api.py
python3 supabase/tests/training_blocks/test_lazy_weeks.py
python3 supabase/tests/training_blocks/test_block_lifecycle.py
python3 supabase/tests/training_blocks/test_exercise_identity.py
python3 supabase/tests/training_blocks/test_nested_exercise_settings.py
python3 supabase/tests/training_blocks/test_batch_upsert.py
python3 supabase/tests/training_blocks/test_sync_conflicts.py
python3 supabase/tests/training_blocks/test_conflict_function_sources.py
python3 supabase/tests/training_blocks/test_storage_limits.py
flutter test --dart-define=OPENGYM_LOCAL_API_TESTS=true test/integration/training_blocks_api_test.dart
flutter test --dart-define=OPENGYM_LOCAL_API_TESTS=true test/integration/sync_batch_api_test.dart
flutter test test/training_block_sync_test.dart test/sync_sequence_test.dart test/sync_data_flow_test.dart
flutter analyze
```

Run the Python suite before the SDK trial to seed its accounts and workouts;
`test_api.py` must run last, since the later files leave that account without
workouts. `test_batch_upsert.py` checks the array upserts batched sync sends,
and `sync_batch_api_test.dart` uploads 250 workouts through the SDK in
batches with one the server refuses in the middle.
The SDK trial is skipped by the ordinary Flutter suite because it requires this
local API. It verifies actual SDK header transport, pulls more than two pages of
equal-timestamp rows, retains duplicate-slot sessions, and uploads a session edit.
The mock honors requested sort direction: the installed SDK defaults to
**descending**, so every forward page explicitly requests ascending order.

The SQL/API suite covers irreversible per-account activation, old read/upsert/
DELETE/preference errors, unactivated accounts, owner and split boundaries,
UUID vectors, sparse union/backfill, preserved sets/timers/orphan IDs, invalid
input rollback, parent tombstones, stale plans/sessions/preferences/progress,
revision tie-breaking, both legacy/random label arrival orders, concurrent
activation, and an old HTTP write held across activation.

These checks prove the isolated schema/API. They do not certify production
pre-request configuration, authorize deploying this migration, or activate any
production account.

Bootstrap rows use neutral edit timestamps (null locally, epoch on first SQL
insert), and the client inserts them only when absent. Existing server structure
wins over synthetic defaults, while explicit local edits use normal LWW. Local
week relabels also flush a fixed-week recovery intent before changing the week or
session labels; startup and sync finish that intent before graph validation.

A second opt-in SDK trial uses the other fixture account and two independent
Hive directories:

```bash
flutter test --dart-define=OPENGYM_LOCAL_API_TESTS=true test/integration/training_blocks_replicas_test.dart
```

It performs independent offline completions with lazily allocated successors,
creates competing appends with the same canonical slot identity,
syncs each cache in turn, and checks both stable IDs/logs, independent progress
and Week 1 cross-block initialization. It cleans up its own temporary split through
the loopback API. This reproduces a pull-before-upload collision that push-only
retry tests cannot exercise; client normalization must reconcile the accepted
remote label with the pending local append before strict graph validation.

The lazy-week suite verifies schema 2 activation and schema 1 rejection for
upgraded accounts, intended duration without eager slot allocation, independent
per-plan availability, metadata backfill without progress/revision changes, and
rejection of invalid/foreign available week references. Session JSON remains
version 1. New lazy slots use a deterministic block/number UUIDv5 ID so two
replicas do not turn one logical Week 2 into Weeks 2 and 3. The Python suites
truncate only the named loopback fixture; never run them against a remote project.


The exercise identity migration adds schema 3. Its standalone SQL proof creates
its own temporary database on the loopback PostgreSQL instance, applies the
base fixture and all four migrations, then drops only that database:

```bash
python3 supabase/tests/training_blocks/test_exercise_identity.py
```

Python 3 must have `psycopg` installed. The test covers custom catalog RLS and
grants, shared IDs under different account keys, durable merge precedence over
newer unmerged writes, stale edits, and schema 2 rejection after activation.
The existing schema 1/2 suites remain useful compatibility proofs for accounts
which have not activated schema 3. Apply the catalog migration to a separate
fixture before running the current opt-in SDK trials; those now send schema 3.

The block lifecycle migration adds schema 4 (`test_block_lifecycle.py`): the
`planned_week_count_updated_at` duration clock (newer clock wins, a tie keeps the
larger count, a null count never replaces a stored one, and a writer that omits
the clock ties with the stored value, so schema 1-3 writers stay grow-only), and
`public.delete_training_block(target uuid)`, which tombstones an unused block
and its weeks in one transaction under the account lock. It refuses with PT409
(`last_block`, `in_use`, `split_deleted`) and PT426 below schema 4, returns null
for an unknown or foreign id, and is idempotent. An account activated at 4
rejects headers 1-3 with PT426. `test_lazy_weeks.py` must keep passing unchanged:
it is the proof that the legacy rule survives.

The nested exercise settings migration adds schema 5
(`test_nested_exercise_settings.py`). It changes no row and no conflict rule:
`exercises` is one key of `data`, so an app that does not know the settings
inside it erases them with any save, which the suite shows at schema 4. An
account activated at 5 refuses headers 1-4 with PT426 for reads, saves and
activation, installing the migration refuses nobody, and accounts rise one by
one.

The storage limits migration keeps one row to 1 MB of text and one account to
64 MB as stored (`test_storage_limits.py`). It judges only what a write adds: a
row or an account that is already larger can still be edited, made smaller and
deleted. A refusal is a check violation (23514), so the app keeps the row on the
device, syncs the rest and tries again later.

`RescueAndLosingUpsertTest` (in `test_block_lifecycle.py`) covers the rescue contract: a session in a
tombstoned week can move to a live week of another block with its completion
evidence re-pointed (and only re-pointed), a progress row that wins last-write-wins
is accepted, and an upsert that loses it is a silent no-op even when the stored
row's parent is a tombstone. Its race tests open two direct connections and take no
advisory lock: the delete RPC row-locks the block's weeks, and every session /
progress write holds its week `FOR SHARE`, so the in-use check cannot miss a write.

## Building from the migrations alone

`base_schema.sql` is a reconstruction of production, kept as a fixture. The
migrations are also complete by themselves: `20260904000000_baseline_workout_tables.sql`
creates `workout_plans` and `workout_sessions` as they were before the split
migrations, so `scaffold.sql` (the roles, `auth` schema and `uuid-ossp` a
Supabase project already provides) plus every file in `supabase/migrations`, in
order, builds the same database. Production already has those two tables, so
the baseline is never run there; mark it applied instead:

```bash
supabase migration repair --status applied 20260904000000 --linked
```

`test_fresh_database.py` builds both a migrations-only database and the fixture
database, requires their tables, constraints, indexes, triggers, policies, RLS
flags, grants (except `service_role`) and functions to match, re-runs the
baseline on both to show it changes nothing, and checks that `authenticated`
cannot `DELETE` plans or sessions while updates (the tombstones the app writes),
the split cascade and account erasure still work. `test_client_delete_api.py` checks the
same through PostgREST against `opengym_training_blocks_test`; build that
database from `scaffold.sql` and the migrations to run the other suites on it
too. All of them read `OPENGYM_TEST_PG_PORT`, `OPENGYM_TEST_PG_USER` and
`PGPASSWORD`; `test_client_delete_api.py` also reads `OPENGYM_TEST_API_PORT`.

`20261203130000_server_clock_conflicts.sql` decides conflicts on the server's
clock (`test_sync_conflicts.py`). Its `CONFLICTS` table is
`../conflict_cases.json`, which `test/sync_conflict_test.dart` runs as well:
two writes on one timeline in minutes, the first stored as it would be had it
arrived at its time (every trigger off), the second sent through the rules,
and the case names the write that must be stored. Cases that only make sense
on one side stay in that side's suite. The suite checks that a fast or far-future stamp
no longer wins once stored (judged at `accepted_at`, which a losing upload,
an unchanged upload, a rename of the length, or a client cannot move), that a
late offline edit loses to a later one,
tombstone precedence both ways, that an old client reads back its own stamp
(so it does not re-upload), the duration clock, preferences and exercise
definitions under the same rule, that `server_seq` is the write time, so a
late row with an old stamp passes no cursor and a reader's cursor never skips a
write that commits after it read, that a write which changes nothing moves
neither `server_seq` nor `accepted_at`, that rows stored before the migration
(acceptance times NULL, set with every trigger off) keep their time through a
losing upload and, for a block length, through a rename, that `data` keys an older app
leaves out are kept (and null clears them), `public.sync_clock()` behind the
schema fence, and the SQLSTATE class a single rejected row reports.
`test_api.py`'s revision tie now uses a past stamp, because two future stamps
no longer tie. The Dart side of the same cases is `test/sync_conflict_test.dart`,
on the replica in `test/support/replica_api.dart` with `judgesEditTimes` on.

## Where the conflict rules live

Several migrations have redefined the conflict functions, and applied
migrations are never edited. Each function's current definition is the last
one, in:

| Function | Current definition |
| --- | --- |
| `training_internal.keep_newest_row()` | `20261203130000_server_clock_conflicts.sql` |
| `training_internal.keep_exercise_definition()` | `20261203130000_server_clock_conflicts.sql` |
| `public.touch_server_seq()` | `20261203130000_server_clock_conflicts.sql` |

Changing one means a new migration that re-creates it, a new row here, and
the same name in `AUTHORITY` in `test_conflict_function_sources.py`. That
suite fails while a later migration redefines a function this table does not
name, and checks that the database built from the migrations runs exactly the
body the named file holds. Review the Dart mirrors against that file, the
client's edit time (`SyncService._editTime` and the pull's decision) and
`test/support/replica_api.dart`, and add any new shared case to
`../conflict_cases.json`.
