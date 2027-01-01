-- Virtual Dating City — Supabase free tier schema
-- Run in Supabase SQL Editor. Anonymous device-based prototype:
-- each browser gets a random device_id; RLS allows anon access scoped by device_id header check in app queries.
-- For production, switch to Supabase Auth and auth.uid() policies.

create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key default gen_random_uuid(),
  device_id text not null unique,
  name text not null,
  gender text, age int, height int, body text, skin text, hair_style text, hair_color text,
  outfit_color text, accessory text, style text, profession text, city text, district text,
  education text, languages text[] default '{}', lifestyle text[] default '{}',
  habits text[] default '{}', sport text[] default '{}', food text[] default '{}',
  music text[] default '{}', pets text, children text, smoking text, alcohol text,
  traits text[] default '{}', interests text[] default '{}', goal text, about text,
  coins int not null default 600, vip boolean not null default false,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now()
);

create table if not exists public.relationships (
  id uuid primary key default gen_random_uuid(),
  device_id text not null, npc_id text not null,
  trust int not null default 0, dates int not null default 0, liked boolean not null default false,
  contacts_exchanged boolean not null default false,
  unique(device_id, npc_id)
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  device_id text not null, npc_id text not null, sender text not null, body text not null,
  created_at timestamptz not null default now()
);

create table if not exists public.inventory (
  id uuid primary key default gen_random_uuid(),
  device_id text not null, item_id text not null, equipped boolean not null default false,
  unique(device_id, item_id)
);

create table if not exists public.transactions (
  id uuid primary key default gen_random_uuid(),
  device_id text not null, kind text not null, amount int not null, note text,
  created_at timestamptz not null default now()
);

create table if not exists public.app_state (
  device_id text primary key,
  state jsonb not null,
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;

-- Prototype anon policies (device_id is a random UUID kept in the browser).
-- Tighten with Supabase Auth before real users / real payments.
do $$
declare t text;
begin
  foreach t in array array['profiles','relationships','messages','inventory','transactions','app_state'] loop
    execute format('drop policy if exists anon_all on public.%I', t);
    execute format('create policy anon_all on public.%I for all to anon using (true) with check (true)', t);
  end loop;
end $$;

-- ============================================================
-- VELVET Auth (free tier): email/password accounts,
-- exactly ONE character per account, guest progress merges in.
-- Idempotent: safe to re-run in Supabase SQL Editor.
-- Dashboard setup (free): Authentication -> Providers -> Email ON;
-- Authentication -> URL Configuration -> Site URL =
-- https://virtual-dating-city.vercel.app (add it to Redirect URLs too).
-- "Confirm email" may stay ON: the app handles the email link.
-- ============================================================

alter table public.profiles      add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.app_state     add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.relationships add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.messages      add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.inventory     add column if not exists user_id uuid references auth.users(id) on delete cascade;
alter table public.transactions  add column if not exists user_id uuid references auth.users(id) on delete cascade;

-- ONE character per account, enforced by the database itself.
create unique index if not exists profiles_one_character_per_account
  on public.profiles(user_id) where user_id is not null;
create unique index if not exists app_state_one_state_per_account
  on public.app_state(user_id) where user_id is not null;

-- Replace wide-open prototype policies with owner-scoped ones.
do $$
declare t text;
begin
  foreach t in array array['profiles','relationships','messages','inventory','transactions','app_state'] loop
    execute format('drop policy if exists anon_all on public.%I', t);
    execute format('drop policy if exists owner_all on public.%I', t);
    execute format('create policy owner_all on public.%I for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid())', t);
  end loop;
end $$;

-- Guest demo state only: anonymous rows must have no owner.
drop policy if exists guest_state on public.app_state;
create policy guest_state on public.app_state
  for all to anon
  using (user_id is null)
  with check (user_id is null);

-- Keep updated_at fresh on the account character.
create or replace function public.velvet_touch_updated_at()
returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;
drop trigger if exists profiles_touch on public.profiles;
create trigger profiles_touch before update on public.profiles
  for each row execute function public.velvet_touch_updated_at();
drop trigger if exists app_state_touch on public.app_state;
create trigger app_state_touch before update on public.app_state
  for each row execute function public.velvet_touch_updated_at();
