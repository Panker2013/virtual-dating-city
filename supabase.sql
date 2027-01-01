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

-- ============================================================
-- VELVET ECONOMY + SERVER AUTHORITY (free tier, idempotent)
-- Клиентский JSON state пока остаётся источником UI-состояния, но:
--  1) constraints + guard-триггеры не дают записать невозможное
--     состояние (монеты вне диапазона, exchanged без церемонии);
--  2) кошелёк/журнал/claim-ы и RPC grant/spend/claim готовы как
--     серверно-авторитетная экономика: цены и награды только из
--     серверного каталога, идемпотентность по ключу, дневные капы.
-- Перед переключением клиента на RPC: service-role сидинг кошельков
-- из app_state (velvet_wallets.balance), затем клиент читает баланс
-- только из RPC/кошелька. До этого RPC можно применять параллельно.
-- ============================================================

-- --- Relationships: поля супер-логики ---
alter table public.relationships add column if not exists chapter int not null default 0;
alter table public.relationships add column if not exists cipher_you boolean not null default false;
alter table public.relationships add column if not exists cipher_partner boolean not null default false;
alter table public.relationships add column if not exists intimate_warnings int not null default 0;
alter table public.relationships add column if not exists intimate_blocked boolean not null default false;
alter table public.relationships add column if not exists exchanged_at timestamptz;
create unique index if not exists relationships_one_per_account_npc
  on public.relationships(user_id, npc_id) where user_id is not null;
create unique index if not exists inventory_one_per_account_item
  on public.inventory(user_id, item_id) where user_id is not null;

-- --- Constraints (NOT VALID: существующие строки не блокируют DDL,
--     все новые записи проверяются сразу) ---
do $$
declare c record;
begin
  for c in select * from (values
    ('profiles','profiles_coins_range','coins between 0 and 999999'),
    ('profiles','profiles_age_range','age is null or age between 18 and 99'),
    ('profiles','profiles_name_len','char_length(name) between 1 and 40'),
    ('relationships','relationships_trust_range','trust between 0 and 100'),
    ('relationships','relationships_chapter_range','chapter between 0 and 3'),
    ('relationships','relationships_warnings_range','intimate_warnings between 0 and 3'),
    ('relationships','relationships_exchange_invariant',
      'not contacts_exchanged or (chapter >= 3 and cipher_you and cipher_partner and not intimate_blocked)'),
    ('messages','messages_body_len','char_length(body) between 1 and 2000'),
    ('messages','messages_sender_kind','sender in (''user'',''npc'',''system'')'),
    ('inventory','inventory_item_len','char_length(item_id) between 1 and 60'),
    ('transactions','transactions_amount_range','amount between -999999 and 999999'),
    ('transactions','transactions_kind_len','char_length(kind) between 1 and 30'),
    ('app_state','app_state_device_len','char_length(device_id) between 8 and 120'),
    ('app_state','app_state_size','pg_column_size(state) < 524288'),
    ('app_state','app_state_coins_range',
      'coalesce((state->>''coins'')::numeric, -1) between 0 and 999999')
  ) as v(tbl, con, expr) loop
    if not exists (select 1 from pg_constraint where conname = c.con) then
      execute format('alter table public.%I add constraint %I check (%s) not valid', c.tbl, c.con, c.expr);
    end if;
  end loop;
end $$;

