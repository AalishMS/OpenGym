-- Schema 5: the settings the app stores inside a plan's or workout's exercises
-- (supersets, progression, load type, rep ranges, written guidance, sets left
-- for next time) are safe from apps that do not know them. The server keeps the
-- top-level keys of `data` that an upload leaves out (20261203130000), but
-- `exercises` is one key: an app before schema 5 uploads the list whole,
-- without those settings, and erases them. An account activated at 5 refuses
-- such an app (PT426) until it is updated.
--
-- Apply before releasing the client that asks for 5; without it that client
-- falls back to 4 and the settings stay exposed. Installation alone upgrades
-- and refuses nobody: an account rises to 5 when an updated app first syncs it.
-- No stored row changes.

-- The ALTER needs a brief exclusive lock. Give up rather than queue behind a
-- long transaction; the file is safe to run again. Reset at the end.
set lock_timeout = '5s';
alter table public.account_training_capabilities
  drop constraint if exists account_training_capabilities_minimum_training_schema_check,
  add constraint account_training_capabilities_minimum_training_schema_check
    check (minimum_training_schema in (1, 2, 3, 4, 5));

-- Same as 20261116120000, now accepting header 5.
create or replace function public.activate_training_schema() returns integer
language plpgsql security definer set search_path = '' as $$
declare
  owner uuid := auth.uid();
  header text := coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-opengym-training-schema','');
  requested integer;
  previous integer;
begin
  if owner is null then raise insufficient_privilege; end if;
  if header not in ('1','2','3','4','5') then
    raise sqlstate 'PT426' using message='Update OpenGym to prepare training data';
  end if;
  requested := header::integer;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('training-account:' || owner::text,0));
  select minimum_training_schema into previous from public.account_training_capabilities where user_id=owner;
  if previous is not null and requested<previous then
    raise sqlstate 'PT426' using message='Update OpenGym to sync this account';
  end if;
  if previous is null then
    insert into public.account_training_capabilities values(owner,requested);
    perform training_internal.normalize_account();
  elsif requested>previous then
    update public.account_training_capabilities set minimum_training_schema=requested where user_id=owner;
  end if;
  if requested>=2 then perform training_internal.prepare_lazy_weeks(owner); end if;
  return requested;
end
$$;
revoke all on function public.activate_training_schema() from public, anon;
grant execute on function public.activate_training_schema() to authenticated;

reset lock_timeout;
notify pgrst, 'reload schema';
