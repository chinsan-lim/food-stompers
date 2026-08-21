-- supabase/migrations/0002_create_food_logs.sql
create table public.food_logs (
  id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  food_name text not null check (char_length(food_name) between 1 and 200),
  calories numeric not null check (calories > 0 and calories < 20000),
  source text not null check (source in ('nutritionix', 'manual')),
  steps_calculated integer not null check (steps_calculated >= 0),
  logged_at timestamptz not null default now()
);

create index food_logs_user_logged_at_idx on public.food_logs (user_id, logged_at);

alter table public.food_logs enable row level security;

create policy "food_logs_select_own" on public.food_logs
  for select using (auth.uid() = user_id);

create policy "food_logs_insert_own" on public.food_logs
  for insert with check (auth.uid() = user_id);

create policy "food_logs_update_own" on public.food_logs
  for update using (auth.uid() = user_id);

create policy "food_logs_delete_own" on public.food_logs
  for delete using (auth.uid() = user_id);

grant select, insert, update, delete on public.food_logs to authenticated;