-- --- Guard: app_state JSON не может нарушить супер-логику/экономику ---
create or replace function public.velvet_guard_app_state()
returns trigger language plpgsql set search_path = public as $$
declare
  rel jsonb; coins_new numeric; coins_old numeric;
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if new.state->'profile'->>'ownerId' is not null
     and new.user_id is not null
     and new.state->'profile'->>'ownerId' <> new.user_id::text then
    raise exception 'profile owner mismatch';
  end if;
  -- exchanged терминально и только после 3 глав + обеих подтверждений.
  for rel in select value from jsonb_each(coalesce(new.state->'rel', '{}'::jsonb)) loop
    if coalesce((rel->>'exchanged')::boolean, false)
       and not (coalesce((rel->>'chapter')::int, 0) >= 3
                and coalesce((rel->>'cipherYou')::boolean, false)
                and coalesce((rel->>'cipherPartner')::boolean, false)) then
      raise exception 'contacts exchanged without story and mutual cipher';
    end if;
    if coalesce((rel->>'trust')::numeric, 0) not between 0 and 100
       or coalesce((rel->>'chapter')::numeric, 0) not between 0 and 3 then
      raise exception 'relationship value out of range';
    end if;
  end loop;
  -- Скачок баланса за один sync ограничен максимальным легитимным
  -- начислением (тестовый пакет 8000); 999999 одной правкой не записать.
  if tg_op = 'UPDATE' then
    coins_new := coalesce((new.state->>'coins')::numeric, 0);
    coins_old := coalesce((old.state->>'coins')::numeric, 0);
    if abs(coins_new - coins_old) > 10000 then
      raise exception 'coin delta too large for one sync';
    end if;
    if old.user_id is distinct from new.user_id then
      raise exception 'state owner is immutable';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists app_state_guard on public.app_state;
create trigger app_state_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state();

-- --- Guard: relationships — exchanged необратимо, рост ограничен ---
create or replace function public.velvet_guard_relationship()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'UPDATE' then
    if old.contacts_exchanged and not new.contacts_exchanged then
      raise exception 'contacts exchange is terminal';
    end if;
    if new.trust - old.trust > 25 then
      raise exception 'trust jump too large';
    end if;
    if new.chapter - old.chapter > 1 then
      raise exception 'chapter jump too large';
    end if;
    if old.user_id is distinct from new.user_id or old.npc_id <> new.npc_id then
      raise exception 'relationship identity is immutable';
    end if;
  end if;
  if new.contacts_exchanged and new.exchanged_at is null then
    new.exchanged_at := now();
  end if;
  return new;
end $$;
drop trigger if exists relationships_guard on public.relationships;
create trigger relationships_guard before insert or update on public.relationships
  for each row execute function public.velvet_guard_relationship();

-- --- Удаление своего состояния/персонажа запрещено (анти-ресет экономики):
--     клиент никогда не удаляет эти строки. ---
drop policy if exists owner_all on public.app_state;
drop policy if exists owner_select on public.app_state;
drop policy if exists owner_insert on public.app_state;
drop policy if exists owner_update on public.app_state;
create policy owner_select on public.app_state for select to authenticated using (user_id = auth.uid());
create policy owner_insert on public.app_state for insert to authenticated with check (user_id = auth.uid());
create policy owner_update on public.app_state for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists owner_all on public.profiles;
drop policy if exists owner_select on public.profiles;
drop policy if exists owner_insert on public.profiles;
drop policy if exists owner_update on public.profiles;
create policy owner_select on public.profiles for select to authenticated using (user_id = auth.uid());
create policy owner_insert on public.profiles for insert to authenticated with check (user_id = auth.uid());
create policy owner_update on public.profiles for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

-- Гость: пока user_id is null строки видны anon по device_id из запроса.
-- Клиент уже шлёт заголовок x-velvet-device; после деплоя этого клиента
-- включите строгий вариант (раскомментировать), чтобы гость видел только своё:
-- drop policy if exists guest_state on public.app_state;
-- create policy guest_state on public.app_state for all to anon
--   using (user_id is null and device_id = current_setting('request.headers', true)::jsonb->>'x-velvet-device')
--   with check (user_id is null and device_id = current_setting('request.headers', true)::jsonb->>'x-velvet-device');

