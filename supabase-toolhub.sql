-- TOOL HUB アカウント用 SQL
-- Supabase の SQL Editor で、このファイル全体を実行してください。

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique
    check (char_length(username) between 3 and 24),
  avatar_icon text not null default '😀',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

drop policy if exists "Users can view their own profile" on public.profiles;
create policy "Users can view their own profile"
on public.profiles for select
to authenticated
using (auth.uid() = id);

drop policy if exists "Users can update their own profile" on public.profiles;
create policy "Users can update their own profile"
on public.profiles for update
to authenticated
using (auth.uid() = id)
with check (auth.uid() = id);

create or replace function public.create_toolhub_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  chosen_username text;
begin
  chosen_username := new.raw_user_meta_data ->> 'username';
  if chosen_username is null or char_length(chosen_username) not between 3 and 24 then
    chosen_username := 'user_' || left(replace(new.id::text, '-', ''), 12);
  end if;

  insert into public.profiles (id, username)
  values (new.id, chosen_username)
  on conflict (username) do nothing;

  if not exists (select 1 from public.profiles where id = new.id) then
    insert into public.profiles (id, username)
    values (new.id, 'user_' || left(replace(new.id::text, '-', ''), 12));
  end if;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_toolhub on auth.users;
create trigger on_auth_user_created_toolhub
after insert on auth.users
for each row execute procedure public.create_toolhub_profile();

create or replace function public.set_profile_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists profiles_updated_at on public.profiles;
create trigger profiles_updated_at
before update on public.profiles
for each row execute procedure public.set_profile_updated_at();

grant select, update on public.profiles to authenticated;
