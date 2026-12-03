-- Baseline: the workout tables as production had them before the split
-- migrations (20260904060853 and later), so a database can be built from
-- supabase/migrations alone.
--
-- workout_plans and workout_sessions were created by hand in the Supabase
-- dashboard before this repository tracked migrations. Production already has
-- them, so this migration is NOT run there: mark it applied with
--   supabase migration repair --status applied 20260904000000
-- Everything below is idempotent anyway, and nothing in it touches a table
-- that already exists, so running it on a database that has them is harmless.
--
-- Assumes what Supabase always provides: the auth schema (auth.users,
-- auth.uid()), the extensions schema with uuid-ossp, and the anon,
-- authenticated and service_role roles. A plain Postgres needs those first
-- (see supabase/tests/training_blocks/scaffold.sql).
--
-- The shape is derived from supabase/tests/training_blocks/base_schema.sql (a
-- catalog inventory of production) minus everything the later migrations add:
-- split_id and its foreign key, the split indexes, and the assign_*_split
-- triggers. 20260904060853 then adds split_id, drops and recreates the four
-- policies of each table, and re-grants.

-- Stamps every write with the server's clock; the sync cursor is
-- (user_id, server_seq). Identical to the definition 20260904060853 replaces.
-- Created only when missing: later migrations redefine it (20261203130000
-- stamps the time of the write), and re-running the baseline must not put the
-- old body back.
do $touch$
begin
  if to_regprocedure('public.touch_server_seq()') is null then
    create function public.touch_server_seq()
    returns trigger
    language plpgsql
    set search_path = ''
    as $function$
    begin
      new.server_seq := now();
      return new;
    end;
    $function$;
  end if;
end
$touch$;

-- Each table is created, with its grants, row level security and policies,
-- only when it does not exist. A database that already has it (production, or
-- one that has since tightened the grants in 20261203120000) is never changed
-- or widened. Signed-in users could read, insert, update and delete their own
-- rows; anonymous callers got nothing. service_role keeps whatever Supabase's
-- default privileges give it.
do $baseline$
begin
  if to_regclass('public.workout_plans') is null then
    create table public.workout_plans (
      id uuid not null,
      user_id uuid not null,
      name text not null,
      plan_color bigint,
      data jsonb not null,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      server_seq timestamptz not null default now(),
      deleted_at timestamptz,
      constraint workout_plans_pkey primary key (id),
      constraint workout_plans_user_id_fkey
        foreign key (user_id) references auth.users(id) on delete cascade
    );
    revoke all on table public.workout_plans from anon, authenticated;
    grant select, insert, update, delete on table public.workout_plans to authenticated;
    alter table public.workout_plans enable row level security;

    -- Owner-only access, one policy per command. Created with the table, never
    -- onto an existing one: 20261203120000 drops the DELETE policies, and
    -- re-running this must not bring them back.
    create policy plans_own_select on public.workout_plans
      for select to authenticated using ((select auth.uid()) = user_id);
    create policy plans_own_insert on public.workout_plans
      for insert to authenticated with check ((select auth.uid()) = user_id);
    create policy plans_own_update on public.workout_plans
      for update to authenticated
      using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
    create policy plans_own_delete on public.workout_plans
      for delete to authenticated using ((select auth.uid()) = user_id);
  end if;

  -- plan_id is deliberately not a foreign key: history keeps session rows
  -- whose plan was deleted long ago.
  if to_regclass('public.workout_sessions') is null then
    create table public.workout_sessions (
      id uuid not null,
      user_id uuid not null,
      plan_id uuid,
      plan_name text not null,
      week_number integer not null default 1,
      date timestamptz not null,
      data jsonb not null,
      created_at timestamptz not null default now(),
      updated_at timestamptz not null default now(),
      server_seq timestamptz not null default now(),
      deleted_at timestamptz,
      constraint workout_sessions_pkey primary key (id),
      constraint workout_sessions_user_id_fkey
        foreign key (user_id) references auth.users(id) on delete cascade
    );
    revoke all on table public.workout_sessions from anon, authenticated;
    grant select, insert, update, delete on table public.workout_sessions to authenticated;
    alter table public.workout_sessions enable row level security;

    create policy sessions_own_select on public.workout_sessions
      for select to authenticated using ((select auth.uid()) = user_id);
    create policy sessions_own_insert on public.workout_sessions
      for insert to authenticated with check ((select auth.uid()) = user_id);
    create policy sessions_own_update on public.workout_sessions
      for update to authenticated
      using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id);
    create policy sessions_own_delete on public.workout_sessions
      for delete to authenticated using ((select auth.uid()) = user_id);
  end if;
end
$baseline$;

create index if not exists workout_plans_user_seq_idx
  on public.workout_plans (user_id, server_seq);

create index if not exists workout_sessions_user_seq_idx
  on public.workout_sessions (user_id, server_seq);

create index if not exists workout_sessions_user_plan_idx
  on public.workout_sessions (user_id, plan_id, week_number);

do $baseline$
begin
  if not exists (
    select 1 from pg_trigger
    where tgrelid = 'public.workout_plans'::regclass and tgname = 't_plans_seq'
  ) then
    create trigger t_plans_seq
      before insert or update on public.workout_plans
      for each row execute function public.touch_server_seq();
  end if;

  if not exists (
    select 1 from pg_trigger
    where tgrelid = 'public.workout_sessions'::regclass and tgname = 't_sessions_seq'
  ) then
    create trigger t_sessions_seq
      before insert or update on public.workout_sessions
      for each row execute function public.touch_server_seq();
  end if;
end
$baseline$;

revoke execute on function public.touch_server_seq() from public, anon, authenticated;