-- --- Серверный кошелёк, журнал и claim-ы ---
create table if not exists public.velvet_wallets (
  user_id uuid primary key references auth.users(id) on delete cascade,
  balance int not null default 600 check (balance between 0 and 999999),
  vip_until timestamptz,
  updated_at timestamptz not null default now()
);
create table if not exists public.velvet_ledger (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 120),
  kind text not null check (char_length(kind) between 1 and 30),
  amount int not null check (amount between -999999 and 999999 and amount <> 0),
  balance_after int not null check (balance_after between 0 and 999999),
  meta jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  unique (user_id, idempotency_key)
);
create index if not exists velvet_ledger_user_time on public.velvet_ledger(user_id, created_at desc);
create table if not exists public.velvet_claims (
  user_id uuid not null references auth.users(id) on delete cascade,
  claim_key text not null check (char_length(claim_key) between 3 and 120),
  amount int not null check (amount between 0 and 999999),
  claimed_at timestamptz not null default now(),
  primary key (user_id, claim_key)
);
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
-- Прямая запись запрещена всем клиентским ролям: пишет только RPC (definer).
revoke insert, update, delete on public.velvet_wallets, public.velvet_ledger, public.velvet_claims from anon, authenticated;
grant select on public.velvet_wallets, public.velvet_ledger, public.velvet_claims to authenticated;
drop policy if exists wallet_select_own on public.velvet_wallets;
create policy wallet_select_own on public.velvet_wallets for select to authenticated using (user_id = auth.uid());
drop policy if exists ledger_select_own on public.velvet_ledger;
create policy ledger_select_own on public.velvet_ledger for select to authenticated using (user_id = auth.uid());
drop policy if exists claims_select_own on public.velvet_claims;
create policy claims_select_own on public.velvet_claims for select to authenticated using (user_id = auth.uid());

-- Серверный каталог цен (зеркало BOUTIQUE в index.html; клиент цену не задаёт).
create or replace function public.velvet_catalog_price(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id
    when 'coffee' then 25 when 'roses' then 40 when 'chocolate' then 65
    when 'knafeh' then 80 when 'perfume' then 180 when 'look' then 220
    when 'pet' then 350 when 'jewelry' then 450 when 'moto' then 650
    when 'car' then 900 when 'cabrio' then 1600 when 'gt' then 2900
    when 'limo' then 5200 when 'studio' then 700 when 'apartment' then 1400
    when 'seaHouse' then 2100 when 'penthouse' then 3200 when 'villa' then 6500
    when 'vip7' then 500 when 'vip30' then 1500
    else null end
$$;

create or replace function public.velvet_wallet_ensure(p_user uuid)
returns public.velvet_wallets language plpgsql security definer set search_path = public as $$
declare w public.velvet_wallets;
begin
  insert into public.velvet_wallets(user_id) values (p_user)
    on conflict (user_id) do nothing;
  select * into w from public.velvet_wallets where user_id = p_user for update;
  return w;
end $$;

-- Spend: покупка только по каталогу, идемпотентно, баланс под lock-ом.
create or replace function public.velvet_spend(p_item_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); price int; w public.velvet_wallets; prev public.velvet_ledger;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  price := public.velvet_catalog_price(p_item_id);
  if price is null then raise exception 'unknown item'; end if;
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  w := public.velvet_wallet_ensure(uid);
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  if w.balance < price then raise exception 'insufficient funds'; end if;
  update public.velvet_wallets set balance = balance - price, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'spend', -price, w.balance, jsonb_build_object('item_id', p_item_id));
  insert into public.inventory(device_id, user_id, item_id)
    values ('user:' || uid::text, uid, p_item_id)
    on conflict (user_id, item_id) where user_id is not null do nothing;
  if p_item_id in ('vip7', 'vip30') then
    update public.velvet_wallets
      set vip_until = least(now() + interval '366 days',
            greatest(now(), coalesce(vip_until, now()))
            + (case p_item_id when 'vip7' then interval '7 days' else interval '30 days' end)),
          updated_at = now()
      where user_id = uid;
  end if;
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', -price);
end $$;

