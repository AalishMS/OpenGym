-- Keeps every synced row, and each account as a whole, to a generous size.
--
--   one row       1 MB of text. A long workout with notes is about 10 KB.
--   one account  64 MB as stored. 2,000 workouts take about 2 MB.
--
-- Only what a write adds is judged. A row that is already larger, or an account
-- that already holds more, can still be edited, made smaller, deleted and read;
-- it only can't grow. No stored row is read or changed by installing this.
--
-- A refusal is a check violation (23514), like the split limit's. Every app
-- that sets refused rows aside keeps the row on the device, syncs the rest and
-- tries it again later. The app needs no update for this, and works the same
-- on a server without it.

-- Creating a trigger needs a brief exclusive lock. Give up rather than queue
-- behind a long transaction; the file is safe to run again. Reset at the end.
set lock_timeout = '5s';

-- The size of a row's content as text, without the stamps: deleting a row or
-- saving it again as it was must never count as growing it. A stamp is about
-- 30 characters, so what one holds past 64 is content.
create or replace function training_internal.row_size(row_value jsonb) returns integer
language sql immutable set search_path = '' as $$
  select pg_catalog.octet_length((
    row_value
      - array['updated_at','deleted_at','server_seq','accepted_at',
              'planned_week_count_updated_at','planned_week_count_accepted_at']
      #- '{data,updatedAt}' #- '{data,deletedAt}'
  )::text)
    + greatest(pg_catalog.octet_length(coalesce(row_value #>> '{data,updatedAt}','')) - 64, 0)
    + greatest(pg_catalog.octet_length(coalesce(row_value #>> '{data,deletedAt}','')) - 64, 0)
$$;

-- What an account's rows take up, compressed as they are stored. 200 bytes a
-- row stands for the columns of a fixed size and the indexes.
create or replace function training_internal.storage_used(account uuid) returns bigint
language sql stable set search_path = '' as $$
  select
    (select coalesce(sum(200 + pg_catalog.pg_column_size(data) + coalesce(pg_catalog.pg_column_size(plan_name),0)),0)
       from public.workout_sessions where user_id = account)
  + (select coalesce(sum(200 + pg_catalog.pg_column_size(data) + coalesce(pg_catalog.pg_column_size(name),0)),0)
       from public.workout_plans where user_id = account)
  + (select coalesce(sum(200 + pg_catalog.pg_column_size(data)),0)
       from public.exercise_definitions where user_id = account)
  + (select coalesce(sum(200 + coalesce(pg_catalog.pg_column_size(available_week_ids),0)),0)
       from public.workout_progress where user_id = account)
  + 200 * ((select count(*) from public.splits where user_id = account)
         + (select count(*) from public.training_blocks where user_id = account)
         + (select count(*) from public.training_weeks where user_id = account))
$$;

-- Runs once per statement, after it. An upsert fires both triggers, each with
-- only the rows it really inserted or updated, so an upload of a row the
-- server already has is judged as the edit it is. The server fills in links
-- while it deletes a row, so a row being deleted may gain a little: deleting
-- always works.
--
-- A row grows when its text does, or when it takes more space as stored. The
-- same length of text can compress a little worse after an edit, so a full
-- account may gain 1 KB a row that way, until it holds twice the limit.
create or replace function training_internal.enforce_storage_limits() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  account_limit constant bigint := 67108864;
  stored text;           -- What storage_used counts of a row of this table.
  largest integer;       -- The largest row this statement made or made larger.
  fuller boolean;        -- Whether any row takes more space as stored,
  much_fuller boolean;   -- and more than an edit of the same length explains.
  account uuid;
  used bigint;
begin
  if tg_op = 'INSERT' then
    select max(training_internal.row_size(to_jsonb(n))) into largest from new_rows n;
  else
    stored := case tg_table_name
      when 'workout_sessions' then 'pg_catalog.pg_column_size(%1$s.data) + coalesce(pg_catalog.pg_column_size(%1$s.plan_name),0)'
      when 'workout_plans' then 'pg_catalog.pg_column_size(%1$s.data) + coalesce(pg_catalog.pg_column_size(%1$s.name),0)'
      when 'exercise_definitions' then 'pg_catalog.pg_column_size(%1$s.data)'
      when 'workout_progress' then 'coalesce(pg_catalog.pg_column_size(%1$s.available_week_ids),0)'
      else '0' end;
    -- The new size as stored is read from the table: new_rows holds the rows
    -- as they were sent.
    execute format($q$
      select max(s.size) filter (where s.size > s.old_size + s.spare),
             bool_or(s.stored > s.old_stored + s.spare),
             bool_or(s.stored > s.old_stored + 1024)
        from (
          select training_internal.row_size(to_jsonb(n)) as size,
                 coalesce(training_internal.row_size(to_jsonb(o)),0) as old_size,
                 %1$s as stored, coalesce(%2$s,0) as old_stored,
                 case when to_jsonb(n)->>'deleted_at' is not null and to_jsonb(o)->>'deleted_at' is null
                      then 1024 else 0 end as spare
            from new_rows n
            join public.%3$I t on t.user_id = n.user_id and t.id = n.id
            left join old_rows o on o.user_id = n.user_id and o.id = n.id
        ) s
    $q$, format(stored, 't'), format(stored, 'o'), tg_table_name) into largest, fuller, much_fuller;
  end if;
  if largest > 1048576 then
    raise exception 'This row is too large to sync' using errcode='23514';
  end if;
  if largest is null and not coalesce(fuller, false) then return null; end if;
  for account in select distinct n.user_id from new_rows n loop
    used := training_internal.storage_used(account);
    if (used > account_limit and (largest is not null or much_fuller)) or used > 2 * account_limit then
      raise exception 'This account has no room for more training data' using errcode='23514';
    end if;
  end loop;
  return null;
end
$$;

do $$
declare table_name text;
begin
  foreach table_name in array array['splits','training_blocks','training_weeks','workout_plans',
                                    'workout_sessions','workout_progress','exercise_definitions'] loop
    execute format('drop trigger if exists z_storage_limits_insert on public.%I', table_name);
    execute format('drop trigger if exists z_storage_limits_update on public.%I', table_name);
    execute format('create trigger z_storage_limits_insert after insert on public.%I
      referencing new table as new_rows
      for each statement execute function training_internal.enforce_storage_limits()', table_name);
    execute format('create trigger z_storage_limits_update after update on public.%I
      referencing old table as old_rows new table as new_rows
      for each statement execute function training_internal.enforce_storage_limits()', table_name);
  end loop;
end
$$;

revoke all on function training_internal.row_size(jsonb), training_internal.storage_used(uuid),
  training_internal.enforce_storage_limits() from public, anon, authenticated;

reset lock_timeout;
