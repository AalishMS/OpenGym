#!/usr/bin/env bash
# Builds a disposable Postgres + PostgREST and runs the Python SQL tests in
# supabase/tests/training_blocks. Used by CI (.github/workflows/ci.yml) and
# runnable by hand:
#
#   supabase/tests/run_sql_tests.sh
#   OPENGYM_TEST_PG_PORT=55443 OPENGYM_TEST_API_PORT=55444 supabase/tests/run_sql_tests.sh
#
# Needs docker, curl, tar, xz, python3 (with venv) and the `USER` of the person
# running it. Everything is bound to 127.0.0.1 and removed on exit. It never
# touches a remote project.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TESTS="$ROOT/supabase/tests/training_blocks"

# --- Overridable settings ---------------------------------------------------
PG_IMAGE="${OPENGYM_TEST_PG_IMAGE:-public.ecr.aws/supabase/postgres:17.6.1.155}"
PG_PORT="${OPENGYM_TEST_PG_PORT:-55439}"
API_PORT="${OPENGYM_TEST_API_PORT:-55440}"
POSTGREST_VERSION="${OPENGYM_TEST_POSTGREST_VERSION:-v16.5}"
CONTAINER="${OPENGYM_TEST_CONTAINER:-opengym-sql-tests-$$}"
# Where the downloaded PostgREST binary and the Python venv are cached.
CACHE_DIR="${OPENGYM_TEST_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/opengym-sql-tests}"
# Migrations are loaded from this timestamp onward, after base_schema.sql. The
# fixture already contains the earlier split migrations. When a baseline
# migration lets the schema be built from migrations alone, change
# load_schema_files() below (and drop this variable).
MIGRATIONS_FROM="${OPENGYM_TEST_MIGRATIONS_FROM:-20261028}"

DB_USER="${USER:-$(id -un)}"
DB_NAME=opengym_training_blocks_test
DB_PASSWORD=opengym-test-superuser
AUTH_PASSWORD=opengym-test-authenticator
JWT_SECRET='opengym-training-blocks-isolated-test-secret-32-characters'

export PGPASSWORD="$DB_PASSWORD"          # read by the Python tests (libpq)
export OPENGYM_TEST_PG_PORT="$PG_PORT"
export OPENGYM_TEST_API_PORT="$API_PORT"
export USER="$DB_USER"

WORK="$(mktemp -d)"
POSTGREST_PID=""

cleanup() {
  status=$?
  [ -n "$POSTGREST_PID" ] && kill "$POSTGREST_PID" 2>/dev/null || true
  docker rm -f "$CONTAINER" >/dev/null 2>&1 || true
  rm -rf "$WORK"
  exit "$status"
}
trap cleanup EXIT

psql_in() {  # psql_in <database> [psql args...]; SQL on stdin
  local db="$1"; shift
  docker exec -i -e PGPASSWORD="$DB_PASSWORD" "$CONTAINER" \
    psql -h 127.0.0.1 -U "$DB_USER" -d "$db" -v ON_ERROR_STOP=1 -q "$@"
}