-- Grant: только фиксированные причины, суммы и дневные капы на сервере.
-- job_shift/job_freelance/job_cafe: суммарно 3 оплачиваемые смены в день (Иерусалим).
-- donate_test_*: один тестовый пакет в день суммарно (как клиентский анти-фарм).
create or replace function public.velvet_grant(p_reason text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets; prev public.velvet_ledger;
  day_start timestamptz := (date_trunc('day', now() at time zone 'Asia/Jerusalem') at time zone 'Asia/Jerusalem');
  used int;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  amount := case p_reason
    when 'job_shift' then 140 when 'job_freelance' then 110 when 'job_cafe' then 60
    when 'donate_test_1000' then 1000 when 'donate_test_3000' then 3000
    when 'donate_test_8000' then 8000
    else null end;
  if amount is null then raise exception 'unknown grant reason'; end if;
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  w := public.velvet_wallet_ensure(uid);  -- lock кошелька сериализует капы
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  if p_reason like 'job_%' then
    select count(*) into used from public.velvet_ledger
      where user_id = uid and kind = 'grant' and meta->>'reason' like 'job_%'
        and created_at >= day_start;
    if used >= 3 then raise exception 'daily job limit'; end if;
  elsif p_reason like 'donate_test_%' then
    select count(*) into used from public.velvet_ledger
      where user_id = uid and kind = 'grant' and meta->>'reason' like 'donate_test_%'
        and created_at >= day_start;
    if used >= 1 then raise exception 'daily test pack limit'; end if;
  end if;
  update public.velvet_wallets
    set balance = least(999999, balance + amount), updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'grant', amount, w.balance, jsonb_build_object('reason', p_reason));
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;

-- Claim: награды один раз. Ключи:
--   daily:YYYY-MM-DD:chat|date|job|chapter (дата = сегодня, Иерусалим)
--   quest:q0..q6 · trophy:<loc>|<kind>|<npc> · mini:YYYY-MM-DD:<npc> · ritual:YYYY-MM-DD
create or replace function public.velvet_claim(p_claim_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets;
  today_il text := to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM-DD');
  inserted int;
begin
  if uid is null then raise exception 'auth required'; end if;
  amount := case
    when p_claim_key = 'daily:' || today_il || ':chat' then 60
    when p_claim_key = 'daily:' || today_il || ':date' then 90
    when p_claim_key = 'daily:' || today_il || ':job' then 80
    when p_claim_key = 'daily:' || today_il || ':chapter' then 120
    when p_claim_key = 'quest:q0' then 80
    when p_claim_key = 'quest:q1' then 150
    when p_claim_key = 'quest:q2' then 220
    when p_claim_key = 'quest:q3' then 180
    when p_claim_key = 'quest:q4' then 160
    when p_claim_key = 'quest:q5' then 200
    when p_claim_key = 'quest:q6' then 400
    when p_claim_key ~ '^trophy:[^|]{1,40}\|[^|]{1,40}\|[a-z]{2,20}$' then 20
    when p_claim_key ~ ('^mini:' || today_il || ':[a-z]{2,20}$') then 60
    when p_claim_key = 'ritual:' || today_il then 80
    else null end;
  if amount is null then raise exception 'unknown or expired claim'; end if;
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, p_claim_key, amount)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  w := public.velvet_wallet_ensure(uid);
  if inserted = 0 then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', 0);
  end if;
  update public.velvet_wallets
    set balance = least(999999, balance + amount), updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, 'claim:' || p_claim_key, 'claim', amount, w.balance,
            jsonb_build_object('claim_key', p_claim_key))
    on conflict (user_id, idempotency_key) do nothing;
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;

-- Церемония на сервере: контакты только история+доверие+оба подтверждения.
create or replace function public.velvet_exchange_contacts(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.chapter < 3 or r.trust < 60
     or not r.cipher_you or not r.cipher_partner then
    raise exception 'story, trust 60 and mutual cipher required';
  end if;
  update public.relationships
    set contacts_exchanged = true, exchanged_at = now()
    where id = r.id;
  return jsonb_build_object('ok', true, 'replay', false, 'exchanged', true);
end $$;

revoke execute on function public.velvet_wallet_ensure(uuid) from public, anon, authenticated;
revoke execute on function public.velvet_catalog_price(text) from public, anon;
grant execute on function public.velvet_catalog_price(text) to authenticated;
revoke execute on function public.velvet_spend(text, text) from public, anon;
revoke execute on function public.velvet_grant(text, text) from public, anon;
revoke execute on function public.velvet_claim(text) from public, anon;
revoke execute on function public.velvet_exchange_contacts(text) from public, anon;
grant execute on function public.velvet_spend(text, text) to authenticated;
grant execute on function public.velvet_grant(text, text) to authenticated;
grant execute on function public.velvet_claim(text) to authenticated;
grant execute on function public.velvet_exchange_contacts(text) to authenticated;
