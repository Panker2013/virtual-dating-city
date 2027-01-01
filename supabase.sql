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