# Prints, in load order, the SQL to apply. This is the one place that decides
# which files make up the schema under test.
load_schema_files() {
  # base_schema.sql minus its `create role` lines: the image already has the
  # Supabase roles, and ensure_roles() below covers a plain Postgres image.
  grep -v '^create role ' "$TESTS/base_schema.sql"
  local f
  for f in "$ROOT"/supabase/migrations/*.sql; do
    [ "$(basename "$f")" \> "$MIGRATIONS_FROM" ] && cat "$f" || true
  done
}

echo "==> Starting Postgres ($PG_IMAGE) on 127.0.0.1:$PG_PORT"
# The Supabase image's superuser is supabase_admin (password POSTGRES_PASSWORD).
# Add a superuser named after the runner user: the Python tests connect as
# $USER, with PGPASSWORD.
docker run -d --name "$CONTAINER" \
  -p "127.0.0.1:$PG_PORT:5432" \
  -e POSTGRES_PASSWORD="$DB_PASSWORD" \
  "$PG_IMAGE" >/dev/null

# Init runs a temporary socket-only server first, so a TCP connection that
# succeeds is the real server.
ready=0
for _ in $(seq 1 120); do
  if docker exec -e PGPASSWORD="$DB_PASSWORD" "$CONTAINER" \
       psql -h 127.0.0.1 -U supabase_admin -d postgres -Atqc 'select 1' >/dev/null 2>&1; then
    ready=1; break
  fi
  sleep 1
done
[ "$ready" = 1 ] || { docker logs "$CONTAINER" | tail -30; echo "Postgres never became ready" >&2; exit 1; }
docker exec -e PGPASSWORD="$DB_PASSWORD" "$CONTAINER" \
  psql -h 127.0.0.1 -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q \
  -c "create role \"$DB_USER\" superuser login password '$DB_PASSWORD'"

echo "==> Creating $DB_NAME and loading the schema"
psql_in postgres -c "create database $DB_NAME"
psql_in "$DB_NAME" <<SQL
do \$\$ begin
  if not exists (select from pg_roles where rolname = 'anon') then create role anon nologin; end if;
  if not exists (select from pg_roles where rolname = 'authenticated') then create role authenticated nologin; end if;
  if not exists (select from pg_roles where rolname = 'service_role') then create role service_role nologin bypassrls; end if;
  if not exists (select from pg_roles where rolname = 'authenticator') then create role authenticator login noinherit; end if;
end \$\$;
-- PostgREST must connect AS authenticator so its pgrst.db_pre_request setting applies.
alter role authenticator login password '$AUTH_PASSWORD';
SQL
load_schema_files | psql_in "$DB_NAME"

echo "==> Fetching PostgREST $POSTGREST_VERSION"
mkdir -p "$CACHE_DIR/postgrest-$POSTGREST_VERSION"
if [ ! -x "$CACHE_DIR/postgrest-$POSTGREST_VERSION/postgrest" ]; then
  curl -fsSL "https://github.com/PostgREST/postgrest/releases/download/$POSTGREST_VERSION/postgrest-$POSTGREST_VERSION-linux-static-x86-64.tar.xz" \
    | tar -xJ -C "$CACHE_DIR/postgrest-$POSTGREST_VERSION"
fi

cat > "$WORK/postgrest.conf" <<CONF
db-uri = "postgresql://authenticator:$AUTH_PASSWORD@127.0.0.1:$PG_PORT/$DB_NAME"
db-schemas = "public"
db-anon-role = "anon"
jwt-secret = "$JWT_SECRET"
server-host = "127.0.0.1"
server-port = $API_PORT
CONF
echo "==> Starting PostgREST on 127.0.0.1:$API_PORT"
"$CACHE_DIR/postgrest-$POSTGREST_VERSION/postgrest" "$WORK/postgrest.conf" \
  >"$WORK/postgrest.log" 2>&1 &
POSTGREST_PID=$!

# The first request after a schema build can fail once while PostgREST loads its
# schema cache, so wait until two consecutive requests succeed.
ready=0
for _ in $(seq 1 60); do
  if curl -fs -o /dev/null "http://127.0.0.1:$API_PORT/" \
     && curl -fs -o /dev/null "http://127.0.0.1:$API_PORT/"; then ready=1; break; fi
  kill -0 "$POSTGREST_PID" 2>/dev/null || { cat "$WORK/postgrest.log"; echo "PostgREST exited" >&2; exit 1; }
  sleep 1
done
[ "$ready" = 1 ] || { cat "$WORK/postgrest.log"; echo "PostgREST never became ready" >&2; exit 1; }

echo "==> Python environment"
if [ ! -x "$CACHE_DIR/venv/bin/python" ]; then
  python3 -m venv "$CACHE_DIR/venv"
  "$CACHE_DIR/venv/bin/pip" install -q 'psycopg[binary]'
fi

echo "==> Running SQL tests"
cd "$TESTS"
PY="$CACHE_DIR/venv/bin/python"
"$PY" test_api.py
"$PY" test_lazy_weeks.py
"$PY" test_block_lifecycle.py
"$PY" test_exercise_identity.py
echo "==> SQL tests passed"
