-- TOOL HUB アカウント用 SQL
-- Supabase の SQL Editor で実行してください。
-- このスクリプトは profiles のデータを削除しません。
-- 同名の既存ポリシー／トリガーがある場合は、削除せず再利用します。

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique
    check (char_length(username) between 3 and 24),
  avatar_icon text not null default '😀',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

-- 自分のプロフィールだけ読めるポリシー
do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'profiles'
      and policyname = 'Users can view their own profile'
  ) then
    create policy "Users can view their own profile"
      on public.profiles for select
      to authenticated
      using (auth.uid() = id);
  end if;
end
$$;

-- 自分のプロフィールだけ更新できるポリシー
do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public'
      and tablename = 'profiles'
      and policyname = 'Users can update their own profile'
  ) then
    create policy "Users can update their own profile"
      on public.profiles for update
      to authenticated
      using (auth.uid() = id)
      with check (auth.uid() = id);
  end if;
end
$$;

-- ユーザー名を小文字に統一し、英数字と _ だけを許可する。
-- 更新日時もこの関数で管理する。
create or replace function public.set_profile_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.username := pg_catalog.lower(pg_catalog.btrim(new.username));

  if new.username !~ '^[a-z0-9_]{3,24}$' then
    raise exception 'Username must be 3-24 characters and contain only a-z, 0-9, or underscore.';
  end if;

  new.updated_at := pg_catalog.now();
  return new;
end;
$$;

-- 既存トリガーがあればそのまま利用し、なければ作成する。
do $$
begin
  if not exists (
    select 1
    from pg_trigger
    where tgname = 'profiles_updated_at'
      and tgrelid = 'public.profiles'::regclass
      and not tgisinternal
  ) then
    create trigger profiles_updated_at
      before update on public.profiles
      for each row execute function public.set_profile_updated_at();
  end if;
end
$$;

-- 新規プロフィール作成時にもユーザー名を検証する。
do $$
begin
  if not exists (
    select 1
    from pg_trigger
    where tgname = 'profiles_validate_insert'
      and tgrelid = 'public.profiles'::regclass
      and not tgisinternal
  ) then
    create trigger profiles_validate_insert
      before insert on public.profiles
      for each row execute function public.set_profile_updated_at();
  end if;
end
$$;

-- Auth のユーザー作成時にプロフィールを自動作成する。
create or replace function public.create_toolhub_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  chosen_username text;
  fallback_username text;
begin
  chosen_username := pg_catalog.lower(
    pg_catalog.btrim(new.raw_user_meta_data ->> 'username')
  );

  if chosen_username is null
     or chosen_username !~ '^[a-z0-9_]{3,24}$' then
    chosen_username := 'user_' || pg_catalog.left(
      pg_catalog.replace(new.id::text, '-', ''), 12
    );
  end if;

  insert into public.profiles (id, username)
  values (new.id, chosen_username)
  on conflict do nothing;

  -- 指定ユーザー名が既に使われていた場合は、UUID由来の名前にする。
  if not exists (
    select 1 from public.profiles where id = new.id
  ) then
    fallback_username := 'u_' || pg_catalog.left(
      pg_catalog.replace(new.id::text, '-', ''), 22
    );

    insert into public.profiles (id, username)
    values (new.id, fallback_username)
    on conflict do nothing;
  end if;

  if not exists (
    select 1 from public.profiles where id = new.id
  ) then
    raise exception 'Could not create a unique TOOL HUB username.';
  end if;

  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1
    from pg_trigger
    where tgname = 'on_auth_user_created_toolhub'
      and tgrelid = 'auth.users'::regclass
      and not tgisinternal
  ) then
    create trigger on_auth_user_created_toolhub
      after insert on auth.users
      for each row execute function public.create_toolhub_profile();
  end if;
end
$$;

-- 読み取りと、ユーザー名・アイコンの変更だけを許可する。
revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to authenticated;
grant update (username, avatar_icon) on public.profiles to authenticated;
