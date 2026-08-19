-- supabase/migrations/0004_create_rate_limits.sql
create table public.rate_limits (
  user_id uuid not null references auth.users(id) on delete cascade,
  window_start timestamptz not null,
  request_count integer not null default 1,
  primary key (user_id, window_start)
);

alter table public.rate_limits enable row level security;

-- No policies: this table is only ever touched by the Edge Function using
-- the service-role key, which bypasses RLS entirely. RLS is still enabled
-- with zero policies so a client querying it directly with a user JWT is
-- denied by default rather than by omission.

-- PostgREST requires table-level GRANTs alongside RLS (this project's
-- supabase/config.toml has auto_expose_new_tables unset, so new tables are
-- not auto-granted). service_role only, matching "only touched by the
-- Edge Function" above; no authenticated/anon grant since this table is
-- never meant to be reachable with a user JWT.
grant select, insert, update on public.rate_limits to service_role;
