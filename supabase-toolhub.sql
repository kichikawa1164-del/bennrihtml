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


-- =========================================================
-- 管理者の自動決定と機能別クリック統計
-- =========================================================

-- 管理者は1人だけ。最初に username=koasa2546_admin で作成された
-- profiles の user_id を固定し、後から同名の人が現れても交代しない。
create table if not exists public.toolhub_admins (
  singleton boolean primary key default true check (singleton = true),
  user_id uuid not null unique references auth.users(id) on delete cascade,
  assigned_at timestamptz not null default now()
);
alter table public.toolhub_admins enable row level security;
revoke all on public.toolhub_admins from anon, authenticated;

create or replace function public.claim_toolhub_admin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.username = 'koasa2546_admin' then
    insert into public.toolhub_admins(singleton, user_id)
    values (true, new.id)
    on conflict (singleton) do nothing;
  end if;
  return new;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_trigger
    where tgname = 'profiles_claim_toolhub_admin'
      and tgrelid = 'public.profiles'::regclass
      and not tgisinternal
  ) then
    create trigger profiles_claim_toolhub_admin
      after insert on public.profiles
      for each row execute function public.claim_toolhub_admin();
  end if;
end
$$;

-- 既に該当プロフィールが存在する場合も、未設定なら管理者にする。
insert into public.toolhub_admins(singleton, user_id)
select true, p.id
from public.profiles p
where p.username = 'koasa2546_admin'
order by p.created_at asc, p.id asc
limit 1
on conflict (singleton) do nothing;

create or replace function public.is_toolhub_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.toolhub_admins
    where singleton = true and user_id = auth.uid()
  );
$$;
revoke all on function public.is_toolhub_admin() from public;
grant execute on function public.is_toolhub_admin() to authenticated;

-- 1機能につき1行で全員分のクリック数を集計する。
create table if not exists public.tool_click_stats (
  tool_id text primary key,
  click_count bigint not null default 0 check (click_count >= 0),
  last_clicked_at timestamptz not null default now()
);
alter table public.tool_click_stats enable row level security;
revoke all on public.tool_click_stats from anon, authenticated;

-- トップページから呼ぶ。認証していない訪問者のクリックも含めて数える。
create or replace function public.record_tool_click(p_tool_id text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if p_tool_id is null or p_tool_id !~ '^[a-z0-9_-]{1,80}$' then
    raise exception 'Invalid tool id';
  end if;

  insert into public.tool_click_stats(tool_id, click_count, last_clicked_at)
  values (p_tool_id, 1, now())
  on conflict (tool_id) do update
    set click_count = public.tool_click_stats.click_count + 1,
        last_clicked_at = now();
end;
$$;
revoke all on function public.record_tool_click(text) from public;
grant execute on function public.record_tool_click(text) to anon, authenticated;

-- 管理者だけが統計一覧を取得できる。
create or replace function public.get_toolhub_stats()
returns table(tool_id text, click_count bigint, last_clicked_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_toolhub_admin() then
    raise exception '管理者権限がありません';
  end if;

  return query
    select s.tool_id, s.click_count, s.last_clicked_at
    from public.tool_click_stats s
    order by s.click_count desc, s.tool_id asc;
end;
$$;
revoke all on function public.get_toolhub_stats() from public;
grant execute on function public.get_toolhub_stats() to authenticated;
