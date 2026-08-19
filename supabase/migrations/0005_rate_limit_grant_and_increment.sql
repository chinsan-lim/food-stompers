-- supabase/migrations/0005_rate_limit_grant_and_increment.sql

-- PostgREST requires table-level GRANTs alongside RLS (this project's
-- supabase/config.toml has auto_expose_new_tables unset, so new tables are
-- not auto-granted). service_role only, matching "only touched by the
-- Edge Function" above; no authenticated/anon grant since this table is
-- never meant to be reachable with a user JWT.
grant select, insert, update on public.rate_limits to service_role;

-- Atomic upsert-and-increment: avoids the read-then-write race where two
-- concurrent requests from the same user in the same window could both
-- read the same count and one increment gets lost. Returns the count
-- AFTER incrementing, so the caller checks the post-increment value.
create or replace function public.increment_rate_limit(p_user_id uuid, p_window_start timestamptz)
returns integer
language sql
security definer
set search_path = public
as $$
  insert into public.rate_limits (user_id, window_start, request_count)
  values (p_user_id, p_window_start, 1)
  on conflict (user_id, window_start)
  do update set request_count = rate_limits.request_count + 1
  returning request_count;
$$;

grant execute on function public.increment_rate_limit(uuid, timestamptz) to service_role;
