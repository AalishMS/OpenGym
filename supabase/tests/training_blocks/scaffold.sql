-- Local test scaffolding for a database built from supabase/migrations alone,
-- with no base_schema.sql fixture: the roles, auth schema and extension that a
-- Supabase project already provides. Never load this into a Supabase project.
-- Roles are cluster-wide, so each is created only when missing (the Supabase
-- Postgres image already has them).
do $scaffold$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'service_role') then
    create role service_role nologin bypassrls;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticator') then
    create role authenticator login noinherit;
  end if;
end
$scaffold$;
grant anon, authenticated to authenticator;
create schema auth;
create schema extensions;
create extension "uuid-ossp" with schema extensions;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select (nullif(current_setting('request.jwt.claims', true), '')::jsonb->>'sub')::uuid $$;
grant usage on schema auth, extensions to anon, authenticated, service_role;
grant execute on function auth.uid() to anon, authenticated, service_role;
