-- Conflicts are decided by when an edit was made, judged on the server's clock,
-- and fields a newer app writes survive an upload from an older one. Apply
-- before releasing the client that calls public.sync_clock(). It changes no
-- table, upgrades no account and fences no client: every released app keeps
-- syncing against it, including the ones that stamp edits with their own clock.
--
-- 1. A stored row's edit time is least(updated_at, server_seq): a row cannot
--    have been edited after the server stored it, so a stamp from a phone whose
--    clock runs fast stops counting as later the moment it is stored. An
--    incoming row's edit time is least(updated_at, now()) for the same reason.
--    Rows keep the updated_at their writer sent, so an older app that compares
--    its upload with the stored row still finds its own stamp and marks it
--    synced instead of uploading it again on every sync.
-- 2. server_seq is the time the row was written (clock_timestamp()), not the
--    start of its transaction. Every write of an account holds the account
--    lock (training_internal.guard_training_schema) from before that moment
--    until it commits, so per account server_seq follows commit order and a
--    pull cursor cannot pass a row that commits later.
-- 3. public.sync_clock() returns the server's clock. Clients measure their
--    offset from it on each sync and stamp edits with corrected time.
-- 4. Keys of `data` that an incoming plan, workout or exercise row does not
--    carry are kept from the stored row: an older app does not know them (a
--    1.0.22-1.0.25 upload has no planExerciseIds). A client that means to clear
--    a field sends it as null, so a field is never removed from `data`.

-- Re-created from the 20261116120000 definition (no later migration touched
-- it). Only the edit times (1), the duration clock judged the same way, and
-- the retained data keys (4) change.
create or replace function training_internal.keep_newest_row() returns trigger
language plpgsql set search_path = '' as $$
declare
  old_clock timestamptz;
  new_clock timestamptz;
  old_edit timestamptz := least(old.updated_at, old.server_seq);
  new_edit timestamptz := least(new.updated_at, pg_catalog.now());
begin
  if tg_table_name='split_preferences' then
    if new_edit < old_edit then return old; end if;
    return new;
  end if;
  if old.deleted_at is not null and new.deleted_at is null then return old; end if;
  if tg_table_name='training_blocks' then
    -- least() skips nulls, so a missing clock is spelled out as -infinity.
    old_clock := case when old.planned_week_count_updated_at is null then '-infinity'::timestamptz
                      else least(old.planned_week_count_updated_at, old.server_seq) end;
    -- A write that leaves the clock as stored (an older client omits the
    -- column) ties with it, as before.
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
    elsif old.planned_week_count is not null and old_clock = new_clock then
      new.planned_week_count := greatest(new.planned_week_count,old.planned_week_count);
    end if;
    old.planned_week_count := new.planned_week_count;
    old.planned_week_count_updated_at := new.planned_week_count_updated_at;
  end if;
  -- Nested so `data` is only read on the tables that have it.
  if tg_table_name in ('workout_plans','workout_sessions') then
    if pg_catalog.jsonb_typeof(old.data)='object' and pg_catalog.jsonb_typeof(new.data)='object' then
      new.data := old.data || new.data;
    end if;
  end if;
  if old.deleted_at is null and new.deleted_at is not null then return new; end if;
  if new_edit < old_edit then return old; end if;
  if tg_table_name='workout_progress' then
    if old.available_week_ids is null and new.available_week_ids is not null and
       (to_jsonb(new)-'available_week_ids'-'server_seq') =
       (to_jsonb(old)-'available_week_ids'-'server_seq') then return new; end if;
    if new.revision=training_internal.initial_revision(new.split_id,new.plan_id) then return old; end if;
    if new_edit=old_edit and new.revision::text < old.revision::text then return old; end if;
  end if;
  return new;
end
$$;

-- Re-created from the 20261105120000 definition: the same edit times (1) and
-- retained data keys (4). Merge precedence still compares the incoming row as
-- sent, before any key is retained.
create or replace function training_internal.keep_exercise_definition() returns trigger
language plpgsql set search_path = '' as $$
declare
  kept jsonb := new.data;
begin
  if pg_catalog.jsonb_typeof(old.data)='object' and pg_catalog.jsonb_typeof(new.data)='object' then
    kept := old.data || new.data;
  end if;
  -- A late unmerged copy cannot undo an explicit merge. Conflicting merges
  -- otherwise follow LWW; the client resolves opposing offline cycles by ID.
  if old.data->>'mergedIntoId' is not null and new.data->>'mergedIntoId' is null then return old; end if;
  if old.data->>'mergedIntoId' is null and new.data->>'mergedIntoId' is not null then
    new.data := kept;
    return new;
  end if;
  if least(new.updated_at, pg_catalog.now()) < least(old.updated_at, old.server_seq) then return old; end if;
  new.data := kept;
  return new;
end
$$;
revoke all on function training_internal.keep_exercise_definition() from public, anon, authenticated;

-- (2) The time the row is written. Every synced table's t_*_seq trigger calls
-- this, and it keeps the grants it had (execution revoked from clients).
create or replace function public.touch_server_seq() returns trigger
language plpgsql set search_path = '' as $$
begin
  new.server_seq := pg_catalog.clock_timestamp();
  return new;
end
$$;

-- (3) Stable, so clients can call it with GET; the pre-request guard then takes
-- only the account's shared lock.
create or replace function public.sync_clock() returns timestamptz
language sql stable set search_path = '' as $$ select pg_catalog.now() $$;
revoke all on function public.sync_clock() from public, anon;
grant execute on function public.sync_clock() to authenticated;

notify pgrst, 'reload schema';
