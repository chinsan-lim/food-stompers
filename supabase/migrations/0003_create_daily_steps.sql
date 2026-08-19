-- supabase/migrations/0003_create_daily_steps.sql
create table public.daily_steps (
  user_id uuid not null references auth.users(id) on delete cascade,
  date date not null,
  real_steps integer check (real_steps is null or real_steps >= 0),
  even_mark_at timestamptz,
  updated_at timestamptz not null default now(),
  primary key (user_id, date)
);

alter table public.daily_steps enable row level security;

create policy "daily_steps_select_own" on public.daily_steps
  for select using (auth.uid() = user_id);

create policy "daily_steps_insert_own" on public.daily_steps
  for insert with check (auth.uid() = user_id);

create policy "daily_steps_update_own" on public.daily_steps
  for update using (auth.uid() = user_id);

create policy "daily_steps_delete_own" on public.daily_steps
  for delete using (auth.uid() = user_id);

grant select, insert, update, delete on public.daily_steps to authenticated;
