-- Conflicts are decided by when an edit was made, judged on the server's clock,
-- and fields a newer app writes survive an upload from an older one. Apply
-- before releasing the client that calls public.sync_clock(). It adds only
-- nullable columns, upgrades no account and fences no client: every released
-- app keeps syncing against it, including the ones that stamp edits with their
-- own clock.
--
-- 1. accepted_at is when the server accepted the stored version of a row, and
--    planned_week_count_accepted_at when it accepted a block's current length.
--    They change only when an incoming edit (or length) wins: an upload that
--    loses, or an upload that changes nothing, leaves them alone, and so does a
--    rename for the length. Null on rows stored before this migration, which
--    then fall back to server_seq; the first write that changes such a row
--    pins them to the server_seq it had, before server_seq moves (see 3).
-- 2. A stored row's edit time is least(updated_at, accepted_at): a row cannot
--    have been edited after the server accepted it, so a stamp from a phone
--    whose clock runs fast stops counting as later the moment it is stored. An
--    incoming row's edit time is least(updated_at, now()) for the same reason.
--    The block length clock is judged the same way against its own column.
--    Rows keep the updated_at their writer sent, so an older app that compares
--    its upload with the stored row still finds its own stamp and marks it
--    synced instead of uploading it again on every sync.
-- 3. server_seq is the time the row was last changed (clock_timestamp()), not
--    the start of its transaction. Every write of an account holds the account
--    lock (training_internal.guard_training_schema) from before that moment
--    until it commits, so per account server_seq follows commit order and a
--    pull cursor cannot pass a row that commits later. A write that changes
--    nothing (an upload that lost, or one that sent what is stored) moves
--    nothing, so it is not pulled again and a row stored before this migration
--    keeps the server_seq its edit time falls back to.
-- 4. public.sync_clock() returns the server's clock. Clients measure their
--    offset from it on each sync and stamp edits with corrected time.
-- 5. Keys of `data` that an incoming plan, workout or exercise row does not
--    carry are kept from the stored row: an older app does not know them (a
--    1.0.22-1.0.25 upload has no planExerciseIds). A client that means to clear
--    a field sends it as null, so a field is never removed from `data`.

-- The ALTERs and the trigger changes below need a brief exclusive lock each.
-- Give up rather than queue behind a long transaction; the file is safe to run
-- again. Reset at the end.
set lock_timeout = '5s';
alter table public.splits add column if not exists accepted_at timestamptz;
alter table public.split_preferences add column if not exists accepted_at timestamptz;
alter table public.workout_plans add column if not exists accepted_at timestamptz;
alter table public.workout_sessions add column if not exists accepted_at timestamptz;
alter table public.training_blocks add column if not exists accepted_at timestamptz;
alter table public.training_blocks add column if not exists planned_week_count_accepted_at timestamptz;
alter table public.training_weeks add column if not exists accepted_at timestamptz;
alter table public.workout_progress add column if not exists accepted_at timestamptz;
alter table public.exercise_definitions add column if not exists accepted_at timestamptz;

-- (1) A new row is accepted when it is inserted. The server owns both
-- columns: whatever a client sends for them is replaced here, and on an
-- upsert that hits an existing row keep_newest_row puts the stored values
-- back before it decides.
create or replace function training_internal.accept_insert() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.accepted_at := pg_catalog.clock_timestamp();
  -- Nested so the column is only read on the table that has it.
  if tg_table_name='training_blocks' then
    new.planned_week_count_accepted_at :=
      case when new.planned_week_count_updated_at is null then null else pg_catalog.clock_timestamp() end;
  end if;
  return new;
end
$$;
revoke all on function training_internal.accept_insert() from public, anon, authenticated;
do $$
declare table_name text;
begin
  foreach table_name in array array['splits','split_preferences','workout_plans','workout_sessions',
                                    'training_blocks','training_weeks','workout_progress','exercise_definitions'] loop
    execute format('drop trigger if exists a_accept_insert on public.%I', table_name);
    execute format('create trigger a_accept_insert before insert on public.%I for each row execute function training_internal.accept_insert()', table_name);
  end loop;
end
$$;

-- Re-created from the 20261116120000 definition (no later migration touched
-- it). Only the edit times (2), the length clock judged the same way, the
-- acceptance times (1) and the retained data keys (5) change.
create or replace function training_internal.keep_newest_row() returns trigger
language plpgsql set search_path = '' as $$
declare
  old_clock timestamptz;
  new_clock timestamptz;
  old_edit timestamptz := least(old.updated_at, coalesce(old.accepted_at, old.server_seq));
  new_edit timestamptz := least(new.updated_at, pg_catalog.now());
