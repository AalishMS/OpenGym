-- Signed-in clients can no longer hard-delete workout_plans or
-- workout_sessions.
--
-- The app never does: removing a plan or a session sets deleted_at (a
-- tombstone) through an upsert, so the delete reaches the user's other devices
-- on their next pull. A hard DELETE leaves no tombstone, so other devices keep
-- the row, and it comes back on the next push.
--
-- Nothing on the server relies on the client's DELETE privilege either:
--   * splits are tombstoned, and cascade_split_tombstone() updates the rows;
--   * delete_training_block() tombstones;
--   * the foreign-key cascades (a deleted account, a hard-deleted split) run as
--     the table owner, which is unaffected;
--   * service_role bypasses row level security and keeps its own grants.
-- No other synced table grants DELETE to authenticated (splits,
-- split_preferences, the training tables and exercise_definitions are
-- select/insert/update only), so these two are the whole list.
--
-- The DELETE policies go too, so a stray future grant would not reopen it.

revoke delete on table public.workout_plans from authenticated;
revoke delete on table public.workout_sessions from authenticated;

drop policy if exists plans_own_delete on public.workout_plans;
drop policy if exists sessions_own_delete on public.workout_sessions;
