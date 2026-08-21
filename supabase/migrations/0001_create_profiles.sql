create table public.profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  weight_kg numeric not null check (weight_kg > 20 and weight_kg < 300),
  weight_unit text not null default 'kg' check (weight_unit in ('lb', 'kg')),
  created_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

create policy "profiles_select_own" on public.profiles
  for select using (auth.uid() = user_id);

create policy "profiles_insert_own" on public.profiles
  for insert with check (auth.uid() = user_id);

create policy "profiles_update_own" on public.profiles
  for update using (auth.uid() = user_id);

create policy "profiles_delete_own" on public.profiles
  for delete using (auth.uid() = user_id);

grant select, insert, update, delete on public.profiles to authenticated;