begin
  -- The acceptance times are the server's; an upload cannot set them.
  new.accepted_at := old.accepted_at;
  if tg_table_name='split_preferences' then
    if new_edit < old_edit then return old; end if;
  else
    if old.deleted_at is not null and new.deleted_at is null then return old; end if;
    if tg_table_name='training_blocks' then
      new.planned_week_count_accepted_at := old.planned_week_count_accepted_at;
      -- least() skips nulls, so a missing clock is spelled out as -infinity.
      old_clock := case when old.planned_week_count_updated_at is null then '-infinity'::timestamptz
                        else least(old.planned_week_count_updated_at,
                                   coalesce(old.planned_week_count_accepted_at, old.server_seq)) end;
      -- A write that leaves the clock as stored (an older client omits the
      -- column, a current one echoes it) ties with it, as before.
      if new.planned_week_count_updated_at is not distinct from old.planned_week_count_updated_at then
        new_clock := old_clock;
      else
        new_clock := case when new.planned_week_count_updated_at is null then '-infinity'::timestamptz
                          else least(new.planned_week_count_updated_at, pg_catalog.now()) end;
      end if;
      if new.planned_week_count is null or
         (old.planned_week_count is not null and old_clock > new_clock) then
        new.planned_week_count := old.planned_week_count;
        new.planned_week_count_updated_at := old.planned_week_count_updated_at;
        new.planned_week_count_accepted_at := old.planned_week_count_accepted_at;
      elsif old.planned_week_count is not null and old_clock = new_clock then
        new.planned_week_count := greatest(new.planned_week_count,old.planned_week_count);
        new.planned_week_count_accepted_at := old.planned_week_count_accepted_at;
      elsif new.planned_week_count_updated_at is distinct from old.planned_week_count_updated_at then
        new.planned_week_count_accepted_at := pg_catalog.clock_timestamp();
      end if;
      old.planned_week_count := new.planned_week_count;
      old.planned_week_count_updated_at := new.planned_week_count_updated_at;
      old.planned_week_count_accepted_at := new.planned_week_count_accepted_at;
    end if;
    -- Nested so `data` is only read on the tables that have it.
    if tg_table_name in ('workout_plans','workout_sessions') then
      if pg_catalog.jsonb_typeof(old.data)='object' and pg_catalog.jsonb_typeof(new.data)='object' then
        new.data := old.data || new.data;
      end if;
    end if;
    if not (old.deleted_at is null and new.deleted_at is not null) then
      if new_edit < old_edit then return old; end if;
      if tg_table_name='workout_progress' then
        -- A metadata backfill, not an edit: it keeps the acceptance time.
        if old.available_week_ids is null and new.available_week_ids is not null and
           (to_jsonb(new)-'available_week_ids'-'server_seq') =
           (to_jsonb(old)-'available_week_ids'-'server_seq') then return new; end if;
        if new.revision=training_internal.initial_revision(new.split_id,new.plan_id) then return old; end if;
        if new_edit=old_edit and new.revision::text < old.revision::text then return old; end if;
      end if;
    end if;
  end if;
  -- The incoming version is accepted. It counts as an edit only if it changes
  -- something besides the server's own columns.
  if (to_jsonb(new)-'server_seq'-'accepted_at'-'planned_week_count_accepted_at') is distinct from
     (to_jsonb(old)-'server_seq'-'accepted_at'-'planned_week_count_accepted_at') then
    new.accepted_at := pg_catalog.clock_timestamp();
  end if;
  return new;
end
$$;

-- Re-created from the 20261105120000 definition: the same edit and acceptance
-- times and retained data keys. Merge precedence still compares the incoming
-- row as sent, before any key is retained.
create or replace function training_internal.keep_exercise_definition() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.accepted_at := old.accepted_at;
  -- A late unmerged copy cannot undo an explicit merge. Conflicting merges
  -- otherwise follow LWW; the client resolves opposing offline cycles by ID.
  if old.data->>'mergedIntoId' is not null and new.data->>'mergedIntoId' is null then return old; end if;
  if (old.data->>'mergedIntoId' is not null or new.data->>'mergedIntoId' is null) and
     least(new.updated_at, pg_catalog.now()) < least(old.updated_at, coalesce(old.accepted_at, old.server_seq)) then
    return old;
  end if;
  if pg_catalog.jsonb_typeof(old.data)='object' and pg_catalog.jsonb_typeof(new.data)='object' then
    new.data := old.data || new.data;
  end if;
  if (to_jsonb(new)-'server_seq'-'accepted_at') is distinct from (to_jsonb(old)-'server_seq'-'accepted_at') then
    new.accepted_at := pg_catalog.clock_timestamp();
  end if;
  return new;
end
$$;
revoke all on function training_internal.keep_exercise_definition() from public, anon, authenticated;

-- (3) The time the row is changed. Every synced table's t_*_seq trigger, the
-- last BEFORE trigger on each, calls this, so NEW is final here; it keeps the
-- grants it had (execution revoked from clients).
create or replace function public.touch_server_seq() returns trigger
language plpgsql set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    if (pg_catalog.to_jsonb(new) - 'server_seq') is not distinct from
       (pg_catalog.to_jsonb(old) - 'server_seq') then
      new.server_seq := old.server_seq;
      return new;
    end if;
    -- (1) A row stored before this migration has no acceptance times. It was
    -- accepted no later than its last change, so pin that before it moves:
    -- otherwise this write (a rename, a merged length, a backfill) would make
    -- a stale clock count as recent.
    if tg_table_name in ('splits','split_preferences','workout_plans','workout_sessions',
                         'training_blocks','training_weeks','workout_progress','exercise_definitions') then
      if new.accepted_at is null then new.accepted_at := old.server_seq; end if;
      -- Nested so the column is only read on the table that has it.
      if tg_table_name = 'training_blocks' then
        if new.planned_week_count_accepted_at is null and new.planned_week_count_updated_at is not null then
          new.planned_week_count_accepted_at := old.server_seq;
        end if;
      end if;
    end if;
  end if;
  new.server_seq := pg_catalog.clock_timestamp();
  return new;
end
$$;

-- (4) The clock at the moment of the call, not the start of the request's
-- transaction (which may have waited for the account lock). Declared stable,
-- so clients can call it with GET; the pre-request guard then takes only the
-- account's shared lock.
create or replace function public.sync_clock() returns timestamptz
language sql stable set search_path = '' as $$ select pg_catalog.clock_timestamp() $$;
revoke all on function public.sync_clock() from public, anon;
grant execute on function public.sync_clock() to authenticated;

reset lock_timeout;
notify pgrst, 'reload schema';
