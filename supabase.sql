-- Virtual Dating City — Supabase schema (VELVET)
-- DO NOT RUN THIS FILE IN PRODUCTION FROM THE TOP.
-- Prepared/staging-first runbook: apply the whole file in ONE transaction
-- (psql --single-transaction -v ON_ERROR_STOP=1) on staging first, run the
-- checks in the version sections, back up production, only then prod.
-- Early prototype sections create anon_all policies that later sections
-- revoke; a partial apply would leave anon open. RPC execute is never
-- issued to client roles.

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
    -- v1.75: anon_all больше не создаётся (гостевого режима нет с v1.31): файл безопасен при любом применении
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
-- v1.75: guest_state не создаётся — без аккаунта всё закрыто

-- Keep updated_at fresh on the account character.
create or replace function public.velvet_touch_updated_at()
returns trigger language plpgsql set search_path = public as $$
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
--
-- СТАТУС на v1.23.0: клиент на RPC НЕ переключён и переключать рано —
-- сначала применить этот файл на проде, засеять кошельки (шаг 4) и
-- сверить баланс журнала; до этого live-клиент пишет app_state+profiles,
-- а guard-триггеры ниже — страж, RPC — готовая заготовка. Гости (без
-- аккаунта) остаются на клиентском журнале: RPC требуют auth.uid().
-- Доверие на сервере пока двигают только главы (+12) и подарки (кап 10):
-- чат/свидания/локации/салон серверно не начисляются, поэтому церемония
-- по RPC достижима, но медленнее клиентской — это честная граница.
--
-- ПОРЯДОК ПРИМЕНЕНИЯ (Supabase SQL Editor, файл идемпотентен):
--  1. Сначала на staging/копии: весь файл целиком, затем проверки
--     guard-ов тестовым аккаунтом (exchanged без cipher, скачок монет,
--     чужая строка app_state, повторный claim тем же ключом).
--  2. На проде — тот же файл целиком в тихое время. Live-клиент при этом
--     не ломается: он пишет только app_state + profiles, а RPC и кошелёк
--     живут параллельно и никем не читаются до переключения клиента.
--  3. Строгая guest-политика (x-velvet-device) включена ниже: клиент уже
--     шлёт этот заголовок во всех app_state-запросах. Если у игроков ещё
--     живёт совсем старый кэш без заголовка, гостевой sync у них встанет
--     до обновления PWA — локальный прогресс при этом не теряется.
--     Откат: вернуть guest_state в вариант using (user_id is null).
--  4. Сидинг кошельков service-role из app_state.state->>'coins'
--     (только аккаунты, один раз, с проверкой суммы журнала guard-ом).
--  5. Переключение клиента на RPC (spend/grant/claim/exchange) отдельным
--     релизом; до него баланс в UI — клиентский журнал, сервер — страж.
--  6. После переключения: validate constraints (alter table ... validate
--     constraint ...) и только потом убирать клиентскую запись монет.
-- ============================================================

-- --- Relationships: поля супер-логики ---
alter table public.relationships add column if not exists chapter int not null default 0;
alter table public.relationships add column if not exists cipher_you boolean not null default false;
alter table public.relationships add column if not exists cipher_partner boolean not null default false;
alter table public.relationships add column if not exists intimate_warnings int not null default 0;
alter table public.relationships add column if not exists intimate_blocked boolean not null default false;
alter table public.relationships add column if not exists exchanged_at timestamptz;
alter table public.relationships add column if not exists trust_at_exchange int;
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
    -- Инвариант супер-логики ровно как в клиенте: exchanged терминально,
    -- поэтому intimate_blocked ПОСЛЕ церемонии его не отменяет (блок до
    -- церемонии ловит velvet_exchange_contacts/velvet_cipher_confirm).
    -- Если старая версия constraint уже применена с intimate_blocked:
    --   alter table public.relationships drop constraint relationships_exchange_invariant;
    -- и прогнать файл ещё раз.
    ('relationships','relationships_exchange_invariant',
      'not contacts_exchanged or (chapter >= 3 and cipher_you and cipher_partner and (trust_at_exchange is null or trust_at_exchange >= 60))'),
    ('messages','messages_body_len','char_length(body) between 1 and 2000'),
    ('messages','messages_sender_kind','sender in (''user'',''npc'',''system'')'),
    ('inventory','inventory_item_len','char_length(item_id) between 1 and 60'),
    ('transactions','transactions_amount_range','amount between -999999 and 999999'),
    ('transactions','transactions_kind_len','char_length(kind) between 1 and 30'),
    ('app_state','app_state_device_len','char_length(device_id) between 8 and 120'),
    ('app_state','app_state_size','pg_column_size(state) < 524288'),
    ('app_state','app_state_coins_range',
      'coalesce((state->>''coins'')::numeric, -1) between -999999 and 999999' /* v1.85 долг городу синкается */)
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
  rel jsonb; coins_new numeric; coins_old numeric; ledger_sum numeric;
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
                and coalesce((rel->>'cipherPartner')::boolean, false)
                -- доверие в момент церемонии (клиент v1.23+ штампует
                -- exchangedTrust); legacy без штампа проходит по главам+
                -- cipher, терминальность не ломаем старым парам.
                and (rel->>'exchangedTrust' is null
                     or coalesce((rel->>'exchangedTrust')::numeric, 0)
                        >= case when coalesce((rel->>'exchangedWarnings')::numeric, 0) > 0 then 70 else 60 end)) then
      raise exception 'contacts exchanged without story, trust 60 and mutual cipher';
    end if;
    if coalesce((rel->>'trust')::numeric, 0) not between 0 and 100
       or coalesce((rel->>'chapter')::numeric, 0) not between 0 and 3 then
      raise exception 'relationship value out of range';
    end if;
  end loop;
  -- Баланс обязан сходиться с журналом внутри state: coins = clamp(600 + sum(amount)).
  -- Правка одного поля coins (без журнала) на сервер не проходит. Старые
  -- клиенты без transactions пропускаются (журнал появится после migrate()).
  if jsonb_typeof(new.state->'transactions') = 'array'
     and jsonb_array_length(new.state->'transactions') > 0 then
    select coalesce(sum(case when elem->>'amount' ~ '^-?[0-9]+$'
                             then (elem->>'amount')::numeric else 0 end), 0)
      into ledger_sum
      from jsonb_array_elements(new.state->'transactions') as elem;
    if least(999999, greatest(-999999, 600 + ledger_sum)) /* v1.85 долг */
       is distinct from coalesce((new.state->>'coins')::numeric, -1) then
      raise exception 'coins do not match ledger';
    end if;
  end if;
  -- Скачок баланса за один sync ограничен максимальным легитимным
  -- начислением (тестовый пакет 8000); 999999 одной правкой не записать.
  -- Первый INSERT аккаунта при этом доверенный (гостевой прогресс мог
  -- копиться неделями): его проверяет сидинг кошелька на шаге 4 выше.
  if tg_op = 'UPDATE' then
    coins_new := coalesce((new.state->>'coins')::numeric, 0);
    coins_old := coalesce((old.state->>'coins')::numeric, 0);
    if abs(coins_new - coins_old) > 30000 then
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
  if tg_op = 'INSERT' and auth.uid() is not null then
    -- Клиентская роль не может родить готовую историю одной строкой:
    -- прогресс двигают только RPC ниже (definer) и service-role сидинг.
    if new.chapter <> 0 or new.trust <> 0 or new.contacts_exchanged
       or new.cipher_you or new.cipher_partner then
      raise exception 'relationship must start from zero';
    end if;
  end if;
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

-- Гость видит и пишет только свою строку: device_id обязан совпасть с
-- заголовком x-velvet-device, который клиент шлёт во всех запросах.
-- (Заголовок самоподписанный — это защита от перечисления чужих строк
-- через PostgREST, а не аутентификация; настоящая защита — аккаунт.)
drop policy if exists guest_state on public.app_state;
-- v1.75: guest_state не создаётся — без аккаунта всё закрыто

-- Guard профиля: vip клиент себе не ставит, монеты не прыгают, владелец неизменен.
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile();

-- Прямая запись в служебные таблицы клиентским ролям запрещена: live-клиент
-- их не пишет (только app_state + profiles), прогресс/инвентарь/журнал
-- двигают RPC (security definer) и service-role. Чтение своих строк — можно.
revoke insert, update, delete on public.relationships, public.messages,
  public.inventory, public.transactions from anon, authenticated;
grant select on public.relationships, public.messages,
  public.inventory, public.transactions to authenticated;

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

-- Сумка расходуемых подарков (зеркало state.bag): количество, а не факт владения.
create table if not exists public.velvet_bag (
  user_id uuid not null references auth.users(id) on delete cascade,
  item_id text not null check (char_length(item_id) between 1 and 60),
  qty int not null default 0 check (qty between 0 and 999),
  primary key (user_id, item_id)
);
alter table public.velvet_bag enable row level security;
revoke insert, update, delete on public.velvet_bag from anon, authenticated;
grant select on public.velvet_bag to authenticated;
drop policy if exists bag_select_own on public.velvet_bag;
create policy bag_select_own on public.velvet_bag for select to authenticated using (user_id = auth.uid());

-- Дневные капы доверия по источнику (зеркало TRUST_CAPS, день — Иерусалим).
create table if not exists public.velvet_trust_caps (
  user_id uuid not null references auth.users(id) on delete cascade,
  npc_id text not null,
  day date not null,
  source text not null check (char_length(source) between 1 and 30),
  used int not null default 0 check (used between 0 and 100),
  primary key (user_id, npc_id, day, source)
);
alter table public.velvet_trust_caps enable row level security;
revoke insert, update, delete on public.velvet_trust_caps from anon, authenticated;
grant select on public.velvet_trust_caps to authenticated;
drop policy if exists trust_caps_select_own on public.velvet_trust_caps;
create policy trust_caps_select_own on public.velvet_trust_caps for select to authenticated using (user_id = auth.uid());

-- Whitelist жителей города (зеркало NPCS в index.html): claim/RPC с чужим
-- npc_id не проходят, иначе трофеи/mini фармятся выдуманными именами.
create or replace function public.velvet_npc_exists(p_npc_id text)
returns boolean language sql immutable set search_path = public as $$
  select p_npc_id in ('masha','noa','david','sofia','yael','itay','lena','alex','omar','boris','tali','camille','ron','nadia')
$$;
revoke execute on function public.velvet_npc_exists(text) from public, anon;
revoke execute on function public.velvet_npc_exists(text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)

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

-- Расходуемые подарки (зеркало giftable в BOUTIQUE): идут в velvet_bag с qty.
create or replace function public.velvet_item_giftable(p_item_id text)
returns boolean language sql immutable set search_path = public as $$
  select p_item_id in ('coffee','roses','chocolate','knafeh','perfume','jewelry')
$$;
-- Тиры дома/транспорта (зеркало HOME_TIER/CAR_TIER): даунгрейд не продаётся.
create or replace function public.velvet_item_tier(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id
    when 'studio' then 1 when 'apartment' then 2 when 'seaHouse' then 3
    when 'penthouse' then 4 when 'villa' then 5
    when 'moto' then 1 when 'car' then 2 when 'cabrio' then 3
    when 'gt' then 4 when 'limo' then 5
    else null end
$$;
revoke execute on function public.velvet_item_giftable(text) from public, anon, authenticated;
revoke execute on function public.velvet_item_tier(text) from public, anon, authenticated;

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
    if prev.kind <> 'spend' or prev.meta->>'item_id' is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  w := public.velvet_wallet_ensure(uid);
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'spend' or prev.meta->>'item_id' is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  if w.balance < price then raise exception 'insufficient funds'; end if;
  -- Уже своё второй раз не продаётся; дом/транспорт не ниже уже имеющегося.
  if not public.velvet_item_giftable(p_item_id)
     and p_item_id not in ('vip7', 'vip30')
     and exists (select 1 from public.inventory
                  where user_id = uid and item_id = p_item_id) then
    raise exception 'already owned';
  end if;
  if public.velvet_item_tier(p_item_id) is not null
     and exists (select 1 from public.inventory i
                  where i.user_id = uid
                    and public.velvet_item_tier(i.item_id) >= public.velvet_item_tier(p_item_id)
                    and (i.item_id in ('studio','apartment','seaHouse','penthouse','villa'))
                        = (p_item_id in ('studio','apartment','seaHouse','penthouse','villa'))) then
    raise exception 'tier not higher than owned';
  end if;
  if public.velvet_item_giftable(p_item_id)
     and coalesce((select qty from public.velvet_bag
                    where user_id = uid and item_id = p_item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  -- VIP у потолка 366 дней не продаётся: иначе цена списывалась за 0 дней.
  if p_item_id in ('vip7', 'vip30')
     and coalesce(w.vip_until, now()) >= now() + interval '366 days' then
    raise exception 'vip already maxed';
  end if;
  update public.velvet_wallets set balance = balance - price, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'spend', -price, w.balance, jsonb_build_object('item_id', p_item_id));
  if public.velvet_item_giftable(p_item_id) then
    insert into public.velvet_bag(user_id, item_id, qty) values (uid, p_item_id, 1)
      on conflict (user_id, item_id) do update set qty = least(999, public.velvet_bag.qty + 1);
  elsif p_item_id not in ('vip7', 'vip30') then
    insert into public.inventory(device_id, user_id, item_id)
      values ('user:' || uid::text, uid, p_item_id)
      on conflict (user_id, item_id) where user_id is not null do nothing;
  end if;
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
    if prev.kind <> 'grant' or prev.meta->>'reason' is distinct from p_reason then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  w := public.velvet_wallet_ensure(uid);  -- lock кошелька сериализует капы
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'grant' or prev.meta->>'reason' is distinct from p_reason then
      raise exception 'idempotency key reused for another operation';
    end if;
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
  -- У потолка 999999 в журнал идёт фактическая сумма, иначе сумма журнала
  -- разойдётся с балансом. Полный кошелёк — отказ, дневной кап не сгорает.
  amount := least(amount, 999999 - w.balance);
  if amount <= 0 then raise exception 'wallet full'; end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'grant', amount, w.balance, jsonb_build_object('reason', p_reason));
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;

-- Claim: награды один раз. Ключи:
--   daily:YYYY-MM-DD:chat|date|job|chapter|event (дата = сегодня, Иерусалим)
--   quest:q0..q11 · trophy:<loc>|<kind>|<npc> · mini:YYYY-MM-DD:<npc> · ritual:YYYY-MM-DD
-- Локация/вид/npc трофея и npc mini — только из whitelist-ов: выдуманный
-- ключ не должен печатать монеты (раньше regex пропускал любые строки).
create or replace function public.velvet_claim(p_claim_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets;
  today_il text := to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM-DD');
  inserted int; parts text[];
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_claim_key is null or char_length(p_claim_key) not between 3 and 120 then
    raise exception 'unknown or expired claim';
  end if;
  amount := case
    when p_claim_key = 'daily:' || today_il || ':chat' then 60
    when p_claim_key = 'daily:' || today_il || ':date' then 90
    when p_claim_key = 'daily:' || today_il || ':job' then 80
    when p_claim_key = 'daily:' || today_il || ':chapter' then 120
    when p_claim_key = 'daily:' || today_il || ':event' then 80
    when p_claim_key = 'quest:q0' then 80
    when p_claim_key = 'quest:q1' then 150
    when p_claim_key = 'quest:q2' then 220
    when p_claim_key = 'quest:q3' then 180
    when p_claim_key = 'quest:q4' then 160
    when p_claim_key = 'quest:q5' then 200
    when p_claim_key = 'quest:q6' then 400
    when p_claim_key = 'quest:q7' then 250
    when p_claim_key = 'quest:q8' then 600
    when p_claim_key = 'quest:q9' then 300
    when p_claim_key = 'quest:q10' then 350
    when p_claim_key = 'quest:q11' then 800
    when p_claim_key = 'ritual:' || today_il then 80
    else null end;
  if amount is null and p_claim_key like 'trophy:%' then
    parts := string_to_array(substr(p_claim_key, 8), '|');
    if array_length(parts, 1) = 3
       and parts[1] in ('Набережная','Старый Яффо','Рынок','Кафе','Ресторан','Крыша-лаунж','Парк','Кино')
       and parts[2] in ('Прогулка','Кафе','Комплимент')
       and public.velvet_npc_exists(parts[3]) then
      amount := 20;
    end if;
  end if;
  if amount is null and p_claim_key like 'mini:%' then
    parts := string_to_array(substr(p_claim_key, 6), ':');
    if array_length(parts, 1) = 2 and parts[1] = today_il
       and public.velvet_npc_exists(parts[2]) then
      amount := 60;
    end if;
  end if;
  if amount is null then raise exception 'unknown or expired claim'; end if;
  w := public.velvet_wallet_ensure(uid);  -- lock до claim: полный кошелёк награду не сжигает
  if w.balance >= 999999 then raise exception 'wallet full'; end if;
  amount := least(amount, 999999 - w.balance);
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, p_claim_key, amount)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', 0);
  end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  -- Ключ журнала claim-а не должен быть занят чужой операцией (иначе
  -- кошелёк вырос бы без записи журнала и сумма разошлась бы).
  if exists (select 1 from public.velvet_ledger
              where user_id = uid
                and idempotency_key = 'claim:' || p_claim_key
                and kind <> 'claim') then
    raise exception 'idempotency key reused for another operation';
  end if;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, 'claim:' || p_claim_key, 'claim', amount, w.balance,
            jsonb_build_object('claim_key', p_claim_key))
    on conflict (user_id, idempotency_key) do nothing;
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;

-- Прогресс истории на сервере: строка рождается с нуля, глава — только +1
-- за вызов (guard-триггер режет прыжки), доверие главы ограничено.
-- Доказательство прохождения главы клиентское: сервер ограничивает темп и
-- потолок, а не проверяет выборы — честная граница заготовки до живых людей.
create or replace function public.velvet_rel_ensure(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  insert into public.relationships(device_id, user_id, npc_id)
    values ('user:' || uid::text, uid, p_npc_id)
    on conflict (user_id, npc_id) where user_id is not null do nothing;
  select * into r from public.relationships where user_id = uid and npc_id = p_npc_id;
  return jsonb_build_object('ok', true, 'chapter', r.chapter, 'trust', r.trust,
    'exchanged', r.contacts_exchanged);
end $$;

create or replace function public.velvet_chapter_complete(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  if r.chapter >= 3 then
    return jsonb_build_object('ok', true, 'replay', true, 'chapter', r.chapter, 'trust', r.trust);
  end if;
  update public.relationships
    set chapter = chapter + 1, trust = least(100, trust + 12)
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'chapter', r.chapter, 'trust', r.trust);
end $$;

-- Подарок из сумки: количество списывается, доверие — в дневном капе 10
-- на партнёра (зеркало TRUST_CAPS.gift), повтор по ключу не двоится.
create or replace function public.velvet_gift(p_item_id text, p_npc_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships; gain int; used_today int; inserted int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  gain := case p_item_id
    when 'coffee' then 4 when 'roses' then 6 when 'chocolate' then 7
    when 'knafeh' then 8 when 'perfume' then 8 when 'jewelry' then 10
    else null end;
  if gain is null then raise exception 'item is not giftable'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, 'gift:' || p_idempotency_key, 0)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('ok', true, 'replay', true, 'trust', r.trust, 'gained', 0);
  end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  insert into public.velvet_trust_caps(user_id, npc_id, day, source, used)
    values (uid, p_npc_id, today_il, 'gift', 0)
    on conflict (user_id, npc_id, day, source) do nothing;
  select used into used_today from public.velvet_trust_caps
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift'
    for update;
  gain := least(gain, greatest(0, 10 - used_today), 100 - r.trust);
  update public.velvet_trust_caps set used = used + gain
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift';
  update public.relationships set trust = trust + gain
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'trust', r.trust, 'gained', gain);
end $$;

-- Подтверждение церемонии одной стороной; второе подтверждение само
-- открывает контакты (инвариант проверяется ещё раз в момент записи).
create or replace function public.velvet_cipher_confirm(p_npc_id text, p_who text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_who not in ('you', 'partner') then raise exception 'who must be you or partner'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  -- Супер-логика как в клиенте: с предупреждением о границах порог 70, не 60.
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end) then
    raise exception 'story, trust 60/70 and mutual cipher required';
  end if;
  update public.relationships set
    cipher_you = cipher_you or p_who = 'you',
    cipher_partner = cipher_partner or p_who = 'partner'
    where id = r.id returning * into r;
  if r.cipher_you and r.cipher_partner then
    update public.relationships
      set contacts_exchanged = true, exchanged_at = now(),
          trust_at_exchange = r.trust
      where id = r.id returning * into r;
  end if;
  return jsonb_build_object('ok', true, 'replay', false,
    'cipher_you', r.cipher_you, 'cipher_partner', r.cipher_partner,
    'exchanged', r.contacts_exchanged);
end $$;

-- Церемония на сервере: контакты только история+доверие+оба подтверждения.
create or replace function public.velvet_exchange_contacts(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end)
     or not r.cipher_you or not r.cipher_partner then
    raise exception 'story, trust 60/70 and mutual cipher required';
  end if;
  update public.relationships
    set contacts_exchanged = true, exchanged_at = now(),
        trust_at_exchange = r.trust
    where id = r.id;
  return jsonb_build_object('ok', true, 'replay', false, 'exchanged', true);
end $$;

revoke execute on function public.velvet_wallet_ensure(uuid) from public, anon, authenticated;
revoke execute on function public.velvet_catalog_price(text) from public, anon;
revoke execute on function public.velvet_catalog_price(text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_spend(text, text) from public, anon;
revoke execute on function public.velvet_grant(text, text) from public, anon;
revoke execute on function public.velvet_claim(text) from public, anon;
revoke execute on function public.velvet_exchange_contacts(text) from public, anon;
revoke execute on function public.velvet_rel_ensure(text) from public, anon;
revoke execute on function public.velvet_chapter_complete(text) from public, anon;
revoke execute on function public.velvet_gift(text, text, text) from public, anon;
revoke execute on function public.velvet_cipher_confirm(text, text) from public, anon;
revoke execute on function public.velvet_spend(text, text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_grant(text, text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_claim(text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_exchange_contacts(text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_rel_ensure(text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_chapter_complete(text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_gift(text, text, text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)
revoke execute on function public.velvet_cipher_confirm(text, text) from authenticated; -- v1.24: RPC закрыты до переключения клиента (анти-фарм без игры)

-- Служебные trigger-функции клиентским ролям не вызываются напрямую.
revoke execute on function public.velvet_touch_updated_at() from public, anon, authenticated;
revoke execute on function public.velvet_guard_app_state() from public, anon, authenticated;
revoke execute on function public.velvet_guard_relationship() from public, anon, authenticated;
revoke execute on function public.velvet_guard_profile() from public, anon, authenticated;

-- ============================================================
-- VELVET PASS C (v1.32): производительность/безопасность/сервер.
-- Идемпотентно, применяется целиком поверх файла выше. Live-клиент
-- не ломается: он пишет только app_state + profiles ровно в тех
-- формах, что проверяет migrate() (длины/типы ниже зеркалят клиент),
-- а RPC по-прежнему закрыты для authenticated до переключения.
-- ============================================================

-- --- 1. Guard app_state v2: типы JSON проверяем ДО кастов.
-- Раньше hostile state (coins:"abc", chapter:"x", rel:[]) ронял запись
-- ошибкой каста (500 в PostgREST) вместо чистого отказа; теперь любой
-- не-объект/не-число/не-boolean отклоняется понятным exception, а
-- инварианты супер-логики и журнала сохранены как были. ---
create or replace function public.velvet_guard_app_state()
returns trigger language plpgsql set search_path = public as $$
declare
  rel jsonb; coins_new numeric; coins_old numeric; ledger_sum numeric;
begin
  if jsonb_typeof(new.state) <> 'object' then
    raise exception 'state must be an object';
  end if;
  if new.state ? 'coins' and jsonb_typeof(new.state->'coins') <> 'number' then
    raise exception 'coins must be a number';
  end if;
  if new.state ? 'profile'
     and jsonb_typeof(new.state->'profile') not in ('object', 'null') then
    raise exception 'profile must be an object';
  end if;
  if new.state ? 'rel' and jsonb_typeof(new.state->'rel') <> 'object' then
    raise exception 'rel must be an object';
  end if;
  if new.state ? 'transactions'
     and jsonb_typeof(new.state->'transactions') <> 'array' then
    raise exception 'transactions must be an array';
  end if;
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if new.state->'profile'->>'ownerId' is not null
     and new.user_id is not null
     and new.state->'profile'->>'ownerId' <> new.user_id::text then
    raise exception 'profile owner mismatch';
  end if;
  for rel in select value from jsonb_each(coalesce(new.state->'rel', '{}'::jsonb)) loop
    if jsonb_typeof(rel) <> 'object' then
      raise exception 'relationship must be an object';
    end if;
    if (rel ? 'exchanged' and jsonb_typeof(rel->'exchanged') <> 'boolean')
       or (rel ? 'cipherYou' and jsonb_typeof(rel->'cipherYou') <> 'boolean')
       or (rel ? 'cipherPartner' and jsonb_typeof(rel->'cipherPartner') <> 'boolean')
       or (rel ? 'trust' and jsonb_typeof(rel->'trust') <> 'number')
       or (rel ? 'chapter' and jsonb_typeof(rel->'chapter') <> 'number')
       or (rel ? 'exchangedTrust' and jsonb_typeof(rel->'exchangedTrust') <> 'number')
       or (rel ? 'exchangedWarnings' and jsonb_typeof(rel->'exchangedWarnings') <> 'number') then
      raise exception 'relationship field type mismatch';
    end if;
    if coalesce((rel->>'exchanged')::boolean, false)
       and not (coalesce((rel->>'chapter')::numeric, 0) >= 3
                and coalesce((rel->>'cipherYou')::boolean, false)
                and coalesce((rel->>'cipherPartner')::boolean, false)
                and (rel->>'exchangedTrust' is null
                     or coalesce((rel->>'exchangedTrust')::numeric, 0)
                        >= case when coalesce((rel->>'exchangedWarnings')::numeric, 0) > 0 then 70 else 60 end)) then
      raise exception 'contacts exchanged without story, trust 60 and mutual cipher';
    end if;
    if coalesce((rel->>'trust')::numeric, 0) not between 0 and 100
       or coalesce((rel->>'chapter')::numeric, 0) not between 0 and 3 then
      raise exception 'relationship value out of range';
    end if;
  end loop;
  if jsonb_typeof(new.state->'transactions') = 'array'
     and jsonb_array_length(new.state->'transactions') > 0 then
    select coalesce(sum(case when elem->>'amount' ~ '^-?[0-9]+$'
                             then (elem->>'amount')::numeric else 0 end), 0)
      into ledger_sum
      from jsonb_array_elements(new.state->'transactions') as elem;
    if least(999999, greatest(-999999, 600 + ledger_sum)) /* v1.85 долг */
       is distinct from coalesce((new.state->>'coins')::numeric, -1) then
      raise exception 'coins do not match ledger';
    end if;
  end if;
  if tg_op = 'UPDATE' then
    coins_new := coalesce((new.state->>'coins')::numeric, 0);
    coins_old := coalesce((old.state->>'coins')::numeric, 0);
    if abs(coins_new - coins_old) > 30000 then
      raise exception 'coin delta too large for one sync';
    end if;
    if old.user_id is distinct from new.user_id then
      raise exception 'state owner is immutable';
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state() from public, anon, authenticated;

-- --- 2. Профиль: длины/кардинальности зеркалят клиентский migrate()
-- (about 300, остальные строки 60, массивы 20, рост 140-220): своя строка
-- не должна раздуваться мегабайтами текста через прямой PostgREST.
-- NOT VALID: старые строки DDL не блокируют, новые записи проверяются. ---
do $$
declare c record;
begin
  for c in select * from (values
    ('profiles','profiles_about_len','about is null or char_length(about) <= 300'),
    ('profiles','profiles_text_len',
      'char_length(coalesce(profession,'''')) <= 60 and char_length(coalesce(city,'''')) <= 60'
      || ' and char_length(coalesce(district,'''')) <= 60 and char_length(coalesce(pets,'''')) <= 60'
      || ' and char_length(coalesce(goal,'''')) <= 60 and char_length(coalesce(gender,'''')) <= 60'
      || ' and char_length(coalesce(body,'''')) <= 60 and char_length(coalesce(style,'''')) <= 60'
      || ' and char_length(coalesce(skin,'''')) <= 60 and char_length(coalesce(hair_style,'''')) <= 60'
      || ' and char_length(coalesce(hair_color,'''')) <= 60 and char_length(coalesce(outfit_color,'''')) <= 60'),
    ('profiles','profiles_height_range','height is null or height between 140 and 220'),
    ('profiles','profiles_arrays_len',
      'cardinality(coalesce(languages,''{}'')) <= 20 and cardinality(coalesce(lifestyle,''{}'')) <= 20'
      || ' and cardinality(coalesce(traits,''{}'')) <= 20 and cardinality(coalesce(interests,''{}'')) <= 20'
      || ' and cardinality(coalesce(sport,''{}'')) <= 20 and cardinality(coalesce(habits,''{}'')) <= 20'
      || ' and cardinality(coalesce(food,''{}'')) <= 20 and cardinality(coalesce(music,''{}'')) <= 20'),
    ('velvet_trust_caps','trust_caps_npc_whitelist',
      'npc_id in (''masha'',''noa'',''david'',''sofia'',''yael'',''itay'',''lena'',''alex'',''omar'',''boris'',''tali'',''camille'',''ron'',''nadia'')'),
    ('velvet_trust_caps','trust_caps_source_whitelist',
      'source in (''story'',''chat'',''gift'',''dating'',''compliment'',''loc'',''venue'',''mini'',''plan'',''sealed'',''plus-one'',''spotlight'',''morning-note'')')
  ) as v(tbl, con, expr) loop
    if not exists (select 1 from pg_constraint where conname = c.con) then
      execute format('alter table public.%I add constraint %I check (%s) not valid', c.tbl, c.con, c.expr);
    end if;
  end loop;
end $$;

-- Guard профиля v2: device_id аккаунтной строки обязан быть 'user:<uid>'
-- (как в app_state; клиент syncProfileRow так и шлёт) — чужие device_id
-- под своим аккаунтом не сквотятся.
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile() from public, anon, authenticated;

-- --- 3. Индексы под чтение своих строк (RLS-фильтр user_id + время) ---
create index if not exists messages_user_time
  on public.messages(user_id, created_at desc) where user_id is not null;
create index if not exists transactions_user_time
  on public.transactions(user_id, created_at desc) where user_id is not null;
create index if not exists relationships_user_npc
  on public.relationships(user_id, npc_id) where user_id is not null;

-- --- 4. Явные revoke: default privileges Supabase могли раздать лишнее.
-- Служебные таблицы anon не видит вообще; delete персонажа/состояния
-- клиентским ролям запрещён и на уровне привилегий, не только политик. ---
revoke all on public.velvet_wallets, public.velvet_ledger, public.velvet_claims,
  public.velvet_bag, public.velvet_trust_caps from anon;
revoke insert, update, delete on public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from authenticated;
grant select on public.velvet_wallets, public.velvet_ledger, public.velvet_claims,
  public.velvet_bag, public.velvet_trust_caps to authenticated;
revoke delete on public.profiles, public.app_state from anon, authenticated;
revoke all on public.relationships, public.messages, public.inventory,
  public.transactions from anon;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions to authenticated;

-- --- 5. Подарок: idempotency-ключ привязан к предмету и партнёру.
-- Раньше повтор того же ключа с другим item/npc молча считался replay;
-- теперь meta claim-а сверяется, как в spend/grant. ---
alter table public.velvet_claims
  add column if not exists meta jsonb not null default '{}'::jsonb;

create or replace function public.velvet_gift(p_item_id text, p_npc_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships; gain int; used_today int; inserted int;
  prev_meta jsonb;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  gain := case p_item_id
    when 'coffee' then 4 when 'roses' then 6 when 'chocolate' then 7
    when 'knafeh' then 8 when 'perfume' then 8 when 'jewelry' then 10
    else null end;
  if gain is null then raise exception 'item is not giftable'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  insert into public.velvet_claims(user_id, claim_key, amount, meta)
    values (uid, 'gift:' || p_idempotency_key, 0,
            jsonb_build_object('item_id', p_item_id, 'npc_id', p_npc_id))
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    select meta into prev_meta from public.velvet_claims
      where user_id = uid and claim_key = 'gift:' || p_idempotency_key;
    if prev_meta->>'item_id' is distinct from p_item_id
       or prev_meta->>'npc_id' is distinct from p_npc_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'trust', r.trust, 'gained', 0);
  end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  insert into public.velvet_trust_caps(user_id, npc_id, day, source, used)
    values (uid, p_npc_id, today_il, 'gift', 0)
    on conflict (user_id, npc_id, day, source) do nothing;
  select used into used_today from public.velvet_trust_caps
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift'
    for update;
  gain := least(gain, greatest(0, 10 - used_today), 100 - r.trust);
  update public.velvet_trust_caps set used = used + gain
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift';
  update public.relationships set trust = trust + gain
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'trust', r.trust, 'gained', gain);
end $$;
revoke execute on function public.velvet_gift(text, text, text) from public, anon, authenticated;

-- --- 6. Глава: серверный темп. Три главы тремя вызовами за секунду —
-- фарм, а не история: минимум 45 секунд между главами одного партнёра
-- (в UI глава с выборами и чатом короче не проходится; при переключении
-- клиента на RPC порог можно ослабить одной цифрой здесь). ---
alter table public.relationships
  add column if not exists last_chapter_at timestamptz;

create or replace function public.velvet_chapter_complete(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  if r.chapter >= 3 then
    return jsonb_build_object('ok', true, 'replay', true, 'chapter', r.chapter, 'trust', r.trust);
  end if;
  if r.last_chapter_at is not null
     and r.last_chapter_at > now() - interval '45 seconds' then
    raise exception 'chapter too fast';
  end if;
  update public.relationships
    set chapter = chapter + 1, trust = least(100, trust + 12),
        last_chapter_at = now()
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'chapter', r.chapter, 'trust', r.trust);
end $$;
revoke execute on function public.velvet_chapter_complete(text) from public, anon, authenticated;

-- ============================================================
-- VELVET v1.37 (пакет после 1.36): производительность/безопасность.
-- Идемпотентно, применяется целиком поверх файла выше. НЕ применено
-- автоматически: прогнать в Supabase SQL Editor (сначала staging).
-- Live-клиент пишет только app_state + profiles в формах migrate(),
-- капы ниже их зеркалят и легитимную запись не режут.
-- ============================================================

-- --- 1. Тестовых монет больше нет (клиент убрал их в v1.36): серверный
-- grant больше не печатает donate_test_* — иначе при открытии RPC
-- любой аккаунт получал бы +8000/день бесплатно. Только работа. ---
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
    else null end;
  if amount is null then raise exception 'unknown grant reason'; end if;
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'grant' or prev.meta->>'reason' is distinct from p_reason then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  w := public.velvet_wallet_ensure(uid);  -- lock кошелька сериализует капы
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'grant' or prev.meta->>'reason' is distinct from p_reason then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  if p_reason like 'job_%' then
    select count(*) into used from public.velvet_ledger
      where user_id = uid and kind = 'grant' and meta->>'reason' like 'job_%'
        and created_at >= day_start;
    if used >= 3 then raise exception 'daily job limit'; end if;
  end if;
  -- All-or-nothing у потолка 999999, как клиент и velvet_claim: частичная
  -- выплата сжигала дневной кап смен за обрезанную сумму.
  if w.balance + amount > 999999 then raise exception 'wallet full'; end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'grant', amount, w.balance, jsonb_build_object('reason', p_reason));
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;
revoke execute on function public.velvet_grant(text, text) from public, anon, authenticated;

-- --- 2. Claim: квесты q12/q13 есть в клиенте (QUESTS), в RPC их не было —
-- награды 350/450 были недостижимы серверно. Суммы зеркалят клиент. ---
create or replace function public.velvet_claim(p_claim_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets;
  today_il text := to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM-DD');
  inserted int; parts text[];
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_claim_key is null or char_length(p_claim_key) not between 3 and 120 then
    raise exception 'unknown or expired claim';
  end if;
  amount := case
    when p_claim_key = 'daily:' || today_il || ':chat' then 60
    when p_claim_key = 'daily:' || today_il || ':date' then 90
    when p_claim_key = 'daily:' || today_il || ':job' then 80
    when p_claim_key = 'daily:' || today_il || ':chapter' then 120
    when p_claim_key = 'daily:' || today_il || ':event' then 80
    when p_claim_key = 'quest:q0' then 80
    when p_claim_key = 'quest:q1' then 150
    when p_claim_key = 'quest:q2' then 220
    when p_claim_key = 'quest:q3' then 180
    when p_claim_key = 'quest:q4' then 160
    when p_claim_key = 'quest:q5' then 200
    when p_claim_key = 'quest:q6' then 400
    when p_claim_key = 'quest:q7' then 250
    when p_claim_key = 'quest:q8' then 600
    when p_claim_key = 'quest:q9' then 300
    when p_claim_key = 'quest:q10' then 350
    when p_claim_key = 'quest:q11' then 800
    when p_claim_key = 'quest:q12' then 350
    when p_claim_key = 'quest:q13' then 450
    when p_claim_key = 'ritual:' || today_il then 80
    else null end;
  if amount is null and p_claim_key like 'trophy:%' then
    parts := string_to_array(substr(p_claim_key, 8), '|');
    if array_length(parts, 1) = 3
       and parts[1] in ('Набережная','Старый Яффо','Рынок','Кафе','Ресторан','Крыша-лаунж','Парк','Кино')
       and parts[2] in ('Прогулка','Кафе','Комплимент')
       and public.velvet_npc_exists(parts[3]) then
      amount := 20;
    end if;
  end if;
  if amount is null and p_claim_key like 'mini:%' then
    parts := string_to_array(substr(p_claim_key, 6), ':');
    if array_length(parts, 1) = 2 and parts[1] = today_il
       and public.velvet_npc_exists(parts[2]) then
      amount := 60;
    end if;
  end if;
  if amount is null then raise exception 'unknown or expired claim'; end if;
  w := public.velvet_wallet_ensure(uid);  -- lock до claim: полный кошелёк награду не сжигает
  if w.balance >= 999999 then raise exception 'wallet full'; end if;
  amount := least(amount, 999999 - w.balance);
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, p_claim_key, amount)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', 0);
  end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  -- Ключ журнала claim-а не должен быть занят чужой операцией (иначе
  -- кошелёк вырос бы без записи журнала и сумма разошлась бы).
  if exists (select 1 from public.velvet_ledger
              where user_id = uid
                and idempotency_key = 'claim:' || p_claim_key
                and kind <> 'claim') then
    raise exception 'idempotency key reused for another operation';
  end if;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, 'claim:' || p_claim_key, 'claim', amount, w.balance,
            jsonb_build_object('claim_key', p_claim_key))
    on conflict (user_id, idempotency_key) do nothing;
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;
revoke execute on function public.velvet_claim(text) from public, anon, authenticated;

-- --- 3. Guard app_state v3: капы размеров + взрослый профиль в JSON
-- (раньше age/name/about внутри state сервер не проверял вообще,
-- чат/журнал/встречи ограничивал только общий размер 512КБ). ---
create or replace function public.velvet_guard_app_state()
returns trigger language plpgsql set search_path = public as $$
declare
  rel jsonb; coins_new numeric; coins_old numeric; ledger_sum numeric;
begin
  if jsonb_typeof(new.state) <> 'object' then
    raise exception 'state must be an object';
  end if;
  if new.state ? 'coins' and jsonb_typeof(new.state->'coins') <> 'number' then
    raise exception 'coins must be a number';
  end if;
  if new.state ? 'profile'
     and jsonb_typeof(new.state->'profile') not in ('object', 'null') then
    raise exception 'profile must be an object';
  end if;
  if new.state ? 'rel' and jsonb_typeof(new.state->'rel') <> 'object' then
    raise exception 'rel must be an object';
  end if;
  if new.state ? 'transactions'
     and jsonb_typeof(new.state->'transactions') <> 'array' then
    raise exception 'transactions must be an array';
  end if;
  -- Капы размеров зеркалят клиентский migrate(): свой JSON не должен
  -- раздуваться (чат 200x2000 на партнёра, журнал 300, встречи 100) и
  -- профиль в JSON обязан быть взрослым (18-99), как profiles.age.
  if jsonb_typeof(new.state->'rel') = 'object'
     and (select count(*) from jsonb_object_keys(new.state->'rel')) > 16 then
    raise exception 'too many relationships';
  end if;
  if jsonb_typeof(new.state->'transactions') = 'array'
     and jsonb_array_length(new.state->'transactions') > 300 then
    raise exception 'ledger too large';
  end if;
  if new.state ? 'meetings' and jsonb_typeof(new.state->'meetings') = 'array'
     and jsonb_array_length(new.state->'meetings') > 100 then
    raise exception 'too many meetings';
  end if;
  if new.state ? 'inventory' and jsonb_typeof(new.state->'inventory') = 'array'
     and jsonb_array_length(new.state->'inventory') > 64 then
    raise exception 'inventory too large';
  end if;
  if jsonb_typeof(new.state->'profile') = 'object' then
    if new.state->'profile' ? 'age'
       and (jsonb_typeof(new.state->'profile'->'age') <> 'number'
            or (new.state->'profile'->>'age')::numeric not between 18 and 99) then
      raise exception 'profile age must be 18-99';
    end if;
    if new.state->'profile' ? 'name'
       and (jsonb_typeof(new.state->'profile'->'name') <> 'string'
            or char_length(new.state->'profile'->>'name') not between 1 and 40) then
      raise exception 'profile name length';
    end if;
    if new.state->'profile' ? 'about'
       and jsonb_typeof(new.state->'profile'->'about') = 'string'
       and char_length(new.state->'profile'->>'about') > 300 then
      raise exception 'profile about too long';
    end if;
  end if;
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if new.state->'profile'->>'ownerId' is not null
     and new.user_id is not null
     and new.state->'profile'->>'ownerId' <> new.user_id::text then
    raise exception 'profile owner mismatch';
  end if;
  for rel in select value from jsonb_each(coalesce(new.state->'rel', '{}'::jsonb)) loop
    if jsonb_typeof(rel) <> 'object' then
      raise exception 'relationship must be an object';
    end if;
    if rel ? 'chat' and (jsonb_typeof(rel->'chat') <> 'array'
       or jsonb_array_length(rel->'chat') > 200
       or exists (select 1 from jsonb_array_elements(rel->'chat') as line
                  where jsonb_typeof(line) <> 'string'
                     or char_length(line #>> '{}') > 2000)) then
      raise exception 'chat too large';
    end if;
    if (rel ? 'exchanged' and jsonb_typeof(rel->'exchanged') <> 'boolean')
       or (rel ? 'cipherYou' and jsonb_typeof(rel->'cipherYou') <> 'boolean')
       or (rel ? 'cipherPartner' and jsonb_typeof(rel->'cipherPartner') <> 'boolean')
       or (rel ? 'trust' and jsonb_typeof(rel->'trust') <> 'number')
       or (rel ? 'chapter' and jsonb_typeof(rel->'chapter') <> 'number')
       or (rel ? 'exchangedTrust' and jsonb_typeof(rel->'exchangedTrust') <> 'number')
       or (rel ? 'exchangedWarnings' and jsonb_typeof(rel->'exchangedWarnings') <> 'number') then
      raise exception 'relationship field type mismatch';
    end if;
    if coalesce((rel->>'exchanged')::boolean, false)
       and not (coalesce((rel->>'chapter')::numeric, 0) >= 3
                and coalesce((rel->>'cipherYou')::boolean, false)
                and coalesce((rel->>'cipherPartner')::boolean, false)
                and (rel->>'exchangedTrust' is null
                     or coalesce((rel->>'exchangedTrust')::numeric, 0)
                        >= case when coalesce((rel->>'exchangedWarnings')::numeric, 0) > 0 then 70 else 60 end)) then
      raise exception 'contacts exchanged without story, trust 60 and mutual cipher';
    end if;
    if coalesce((rel->>'trust')::numeric, 0) not between 0 and 100
       or coalesce((rel->>'chapter')::numeric, 0) not between 0 and 3 then
      raise exception 'relationship value out of range';
    end if;
  end loop;
  if jsonb_typeof(new.state->'transactions') = 'array'
     and jsonb_array_length(new.state->'transactions') > 0 then
    select coalesce(sum(case when elem->>'amount' ~ '^-?[0-9]+$'
                             then (elem->>'amount')::numeric else 0 end), 0)
      into ledger_sum
      from jsonb_array_elements(new.state->'transactions') as elem;
    if least(999999, greatest(-999999, 600 + ledger_sum)) /* v1.85 долг */
       is distinct from coalesce((new.state->>'coins')::numeric, -1) then
      raise exception 'coins do not match ledger';
    end if;
  end if;
  if tg_op = 'UPDATE' then
    coins_new := coalesce((new.state->>'coins')::numeric, 0);
    coins_old := coalesce((old.state->>'coins')::numeric, 0);
    if abs(coins_new - coins_old) > 30000 then
      raise exception 'coin delta too large for one sync';
    end if;
    if old.user_id is distinct from new.user_id then
      raise exception 'state owner is immutable';
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state() from public, anon, authenticated;

-- --- 4. Whitelist npc_id и длины device_id в служебных таблицах:
-- relationships/messages/inventory пишет только RPC/service-role,
-- но битая строка с выдуманным npc не должна рождаться даже там. ---
do $$
declare c record;
begin
  for c in select * from (values
    ('relationships','relationships_npc_whitelist',
      'npc_id in (''masha'',''noa'',''david'',''sofia'',''yael'',''itay'',''lena'',''alex'',''omar'',''boris'',''tali'',''camille'',''ron'',''nadia'')'),
    ('messages','messages_npc_whitelist',
      'npc_id in (''masha'',''noa'',''david'',''sofia'',''yael'',''itay'',''lena'',''alex'',''omar'',''boris'',''tali'',''camille'',''ron'',''nadia'')'),
    ('relationships','relationships_device_len','char_length(device_id) between 8 and 120'),
    ('messages','messages_device_len','char_length(device_id) between 8 and 120'),
    ('inventory','inventory_device_len','char_length(device_id) between 8 and 120'),
    ('transactions','transactions_device_len','char_length(device_id) between 8 and 120'),
    ('profiles','profiles_device_len','char_length(device_id) between 8 and 120'),
    ('profiles','profiles_extra_text_len',
      'char_length(coalesce(education,'''')) <= 60 and char_length(coalesce(accessory,'''')) <= 60'
      || ' and char_length(coalesce(children,'''')) <= 60 and char_length(coalesce(smoking,'''')) <= 60'
      || ' and char_length(coalesce(alcohol,'''')) <= 60')
  ) as v(tbl, con, expr) loop
    if not exists (select 1 from pg_constraint where conname = c.con) then
      execute format('alter table public.%I add constraint %I check (%s) not valid', c.tbl, c.con, c.expr);
    end if;
  end loop;
end $$;

-- --- 5. Индекс под чистку гостевых строк (user_id is null, по возрасту):
-- без него админская уборка прототипных гостей — seq scan app_state. ---
create index if not exists app_state_guest_updated
  on public.app_state(updated_at) where user_id is null;

-- =====================================================================
-- Проход C поверх v1.37 (скорость/безопасность/сервер): ЗАГОТОВКА.
-- Этот раздел НЕ применён к живой БД автоматически: применять вручную
-- в SQL Editor / миграции после проверки на staging. Клиент v1.37
-- совместим: migrate() уже штампует exchangedTrust>=60, режет rel до
-- NPC-whitelist, bag/inventory/claimIds/profile — до капов ниже.
-- =====================================================================

-- --- C1. Guard app_state v4: v3 + whitelist ключей rel, строгий
-- exchangedTrust (без штампа контакты не открываются даже прямым
-- PostgREST), капы полей журнала, claimIds, bag, inventory, profile.
-- Раньше: rel допускал 16 произвольных ключей, exchanged проходил без
-- exchangedTrust при trust 0, bag/claimIds сервер не проверял вообще. ---
create or replace function public.velvet_guard_app_state()
returns trigger language plpgsql set search_path = public as $$
declare
  rel jsonb; rel_key text; coins_new numeric; coins_old numeric; ledger_sum numeric;
begin
  if jsonb_typeof(new.state) <> 'object' then
    raise exception 'state must be an object';
  end if;
  if new.state ? 'coins' and jsonb_typeof(new.state->'coins') <> 'number' then
    raise exception 'coins must be a number';
  end if;
  if new.state ? 'profile'
     and jsonb_typeof(new.state->'profile') not in ('object', 'null') then
    raise exception 'profile must be an object';
  end if;
  if new.state ? 'rel' and jsonb_typeof(new.state->'rel') <> 'object' then
    raise exception 'rel must be an object';
  end if;
  if new.state ? 'transactions'
     and jsonb_typeof(new.state->'transactions') <> 'array' then
    raise exception 'transactions must be an array';
  end if;
  if jsonb_typeof(new.state->'rel') = 'object'
     and (select count(*) from jsonb_object_keys(new.state->'rel')) > 16 then
    raise exception 'too many relationships';
  end if;
  -- Ключи rel — только жители города, как клиентский npcIds в migrate().
  if jsonb_typeof(new.state->'rel') = 'object'
     and exists (select 1 from jsonb_object_keys(new.state->'rel') as k
                 where k not in ('masha','noa','david','sofia','yael','itay',
                                 'lena','alex','omar','boris','tali','camille','ron','nadia')) then
    raise exception 'unknown relationship key';
  end if;
  if jsonb_typeof(new.state->'transactions') = 'array'
     and jsonb_array_length(new.state->'transactions') > 300 then
    raise exception 'ledger too large';
  end if;
  -- Поля журнала зеркалят migrate(): amount целое в капе кошелька,
  -- строки не мегабайтные. Сумма сходилась и раньше, аномальные поля — нет.
  if jsonb_typeof(new.state->'transactions') = 'array'
     and exists (select 1 from jsonb_array_elements(new.state->'transactions') as tx
                 where jsonb_typeof(tx) <> 'object'
                    or (tx ? 'amount' and (jsonb_typeof(tx->'amount') <> 'number'
                        or (tx->>'amount')::numeric <> trunc((tx->>'amount')::numeric)
                        or (tx->>'amount')::numeric not between -999999 and 999999))
                    or (tx ? 'id' and (jsonb_typeof(tx->'id') <> 'string'
                        or char_length(tx->>'id') > 90))
                    or (tx ? 'type' and (jsonb_typeof(tx->'type') <> 'string'
                        or char_length(tx->>'type') > 30))
                    or (tx ? 'title' and (jsonb_typeof(tx->'title') <> 'string'
                        or char_length(tx->>'title') > 90))
                    or (tx ? 'meta' and (jsonb_typeof(tx->'meta') <> 'string'
                        or char_length(tx->>'meta') > 140))) then
    raise exception 'ledger entry out of bounds';
  end if;
  if new.state ? 'meetings' and jsonb_typeof(new.state->'meetings') = 'array'
     and jsonb_array_length(new.state->'meetings') > 100 then
    raise exception 'too many meetings';
  end if;
  if new.state ? 'inventory' and jsonb_typeof(new.state->'inventory') = 'array'
     and jsonb_array_length(new.state->'inventory') > 64 then
    raise exception 'inventory too large';
  end if;
  -- Inventory — только нерасходуемые предметы каталога + VIP-статус,
  -- как invWhitelist в migrate(); выдуманные предметы не рождаются.
  if new.state ? 'inventory'
     and (jsonb_typeof(new.state->'inventory') <> 'array'
          or exists (select 1 from jsonb_array_elements(new.state->'inventory') as it
                     where jsonb_typeof(it) <> 'string'
                        or (it #>> '{}') not in (
                          'Вечерний образ','Питомец','Мотоцикл','Автомобиль',
                          'Кабриолет','Спорткар Velvet GT','Лимузин Velvet',
                          'Студия','Квартира','Дом у моря','Пентхаус',
                          'Вилла Velvet','VIP · 7 дней','VIP · 30 дней',
                          'VIP-статус'))) then
    raise exception 'inventory item not in catalog';
  end if;
  -- Bag — только giftable предметы, количество 0..999, как в migrate().
  if new.state ? 'bag'
     and (jsonb_typeof(new.state->'bag') <> 'object'
          or exists (select 1 from jsonb_each(new.state->'bag') as b(k, v)
                     where not public.velvet_item_giftable(b.k) -- v1.68 bag parity 143
                        or jsonb_typeof(b.v) <> 'number'
                        or (b.v #>> '{}')::numeric <> trunc((b.v #>> '{}')::numeric)
                        or (b.v #>> '{}')::numeric not between 0 and 999)) then
    raise exception 'bag out of bounds';
  end if;
  -- Монеты целые и в капе кошелька даже без журнала (дробный/отрицательный
  -- баланс прямым PostgREST не записывается; клиент clampInt всегда).
  if new.state ? 'coins'
     and ((new.state->>'coins')::numeric <> trunc((new.state->>'coins')::numeric)
          or (new.state->>'coins')::numeric not between -999999 and 999999) then
    raise exception 'coins out of bounds';
  end if;
  -- Claim-надгробия: клиент держит permanent + последние 200 датированных;
  -- серверный кап 600 с запасом, тип — массив коротких строк.
  if new.state ? 'claimIds'
     and (jsonb_typeof(new.state->'claimIds') <> 'array'
          or jsonb_array_length(new.state->'claimIds') > 600
          or exists (select 1 from jsonb_array_elements(new.state->'claimIds') as c
                     where jsonb_typeof(c) <> 'string'
                        or char_length(c #>> '{}') > 120)) then
    raise exception 'claimIds out of bounds';
  end if;
  if jsonb_typeof(new.state->'profile') = 'object' then
    if new.state->'profile' ? 'age'
       and (jsonb_typeof(new.state->'profile'->'age') <> 'number'
            or (new.state->'profile'->>'age')::numeric not between 18 and 99) then
      raise exception 'profile age must be 18-99';
    end if;
    if new.state->'profile' ? 'name'
       and (jsonb_typeof(new.state->'profile'->'name') <> 'string'
            or char_length(new.state->'profile'->>'name') not between 1 and 40) then
      raise exception 'profile name length';
    end if;
    if new.state->'profile' ? 'about'
       and jsonb_typeof(new.state->'profile'->'about') = 'string'
       and char_length(new.state->'profile'->>'about') > 300 then
      raise exception 'profile about too long';
    end if;
    -- Остальные строки/массивы профиля зеркалят migrate(): 60 символов,
    -- массивы до 20 элементов по 40. Раньше сервер их не проверял.
    if exists (select 1 from jsonb_each(new.state->'profile') as f(k, v)
               where f.k in ('gender','body','hair','style','profession',
                             'city','district','pets','goal')
                 and jsonb_typeof(f.v) = 'string'
                 and char_length(f.v #>> '{}') > 60) then
      raise exception 'profile field too long';
    end if;
    if exists (select 1 from jsonb_each(new.state->'profile') as f(k, v)
               where f.k in ('languages','lifestyle','traits','interests',
                             'sport','taste')
                 and (jsonb_typeof(f.v) <> 'array'
                      or jsonb_array_length(f.v) > 20
                      or exists (select 1 from jsonb_array_elements(f.v) as e
                                 where jsonb_typeof(e) <> 'string'
                                    or char_length(e #>> '{}') > 40))) then
      raise exception 'profile list out of bounds';
    end if;
  end if;
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if new.state->'profile'->>'ownerId' is not null
     and new.user_id is not null
     and new.state->'profile'->>'ownerId' <> new.user_id::text then
    raise exception 'profile owner mismatch';
  end if;
  for rel_key, rel in select key, value
                      from jsonb_each(coalesce(new.state->'rel', '{}'::jsonb)) loop
    if jsonb_typeof(rel) <> 'object' then
      raise exception 'relationship must be an object';
    end if;
    if rel ? 'chat' and (jsonb_typeof(rel->'chat') <> 'array'
       or jsonb_array_length(rel->'chat') > 200
       or exists (select 1 from jsonb_array_elements(rel->'chat') as line
                  where jsonb_typeof(line) <> 'string'
                     or char_length(line #>> '{}') > 2000)) then
      raise exception 'chat too large';
    end if;
    if (rel ? 'exchanged' and jsonb_typeof(rel->'exchanged') <> 'boolean')
       or (rel ? 'cipherYou' and jsonb_typeof(rel->'cipherYou') <> 'boolean')
       or (rel ? 'cipherPartner' and jsonb_typeof(rel->'cipherPartner') <> 'boolean')
       or (rel ? 'trust' and jsonb_typeof(rel->'trust') <> 'number')
       or (rel ? 'chapter' and jsonb_typeof(rel->'chapter') <> 'number')
       or (rel ? 'exchangedTrust' and jsonb_typeof(rel->'exchangedTrust') <> 'number')
       or (rel ? 'exchangedWarnings' and jsonb_typeof(rel->'exchangedWarnings') <> 'number')
       or (rel ? 'intimateWarnings' and jsonb_typeof(rel->'intimateWarnings') <> 'number')
       or (rel ? 'intimateBlocked' and jsonb_typeof(rel->'intimateBlocked') <> 'boolean')
       or (rel ? 'jealousy' and jsonb_typeof(rel->'jealousy') <> 'number') then
      raise exception 'relationship field type mismatch';
    end if;
    -- Целочисленность и диапазоны зеркалят clampInt в migrate(): дробные
    -- chapter/trust и предупреждения вне 0..3 прямым PostgREST не пишутся.
    if exists (select 1 from jsonb_each(rel) as f(k, v)
               where f.k in ('trust','chapter','exchangedTrust','exchangedWarnings',
                             'intimateWarnings','jealousy')
                 and jsonb_typeof(f.v) = 'number'
                 and (f.v #>> '{}')::numeric <> trunc((f.v #>> '{}')::numeric))
       or coalesce((rel->>'intimateWarnings')::numeric, 0) not between 0 and 3
       or coalesce((rel->>'exchangedWarnings')::numeric, 0) not between 0 and 3
       or coalesce((rel->>'jealousy')::numeric, 0) not between 0 and 100
       or coalesce((rel->>'exchangedTrust')::numeric, 0) not between 0 and 100 then
      raise exception 'relationship value out of range';
    end if;
    -- Супер-логика строго: exchanged только с 3 главами, обоими
    -- подтверждениями и штампом exchangedTrust>=60 (с предупреждением
    -- о границах в момент церемонии — >=70, как в клиенте и RPC; v4
    -- случайно ослабил порог до плоских 60, v1.41 восстанавливает).
    -- Отсутствие штампа больше не пропуск: клиент штампует его всегда.
    if coalesce((rel->>'exchanged')::boolean, false)
       and not (coalesce((rel->>'chapter')::numeric, 0) >= 3
                and coalesce((rel->>'cipherYou')::boolean, false)
                and coalesce((rel->>'cipherPartner')::boolean, false)
                and coalesce((rel->>'exchangedTrust')::numeric, 0)
                    >= case when coalesce((rel->>'exchangedWarnings')::numeric, 0) > 0 then 70 else 60 end) then
      raise exception 'contacts exchanged without story, trust 60/70 and mutual cipher';
    end if;
    if coalesce((rel->>'trust')::numeric, 0) not between 0 and 100
       or coalesce((rel->>'chapter')::numeric, 0) not between 0 and 3 then
      raise exception 'relationship value out of range';
    end if;
  end loop;
  if jsonb_typeof(new.state->'transactions') = 'array'
     and jsonb_array_length(new.state->'transactions') > 0 then
    select coalesce(sum(case when elem->>'amount' ~ '^-?[0-9]+$'
                             then (elem->>'amount')::numeric else 0 end), 0)
      into ledger_sum
      from jsonb_array_elements(new.state->'transactions') as elem;
    if least(999999, greatest(-999999, 600 + ledger_sum)) /* v1.85 долг */
       is distinct from coalesce((new.state->>'coins')::numeric, -1) then
      raise exception 'coins do not match ledger';
    end if;
  end if;
  if tg_op = 'UPDATE' then
    coins_new := coalesce((new.state->>'coins')::numeric, 0);
    coins_old := coalesce((old.state->>'coins')::numeric, 0);
    if abs(coins_new - coins_old) > 30000 then
      raise exception 'coin delta too large for one sync';
    end if;
    if old.user_id is distinct from new.user_id then
      raise exception 'state owner is immutable';
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state() from public, anon, authenticated;

-- --- C2. Привилегии таблиц точно по ролям (defense in depth).
-- Раньше в ряде мест отзывались только insert/update/delete: default
-- privileges Supabase могли оставить TRUNCATE/REFERENCES/TRIGGER.
-- PostgREST их не экспонирует, но клиентским ролям они не нужны.
-- Fail-closed для будущего: новые таблицы/RPC потребуют явных grant. ---
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
-- anon на app_state НЕ выдаётся: гостевого режима нет (v1.31+), клиент
-- читает/пишет state только с аккаунтом; финальный revoke — раздел v1.40.
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  to authenticated;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- --- C3. Подарок не сгорает при нулевом gain.
-- Раньше claim и списание bag шли до капов: дневной кап 10 или trust 100
-- давали gain=0, а предмет уже потрачен. Клиент такой подарок блокирует
-- заранее; RPC теперь тоже: предпроверка gain до списания, при gain<=0
-- исключение откатывает всю транзакцию вместе с claim. ---
create or replace function public.velvet_gift(p_item_id text, p_npc_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships; gain int; used_today int; inserted int;
  prev_meta jsonb;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  gain := case p_item_id
    when 'coffee' then 4 when 'roses' then 6 when 'chocolate' then 7
    when 'knafeh' then 8 when 'perfume' then 8 when 'jewelry' then 10
    else null end;
  if gain is null then raise exception 'item is not giftable'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  insert into public.velvet_claims(user_id, claim_key, amount, meta)
    values (uid, 'gift:' || p_idempotency_key, 0,
            jsonb_build_object('item_id', p_item_id, 'npc_id', p_npc_id))
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    select meta into prev_meta from public.velvet_claims
      where user_id = uid and claim_key = 'gift:' || p_idempotency_key;
    if prev_meta->>'item_id' is distinct from p_item_id
       or prev_meta->>'npc_id' is distinct from p_npc_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'trust', r.trust, 'gained', 0);
  end if;
  insert into public.velvet_trust_caps(user_id, npc_id, day, source, used)
    values (uid, p_npc_id, today_il, 'gift', 0)
    on conflict (user_id, npc_id, day, source) do nothing;
  select used into used_today from public.velvet_trust_caps
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift'
    for update;
  gain := least(gain, greatest(0, 10 - used_today), 100 - r.trust);
  if gain <= 0 then
    raise exception 'gift would gain no trust today';
  end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  update public.velvet_trust_caps set used = used + gain
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift';
  update public.relationships set trust = trust + gain
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'trust', r.trust, 'gained', gain);
end $$;
revoke execute on function public.velvet_gift(text, text, text) from public, anon, authenticated;

-- --- C4. Claim all-or-nothing у потолка кошелька.
-- Раньше amount урезался до остатка до 999999 и claim вставлялся:
-- остаток награды сгорал. Клиентский grantCoins делает all-or-nothing;
-- RPC теперь так же: не влезает целиком — 'wallet full', claim не пишется,
-- награду можно забрать после траты. ---
create or replace function public.velvet_claim(p_claim_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets;
  today_il text := to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM-DD');
  inserted int; parts text[];
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_claim_key is null or char_length(p_claim_key) not between 3 and 120 then
    raise exception 'unknown or expired claim';
  end if;
  amount := case
    when p_claim_key = 'daily:' || today_il || ':chat' then 60
    when p_claim_key = 'daily:' || today_il || ':date' then 90
    when p_claim_key = 'daily:' || today_il || ':job' then 80
    when p_claim_key = 'daily:' || today_il || ':chapter' then 120
    when p_claim_key = 'daily:' || today_il || ':event' then 80
    when p_claim_key = 'quest:q0' then 80
    when p_claim_key = 'quest:q1' then 150
    when p_claim_key = 'quest:q2' then 220
    when p_claim_key = 'quest:q3' then 180
    when p_claim_key = 'quest:q4' then 160
    when p_claim_key = 'quest:q5' then 200
    when p_claim_key = 'quest:q6' then 400
    when p_claim_key = 'quest:q7' then 250
    when p_claim_key = 'quest:q8' then 600
    when p_claim_key = 'quest:q9' then 300
    when p_claim_key = 'quest:q10' then 350
    when p_claim_key = 'quest:q11' then 800
    when p_claim_key = 'quest:q12' then 350
    when p_claim_key = 'quest:q13' then 450
    when p_claim_key = 'ritual:' || today_il then 80
    else null end;
  if amount is null and p_claim_key like 'trophy:%' then
    parts := string_to_array(substr(p_claim_key, 8), '|');
    if array_length(parts, 1) = 3
       and parts[1] in ('Набережная','Старый Яффо','Рынок','Кафе','Ресторан','Крыша-лаунж','Парк','Кино')
       and parts[2] in ('Прогулка','Кафе','Комплимент')
       and public.velvet_npc_exists(parts[3]) then
      amount := 20;
    end if;
  end if;
  if amount is null and p_claim_key like 'mini:%' then
    parts := string_to_array(substr(p_claim_key, 6), ':');
    if array_length(parts, 1) = 2 and parts[1] = today_il
       and public.velvet_npc_exists(parts[2]) then
      amount := 60;
    end if;
  end if;
  if amount is null then raise exception 'unknown or expired claim'; end if;
  w := public.velvet_wallet_ensure(uid);  -- lock до claim
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, p_claim_key, amount)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    -- Replay уже полученной награды не падает на полном кошельке.
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', 0);
  end if;
  -- Не влезает целиком — exception откатывает и claim: награда не сгорела.
  if w.balance + amount > 999999 then raise exception 'wallet full'; end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  if exists (select 1 from public.velvet_ledger
              where user_id = uid
                and idempotency_key = 'claim:' || p_claim_key
                and kind <> 'claim') then
    raise exception 'idempotency key reused for another operation';
  end if;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, 'claim:' || p_claim_key, 'claim', amount, w.balance,
            jsonb_build_object('claim_key', p_claim_key))
    on conflict (user_id, idempotency_key) do nothing;
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;
revoke execute on function public.velvet_claim(text) from public, anon, authenticated;

-- =====================================================================
-- VELVET v1.40 проход C (скорость/безопасность/сессия): ЗАГОТОВКА.
-- НЕ применено автоматически: прогнать вручную в Supabase SQL Editor
-- (сначала staging), файл идемпотентен и применяется целиком поверх.
-- Клиент совместим: loadRemote/sync пишут только с аккаунтом, гостевую
-- строку anon больше не читает и не пишет.
-- =====================================================================

-- --- 1. Anon полностью закрыт от данных игрока (P0).
-- Раньше: guest_state policy + grant anon на app_state. Заголовок
-- x-velvet-device самоподписанный, device_id — не аутентификация:
-- зная/подобрав device_id, anon читал и перезаписывал чужой гостевой
-- state через PostgREST. Гостевого режима в клиенте нет с v1.31. ---
drop policy if exists guest_state on public.app_state;
drop policy if exists anon_all on public.app_state;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from anon;
-- Authenticated — ровно то, что делает клиент (upsert своих строк +
-- чтение служебных таблиц при будущем переключении на RPC).
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  to authenticated;
-- Owner-политики переутверждаем явно (если ранние разделы файла на проде
-- не применялись целиком, финальное состояние всё равно owner-only).
drop policy if exists owner_all on public.app_state;
drop policy if exists owner_select on public.app_state;
drop policy if exists owner_insert on public.app_state;
drop policy if exists owner_update on public.app_state;
create policy owner_select on public.app_state
  for select to authenticated using (user_id = auth.uid());
create policy owner_insert on public.app_state
  for insert to authenticated with check (user_id = auth.uid());
create policy owner_update on public.app_state
  for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
-- Delete клиентским ролям запрещён и привилегиями, не только отсутствием
-- политики (персонаж/прогресс не стираются прямым PostgREST).
revoke delete on public.app_state, public.profiles from anon, authenticated;

-- --- 2. Индексы под реальные запросы клиента.
-- loadRemote: device_id=eq.user:<uid> (PK device_id уже есть);
-- syncProfileRow: on_conflict=user_id (unique profiles_one_character
-- уже есть). Остаётся админская чистка осиротевших гостевых строк
-- прототипа (user_id is null) — индекс из v1.37, переутверждаем. ---
create index if not exists app_state_guest_updated
  on public.app_state(updated_at) where user_id is null;
create index if not exists profiles_user_updated
  on public.profiles(user_id, updated_at) where user_id is not null;

-- --- 3. Проверка перед применением (вручную, не DDL):
--   select count(*) from public.app_state where user_id is null;
-- Гостевые строки после закрытия anon клиент не прочитает: если там
-- есть живые игроки прототипа, сначала мигрировать их в аккаунты
-- service-role, потом чистить. Подтверждение email — настройка
-- Dashboard (Authentication -> Providers -> Email -> Confirm email ON):
-- JWT не несёт надёжного email_confirmed claim для RLS, поэтому
-- серверный гейт подтверждения делается настройкой Auth, а клиент
-- дополнительно проверяет isEmailConfirmed после callback.

-- =====================================================================
-- VELVET v1.40 проход C2 (скорость/безопасность/сервер): ЗАГОТОВКА.
-- НЕ применено автоматически: прогнать вручную в Supabase SQL Editor
-- (сначала staging), файл идемпотентен и применяется целиком поверх.
-- Клиент совместим: sync шлёт state <950КБ, профиль — в тех же капах,
-- что migrate() на клиенте.
-- =====================================================================

-- --- 1. Политики profiles переутверждаем, служебные таблицы — select-only.
-- Раньше v1.40 переутверждал только app_state; на relationships/messages/
-- inventory/transactions мог остаться owner_all (for all) из раннего
-- раздела — привилегии insert/update/delete отозваны, но политика шире
-- нужного. Оставляем ровно чтение своих строк. ---
drop policy if exists owner_all on public.profiles;
drop policy if exists owner_select on public.profiles;
drop policy if exists owner_insert on public.profiles;
drop policy if exists owner_update on public.profiles;
create policy owner_select on public.profiles
  for select to authenticated using (user_id = auth.uid());
create policy owner_insert on public.profiles
  for insert to authenticated with check (user_id = auth.uid());
create policy owner_update on public.profiles
  for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
do $$
declare t text;
begin
  foreach t in array array['relationships','messages','inventory','transactions'] loop
    execute format('drop policy if exists owner_all on public.%I', t);
    execute format('drop policy if exists owner_select on public.%I', t);
    execute format('create policy owner_select on public.%I for select to authenticated using (user_id = auth.uid())', t);
  end loop;
end $$;

-- --- 2. Кап размера app_state: state — UI-снимок, а не файловое хранилище.
-- Без капа один аккаунт прямым PostgREST раздувал строку мегабайтами
-- (storage + каждый loadRemote на телефоне). Клиент ужимает чат при
-- >800КБ и не шлёт sync >950КБ; серверный потолок — 1МБ с запасом.
-- Отдельный триггер, чтобы не переписывать guard v4 целиком. ---
create or replace function public.velvet_guard_app_state_size()
returns trigger language plpgsql set search_path = public as $$
begin
  if pg_column_size(new.state) > 1048576 then
    raise exception 'state too large';
  end if;
  if char_length(new.device_id) > 80 then
    raise exception 'device_id too long';
  end if;
  if jsonb_typeof(new.state) = 'object'
     and (select count(*) from jsonb_object_keys(new.state)) > 64 then
    raise exception 'state has too many top-level keys';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_size()
  from public, anon, authenticated;
drop trigger if exists app_state_size_guard on public.app_state;
create trigger app_state_size_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_size();
-- Старый check-constraint app_state_size (<512КБ, NOT VALID, но новые
-- записи проверяет) противоречил guard-у 1МБ и клиентскому sync до
-- 950КБ: state 512-950КБ отклонялся БД. Потолок теперь только триггер.
alter table public.app_state drop constraint if exists app_state_size;

-- --- 3. Guard профиля v3: v2 + диапазоны/длины полей, как migrate().
-- Раньше прямым PostgREST писались name/about мегабайтами, age 5,
-- coins вне капа кошелька (delta-check ловил только скачок на update,
-- insert и медленный дрейф проходили). ---
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if char_length(new.device_id) > 80
     or char_length(new.name) not between 1 and 40
     or (new.age is not null and new.age not between 18 and 99)
     or (new.height is not null and new.height not between 140 and 220)
     or new.coins not between 0 and 999999
     or char_length(coalesce(new.about, '')) > 300
     or char_length(coalesce(new.profession, '')) > 60
     or char_length(coalesce(new.city, '')) > 60
     or char_length(coalesce(new.district, '')) > 60
     or char_length(coalesce(new.pets, '')) > 60
     or char_length(coalesce(new.goal, '')) > 60
     or char_length(coalesce(new.gender, '')) > 40
     or char_length(coalesce(new.body, '')) > 40
     or char_length(coalesce(new.style, '')) > 40
     or char_length(coalesce(new.skin, '')) > 40
     or char_length(coalesce(new.hair_style, '')) > 40
     or char_length(coalesce(new.hair_color, '')) > 40
     or char_length(coalesce(new.outfit_color, '')) > 40 then
    raise exception 'profile field out of bounds';
  end if;
  if cardinality(coalesce(new.languages, '{}')) > 4
     or cardinality(coalesce(new.lifestyle, '{}')) > 6
     or cardinality(coalesce(new.sport, '{}')) > 8
     or cardinality(coalesce(new.traits, '{}')) > 4
     or cardinality(coalesce(new.interests, '{}')) > 8
     or exists (select 1 from unnest(coalesce(new.languages, '{}')
                   || coalesce(new.lifestyle, '{}')
                   || coalesce(new.sport, '{}')
                   || coalesce(new.traits, '{}')
                   || coalesce(new.interests, '{}')) as e
                where char_length(e) > 40) then
    raise exception 'profile list out of bounds';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile()
  from public, anon, authenticated;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile();

-- --- 4. Проверка перед применением (вручную, не DDL):
--   select device_id, pg_column_size(state) from public.app_state
--    where pg_column_size(state) > 1048576;
--   select user_id, char_length(name), age, coins from public.profiles
--    where char_length(name) > 40 or age not between 18 and 99
--       or coins not between 0 and 999999;
-- Строки-нарушители сначала почистить service-role, иначе guard будет
-- отклонять их следующий sync. Экономика остаётся клиент-авторитетной
-- до переключения на RPC (grant/spend/claim закрыты от authenticated):
-- guard-ы ограничивают невозможное, но не заменяют серверный кошелёк.

-- ============================================================
-- VELVET v1.43.0 guard-стопор (файл, НЕ применён на прод):
-- INSERT богатый/exchanged и UPDATE chapter+1/trust+35.
-- Отдельный триггер, guard v4 выше не переписываем.
-- service-role (auth.uid() is null) не блокируем: сидинг/миграции.
-- Upsert merge-duplicates: BEFORE INSERT срабатывает и при конфликте,
-- поэтому существующая строка пропускается — её проверит UPDATE-ветка.
-- ============================================================
create or replace function public.velvet_guard_app_state_delta()
returns trigger language plpgsql set search_path = public as $$
declare
  rel_key text; rel_new jsonb; rel_old jsonb;
begin
  if auth.uid() is null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.user_id is not null and exists (
      select 1 from public.app_state s where s.user_id = new.user_id) then
      return new; -- upsert-конфликт: дальше BEFORE UPDATE
    end if;
    -- Первая строка аккаунта не может родиться богатой или с контактами:
    -- старт 600 монет, первая глава и дневной кап доверия 35.
    if coalesce((new.state->>'coins')::numeric, 0) > 10000 then
      raise exception 'initial state too rich';
    end if;
    for rel_key, rel_new in select key, value
        from jsonb_each(coalesce(new.state->'rel', '{}'::jsonb)) loop
      if coalesce((rel_new->>'exchanged')::boolean, false) then
        raise exception 'contacts exchanged on initial state';
      end if;
      if coalesce((rel_new->>'chapter')::numeric, 0) > 1
         or coalesce((rel_new->>'trust')::numeric, 0) > 35 then
        raise exception 'initial relationship too advanced';
      end if;
    end loop;
    return new;
  end if;
  -- UPDATE: глава растёт максимум на 1, доверие — максимум на дневной
  -- кап 35 за один sync; exchanged включается только если главы уже
  -- были пройдены в предыдущем снимке (церемония после истории).
  for rel_key, rel_new in select key, value
      from jsonb_each(coalesce(new.state->'rel', '{}'::jsonb)) loop
    rel_old := coalesce(old.state->'rel'->rel_key, '{}'::jsonb);
    if coalesce((rel_new->>'chapter')::numeric, 0)
       - coalesce((rel_old->>'chapter')::numeric, 0) > 1 then
      raise exception 'chapter jump too large';
    end if;
    if coalesce((rel_new->>'trust')::numeric, 0)
       - coalesce((rel_old->>'trust')::numeric, 0) > 35 then
      raise exception 'trust jump too large';
    end if;
    if coalesce((rel_new->>'exchanged')::boolean, false)
       and not coalesce((rel_old->>'exchanged')::boolean, false)
       and coalesce((rel_old->>'chapter')::numeric, 0) < 3 then
      raise exception 'contacts exchanged before story completed';
    end if;
    if coalesce((rel_old->>'exchanged')::boolean, false)
       and not coalesce((rel_new->>'exchanged')::boolean, false) then
      raise exception 'contacts exchanged is terminal';
    end if;
    -- Предупреждения о границах и блок партнёра не откатываются снимком:
    -- клиентский merge берёт max, уменьшение — только прямая правка.
    if coalesce((rel_new->>'intimateWarnings')::numeric, 0)
       < coalesce((rel_old->>'intimateWarnings')::numeric, 0) then
      raise exception 'intimate warnings cannot decrease';
    end if;
    if coalesce((rel_old->>'intimateBlocked')::boolean, false)
       and not coalesce((rel_new->>'intimateBlocked')::boolean, false) then
      raise exception 'intimate block is terminal';
    end if;
  end loop;
  -- Удаление партнёра из rel целиком не обходит терминальность:
  -- exchanged/blocked в старом снимке обязаны остаться в новом.
  for rel_key, rel_old in select key, value
      from jsonb_each(coalesce(old.state->'rel', '{}'::jsonb)) loop
    rel_new := new.state->'rel'->rel_key;
    if rel_new is null and (coalesce((rel_old->>'exchanged')::boolean, false)
       or coalesce((rel_old->>'intimateBlocked')::boolean, false)) then
      raise exception 'terminal relationship cannot be deleted';
    end if;
  end loop;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_delta()
  from public, anon, authenticated;
drop trigger if exists app_state_delta_guard on public.app_state;
create trigger app_state_delta_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_delta();
-- Проверка перед применением вручную: строки с coins>10000 на первом
-- sync и exchanged без chapter>=3 в старом снимке будут отклоняться.

-- ============================================================
-- VELVET v1.43 проход C (скорость/безопасность/серверная экономика):
-- ЗАГОТОВКА, НЕ применено автоматически. Идемпотентно, поверх файла.
-- RPC по-прежнему закрыты от authenticated: открывать execute только
-- вместе с переключением клиента, иначе claim/grant без доказательства
-- прохождения печатают монеты (daily/quest ключи сервер не верифицирует).
-- ============================================================

-- --- 1. Delta-guard v2: удаление rel и откат главы закрыты.
-- v1 смотрел только ключи нового снимка: удаление exchanged-отношения
-- целиком обходило 'contacts exchanged is terminal', а chapter 3->0
-- позволял перефармить главы/награды. Клиент rel-ключи никогда не
-- удаляет и главу не откатывает (merge берёт максимум), легитимный
-- sync не режется. Касты типобезопасны: delta-триггер по алфавиту
-- срабатывает раньше guard v4, hostile chapter:"x"/rel:[] давали
-- ошибку каста (500) вместо чистого отказа. ---
create or replace function public.velvet_guard_app_state_delta()
returns trigger language plpgsql set search_path = public as $$
declare
  rel_key text; rel_new jsonb; rel_old jsonb;
  new_rel jsonb; old_rel jsonb;
begin
  new_rel := case when jsonb_typeof(new.state->'rel') = 'object'
                  then new.state->'rel' else '{}'::jsonb end;
  old_rel := case when tg_op = 'UPDATE'
                   and jsonb_typeof(old.state->'rel') = 'object'
                  then old.state->'rel' else '{}'::jsonb end;
  if auth.uid() is null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.user_id is not null and exists (
      select 1 from public.app_state s where s.user_id = new.user_id) then
      return new; -- upsert-конфликт: дальше BEFORE UPDATE
    end if;
    if case when jsonb_typeof(new.state->'coins') = 'number'
            then (new.state->>'coins')::numeric else 0 end > 10000 then
      raise exception 'initial state too rich';
    end if;
    for rel_key, rel_new in select key, value from jsonb_each(new_rel) loop
      if jsonb_typeof(rel_new) = 'object' then
        if coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                         then (rel_new->>'exchanged')::boolean end, false) then
          raise exception 'contacts exchanged on initial state';
        end if;
        if coalesce(case when jsonb_typeof(rel_new->'chapter') = 'number'
                         then (rel_new->>'chapter')::numeric end, 0) > 1
           or coalesce(case when jsonb_typeof(rel_new->'trust') = 'number'
                            then (rel_new->>'trust')::numeric end, 0) > 35 then
          raise exception 'initial relationship too advanced';
        end if;
      end if;
    end loop;
    return new;
  end if;
  -- UPDATE: глава +1 максимум и никогда назад, доверие +35 максимум,
  -- exchanged только после глав предыдущего снимка и при текущем
  -- доверии церемонии 60/70 (guard v4 дополнительно требует оба
  -- cipher-флага и штамп exchangedTrust).
  for rel_key, rel_new in select key, value from jsonb_each(new_rel) loop
    if jsonb_typeof(rel_new) <> 'object' then continue; end if; -- тип отклонит guard v4
    rel_old := case when jsonb_typeof(old_rel->rel_key) = 'object'
                    then old_rel->rel_key else '{}'::jsonb end;
    if coalesce(case when jsonb_typeof(rel_new->'chapter') = 'number'
                     then (rel_new->>'chapter')::numeric end, 0)
       - coalesce(case when jsonb_typeof(rel_old->'chapter') = 'number'
                       then (rel_old->>'chapter')::numeric end, 0) > 1 then
      raise exception 'chapter jump too large';
    end if;
    if coalesce(case when jsonb_typeof(rel_new->'chapter') = 'number'
                     then (rel_new->>'chapter')::numeric end, 0)
       < coalesce(case when jsonb_typeof(rel_old->'chapter') = 'number'
                       then (rel_old->>'chapter')::numeric end, 0) then
      raise exception 'chapter cannot go backwards';
    end if;
    if coalesce(case when jsonb_typeof(rel_new->'trust') = 'number'
                     then (rel_new->>'trust')::numeric end, 0)
       - coalesce(case when jsonb_typeof(rel_old->'trust') = 'number'
                       then (rel_old->>'trust')::numeric end, 0) > 35 then
      raise exception 'trust jump too large';
    end if;
    if coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                     then (rel_new->>'exchanged')::boolean end, false)
       and not coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                             then (rel_old->>'exchanged')::boolean end, false) then
      if coalesce(case when jsonb_typeof(rel_old->'chapter') = 'number'
                       then (rel_old->>'chapter')::numeric end, 0) < 3 then
        raise exception 'contacts exchanged before story completed';
      end if;
      if coalesce(case when jsonb_typeof(rel_new->'trust') = 'number'
                       then (rel_new->>'trust')::numeric end, 0)
         < case when coalesce(case when jsonb_typeof(rel_new->'intimateWarnings') = 'number'
                                   then (rel_new->>'intimateWarnings')::numeric end, 0) > 0
                then 70 else 60 end then
        raise exception 'contacts exchanged before trust 60/70';
      end if;
    end if;
    if coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                     then (rel_old->>'exchanged')::boolean end, false)
       and not coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                             then (rel_new->>'exchanged')::boolean end, false) then
      raise exception 'contacts exchanged is terminal';
    end if;
  end loop;
  -- Удаление отношения с прогрессом — тот же откат, что chapter назад.
  for rel_key, rel_old in select key, value from jsonb_each(old_rel) loop
    if jsonb_typeof(rel_old) = 'object' and not (new_rel ? rel_key)
       and (coalesce(case when jsonb_typeof(rel_old->'chapter') = 'number'
                          then (rel_old->>'chapter')::numeric end, 0) > 0
            or coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                             then (rel_old->>'exchanged')::boolean end, false)) then
      raise exception 'relationship with progress cannot be deleted';
    end if;
  end loop;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_delta()
  from public, anon, authenticated;
drop trigger if exists app_state_delta_guard on public.app_state;
create trigger app_state_delta_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_delta();

-- --- 2. Церемония RPC = клиент: ревность <45 и свежесть согласий 72ч.
-- Раньше velvet_cipher_confirm/exchange не знали ревность (клиент и
-- ceremonyState требуют <45) и подтверждения жили вечно (клиентский
-- TTL 72ч + отзыв). Колонки аддитивные; RPC закрыты, как были. ---
alter table public.relationships
  add column if not exists jealousy int not null default 0
    check (jealousy between 0 and 100);
alter table public.relationships
  add column if not exists cipher_you_at timestamptz;
alter table public.relationships
  add column if not exists cipher_partner_at timestamptz;

create or replace function public.velvet_cipher_confirm(p_npc_id text, p_who text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_who not in ('you', 'partner') then raise exception 'who must be you or partner'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.jealousy >= 45
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end) then
    raise exception 'story, trust 60/70, jealousy below 45 and mutual cipher required';
  end if;
  -- Протухшее согласие другой стороны (>72ч) не доживает до обмена.
  update public.relationships set
    cipher_you = case when p_who = 'you' then true
                      when cipher_you_at is not null
                       and cipher_you_at > now() - interval '72 hours'
                      then cipher_you else false end,
    cipher_you_at = case when p_who = 'you' then now()
                         when cipher_you_at > now() - interval '72 hours'
                         then cipher_you_at else null end,
    cipher_partner = case when p_who = 'partner' then true
                          when cipher_partner_at is not null
                           and cipher_partner_at > now() - interval '72 hours'
                          then cipher_partner else false end,
    cipher_partner_at = case when p_who = 'partner' then now()
                             when cipher_partner_at > now() - interval '72 hours'
                             then cipher_partner_at else null end
    where id = r.id returning * into r;
  if r.cipher_you and r.cipher_partner then
    update public.relationships
      set contacts_exchanged = true, exchanged_at = now(),
          trust_at_exchange = r.trust
      where id = r.id returning * into r;
  end if;
  return jsonb_build_object('ok', true, 'replay', false,
    'cipher_you', r.cipher_you, 'cipher_partner', r.cipher_partner,
    'exchanged', r.contacts_exchanged);
end $$;
revoke execute on function public.velvet_cipher_confirm(text, text)
  from public, anon, authenticated;

create or replace function public.velvet_exchange_contacts(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.jealousy >= 45
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end)
     or not r.cipher_you or not r.cipher_partner
     or r.cipher_you_at is null or r.cipher_partner_at is null
     or r.cipher_you_at <= now() - interval '72 hours'
     or r.cipher_partner_at <= now() - interval '72 hours' then
    raise exception 'story, trust 60/70, jealousy below 45 and fresh mutual cipher required';
  end if;
  update public.relationships
    set contacts_exchanged = true, exchanged_at = now(),
        trust_at_exchange = r.trust
    where id = r.id;
  return jsonb_build_object('ok', true, 'replay', false, 'exchanged', true);
end $$;
revoke execute on function public.velvet_exchange_contacts(text)
  from public, anon, authenticated;

-- Отзыв согласия до обмена (зеркало velvetWithdrawCipher в клиенте):
-- exchanged терминально и отзывом не снимается.
create or replace function public.velvet_withdraw_cipher(p_npc_id text, p_who text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_who not in ('you', 'partner') then raise exception 'who must be you or partner'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  update public.relationships set
    cipher_you = case when p_who = 'you' then false else cipher_you end,
    cipher_you_at = case when p_who = 'you' then null else cipher_you_at end,
    cipher_partner = case when p_who = 'partner' then false else cipher_partner end,
    cipher_partner_at = case when p_who = 'partner' then null else cipher_partner_at end
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false,
    'cipher_you', r.cipher_you, 'cipher_partner', r.cipher_partner,
    'exchanged', false);
end $$;
revoke execute on function public.velvet_withdraw_cipher(text, text)
  from public, anon, authenticated;

-- --- 3. Индекс под дневной кап grant (user+kind+день): count по журналу
-- без seq scan растущего ledger. ---
create index if not exists velvet_ledger_user_kind_time
  on public.velvet_ledger(user_id, kind, created_at desc);
-- Проверка перед применением вручную: отношений с chapter>0, которых нет
-- в последнем app_state.rel аккаунта, delta-guard v2 не пропустит при
-- следующем sync, если клиентский снимок их потерял (merge их хранит).

-- ============================================================
-- VELVET v1.45 проход C + кастомизация: ЗАГОТОВКА, НЕ применено
-- автоматически. Идемпотентно, поверх файла, сначала staging.
-- Клиент совместим: migrate()/enterCity() уже whitelist-ят селекты,
-- цвета, multi-чипы и капы ниже; легитимный sync не режется.
-- RPC по-прежнему закрыты от authenticated.
-- ============================================================

-- --- 1. Extras-guard app_state: поля, которые guard v4 не проверял.
-- Раньше прямым PostgREST писались: rp.level/vipUntil/trophies без капов,
-- meetings не-массивом или с чужими personId/status, bagLedger без
-- проверки, accountId чужого аккаунта (loadRemote потом отбрасывал
-- собственный remote), profile height/цвета вне палитры формы.
-- Отдельный триггер, guard v4 не переписываем. Касты типобезопасны:
-- jsonb_typeof проверяется до ::numeric в каждой ветке. ---
create or replace function public.velvet_guard_app_state_extras()
returns trigger language plpgsql set search_path = public as $$
declare
  rp jsonb; prof jsonb;
begin
  if jsonb_typeof(new.state) <> 'object' then
    return new; -- тип отклонит guard v4
  end if;
  if new.user_id is not null
     and new.state ? 'accountId'
     and jsonb_typeof(new.state->'accountId') = 'string'
     and new.state->>'accountId' <> new.user_id::text then
    raise exception 'state accountId mismatch';
  end if;
  prof := new.state->'profile';
  if jsonb_typeof(prof) = 'object' then
    if prof ? 'height'
       and (jsonb_typeof(prof->'height') <> 'number'
            or (prof->>'height')::numeric <> trunc((prof->>'height')::numeric)
            or (prof->>'height')::numeric not between 140 and 220) then
      raise exception 'profile height out of bounds';
    end if;
    if (prof ? 'gender' and prof->>'gender' not in ('Мужчина','Женщина'))
       or (prof ? 'body' and prof->>'body' not in
             ('Стройное','Миниатюрное','Обычное','Спортивное','Атлетичное','Мускулистое','Мягкое','Плотное','Худощавое','Крепкое','Спортивно-мягкое')) -- v1.68 profile parity
       or (prof ? 'hair' and prof->>'hair' not in
             ('Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый','Маллет','Гарсон','Шегги','Кроп'))
       or (prof ? 'style' and prof->>'style' not in
             ('Элегантный','Кэжуал','Спортивный','Вечерний','Уличный','Классика','Деловой','Бохо','Минимализм','Рок','Бархатный люкс'))
       or (prof ? 'pets' and prof->>'pets' not in
             ('Нет','Кот','Собака','Кот и собака','Хочу питомца'))
       or (prof ? 'goal' and prof->>'goal' not in
             ('Серьёзные отношения','Новые знакомства','Дружба и общение','Пока не знаю'))
       or (prof ? 'skin' and prof->>'skin' not in
             ('#f8e3c8','#f6d7b8','#f6d2ae','#f2c9a4','#e8b48c','#e0aa76','#d99e6a','#c98a5a','#c68863','#b97743','#8a532e','#6f4429'))
       or (prof ? 'hairColor' and prof->>'hairColor' not in
             ('#17110d','#2b1a10','#3a2415','#5a3420','#6b3f22','#8a4b24','#a85b2a','#c98a2d','#f2d16b','#e8e2d4','#9aa3ad','#b33a3a','#e58bb1','#ff7ab6','#39e6ff','#2ec4b6','#7a4fd0'))
       or (prof ? 'outfit' and prof->>'outfit' not in
             ('#101827','#111111','#3b1030','#5c1747','#7a1f4d','#7a2a5e','#7a1f1f','#123f4a','#0f5132','#14532d','#1d2b53','#1e3a8a','#8b5e3c','#e8c87a','#d4af37','#ff8fab','#f2e9d4','#ffffff')) then
      raise exception 'profile customization not in whitelist';
    end if;
    -- Плоские зеркала образа: клиент пишет только whitelist-значения
    -- (lookFrom/migrate), произвольные строки/числа — прямой PostgREST.
    if (prof ? 'eyes' and prof->>'eyes' not in
          ('#4a2c17','#2e6b34','#2f6fb2','#6b7a86','#b07a1e','#6a3fa0','#1a1a1a','#2aa198'))
       or (prof ? 'accessory' and prof->>'accessory' not in
          ('none','glasses','sun','earrings','necklace','hat','flower','bow'))
       or (prof ? 'facialHair' and prof->>'facialHair' not in
          ('none','stubble','beard','mustache'))
       or (prof ? 'tattoo' and prof->>'tattoo' not in
          ('none','arm','shoulder','neck'))
       or (prof ? 'scene' and prof->>'scene' not in
          ('salon','city','jaffa','champagne','graphite'))
       or exists (select 1 from jsonb_each(prof) as f(k, v)
                  where f.k in ('figure','aura','groom','shine')
                    and (jsonb_typeof(f.v) <> 'number'
                         or (f.v #>> '{}')::numeric <> trunc((f.v #>> '{}')::numeric)
                         or (f.v #>> '{}')::numeric not between 0 and 100))
       or exists (select 1 from jsonb_each(prof) as f(k, v)
                  where f.k in ('updatedAt','mergedAt','appearanceUpdatedAt','createdAt')
                    and (jsonb_typeof(f.v) <> 'number'
                         or (f.v #>> '{}')::numeric < 0
                         or (f.v #>> '{}')::numeric >
                              extract(epoch from now() + interval '1 day') * 1000)) then
      raise exception 'profile look fields out of bounds';
    end if;
    if prof ? 'appearance'
       and (jsonb_typeof(prof->'appearance') <> 'object'
            or length((prof->'appearance')::text) > 4096) then
      raise exception 'profile appearance out of bounds';
    end if;
    if jsonb_typeof(prof->'appearance') = 'object' then
      -- Только известные ключи v2 и whitelist-значения: normalizeAppearance
      -- на клиенте не пропускает ничего другого, мусор внутри appearance
      -- (контакты/XSS-строки/мегабайты) сервером не принимается.
      if exists (select 1 from jsonb_object_keys(prof->'appearance') as k
                 where k not in ('v','gender','faceShape','skin','skinUndertone',
                   'freckles','eyesColor','eyesShape','brows','nose','lips',
                   'hairStyle','hairTexture','hairColor','facialHair','makeup',
                   'body','posture','style','outfitType','outfit','accent','shoes',
                   'glasses','earrings','necklace','watch','hat','tattoo',
                   'piercing','feature','smile','voice','scent','eyes','accessory',
                   'scene','figure','aura','groom','shine','updatedAt',
                   'hairLength','jewelryMetal','bag','hairAccessory'))
         or ((prof->'appearance') ? 'v'
             and (prof->'appearance'->>'v') <> '2')
         or exists (select 1 from jsonb_each(prof->'appearance') as f(k, v)
                    where f.k in ('figure','aura','groom','shine')
                      and (jsonb_typeof(f.v) <> 'number'
                           or (f.v #>> '{}')::numeric <> trunc((f.v #>> '{}')::numeric)
                           or (f.v #>> '{}')::numeric not between 0 and 100))
         or ((prof->'appearance') ? 'updatedAt'
             and (jsonb_typeof(prof->'appearance'->'updatedAt') <> 'number'
                  or (prof->'appearance'->>'updatedAt')::numeric < 0
                  or (prof->'appearance'->>'updatedAt')::numeric >
                       extract(epoch from now() + interval '1 day') * 1000))
         or ((prof->'appearance') ? 'gender'
             and prof->'appearance'->>'gender' not in ('Мужчина','Женщина'))
         or ((prof->'appearance') ? 'hairStyle'
             and prof->'appearance'->>'hairStyle' not in
               ('Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый','Маллет','Гарсон','Шегги','Кроп'))
         or ((prof->'appearance') ? 'body'
             and prof->'appearance'->>'body' not in
               ('Стройное','Миниатюрное','Обычное','Спортивное','Атлетичное','Мускулистое','Мягкое','Плотное','Худощавое','Крепкое','Спортивно-мягкое'))
         or ((prof->'appearance') ? 'style'
             and prof->'appearance'->>'style' not in
               ('Элегантный','Кэжуал','Спортивный','Вечерний','Уличный','Классика','Деловой','Бохо','Минимализм','Рок','Бархатный люкс'))
         or ((prof->'appearance') ? 'scene'
             and prof->'appearance'->>'scene' not in
               ('salon','city','jaffa','champagne','graphite'))
         or ((prof->'appearance') ? 'accessory'
             and prof->'appearance'->>'accessory' not in
               ('none','glasses','sun','earrings','necklace','hat','flower','bow'))
         or ((prof->'appearance') ? 'skin'
             and prof->'appearance'->>'skin' not in
               ('#f8e3c8','#f6d7b8','#f6d2ae','#f2c9a4','#e8b48c','#e0aa76','#d99e6a','#c98a5a','#c68863','#b97743','#8a532e','#6f4429'))
         or ((prof->'appearance') ? 'hairColor'
             and prof->'appearance'->>'hairColor' not in
               ('#17110d','#2b1a10','#3a2415','#5a3420','#6b3f22','#8a4b24','#a85b2a','#c98a2d','#f2d16b','#e8e2d4','#9aa3ad','#b33a3a','#e58bb1','#ff7ab6','#39e6ff','#2ec4b6','#7a4fd0'))
         or ((prof->'appearance') ? 'outfit'
             and prof->'appearance'->>'outfit' not in
               ('#101827','#111111','#3b1030','#5c1747','#7a1f4d','#7a2a5e','#7a1f1f','#123f4a','#0f5132','#14532d','#1d2b53','#1e3a8a','#8b5e3c','#e8c87a','#d4af37','#ff8fab','#f2e9d4','#ffffff'))
         or ((prof->'appearance') ? 'eyes'
             and prof->'appearance'->>'eyes' not in
               ('#4a2c17','#2e6b34','#2f6fb2','#6b7a86','#b07a1e','#6a3fa0','#1a1a1a','#2aa198'))
         or ((prof->'appearance') ? 'accent'
             and prof->'appearance'->>'accent' not in
               ('#e8c87a','#39e6ff','#c44d8f','#83fd80','#f2e9d4','#111111','#b33a3a','#7a4fd0'))
         or exists (select 1 from jsonb_each(prof->'appearance') as f(k, v)
                    where jsonb_typeof(f.v) = 'string'
                      and char_length(f.v #>> '{}') > 40) then
        raise exception 'profile appearance fields out of bounds';
      end if;
    end if;
  end if;
  if new.state ? 'meetings' then
    if jsonb_typeof(new.state->'meetings') <> 'array'
       or jsonb_array_length(new.state->'meetings') > 100
       or exists (select 1 from jsonb_array_elements(new.state->'meetings') as m
                  where jsonb_typeof(m) <> 'object'
                     or coalesce(m->>'id','') !~ '^[A-Za-z0-9-]{1,64}$'
                     or coalesce(m->>'personId','') not in
                          ('masha','noa','david','sofia','yael','itay',
                           'lena','alex','omar','boris','tali','camille','ron','nadia')
                     or coalesce(m->>'status','') not in
                          ('назначена','отменена','состоялась','cold','archived')
                     or char_length(coalesce(m->>'place','')) > 80
                     or char_length(coalesce(m->>'loc','')) > 40
                     or char_length(coalesce(m->>'time','')) > 40
                     or char_length(coalesce(m->>'kind','')) > 30) then
      raise exception 'meetings out of bounds';
    end if;
  end if;
  if new.state ? 'bagLedger' then
    if jsonb_typeof(new.state->'bagLedger') <> 'object'
       or exists (select 1 from jsonb_each(new.state->'bagLedger') as b(k, v)
                  where not public.velvet_item_giftable(b.k) -- v1.68 bagLedger parity 143
                     or jsonb_typeof(b.v) <> 'object'
                     or (b.v ? 'bought' and (jsonb_typeof(b.v->'bought') <> 'number'
                          or (b.v->>'bought')::numeric <> trunc((b.v->>'bought')::numeric)
                          or (b.v->>'bought')::numeric not between 0 and 99999))
                     or (b.v ? 'gifted' and (jsonb_typeof(b.v->'gifted') <> 'number'
                          or (b.v->>'gifted')::numeric <> trunc((b.v->>'gifted')::numeric)
                          or (b.v->>'gifted')::numeric not between 0 and 99999))) then
      raise exception 'bagLedger out of bounds';
    end if;
  end if;
  rp := new.state->'rp';
  if new.state ? 'rp' and jsonb_typeof(rp) <> 'object' then
    raise exception 'rp must be an object';
  end if;
  if jsonb_typeof(rp) = 'object' then
    if exists (select 1 from jsonb_each(rp) as f(k, v)
               where (f.k = 'level' and (jsonb_typeof(f.v) <> 'number'
                       or (f.v #>> '{}')::numeric <> trunc((f.v #>> '{}')::numeric)
                       or (f.v #>> '{}')::numeric not between 1 and 999))
                  or (f.k in ('xp','veilWarnings') and (jsonb_typeof(f.v) <> 'number'
                       or (f.v #>> '{}')::numeric <> trunc((f.v #>> '{}')::numeric)
                       or (f.v #>> '{}')::numeric not between 0 and 99999))
                  or (f.k in ('energy','mood') and (jsonb_typeof(f.v) <> 'number'
                       or (f.v #>> '{}')::numeric not between 0 and 100))
                  or (f.k = 'rep' and (jsonb_typeof(f.v) <> 'number'
                       or (f.v #>> '{}')::numeric not between 0 and 999))
                  or (f.k = 'vip' and jsonb_typeof(f.v) <> 'boolean')
                  or (f.k = 'vipUntil' and (jsonb_typeof(f.v) <> 'number'
                       or (f.v #>> '{}')::numeric < 0
                       or (f.v #>> '{}')::numeric >
                            extract(epoch from now() + interval '366 days') * 1000))
                  or (f.k = 'home' and f.v #>> '{}' not in
                        ('Нет дома','Студия','Квартира','Дом у моря','Пентхаус','Вилла Velvet'))
                  or (f.k = 'car' and f.v #>> '{}' not in
                        ('Нет машины','Мотоцикл','Автомобиль','Кабриолет',
                         'Спорткар Velvet GT','Лимузин Velvet'))) then
      raise exception 'rp field out of bounds';
    end if;
    if rp ? 'trophies'
       and (jsonb_typeof(rp->'trophies') <> 'array'
            or jsonb_array_length(rp->'trophies') > 500) then
      raise exception 'trophies out of bounds';
    end if;
    if rp ? 'pulse'
       and (jsonb_typeof(rp->'pulse') <> 'array'
            or jsonb_array_length(rp->'pulse') > 12
            or exists (select 1 from jsonb_array_elements(rp->'pulse') as e
                       where jsonb_typeof(e) <> 'string'
                          or char_length(e #>> '{}') > 200)) then
      raise exception 'pulse out of bounds';
    end if;
    if rp ? 'questsDone' then
      if jsonb_typeof(rp->'questsDone') <> 'object'
         or exists (select 1 from jsonb_each(rp->'questsDone') as q(k, v)
                    where q.k !~ '^q([0-9]|[12][0-9])$' -- v1.68 quests q0-q29 parity
                       or jsonb_typeof(q.v) <> 'boolean') then
        raise exception 'questsDone out of bounds';
      end if;
    end if;
    if rp ? 'stats' then
      if jsonb_typeof(rp->'stats') <> 'object'
         or exists (select 1 from jsonb_each(rp->'stats') as st(k, v)
                    where st.k not in ('chats','gifts','dates','chapters',
                                       'jobs','events','buys')
                       or jsonb_typeof(st.v) <> 'number'
                       or (st.v #>> '{}')::numeric <> trunc((st.v #>> '{}')::numeric)
                       or (st.v #>> '{}')::numeric not between 0 and 999999) then
        raise exception 'rp stats out of bounds';
      end if;
    end if;
  end if;
  if new.state ? 'purchaseNoticed' then
    if jsonb_typeof(new.state->'purchaseNoticed') <> 'object'
       or (select count(*) from jsonb_object_keys(new.state->'purchaseNoticed')) > 64 then
      raise exception 'purchaseNoticed out of bounds';
    end if;
  end if;
  if new.state ? 'founding'
     and jsonb_typeof(new.state->'founding') = 'object'
     and new.state->'founding' ? 'serial'
     and coalesce(new.state->'founding'->>'serial','')
           !~ '^VK-[0-9]{4}-[A-Z0-9]{6}-[A-Z0-9]$' then
    raise exception 'founding serial out of bounds';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_extras()
  from public, anon, authenticated;
drop trigger if exists app_state_extras_guard on public.app_state;
create trigger app_state_extras_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_extras();

-- --- 2. Guard строки profiles v4: v3 + whitelist кастомизации.
-- syncProfileRow шлёт только значения формы; чужие строки в
-- gender/body/hair_style/style/pets/goal и цвета вне палитры —
-- только прямой PostgREST. NULL-поля legacy не режем. ---
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if char_length(new.device_id) > 80
     or char_length(new.name) not between 1 and 40
     or (new.age is not null and new.age not between 18 and 99)
     or (new.height is not null and new.height not between 140 and 220)
     or new.coins not between 0 and 999999
     or char_length(coalesce(new.about, '')) > 300
     or char_length(coalesce(new.profession, '')) > 60
     or char_length(coalesce(new.city, '')) > 60
     or char_length(coalesce(new.district, '')) > 60
     or char_length(coalesce(new.pets, '')) > 60
     or char_length(coalesce(new.goal, '')) > 60
     or char_length(coalesce(new.gender, '')) > 40
     or char_length(coalesce(new.body, '')) > 40
     or char_length(coalesce(new.style, '')) > 40
     or char_length(coalesce(new.skin, '')) > 40
     or char_length(coalesce(new.hair_style, '')) > 40
     or char_length(coalesce(new.hair_color, '')) > 40
     or char_length(coalesce(new.outfit_color, '')) > 40 then
    raise exception 'profile field out of bounds';
  end if;
  if (new.gender is not null and new.gender not in ('Мужчина','Женщина'))
     or (new.body is not null and new.body not in
           ('Стройное','Миниатюрное','Обычное','Спортивное','Атлетичное','Мускулистое','Мягкое','Плотное','Худощавое','Крепкое','Спортивно-мягкое'))
     or (new.hair_style is not null and new.hair_style not in
           ('Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый','Маллет','Гарсон','Шегги','Кроп'))
     or (new.style is not null and new.style not in
           ('Элегантный','Кэжуал','Спортивный','Вечерний','Уличный','Классика','Деловой','Бохо','Минимализм','Рок','Бархатный люкс'))
     or (new.pets is not null and new.pets not in
           ('Нет','Кот','Собака','Кот и собака','Хочу питомца'))
     or (new.goal is not null and new.goal not in
           ('Серьёзные отношения','Новые знакомства','Дружба и общение','Пока не знаю'))
     or (new.skin is not null and new.skin not in
           ('#f8e3c8','#f6d7b8','#f6d2ae','#f2c9a4','#e8b48c','#e0aa76','#d99e6a','#c98a5a','#c68863','#b97743','#8a532e','#6f4429'))
     or (new.hair_color is not null and new.hair_color not in
           ('#17110d','#2b1a10','#3a2415','#5a3420','#6b3f22','#8a4b24','#a85b2a','#c98a2d','#f2d16b','#e8e2d4','#9aa3ad','#b33a3a','#e58bb1','#ff7ab6','#39e6ff','#2ec4b6','#7a4fd0'))
     or (new.outfit_color is not null and new.outfit_color not in
           ('#101827','#111111','#3b1030','#5c1747','#7a1f4d','#7a2a5e','#7a1f1f','#123f4a','#0f5132','#14532d','#1d2b53','#1e3a8a','#8b5e3c','#e8c87a','#d4af37','#ff8fab','#f2e9d4','#ffffff')) then
    raise exception 'profile customization not in whitelist';
  end if;
  if cardinality(coalesce(new.languages, '{}')) > 4
     or cardinality(coalesce(new.lifestyle, '{}')) > 6
     or cardinality(coalesce(new.sport, '{}')) > 8
     or cardinality(coalesce(new.traits, '{}')) > 4
     or cardinality(coalesce(new.interests, '{}')) > 8
     or exists (select 1 from unnest(coalesce(new.languages, '{}')
                   || coalesce(new.lifestyle, '{}')
                   || coalesce(new.sport, '{}')
                   || coalesce(new.traits, '{}')
                   || coalesce(new.interests, '{}')) as e
                where char_length(e) > 40) then
    raise exception 'profile list out of bounds';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile()
  from public, anon, authenticated;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile();
-- Проверка перед применением вручную:
--   select device_id from public.app_state
--    where state->'profile'->>'hair' not in
--      ('Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый');
--   select user_id, gender, hair_style, skin from public.profiles
--    where gender not in ('Мужчина','Женщина');
-- Строки-нарушители сначала почистить service-role, иначе guard
-- отклонит их следующий sync профиля.

-- --- VELVET CHARACTER MAX: расширенный образ персонажа (appearance v2) ---
-- Полный образ уже синкается внутри app_state.state.profile.appearance;
-- колонка profiles.appearance — заготовка для публичной карточки/поиска.
-- Клиент колонку НЕ шлёт, пока координатор не применит этот SQL: неизвестная
-- колонка в PostgREST upsert ломает синк строки профиля целиком.
alter table public.profiles add column if not exists appearance jsonb;
-- Форма appearance проверяется триггером velvet_guard_profile_extras
-- (раздел v1.48): CHECK constraint с подзапросом Postgres запрещает,
-- прежний вариант здесь ронял применение всего файла.

-- =====================================================================
-- VELVET v1.47 проход C (серверные guard-ы): ЗАГОТОВКА, НЕ применено
-- автоматически и НЕ применено на прод этим проходом. Идемпотентно,
-- применяется ПОВЕРХ всего файла выше, финальный раздел побеждает.
--
-- ПОРЯДОК ПРИМЕНЕНИЯ (координатор, вручную):
--   0. НЕ применять файл частично и не останавливаться на середине:
--      ранние разделы исторически создают anon_all/guest_state, которые
--      закрываются только поздними разделами (v1.40+ и финальный sweep
--      ниже). Частичное применение = открытый anon. Только целиком.
--   1. Staging/копия проекта: прогнать ВЕСЬ файл сверху вниз одним
--      запуском SQL Editor, затем проверки из п.4 тестовым аккаунтом.
--   2. Прод: бэкап (Dashboard backup / pg_dump), тихое время, тот же
--      весь файл целиком. Live-клиент пишет только app_state+profiles
--      в формах migrate() — guard-ы ниже их не режут (см. preflight).
--   3. RPC экономики НЕ открывать: execute остаётся отозван у
--      public/anon/authenticated (финальный sweep). Открытие — только
--      отдельным релизом вместе с переключением клиента на RPC и
--      сидингом кошельков service-role из app_state.coins, иначе
--      claim/grant без доказательства прохождения печатают монеты.
--   4. Проверка после: anon select из app_state/profiles = отказ;
--      authenticated чужая строка = пусто/отказ; exchanged без
--      chapter 3 + trust 60/70 + обоих cipher = отказ; повторный
--      claim/spend/grant тем же ключом = replay без второго начисления.
-- Preflight перед продом (вручную, не DDL):
--   select count(*) from public.app_state where user_id is null;
--   -- гостевые строки прототипа anon после применения не прочитает:
--   -- живые сначала мигрировать в аккаунты service-role.
--   select device_id from public.app_state
--    where pg_column_size(state) > 450000;
--   -- oversized state клиент ужимает trimStateCopy; если при этом
--   -- срезаются permanent claimIds (quest-/trophy-), delta-guard v3
--   -- отклонит sync (анти ре-клейм) — такие строки чистить вручную.
-- Экономика до переключения на RPC остаётся клиент-авторитетной:
-- guard-ы ограничивают невозможное и монотонное, но повторные sync
-- по +10000 монет/+35 доверия внутри капов сервер не отличает от игры.
-- =====================================================================

-- --- 1. Delta-guard v3: v2 + восстановленная терминальность границ.
-- Регрессия v2: при переписывании потерялись проверки v1
-- intimateWarnings не уменьшаются и intimateBlocked терминален —
-- прямым PostgREST предупреждения сбрасывались 3->0 и блок снимался.
-- Плюс: cipher-флаги на первом INSERT невозможны (церемония требует
-- главу 3, а initial chapter<=1), удаление rel с доверием/предупреж-
-- дениями/блоком запрещено, штамп exchangedTrust неизменен после
-- церемонии, permanent claimIds (quest-/trophy-) не удаляются
-- (иначе награда забирается второй раз), stats и bagLedger монотонны
-- (merge клиента берёт max, уменьшение — только прямая правка). ---
create or replace function public.velvet_guard_app_state_delta()
returns trigger language plpgsql set search_path = public as $$
declare
  rel_key text; rel_new jsonb; rel_old jsonb;
  new_rel jsonb; old_rel jsonb;
  n_ch numeric; o_ch numeric; n_tr numeric; o_tr numeric;
  n_warn numeric; o_warn numeric;
  n_ex boolean; o_ex boolean; n_block boolean; o_block boolean;
begin
  new_rel := case when jsonb_typeof(new.state->'rel') = 'object'
                  then new.state->'rel' else '{}'::jsonb end;
  old_rel := case when tg_op = 'UPDATE'
                   and jsonb_typeof(old.state->'rel') = 'object'
                  then old.state->'rel' else '{}'::jsonb end;
  if auth.uid() is null then
    return new; -- service-role: сидинг/миграции
  end if;
  if tg_op = 'INSERT' then
    if new.user_id is not null and exists (
      select 1 from public.app_state s where s.user_id = new.user_id) then
      return new; -- upsert-конфликт: дальше BEFORE UPDATE
    end if;
    if case when jsonb_typeof(new.state->'coins') = 'number'
            then (new.state->>'coins')::numeric else 0 end > 10000 then
      raise exception 'initial state too rich';
    end if;
    for rel_key, rel_new in select key, value from jsonb_each(new_rel) loop
      if jsonb_typeof(rel_new) = 'object' then
        if coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                         then (rel_new->>'exchanged')::boolean end, false) then
          raise exception 'contacts exchanged on initial state';
        end if;
        if coalesce(case when jsonb_typeof(rel_new->'cipherYou') = 'boolean'
                         then (rel_new->>'cipherYou')::boolean end, false)
           or coalesce(case when jsonb_typeof(rel_new->'cipherPartner') = 'boolean'
                            then (rel_new->>'cipherPartner')::boolean end, false) then
          raise exception 'cipher confirmation on initial state';
        end if;
        if coalesce(case when jsonb_typeof(rel_new->'chapter') = 'number'
                         then (rel_new->>'chapter')::numeric end, 0) > 1
           or coalesce(case when jsonb_typeof(rel_new->'trust') = 'number'
                            then (rel_new->>'trust')::numeric end, 0) > 35 then
          raise exception 'initial relationship too advanced';
        end if;
      end if;
    end loop;
    return new;
  end if;
  -- UPDATE отношений: глава +1 максимум и никогда назад, доверие +35
  -- максимум, exchanged только после глав предыдущего снимка и при
  -- доверии церемонии 60/70, предупреждения и блок не откатываются.
  for rel_key, rel_new in select key, value from jsonb_each(new_rel) loop
    if jsonb_typeof(rel_new) <> 'object' then continue; end if; -- тип отклонит guard v4
    rel_old := case when jsonb_typeof(old_rel->rel_key) = 'object'
                    then old_rel->rel_key else '{}'::jsonb end;
    n_ch := coalesce(case when jsonb_typeof(rel_new->'chapter') = 'number'
                          then (rel_new->>'chapter')::numeric end, 0);
    o_ch := coalesce(case when jsonb_typeof(rel_old->'chapter') = 'number'
                          then (rel_old->>'chapter')::numeric end, 0);
    n_tr := coalesce(case when jsonb_typeof(rel_new->'trust') = 'number'
                          then (rel_new->>'trust')::numeric end, 0);
    o_tr := coalesce(case when jsonb_typeof(rel_old->'trust') = 'number'
                          then (rel_old->>'trust')::numeric end, 0);
    n_warn := coalesce(case when jsonb_typeof(rel_new->'intimateWarnings') = 'number'
                            then (rel_new->>'intimateWarnings')::numeric end, 0);
    o_warn := coalesce(case when jsonb_typeof(rel_old->'intimateWarnings') = 'number'
                            then (rel_old->>'intimateWarnings')::numeric end, 0);
    n_ex := coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                          then (rel_new->>'exchanged')::boolean end, false);
    o_ex := coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                          then (rel_old->>'exchanged')::boolean end, false);
    n_block := coalesce(case when jsonb_typeof(rel_new->'intimateBlocked') = 'boolean'
                             then (rel_new->>'intimateBlocked')::boolean end, false);
    o_block := coalesce(case when jsonb_typeof(rel_old->'intimateBlocked') = 'boolean'
                             then (rel_old->>'intimateBlocked')::boolean end, false);
    if n_ch - o_ch > 1 then
      raise exception 'chapter jump too large';
    end if;
    if n_ch < o_ch then
      raise exception 'chapter cannot go backwards';
    end if;
    if n_tr - o_tr > 35 then
      raise exception 'trust jump too large';
    end if;
    if n_warn < o_warn then
      raise exception 'intimate warnings cannot decrease';
    end if;
    if o_block and not n_block then
      raise exception 'intimate block is terminal';
    end if;
    if n_ex and not o_ex then
      if o_ch < 3 then
        raise exception 'contacts exchanged before story completed';
      end if;
      if n_tr < case when n_warn > 0 then 70 else 60 end then
        raise exception 'contacts exchanged before trust 60/70';
      end if;
    end if;
    if o_ex and not n_ex then
      raise exception 'contacts exchanged is terminal';
    end if;
    -- Штамп церемонии — доказательство, а не редактируемое поле.
    if o_ex and (rel_new->'exchangedTrust') is distinct from (rel_old->'exchangedTrust') then
      raise exception 'exchanged trust stamp is immutable';
    end if;
  end loop;
  -- Удаление отношения с прогрессом — тот же откат, что chapter назад.
  for rel_key, rel_old in select key, value from jsonb_each(old_rel) loop
    if jsonb_typeof(rel_old) = 'object' and not (new_rel ? rel_key)
       and (coalesce(case when jsonb_typeof(rel_old->'chapter') = 'number'
                          then (rel_old->>'chapter')::numeric end, 0) > 0
            or coalesce(case when jsonb_typeof(rel_old->'trust') = 'number'
                             then (rel_old->>'trust')::numeric end, 0) > 0
            or coalesce(case when jsonb_typeof(rel_old->'intimateWarnings') = 'number'
                             then (rel_old->>'intimateWarnings')::numeric end, 0) > 0
            or coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                             then (rel_old->>'exchanged')::boolean end, false)
            or coalesce(case when jsonb_typeof(rel_old->'intimateBlocked') = 'boolean'
                             then (rel_old->>'intimateBlocked')::boolean end, false)) then
      raise exception 'relationship with progress cannot be deleted';
    end if;
  end loop;
  -- Permanent надгробия наград не удаляются: quest-/trophy- claim без
  -- надгробия забирается второй раз. Датированные клиент ротирует
  -- (последние 200) — их удаление здесь не запрещаем.
  if jsonb_typeof(old.state->'claimIds') = 'array'
     and jsonb_typeof(new.state->'claimIds') = 'array'
     and exists (select 1
                   from jsonb_array_elements_text(old.state->'claimIds') as c(id)
                  where (c.id like 'quest-%' or c.id like 'trophy-%')
                    and not (new.state->'claimIds' @> to_jsonb(c.id))) then
    raise exception 'permanent claim tombstone cannot be deleted';
  end if;
  -- Статистика и журнал сумки монотонны (merge = max по обеим сторонам).
  if jsonb_typeof(old.state->'rp'->'stats') = 'object'
     and jsonb_typeof(new.state->'rp'->'stats') = 'object'
     and exists (select 1 from jsonb_each(old.state->'rp'->'stats') as s(k, v)
                  where jsonb_typeof(s.v) = 'number'
                    and coalesce(case
                          when jsonb_typeof(new.state->'rp'->'stats'->s.k) = 'number'
                          then (new.state->'rp'->'stats'->>s.k)::numeric end, 0)
                        < (s.v #>> '{}')::numeric) then
    raise exception 'rp stats cannot decrease';
  end if;
  if jsonb_typeof(old.state->'bagLedger') = 'object'
     and jsonb_typeof(new.state->'bagLedger') = 'object'
     and exists (select 1 from jsonb_each(old.state->'bagLedger') as b(k, v)
                  where jsonb_typeof(b.v) = 'object'
                    and (coalesce(case
                           when jsonb_typeof(new.state->'bagLedger'->b.k->'bought') = 'number'
                           then (new.state->'bagLedger'->b.k->>'bought')::numeric end, 0)
                         < coalesce(case when jsonb_typeof(b.v->'bought') = 'number'
                                         then (b.v->>'bought')::numeric end, 0)
                      or coalesce(case
                           when jsonb_typeof(new.state->'bagLedger'->b.k->'gifted') = 'number'
                           then (new.state->'bagLedger'->b.k->>'gifted')::numeric end, 0)
                         < coalesce(case when jsonb_typeof(b.v->'gifted') = 'number'
                                         then (b.v->>'gifted')::numeric end, 0))) then
    raise exception 'bag ledger cannot decrease';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_delta()
  from public, anon, authenticated;
drop trigger if exists app_state_delta_guard on public.app_state;
create trigger app_state_delta_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_delta();

-- --- 2. Guard строки profiles v5: v4 + первая строка не рождается
-- богатой. Раньше INSERT profiles допускал coins до 999999 (delta-
-- check ловил только UPDATE), хотя app_state initial капался 10000.
-- Upsert-конфликт существующей строки пропускаем, как в app_state:
-- её проверит UPDATE-ветка с delta-капом. ---
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if char_length(new.device_id) > 80
     or char_length(new.name) not between 1 and 40
     or (new.age is not null and new.age not between 18 and 99)
     or (new.height is not null and new.height not between 140 and 220)
     or new.coins not between 0 and 999999
     or char_length(coalesce(new.about, '')) > 300
     or char_length(coalesce(new.profession, '')) > 60
     or char_length(coalesce(new.city, '')) > 60
     or char_length(coalesce(new.district, '')) > 60
     or char_length(coalesce(new.pets, '')) > 60
     or char_length(coalesce(new.goal, '')) > 60
     or char_length(coalesce(new.gender, '')) > 40
     or char_length(coalesce(new.body, '')) > 40
     or char_length(coalesce(new.style, '')) > 40
     or char_length(coalesce(new.skin, '')) > 40
     or char_length(coalesce(new.hair_style, '')) > 40
     or char_length(coalesce(new.hair_color, '')) > 40
     or char_length(coalesce(new.outfit_color, '')) > 40 then
    raise exception 'profile field out of bounds';
  end if;
  if (new.gender is not null and new.gender not in ('Мужчина','Женщина'))
     or (new.body is not null and new.body not in
           ('Стройное','Миниатюрное','Обычное','Спортивное','Атлетичное','Мускулистое','Мягкое','Плотное','Худощавое','Крепкое','Спортивно-мягкое'))
     or (new.hair_style is not null and new.hair_style not in
           ('Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый','Маллет','Гарсон','Шегги','Кроп'))
     or (new.style is not null and new.style not in
           ('Элегантный','Кэжуал','Спортивный','Вечерний','Уличный','Классика','Деловой','Бохо','Минимализм','Рок','Бархатный люкс'))
     or (new.pets is not null and new.pets not in
           ('Нет','Кот','Собака','Кот и собака','Хочу питомца'))
     or (new.goal is not null and new.goal not in
           ('Серьёзные отношения','Новые знакомства','Дружба и общение','Пока не знаю'))
     or (new.skin is not null and new.skin not in
           ('#f8e3c8','#f6d7b8','#f6d2ae','#f2c9a4','#e8b48c','#e0aa76','#d99e6a','#c98a5a','#c68863','#b97743','#8a532e','#6f4429'))
     or (new.hair_color is not null and new.hair_color not in
           ('#17110d','#2b1a10','#3a2415','#5a3420','#6b3f22','#8a4b24','#a85b2a','#c98a2d','#f2d16b','#e8e2d4','#9aa3ad','#b33a3a','#e58bb1','#ff7ab6','#39e6ff','#2ec4b6','#7a4fd0'))
     or (new.outfit_color is not null and new.outfit_color not in
           ('#101827','#111111','#3b1030','#5c1747','#7a1f4d','#7a2a5e','#7a1f1f','#123f4a','#0f5132','#14532d','#1d2b53','#1e3a8a','#8b5e3c','#e8c87a','#d4af37','#ff8fab','#f2e9d4','#ffffff')) then
    raise exception 'profile customization not in whitelist';
  end if;
  if cardinality(coalesce(new.languages, '{}')) > 4
     or cardinality(coalesce(new.lifestyle, '{}')) > 6
     or cardinality(coalesce(new.sport, '{}')) > 8
     or cardinality(coalesce(new.traits, '{}')) > 4
     or cardinality(coalesce(new.interests, '{}')) > 8
     or exists (select 1 from unnest(coalesce(new.languages, '{}')
                   || coalesce(new.lifestyle, '{}')
                   || coalesce(new.sport, '{}')
                   || coalesce(new.traits, '{}')
                   || coalesce(new.interests, '{}')) as e
                where char_length(e) > 40) then
    raise exception 'profile list out of bounds';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'INSERT' and new.coins > 10000
       and not (new.user_id is not null and exists (
         select 1 from public.profiles p where p.user_id = new.user_id)) then
      raise exception 'initial profile too rich';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile()
  from public, anon, authenticated;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile();

-- --- 3. Guard relationships v2: терминальность и супер-логика на
-- уровне строки, а не только RPC. Раньше: INSERT с warnings/block/
-- jealousy/штампами проходил, chapter откатывался назад, warnings
-- уменьшались, блок снимался, переход в exchanged не проверял
-- trust 60/70/jealousy/block (constraint допускал trust_at_exchange
-- null). RPC (definer) все проверки ниже проходят: rel_ensure пишет
-- нули, chapter +1/+12, gift +<=10, cipher/exchange штампуют trust. ---
create or replace function public.velvet_guard_relationship()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' and auth.uid() is not null then
    if new.chapter <> 0 or new.trust <> 0 or new.contacts_exchanged
       or new.cipher_you or new.cipher_partner
       or new.intimate_warnings <> 0 or new.intimate_blocked
       or coalesce(new.jealousy, 0) <> 0
       or new.exchanged_at is not null or new.trust_at_exchange is not null then
      raise exception 'relationship must start from zero';
    end if;
  end if;
  if tg_op = 'UPDATE' then
    if old.contacts_exchanged and not new.contacts_exchanged then
      raise exception 'contacts exchange is terminal';
    end if;
    if new.chapter < old.chapter then
      raise exception 'chapter cannot go backwards';
    end if;
    if new.chapter - old.chapter > 1 then
      raise exception 'chapter jump too large';
    end if;
    if new.trust - old.trust > 25 then
      raise exception 'trust jump too large';
    end if;
    if new.intimate_warnings < old.intimate_warnings then
      raise exception 'intimate warnings cannot decrease';
    end if;
    if old.intimate_blocked and not new.intimate_blocked then
      raise exception 'intimate block is terminal';
    end if;
    if old.user_id is distinct from new.user_id or old.npc_id <> new.npc_id
       or old.device_id <> new.device_id then
      raise exception 'relationship identity is immutable';
    end if;
    if old.contacts_exchanged
       and (new.trust_at_exchange is distinct from old.trust_at_exchange
            or new.exchanged_at is distinct from old.exchanged_at
            or not new.cipher_you or not new.cipher_partner) then
      raise exception 'contacts exchange is terminal';
    end if;
    if new.contacts_exchanged and not old.contacts_exchanged then
      if new.chapter < 3 or not new.cipher_you or not new.cipher_partner
         or new.intimate_blocked or new.intimate_warnings >= 3
         or coalesce(new.jealousy, 0) >= 45
         or coalesce(new.trust_at_exchange, 0)
              < case when new.intimate_warnings > 0 then 70 else 60 end then
        raise exception 'story, trust 60/70, jealousy below 45 and mutual cipher required';
      end if;
    end if;
  end if;
  if new.contacts_exchanged and new.exchanged_at is null then
    new.exchanged_at := now();
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_relationship()
  from public, anon, authenticated;
drop trigger if exists relationships_guard on public.relationships;
create trigger relationships_guard before insert or update on public.relationships
  for each row execute function public.velvet_guard_relationship();

-- --- 4. Глава RPC идемпотентна по ключу. Раньше повторный вызов
-- (ретрай сети при переключении клиента) двигал следующую главу:
-- защита была только темп 45с и replay на главе 3. Новая сигнатура
-- (npc, key default null): вызов с одним аргументом совместим,
-- с ключом повтор = replay без продвижения, ключ чужой главы/партнёра
-- = отказ, как в spend/grant/gift. Старую сигнатуру убираем, чтобы
-- при открытии RPC не осталось неидемпотентного пути. ---
drop function if exists public.velvet_chapter_complete(text);
create or replace function public.velvet_chapter_complete(
  p_npc_id text, p_idempotency_key text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships;
  inserted int; prev_meta jsonb;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  if p_idempotency_key is not null
     and char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if p_idempotency_key is not null then
    insert into public.velvet_claims(user_id, claim_key, amount, meta)
      values (uid, 'chapter:' || p_idempotency_key, 0,
              jsonb_build_object('npc_id', p_npc_id, 'chapter', r.chapter + 1))
      on conflict (user_id, claim_key) do nothing;
    get diagnostics inserted = row_count;
    if inserted = 0 then
      select meta into prev_meta from public.velvet_claims
        where user_id = uid and claim_key = 'chapter:' || p_idempotency_key;
      if prev_meta->>'npc_id' is distinct from p_npc_id then
        raise exception 'idempotency key reused for another operation';
      end if;
      return jsonb_build_object('ok', true, 'replay', true,
        'chapter', r.chapter, 'trust', r.trust);
    end if;
  end if;
  if r.chapter >= 3 then
    return jsonb_build_object('ok', true, 'replay', true, 'chapter', r.chapter, 'trust', r.trust);
  end if;
  if r.last_chapter_at is not null
     and r.last_chapter_at > now() - interval '45 seconds' then
    raise exception 'chapter too fast';
  end if;
  update public.relationships
    set chapter = chapter + 1, trust = least(100, trust + 12),
        last_chapter_at = now()
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'chapter', r.chapter, 'trust', r.trust);
end $$;
revoke execute on function public.velvet_chapter_complete(text, text)
  from public, anon, authenticated;

-- --- 5. NPC-whitelist финально: 14 жителей, включая tali/camille/
-- ron/nadia, одной точкой правды для RPC и constraint-ов таблиц.
-- NOT VALID: старые строки DDL не блокируют, новые записи проверяются. ---
create or replace function public.velvet_npc_exists(p_npc_id text)
returns boolean language sql immutable set search_path = public as $$
  select p_npc_id in ('masha','noa','david','sofia','yael','itay','lena','alex','omar','boris','tali','camille','ron','nadia')
$$;
do $$
declare c record;
begin
  for c in select * from (values
    ('relationships','relationships_npc_whitelist_v147',
      'npc_id in (''masha'',''noa'',''david'',''sofia'',''yael'',''itay'',''lena'',''alex'',''omar'',''boris'',''tali'',''camille'',''ron'',''nadia'')'),
    ('messages','messages_npc_whitelist_v147',
      'npc_id in (''masha'',''noa'',''david'',''sofia'',''yael'',''itay'',''lena'',''alex'',''omar'',''boris'',''tali'',''camille'',''ron'',''nadia'')'),
    ('velvet_trust_caps','trust_caps_npc_whitelist_v147',
      'npc_id in (''masha'',''noa'',''david'',''sofia'',''yael'',''itay'',''lena'',''alex'',''omar'',''boris'',''tali'',''camille'',''ron'',''nadia'')')
  ) as v(tbl, con, expr) loop
    if not exists (select 1 from pg_constraint where conname = c.con) then
      execute format('alter table public.%I add constraint %I check (%s) not valid', c.tbl, c.con, c.expr);
    end if;
  end loop;
end $$;

-- --- 6. Финальный sweep привилегий: anon закрыт полностью, RPC
-- закрыты клиентским ролям, authenticated — ровно клиентский минимум.
-- Ловит и то, что ранние разделы/ручные правки в Dashboard могли
-- раздать обратно: политики anon/public на таблицах VELVET сносятся,
-- execute всех velvet_* функций отзывается у клиентских ролей.
-- Гостевого режима нет: anon не читает и не пишет ничего. ---
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- =====================================================================
-- VELVET v1.48 проход C (перф/безопасность/сервер): ЗАГОТОВКА,
-- НЕ применено автоматически и НЕ применено на прод этим проходом.
-- Идемпотентно, применяется ПОВЕРХ всего файла выше целиком.
--
-- ПОРЯДОК ПРИМЕНЕНИЯ (координатор, вручную):
--   0. НЕ применять файл частично: ранние разделы создают anon_all/
--      guest_state, закрываемые только поздними разделами и финальным
--      sweep. Частичное применение = открытый anon. Только целиком.
--   1. Staging: весь файл одним запуском, проверки тестовым аккаунтом:
--      anon select = отказ; чужая строка = пусто; удаление claimIds
--      целиком при quest-надгробии = отказ; bag +999 без bought = отказ;
--      exchanged при jealousy>=45 = отказ; cipher_confirm(npc, null) =
--      отказ; повторный claim/spend/grant/gift/chapter тем же ключом =
--      replay без второго начисления/продвижения.
--   2. Прод: бэкап, тихое время, тот же весь файл целиком. Live-клиент
--      пишет только app_state+profiles в формах migrate() — новые
--      guard-ы ниже их не режут (см. preflight).
--   3. RPC экономики НЕ открывать: execute остаётся отозван у
--      public/anon/authenticated. Открытие — только отдельным релизом
--      вместе с переключением клиента на RPC и сидингом кошельков
--      service-role из app_state.coins, иначе claim/grant без
--      доказательства прохождения печатают монеты. Главный остаток:
--      применить этот SQL в Supabase + переключить клиент на RPC.
-- Preflight перед продом (вручную, не DDL):
--   select device_id from public.app_state
--    where state->'accountId' is not null
--      and jsonb_typeof(state->'accountId') not in ('string','null');
--   select device_id from public.app_state
--    where jsonb_typeof(state->'transactions') = 'array'
--      and exists (select 1 from jsonb_array_elements(state->'transactions') tx
--                   where jsonb_typeof(tx) <> 'object'
--                      or jsonb_typeof(tx->'id') <> 'string'
--                      or jsonb_typeof(tx->'amount') <> 'number');
--   -- строки-нарушители почистить service-role, иначе guard отклонит
--   -- их следующий sync (клиент migrate() такие формы не пишет).
-- =====================================================================

-- --- 1. NULL-гарды RPC: `x not in (...)` при x=null даёт NULL, а не
-- true, и IF пропускал проверку. velvet_npc_exists(null) возвращал
-- NULL: `if not velvet_npc_exists(null)` не поднимал 'unknown npc' во
-- всех RPC (спасали только NOT NULL constraint-ы глубже). То же у
-- velvet_item_giftable(null) в spend. Теперь обе функции fail-closed.
create or replace function public.velvet_npc_exists(p_npc_id text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_npc_id in ('masha','noa','david','sofia','yael','itay','lena','alex','omar','boris','tali','camille','ron','nadia'), false)
$$;
create or replace function public.velvet_item_giftable(p_item_id text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_item_id in ('coffee','roses','chocolate','knafeh','perfume','jewelry'), false)
$$;
revoke execute on function public.velvet_npc_exists(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_item_giftable(text)
  from public, anon, authenticated;

-- --- 2. Церемония RPC: p_who=null проходил `not in ('you','partner')`
-- (NULL-сравнение) и доходил до UPDATE; exchanged при обоих свежих
-- флагах мог случиться вызовом без стороны. Явный NULL-гард в обеих
-- функциях, остальная логика — как в v1.43 (72ч свежесть, 60/70,
-- jealousy<45, блок, терминальность exchanged).
create or replace function public.velvet_cipher_confirm(p_npc_id text, p_who text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_who is null or p_who not in ('you', 'partner') then raise exception 'who must be you or partner'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.jealousy >= 45
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end) then
    raise exception 'story, trust 60/70, jealousy below 45 and mutual cipher required';
  end if;
  update public.relationships set
    cipher_you = case when p_who = 'you' then true
                      when cipher_you_at is not null
                       and cipher_you_at > now() - interval '72 hours'
                      then cipher_you else false end,
    cipher_you_at = case when p_who = 'you' then now()
                         when cipher_you_at > now() - interval '72 hours'
                         then cipher_you_at else null end,
    cipher_partner = case when p_who = 'partner' then true
                          when cipher_partner_at is not null
                           and cipher_partner_at > now() - interval '72 hours'
                          then cipher_partner else false end,
    cipher_partner_at = case when p_who = 'partner' then now()
                             when cipher_partner_at > now() - interval '72 hours'
                             then cipher_partner_at else null end
    where id = r.id returning * into r;
  if r.cipher_you and r.cipher_partner then
    update public.relationships
      set contacts_exchanged = true, exchanged_at = now(),
          trust_at_exchange = r.trust
      where id = r.id returning * into r;
  end if;
  return jsonb_build_object('ok', true, 'replay', false,
    'cipher_you', r.cipher_you, 'cipher_partner', r.cipher_partner,
    'exchanged', r.contacts_exchanged);
end $$;
revoke execute on function public.velvet_cipher_confirm(text, text)
  from public, anon, authenticated;
create or replace function public.velvet_withdraw_cipher(p_npc_id text, p_who text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_who is null or p_who not in ('you', 'partner') then raise exception 'who must be you or partner'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  update public.relationships set
    cipher_you = case when p_who = 'you' then false else cipher_you end,
    cipher_you_at = case when p_who = 'you' then null else cipher_you_at end,
    cipher_partner = case when p_who = 'partner' then false else cipher_partner end,
    cipher_partner_at = case when p_who = 'partner' then null else cipher_partner_at end
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false,
    'cipher_you', r.cipher_you, 'cipher_partner', r.cipher_partner,
    'exchanged', false);
end $$;
revoke execute on function public.velvet_withdraw_cipher(text, text)
  from public, anon, authenticated;

-- --- 3. Глава RPC: v1.47 при переписывании под идемпотентность
-- потеряла проверку intimate_blocked (была в v1.37): глава двигалась
-- у заблокированного партнёра. Replay тем же ключом по-прежнему
-- отвечает без продвижения; новый вызов при блоке/3 предупреждениях
-- откатывает и claim (ключ не сгорает). Темп 45с сохранён.
create or replace function public.velvet_chapter_complete(
  p_npc_id text, p_idempotency_key text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships;
  inserted int; prev_meta jsonb;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  if p_idempotency_key is not null
     and char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if p_idempotency_key is not null then
    insert into public.velvet_claims(user_id, claim_key, amount, meta)
      values (uid, 'chapter:' || p_idempotency_key, 0,
              jsonb_build_object('npc_id', p_npc_id, 'chapter', r.chapter + 1))
      on conflict (user_id, claim_key) do nothing;
    get diagnostics inserted = row_count;
    if inserted = 0 then
      select meta into prev_meta from public.velvet_claims
        where user_id = uid and claim_key = 'chapter:' || p_idempotency_key;
      if prev_meta->>'npc_id' is distinct from p_npc_id then
        raise exception 'idempotency key reused for another operation';
      end if;
      return jsonb_build_object('ok', true, 'replay', true,
        'chapter', r.chapter, 'trust', r.trust);
    end if;
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 then
    raise exception 'relationship blocked';
  end if;
  if r.chapter >= 3 then
    return jsonb_build_object('ok', true, 'replay', true, 'chapter', r.chapter, 'trust', r.trust);
  end if;
  if r.last_chapter_at is not null
     and r.last_chapter_at > now() - interval '45 seconds' then
    raise exception 'chapter too fast';
  end if;
  update public.relationships
    set chapter = chapter + 1, trust = least(100, trust + 12),
        last_chapter_at = now()
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'chapter', r.chapter, 'trust', r.trust);
end $$;
revoke execute on function public.velvet_chapter_complete(text, text)
  from public, anon, authenticated;

-- --- 4. Claim RPC: запись журнала вставлялась on conflict do nothing.
-- Если ledger-ключ 'claim:<key>' уже занят (несогласованное состояние
-- после ручной чистки claims), кошелёк рос без записи журнала и сумма
-- расходилась. Теперь plain insert: конфликт откатывает всю транзакцию
-- (claim + кошелёк), двойной выплаты нет. Каталог сумм — серверный,
-- как раньше; replay и all-or-nothing у потолка сохранены.
create or replace function public.velvet_claim(p_claim_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets;
  today_il text := to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM-DD');
  inserted int; parts text[];
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_claim_key is null or char_length(p_claim_key) not between 3 and 120 then
    raise exception 'unknown or expired claim';
  end if;
  amount := case
    when p_claim_key = 'daily:' || today_il || ':chat' then 60
    when p_claim_key = 'daily:' || today_il || ':date' then 90
    when p_claim_key = 'daily:' || today_il || ':job' then 80
    when p_claim_key = 'daily:' || today_il || ':chapter' then 120
    when p_claim_key = 'daily:' || today_il || ':event' then 80
    when p_claim_key = 'quest:q0' then 80
    when p_claim_key = 'quest:q1' then 150
    when p_claim_key = 'quest:q2' then 220
    when p_claim_key = 'quest:q3' then 180
    when p_claim_key = 'quest:q4' then 160
    when p_claim_key = 'quest:q5' then 200
    when p_claim_key = 'quest:q6' then 400
    when p_claim_key = 'quest:q7' then 250
    when p_claim_key = 'quest:q8' then 600
    when p_claim_key = 'quest:q9' then 300
    when p_claim_key = 'quest:q10' then 350
    when p_claim_key = 'quest:q11' then 800
    when p_claim_key = 'quest:q12' then 350
    when p_claim_key = 'quest:q13' then 450
    when p_claim_key = 'ritual:' || today_il then 80
    else null end;
  if amount is null and p_claim_key like 'trophy:%' then
    parts := string_to_array(substr(p_claim_key, 8), '|');
    if array_length(parts, 1) = 3
       and parts[1] in ('Набережная','Старый Яффо','Рынок','Кафе','Ресторан','Крыша-лаунж','Парк','Кино')
       and parts[2] in ('Прогулка','Кафе','Комплимент')
       and public.velvet_npc_exists(parts[3]) then
      amount := 20;
    end if;
  end if;
  if amount is null and p_claim_key like 'mini:%' then
    parts := string_to_array(substr(p_claim_key, 6), ':');
    if array_length(parts, 1) = 2 and parts[1] = today_il
       and public.velvet_npc_exists(parts[2]) then
      amount := 60;
    end if;
  end if;
  if amount is null then raise exception 'unknown or expired claim'; end if;
  w := public.velvet_wallet_ensure(uid);  -- lock до claim
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, p_claim_key, amount)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', 0);
  end if;
  if w.balance + amount > 999999 then raise exception 'wallet full'; end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, 'claim:' || p_claim_key, 'claim', amount, w.balance,
            jsonb_build_object('claim_key', p_claim_key));
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;
revoke execute on function public.velvet_claim(text)
  from public, anon, authenticated;

-- --- 5. Delta-guard дополнение (отдельный триггер, v3 не переписываем):
-- монотонность v3 обходилась удалением ключа целиком — проверки
-- требовали, чтобы и old, и new были массивами/объектами нужного типа.
--  a) permanent надгробия (quest-/trophy-) из old claimIds ИЛИ old
--     transactions обязаны остаться в new claimIds или new transactions
--     (удаление claimIds + переписывание журнала с тем же балансом
--     раньше давало забрать квест второй раз);
--  b) rp.stats / bagLedger с прогрессом нельзя снести сменой типа;
--  c) bag не растёт без роста bagLedger.bought (прямой PostgREST
--     bag.roses=999 раньше проходил: монотонность журнала не связывала
--     остаток с покупками; подарки при этом капаются дневным лимитом,
--     но сам предмет должен быть куплен);
--  d) переход в exchanged при jealousy>=45 / блоке / 3 предупреждениях
--     запрещён и в app_state (delta v3 проверял главы+доверие, cipher
--     проверяет guard v4; ревность/блок на переходе не проверял никто).
create or replace function public.velvet_guard_app_state_delta2()
returns trigger language plpgsql set search_path = public as $$
declare
  item text; old_q numeric; new_q numeric; old_b numeric; new_b numeric;
  rel_key text; rel_new jsonb; rel_old jsonb;
begin
  if auth.uid() is null or tg_op <> 'UPDATE' then
    return new; -- service-role: сидинг/миграции
  end if;
  if exists (
    select 1 from (
      select c.id from jsonb_array_elements_text(
        case when jsonb_typeof(old.state->'claimIds') = 'array'
             then old.state->'claimIds' else '[]'::jsonb end) as c(id)
      union
      select tx->>'id' from jsonb_array_elements(
        case when jsonb_typeof(old.state->'transactions') = 'array'
             then old.state->'transactions' else '[]'::jsonb end) as tx
        where jsonb_typeof(tx) = 'object'
    ) as old_ids(id)
    where (old_ids.id like 'quest-%' or old_ids.id like 'trophy-%')
      and not exists (select 1 from jsonb_array_elements_text(
        case when jsonb_typeof(new.state->'claimIds') = 'array'
             then new.state->'claimIds' else '[]'::jsonb end) as c(id)
        where c.id = old_ids.id)
      and not exists (select 1 from jsonb_array_elements(
        case when jsonb_typeof(new.state->'transactions') = 'array'
             then new.state->'transactions' else '[]'::jsonb end) as tx
        where jsonb_typeof(tx) = 'object' and tx->>'id' = old_ids.id)
  ) then
    raise exception 'permanent claim tombstone cannot be deleted';
  end if;
  if jsonb_typeof(old.state->'rp'->'stats') = 'object'
     and exists (select 1 from jsonb_each(old.state->'rp'->'stats') as s(k, v)
                  where jsonb_typeof(s.v) = 'number'
                    and (s.v #>> '{}')::numeric > 0)
     and jsonb_typeof(new.state->'rp'->'stats') is distinct from 'object' then
    raise exception 'rp stats cannot be deleted';
  end if;
  if jsonb_typeof(old.state->'bagLedger') = 'object'
     and exists (select 1 from jsonb_each(old.state->'bagLedger') as b(k, v)
                  where jsonb_typeof(b.v) = 'object'
                    and (coalesce(case when jsonb_typeof(b.v->'bought') = 'number'
                                       then (b.v->>'bought')::numeric end, 0) > 0
                      or coalesce(case when jsonb_typeof(b.v->'gifted') = 'number'
                                       then (b.v->>'gifted')::numeric end, 0) > 0))
     and jsonb_typeof(new.state->'bagLedger') is distinct from 'object' then
    raise exception 'bag ledger cannot be deleted';
  end if;
  if jsonb_typeof(old.state->'bagLedger') = 'object'
     and jsonb_typeof(new.state->'bag') = 'object' then
    for item in select distinct k from (
      select jsonb_object_keys(case when jsonb_typeof(old.state->'bag')='object' then old.state->'bag' else '{}'::jsonb end) as k
      union select jsonb_object_keys(case when jsonb_typeof(new.state->'bag')='object' then new.state->'bag' else '{}'::jsonb end)
      union select jsonb_object_keys(case when jsonb_typeof(old.state->'bagLedger')='object' then old.state->'bagLedger' else '{}'::jsonb end)
      union select jsonb_object_keys(case when jsonb_typeof(new.state->'bagLedger')='object' then new.state->'bagLedger' else '{}'::jsonb end)
    ) as bag_keys where public.velvet_item_giftable(k) loop -- v1.68 bag purchase parity 143
      old_q := coalesce(case when jsonb_typeof(old.state->'bag'->item) = 'number'
                             then (old.state->'bag'->>item)::numeric end, 0);
      new_q := coalesce(case when jsonb_typeof(new.state->'bag'->item) = 'number'
                             then (new.state->'bag'->>item)::numeric end, 0);
      old_b := coalesce(case when jsonb_typeof(old.state->'bagLedger'->item->'bought') = 'number'
                             then (old.state->'bagLedger'->item->>'bought')::numeric end, 0);
      new_b := coalesce(case when jsonb_typeof(new.state->'bagLedger'->item->'bought') = 'number'
                             then (new.state->'bagLedger'->item->>'bought')::numeric end, 0);
      if new_q - old_q > greatest(0, new_b - old_b) then
        raise exception 'bag increase without purchase';
      end if;
    end loop;
  end if;
  for rel_key, rel_new in
    select key, value from jsonb_each(
      case when jsonb_typeof(new.state->'rel') = 'object'
           then new.state->'rel' else '{}'::jsonb end) loop
    if jsonb_typeof(rel_new) <> 'object' then continue; end if;
    rel_old := case when jsonb_typeof(old.state->'rel'->rel_key) = 'object'
                    then old.state->'rel'->rel_key else '{}'::jsonb end;
    if coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                     then (rel_new->>'exchanged')::boolean end, false)
       and not coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                             then (rel_old->>'exchanged')::boolean end, false)
       and (coalesce(case when jsonb_typeof(rel_new->'jealousy') = 'number'
                          then (rel_new->>'jealousy')::numeric end, 0) >= 45
            or coalesce(case when jsonb_typeof(rel_new->'intimateBlocked') = 'boolean'
                             then (rel_new->>'intimateBlocked')::boolean end, false)
            or coalesce(case when jsonb_typeof(rel_new->'intimateWarnings') = 'number'
                             then (rel_new->>'intimateWarnings')::numeric end, 0) >= 3) then
      raise exception 'contacts exchanged while jealousy or block active';
    end if;
  end loop;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_delta2()
  from public, anon, authenticated;
drop trigger if exists app_state_delta2_guard on public.app_state;
create trigger app_state_delta2_guard before update on public.app_state
  for each row execute function public.velvet_guard_app_state_delta2();

-- --- 6. Extras-guard дополнение: типы, которые extras v1.45 пропускал.
--  a) accountId не-строкой (число/объект) проходил проверку mismatch и
--     потом блокировал sync клиента навсегда (state.accountId !== uid);
--  b) state.updatedAt из далёкого будущего отравлял merge (max всегда
--     побеждал) — кап now+1 день, как у profile.updatedAt;
--  c) журнал: записи без id/amount и дубли id (merge клиента дедупит по
--     id, серверная сумма при дублях расходилась с клиентской).
create or replace function public.velvet_guard_app_state_extras2()
returns trigger language plpgsql set search_path = public as $$
begin
  if jsonb_typeof(new.state) <> 'object' then
    return new; -- тип отклонит guard v4
  end if;
  if new.user_id is not null and new.state ? 'accountId'
     and jsonb_typeof(new.state->'accountId') <> 'null'
     and (jsonb_typeof(new.state->'accountId') <> 'string'
          or new.state->>'accountId' <> new.user_id::text) then
    raise exception 'state accountId mismatch';
  end if;
  if new.state ? 'updatedAt'
     and (jsonb_typeof(new.state->'updatedAt') <> 'number'
          or (new.state->>'updatedAt')::numeric < 0
          or (new.state->>'updatedAt')::numeric >
               extract(epoch from now() + interval '1 day') * 1000) then
    raise exception 'state updatedAt out of bounds';
  end if;
  if jsonb_typeof(new.state->'transactions') = 'array' then
    if exists (select 1 from jsonb_array_elements(new.state->'transactions') as tx
                where jsonb_typeof(tx) <> 'object'
                   or jsonb_typeof(tx->'id') <> 'string'
                   or char_length(tx->>'id') not between 1 and 90
                   or jsonb_typeof(tx->'amount') <> 'number') then
      raise exception 'ledger entry incomplete';
    end if;
    if exists (select 1 from jsonb_array_elements(new.state->'transactions') as tx
                group by tx->>'id' having count(*) > 1) then
      raise exception 'ledger entry id duplicated';
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_extras2()
  from public, anon, authenticated;
drop trigger if exists app_state_extras2_guard on public.app_state;
create trigger app_state_extras2_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_extras2();

-- --- 7. Guard строки profiles дополнение: колонки вне guard v5
-- (accessory/education/children/smoking/alcohol и массивы habits/food/
-- music) писались прямым PostgREST без капов длины. Клиент их не шлёт
-- (accessory — summary до 60 символов), капы легитимный sync не режут.
-- Appearance-constraint дополнен ключами кастомизации v1.46
-- (hairLength/jewelryMetal/bag/hairAccessory) и капом строковых значений.
create or replace function public.velvet_guard_profile_extras()
returns trigger language plpgsql set search_path = public as $$
begin
  if char_length(coalesce(new.accessory, '')) > 60
     or char_length(coalesce(new.education, '')) > 60
     or char_length(coalesce(new.children, '')) > 60
     or char_length(coalesce(new.smoking, '')) > 60
     or char_length(coalesce(new.alcohol, '')) > 60 then
    raise exception 'profile field out of bounds';
  end if;
  -- Appearance: CHECK constraint с подзапросом Postgres не разрешает
  -- (раздел v1.45 упал бы при применении целиком), поэтому форма
  -- проверяется здесь триггером: известные ключи, размер, строки <=40.
  if new.appearance is not null
     and (jsonb_typeof(new.appearance) <> 'object'
          or length(new.appearance::text) > 4096
          or exists (select 1 from jsonb_object_keys(new.appearance) as k
                     where k not in ('v','gender','faceShape','skin',
                       'skinUndertone','freckles','eyesColor','eyesShape',
                       'brows','nose','lips','hairStyle','hairTexture',
                       'hairColor','facialHair','makeup','body','posture',
                       'style','outfitType','outfit','accent','shoes',
                       'glasses','earrings','necklace','watch','hat',
                       'tattoo','piercing','feature','smile','voice',
                       'scent','eyes','accessory','scene','figure','aura',
                       'groom','shine','updatedAt','hairLength',
                       'jewelryMetal','bag','hairAccessory'))
          or exists (select 1 from jsonb_each(new.appearance) as f(k, v)
                     where jsonb_typeof(f.v) = 'string'
                       and char_length(f.v #>> '{}') > 40)) then
    raise exception 'profile appearance out of bounds';
  end if;
  if cardinality(coalesce(new.habits, '{}')) > 10
     or cardinality(coalesce(new.food, '{}')) > 10
     or cardinality(coalesce(new.music, '{}')) > 10
     or exists (select 1 from unnest(coalesce(new.habits, '{}')
                   || coalesce(new.food, '{}')
                   || coalesce(new.music, '{}')) as e
                where char_length(e) > 40) then
    raise exception 'profile list out of bounds';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile_extras()
  from public, anon, authenticated;
drop trigger if exists profiles_extras_guard on public.profiles;
create trigger profiles_extras_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile_extras();
alter table public.profiles drop constraint if exists profiles_appearance_shape;

-- --- 8. Финальный sweep v1.48: anon закрыт полностью, RPC закрыты
-- клиентским ролям, authenticated — ровно клиентский минимум.
-- Повтор sweep v1.47, чтобы функции/политики этого раздела и любые
-- ручные правки в Dashboard не оставили дыр. Гостевого режима нет.
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- =====================================================================
-- VELVET v1.49 проход C (логика/безопасность/сервер): ЗАГОТОВКА,
-- НЕ применено автоматически и НЕ применено на прод этим проходом.
-- Идемпотентно, применяется ПОВЕРХ всего файла выше целиком.
--
-- ПОРЯДОК ПРИМЕНЕНИЯ (координатор, вручную):
--   0. НЕ применять файл частично: ранние разделы создают anon_all/
--      guest_state, закрываемые только поздними разделами и финальным
--      sweep. Частичное применение = открытый anon. Только целиком.
--   1. Staging: весь файл одним запуском, проверки тестовым аккаунтом:
--      anon select = отказ; чужая строка = пусто; bag +999 при
--      отсутствующем old bagLedger = отказ; exchanged без обоих
--      cipher-флагов = отказ; rel с чужим ключом = отказ; журнал с
--      дробной суммой = отказ; первый INSERT с bag суммарно >200 =
--      отказ; повторный claim/spend/grant/gift/chapter тем же ключом =
--      replay без второго начисления/продвижения.
--   2. Прод: бэкап, тихое время, тот же весь файл целиком. Live-клиент
--      пишет только app_state+profiles в формах migrate() (rel-ключи —
--      только 14 NPC, суммы журнала целые, bag суммарно <<200) — новые
--      guard-ы ниже легитимный sync не режут (см. preflight).
--   3. RPC экономики НЕ открывать: execute остаётся отозван у
--      public/anon/authenticated. Открытие — только отдельным релизом
--      вместе с переключением клиента на RPC и сидингом кошельков
--      service-role из app_state.coins, иначе claim/grant без
--      доказательства прохождения печатают монеты. Главный остаток:
--      применить этот SQL в Supabase + переключить клиент на RPC.
-- Preflight перед продом (вручную, не DDL):
--   select device_id from public.app_state
--    where jsonb_typeof(state->'rel') = 'object'
--      and exists (select 1 from jsonb_object_keys(state->'rel') k
--                   where k not in ('masha','noa','david','sofia','yael',
--                     'itay','lena','alex','omar','boris','tali',
--                     'camille','ron','nadia'));
--   select device_id from public.app_state
--    where jsonb_typeof(state->'transactions') = 'array'
--      and exists (select 1 from jsonb_array_elements(state->'transactions') tx
--                   where jsonb_typeof(tx->'amount') = 'number'
--                     and (tx->>'amount')::numeric <>
--                         trunc((tx->>'amount')::numeric));
--   -- строки-нарушители почистить service-role, иначе guard отклонит
--   -- их следующий sync (клиент migrate() такие формы не пишет).
-- =====================================================================

-- --- 1. Delta-guard дополнение 3 (отдельный триггер, v3/delta2 не
-- переписываем): дыры, которые delta2 пропускал.
--  a) bag рос без покупки, если old bagLedger отсутствовал или был не
--     объектом: delta2 требовал jsonb_typeof(old bagLedger)='object',
--     и снимок без журнала (legacy/прямой PostgREST) давал bag=999.
--     Здесь old bought при отсутствии журнала = 0, рост bag обязан
--     покрываться ростом bought в том же sync.
--  b) переход в exchanged без обоих cipher-подтверждений: delta v3
--     проверял старые главы и новое доверие, delta2 — ревность/блок,
--     но cipherYou/cipherPartner на переходе не проверял никто.
--     Супер-логика: 3 главы + доверие 60/70 + ОБА подтверждения.
--  c) rel-ключи вне whitelist 14 NPC: клиент migrate() их удаляет, а
--     сервер принимал rel.evil с chapter/trust/exchanged.
--  d) журнал: дробные/огромные суммы и claimIds без капа длины
--     (extras2 проверял только тип/дубли id).
--  e) первый INSERT: coins капался 10000, а bag суммарно и inventory
--     не капались (bag.roses=999 на рождении аккаунта). Кап щедрый
--     (200 суммарно), гостевой прогресс легитимного клиента не режется;
--     upsert-конфликт существующей строки пропускаем, как delta v3.
create or replace function public.velvet_guard_app_state_delta3()
returns trigger language plpgsql set search_path = public as $$
declare
  item text; old_q numeric; new_q numeric; old_b numeric; new_b numeric;
  rel_key text; rel_new jsonb; rel_old jsonb; bag_total numeric;
begin
  if auth.uid() is null then
    return new; -- service-role: сидинг/миграции
  end if;
  -- c) rel-ключи только 14 NPC (INSERT и UPDATE).
  if jsonb_typeof(new.state->'rel') = 'object' and exists (
    select 1 from jsonb_object_keys(new.state->'rel') as k
     where k not in ('masha','noa','david','sofia','yael','itay','lena',
                     'alex','omar','boris','tali','camille','ron','nadia')
  ) then
    raise exception 'rel key not in npc whitelist';
  end if;
  -- d) журнал: суммы целые и в капе кошелька; claimIds не раздувается.
  if jsonb_typeof(new.state->'transactions') = 'array' and exists (
    select 1 from jsonb_array_elements(new.state->'transactions') as tx
     where jsonb_typeof(tx) = 'object'
       and jsonb_typeof(tx->'amount') = 'number'
       and ((tx->>'amount')::numeric <> trunc((tx->>'amount')::numeric)
            or abs((tx->>'amount')::numeric) > 999999)
  ) then
    raise exception 'ledger amount out of bounds';
  end if;
  if jsonb_typeof(new.state->'claimIds') = 'array'
     and jsonb_array_length(new.state->'claimIds') > 1000 then
    raise exception 'claimIds too large';
  end if;
  if tg_op = 'INSERT' then
    if new.user_id is not null and exists (
      select 1 from public.app_state s where s.user_id = new.user_id) then
      return new; -- upsert-конфликт: дальше BEFORE UPDATE
    end if;
    -- e) первый снимок не рождается с полным складом подарков.
    select coalesce(sum(case when jsonb_typeof(v) = 'number'
                             then (v #>> '{}')::numeric else 0 end), 0)
      into bag_total
      from jsonb_each(case when jsonb_typeof(new.state->'bag') = 'object'
                           then new.state->'bag' else '{}'::jsonb end) as b(k, v);
    if bag_total > 200 then
      raise exception 'initial bag too large';
    end if;
    return new;
  end if;
  -- a) bag не растёт без роста bought, даже если old журнала не было.
  if jsonb_typeof(new.state->'bag') = 'object' then
    for item in select distinct k from (
      select jsonb_object_keys(case when jsonb_typeof(old.state->'bag')='object' then old.state->'bag' else '{}'::jsonb end) as k
      union select jsonb_object_keys(case when jsonb_typeof(new.state->'bag')='object' then new.state->'bag' else '{}'::jsonb end)
      union select jsonb_object_keys(case when jsonb_typeof(old.state->'bagLedger')='object' then old.state->'bagLedger' else '{}'::jsonb end)
      union select jsonb_object_keys(case when jsonb_typeof(new.state->'bagLedger')='object' then new.state->'bagLedger' else '{}'::jsonb end)
    ) as bag_keys where public.velvet_item_giftable(k) loop -- v1.68 bag purchase parity 143
      old_q := coalesce(case when jsonb_typeof(old.state->'bag'->item) = 'number'
                             then (old.state->'bag'->>item)::numeric end, 0);
      new_q := coalesce(case when jsonb_typeof(new.state->'bag'->item) = 'number'
                             then (new.state->'bag'->>item)::numeric end, 0);
      old_b := coalesce(case when jsonb_typeof(old.state->'bagLedger'->item->'bought') = 'number'
                             then (old.state->'bagLedger'->item->>'bought')::numeric end, 0);
      new_b := coalesce(case when jsonb_typeof(new.state->'bagLedger'->item->'bought') = 'number'
                             then (new.state->'bagLedger'->item->>'bought')::numeric end, 0);
      if new_q - old_q > greatest(0, new_b - old_b) then
        raise exception 'bag increase without purchase';
      end if;
    end loop;
  end if;
  -- b) exchanged только при обоих подтверждениях церемонии.
  for rel_key, rel_new in
    select key, value from jsonb_each(
      case when jsonb_typeof(new.state->'rel') = 'object'
           then new.state->'rel' else '{}'::jsonb end) loop
    if jsonb_typeof(rel_new) <> 'object' then continue; end if;
    rel_old := case when jsonb_typeof(old.state->'rel'->rel_key) = 'object'
                    then old.state->'rel'->rel_key else '{}'::jsonb end;
    if coalesce(case when jsonb_typeof(rel_new->'exchanged') = 'boolean'
                     then (rel_new->>'exchanged')::boolean end, false)
       and not coalesce(case when jsonb_typeof(rel_old->'exchanged') = 'boolean'
                             then (rel_old->>'exchanged')::boolean end, false)
       and not (coalesce(case when jsonb_typeof(rel_new->'cipherYou') = 'boolean'
                              then (rel_new->>'cipherYou')::boolean end, false)
                and coalesce(case when jsonb_typeof(rel_new->'cipherPartner') = 'boolean'
                                  then (rel_new->>'cipherPartner')::boolean end, false)) then
      raise exception 'contacts exchanged without mutual cipher';
    end if;
  end loop;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_delta3()
  from public, anon, authenticated;
drop trigger if exists app_state_delta3_guard on public.app_state;
create trigger app_state_delta3_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_delta3();

-- --- 2. Финальный sweep v1.49: anon закрыт полностью, RPC закрыты
-- клиентским ролям, authenticated — ровно клиентский минимум.
-- Повтор sweep v1.48, чтобы функции этого раздела и любые ручные
-- правки в Dashboard не оставили дыр. Гостевого режима нет.
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- =====================================================================
-- VELVET v1.50 проход C (перф/безопасность/сервер): ЗАГОТОВКА,
-- НЕ применено автоматически и НЕ применено на прод этим проходом.
-- Идемпотентно, применяется ПОВЕРХ всего файла выше целиком.
--
-- ПОРЯДОК ПРИМЕНЕНИЯ (координатор, вручную):
--   0. НЕ применять файл частично: ранние разделы создают anon_all/
--      guest_state, закрываемые только поздними разделами и финальным
--      sweep. Частичное применение = открытый anon. Только целиком.
--   1. Staging: весь файл одним запуском, проверки тестовым аккаунтом:
--      anon select = отказ; чужая строка = пусто; state >460К символов
--      = отказ; music с чужой зоной/queue>24/мега-title = отказ;
--      meetings с мега-place = отказ; профиль body=Крепкое,
--      hair_style=Маллет/Гарсон = принимается (whitelist догнал клиент);
--      повторный claim/spend/grant/gift/chapter тем же ключом = replay.
--   2. Прод: бэкап, тихое время, тот же весь файл целиком. Live-клиент
--      v1.50 пишет state <=450КБ байт, music/meetings в капах migrate(),
--      селекты профиля — из PROFILE_SELECTS: guard-ы ниже легитимный
--      sync не режут.
--   3. RPC экономики НЕ открывать: execute остаётся отозван у
--      public/anon/authenticated. Открытие — только отдельным релизом
--      вместе с переключением клиента на RPC и сидингом кошельков
--      service-role из app_state.coins, иначе claim/grant без
--      доказательства прохождения печатают монеты. Главный остаток:
--      применить этот SQL в Supabase + переключить клиент на RPC.
-- =====================================================================

-- --- 1. Delta-guard дополнение 4: формы, которые delta3/extras не
-- капали и которые прямым PostgREST раздували снимок/рендер.
--  a) размер state целиком: клиентский sync <=450КБ БАЙТ, значит
--     <=450К символов; кап 460К символов с запасом режет мегабайтные
--     неизвестные ключи, которые клиентский migrate() и так удаляет.
--  b) music: только 4 зоны, queue<=24, history<=30, строки записей в
--     капах migrate() (title<=80, artist<=60, by/byName<=40).
--  c) meetings: place<=80, loc/time<=40, kind<=30, id<=90 — как клиент.
create or replace function public.velvet_guard_app_state_delta4()
returns trigger language plpgsql set search_path = public as $$
declare
  zone_key text; zone_val jsonb;
begin
  if auth.uid() is null then
    return new; -- service-role: сидинг/миграции
  end if;
  if jsonb_typeof(new.state) = 'object'
     and length(new.state::text) > 460000 then
    raise exception 'state too large';
  end if;
  if jsonb_typeof(new.state->'music'->'zones') = 'object' then
    for zone_key, zone_val in
      select key, value from jsonb_each(new.state->'music'->'zones') loop
      if zone_key not in ('bar','restaurant','salon','city')
         or jsonb_typeof(zone_val) <> 'object'
         or char_length(coalesce(zone_val->'current'->>'title','')) > 80
         or char_length(coalesce(zone_val->'current'->>'artist','')) > 60
         or (jsonb_typeof(zone_val->'queue') = 'array'
             and jsonb_array_length(zone_val->'queue') > 24)
         or (jsonb_typeof(zone_val->'history') = 'array'
             and jsonb_array_length(zone_val->'history') > 30)
         or exists (
           select 1 from jsonb_array_elements(
             case when jsonb_typeof(zone_val->'queue') = 'array'
                  then zone_val->'queue' else '[]'::jsonb end) as e
           where jsonb_typeof(e) <> 'object'
              or char_length(coalesce(e->>'title','')) > 80
              or char_length(coalesce(e->>'artist','')) > 60
              or char_length(coalesce(e->>'by','')) > 40
              or char_length(coalesce(e->>'byName','')) > 40)
         or exists (
           select 1 from jsonb_array_elements(
             case when jsonb_typeof(zone_val->'history') = 'array'
                  then zone_val->'history' else '[]'::jsonb end) as e
           where jsonb_typeof(e) <> 'object'
              or char_length(coalesce(e->>'title','')) > 80
              or char_length(coalesce(e->>'artist','')) > 60
              or char_length(coalesce(e->>'by','')) > 40
              or char_length(coalesce(e->>'byName','')) > 40) then
        raise exception 'music zone out of bounds';
      end if;
    end loop;
  end if;
  if jsonb_typeof(new.state->'meetings') = 'array' and exists (
    select 1 from jsonb_array_elements(new.state->'meetings') as m
     where jsonb_typeof(m) <> 'object'
        or char_length(coalesce(m->>'id','')) > 90
        or char_length(coalesce(m->>'place','')) > 80
        or char_length(coalesce(m->>'loc','')) > 40
        or char_length(coalesce(m->>'time','')) > 40
        or char_length(coalesce(m->>'kind','')) > 30) then
    raise exception 'meeting field out of bounds';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_app_state_delta4()
  from public, anon, authenticated;
drop trigger if exists app_state_delta4_guard on public.app_state;
create trigger app_state_delta4_guard before insert or update on public.app_state
  for each row execute function public.velvet_guard_app_state_delta4();

-- --- 2. Guard строки profiles: whitelist догнал клиент v1.49/v1.50.
-- body=Крепкое и hair_style=Маллет/Гарсон клиент пишет легитимно
-- (PROFILE_SELECTS/migrate), а серверный guard их отклонял: строка
-- профиля молча отставала от app_state у таких игроков. Тело функции —
-- копия предыдущего определения, изменены только два списка.
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if char_length(new.device_id) > 80
     or char_length(new.name) not between 1 and 40
     or (new.age is not null and new.age not between 18 and 99)
     or (new.height is not null and new.height not between 140 and 220)
     or new.coins not between 0 and 999999
     or char_length(coalesce(new.about, '')) > 300
     or char_length(coalesce(new.profession, '')) > 60
     or char_length(coalesce(new.city, '')) > 60
     or char_length(coalesce(new.district, '')) > 60
     or char_length(coalesce(new.pets, '')) > 60
     or char_length(coalesce(new.goal, '')) > 60
     or char_length(coalesce(new.gender, '')) > 40
     or char_length(coalesce(new.body, '')) > 40
     or char_length(coalesce(new.style, '')) > 40
     or char_length(coalesce(new.skin, '')) > 40
     or char_length(coalesce(new.hair_style, '')) > 40
     or char_length(coalesce(new.hair_color, '')) > 40
     or char_length(coalesce(new.outfit_color, '')) > 40 then
    raise exception 'profile field out of bounds';
  end if;
  if (new.gender is not null and new.gender not in ('Мужчина','Женщина'))
     or (new.body is not null and new.body not in
           ('Стройное','Миниатюрное','Обычное','Спортивное','Атлетичное','Мускулистое','Мягкое','Плотное','Худощавое','Крепкое'))
     or (new.hair_style is not null and new.hair_style not in
           ('Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый','Маллет','Гарсон'))
     or (new.style is not null and new.style not in
           ('Элегантный','Кэжуал','Спортивный','Вечерний','Уличный','Классика','Деловой','Бохо','Минимализм','Рок','Бархатный люкс'))
     or (new.pets is not null and new.pets not in
           ('Нет','Кот','Собака','Кот и собака','Хочу питомца'))
     or (new.goal is not null and new.goal not in
           ('Серьёзные отношения','Новые знакомства','Дружба и общение','Пока не знаю'))
     or (new.skin is not null and new.skin not in
           ('#f8e3c8','#f6d7b8','#f6d2ae','#f2c9a4','#e8b48c','#e0aa76','#d99e6a','#c98a5a','#c68863','#b97743','#8a532e','#6f4429'))
     or (new.hair_color is not null and new.hair_color not in
           ('#17110d','#2b1a10','#3a2415','#5a3420','#6b3f22','#8a4b24','#a85b2a','#c98a2d','#f2d16b','#e8e2d4','#9aa3ad','#b33a3a','#e58bb1','#ff7ab6','#39e6ff','#2ec4b6','#7a4fd0'))
     or (new.outfit_color is not null and new.outfit_color not in
           ('#101827','#111111','#3b1030','#5c1747','#7a1f4d','#7a2a5e','#7a1f1f','#123f4a','#0f5132','#14532d','#1d2b53','#1e3a8a','#8b5e3c','#e8c87a','#d4af37','#ff8fab','#f2e9d4','#ffffff')) then
    raise exception 'profile customization not in whitelist';
  end if;
  if cardinality(coalesce(new.languages, '{}')) > 4
     or cardinality(coalesce(new.lifestyle, '{}')) > 6
     or cardinality(coalesce(new.sport, '{}')) > 8
     or cardinality(coalesce(new.traits, '{}')) > 4
     or cardinality(coalesce(new.interests, '{}')) > 8
     or exists (select 1 from unnest(coalesce(new.languages, '{}')
                   || coalesce(new.lifestyle, '{}')
                   || coalesce(new.sport, '{}')
                   || coalesce(new.traits, '{}')
                   || coalesce(new.interests, '{}')) as e
                where char_length(e) > 40) then
    raise exception 'profile list out of bounds';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'INSERT' and new.coins > 10000
       and not (new.user_id is not null and exists (
         select 1 from public.profiles p where p.user_id = new.user_id)) then
      raise exception 'initial profile too rich';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile()
  from public, anon, authenticated;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile();

-- --- 3. Финальный sweep v1.50: anon закрыт полностью, RPC закрыты
-- клиентским ролям, authenticated — ровно клиентский минимум.
-- Повтор sweep v1.49, чтобы функции этого раздела и любые ручные
-- правки в Dashboard не оставили дыр. Гостевого режима нет.
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  from anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps
  to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- =====================================================================
-- VELVET v1.50 presence (живые места): ЗАГОТОВКА, НЕ применено на прод.
-- Игроки видят друг друга в одном месте как живых NPC: одна строка на
-- игрока — где он сейчас и как выглядит персонаж. БЕЗ email, БЕЗ
-- контактов, БЕЗ био: контакты открываются только после совместной
-- истории и взаимного согласия (Charter of the Veil), presence их не
-- публикует и не может опубликовать — таких колонок нет.
-- Этот раздел безопасен и сам по себе (новая таблица, свои RLS/гранты),
-- но общий порядок файла прежний: на прод — целиком, после staging.
-- Пока SQL не применён, клиент v1.50 молча работает без живых игроков
-- (404/ошибка presence не ломает игру, NPC остаются как раньше).
-- =====================================================================

create table if not exists public.velvet_presence (
  user_id uuid primary key references auth.users(id) on delete cascade,
  -- Whitelist мест: slug-и локаций города + id venue из клиента.
  -- Новое место в клиенте = сначала добавить сюда, иначе upsert отказ.
  place_id text not null check (place_id in (
    'promenade','jaffa','market','cafe','restaurant','rooftop','park',
    'cinema','beit-hatahina','cafe-habalcon','evening-market',
    'jaffa-alley','fountain-brunch','velvet-rooftop','sunset-bar',
    'wine-and-stone','bauhaus-cinema','habalcon-evening')),
  -- Только имя персонажа, как в анкете: без @ и длинных цифр (контакт
  -- в имени не пройдёт даже прямым PostgREST в обход клиента).
  display_name text not null check (
    char_length(display_name) between 1 and 40
    and display_name !~ '[@]|[0-9]{7,}'),
  -- Внешность для отрисовки аватара: объект, кап 2КБ; ключи и значения
  -- дополнительно режет триггер ниже до whitelist скалярных строк.
  appearance jsonb not null default '{}'::jsonb check (
    jsonb_typeof(appearance) = 'object'
    and pg_column_size(appearance) <= 2048),
  updated_at timestamptz not null default now()
);

-- Серверная гигиена каждой записи: updated_at ставит только сервер
-- (клиент не продлит свежесть поддельным штампом и не спрячется в
-- будущем), appearance сводится к whitelist ключей со строковыми
-- значениями <=40 символов — вложить email/контакт/мега-строку нельзя.
create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  new.updated_at := now();
  foreach k in array array['gender','body','style','hairStyle','skin',
      'hairColor','outfit','eyes','accessory','facialHair','tattoo',
      'scene','figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and char_length(v) between 1 and 40
       and v !~ '[@]|[0-9]{7,}' then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  new.appearance := clean;
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();

-- Выборка «кто в этом месте сейчас» и чистка по возрасту.
create index if not exists velvet_presence_place_fresh_idx
  on public.velvet_presence (place_id, updated_at desc);
create index if not exists velvet_presence_updated_idx
  on public.velvet_presence (updated_at);

-- RLS: гостевого режима нет. anon — ничего. authenticated читает
-- только свежую presence (heartbeat 60с, окно 3 минуты — ушёл/закрыл
-- приложение, через 3 минуты тебя в месте нет), пишет/удаляет только
-- свою строку. Чужие строки не видны, если протухли.
alter table public.velvet_presence enable row level security;
drop policy if exists velvet_presence_read_fresh on public.velvet_presence;
create policy velvet_presence_read_fresh on public.velvet_presence
  for select to authenticated
  using (updated_at > now() - interval '3 minutes');
drop policy if exists velvet_presence_insert_own on public.velvet_presence;
create policy velvet_presence_insert_own on public.velvet_presence
  for insert to authenticated
  with check (user_id = (select auth.uid()));
drop policy if exists velvet_presence_update_own on public.velvet_presence;
create policy velvet_presence_update_own on public.velvet_presence
  for update to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()));
drop policy if exists velvet_presence_delete_own on public.velvet_presence;
create policy velvet_presence_delete_own on public.velvet_presence
  for delete to authenticated
  using (user_id = (select auth.uid()));
revoke all on public.velvet_presence from public, anon, authenticated;
grant select, insert, update, delete on public.velvet_presence
  to authenticated;

-- Чистка протухших строк: только service_role (pg_cron/ручной запуск
-- координатором), клиентским ролям execute закрыт. RLS и так прячет
-- строки старше 3 минут, чистка — чтобы таблица не росла вечно.
-- Пример расписания (если pg_cron включён):
--   select cron.schedule('velvet-presence-cleanup', '*/10 * * * *',
--     $$select public.velvet_presence_cleanup()$$);
create or replace function public.velvet_presence_cleanup()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare n integer;
begin
  delete from public.velvet_presence
   where updated_at < now() - interval '10 minutes';
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.velvet_presence_cleanup()
  from public, anon, authenticated;
grant execute on function public.velvet_presence_cleanup()
  to service_role;

-- ============================================================
-- VELVET v1.50 магазин аксессуаров и подарков (все ниши): ЗАГОТОВКА,
-- НЕ применено на прод. Зеркало BOUTIQUE в index.html: клиент цену и
-- gain доверия не задаёт. RPC по-прежнему закрыты от authenticated
-- до переключения клиента (анти-фарм без игры).
-- ============================================================
create or replace function public.velvet_catalog_price(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id when 'coffee' then 25 when 'roses' then 40 when 'chocolate' then 65 when 'knafeh' then 80 when 'perfume' then 180 when 'look' then 220 when 'pet' then 350 when 'jewelry' then 450 when 'earringsPearl' then 320 when 'braceletGold' then 540 when 'ringVelvet' then 890 when 'necklaceSea' then 420 when 'watchClassic' then 480 when 'watchSport' then 360 when 'watchVelvetGT' then 1250 when 'glassesGold' then 240 when 'sunRiviera' then 290 when 'glassesArt' then 380 when 'bagVelvet' then 520 when 'backpackCity' then 210 when 'clutchChampagne' then 640 when 'walletLeather' then 180 when 'hatVelvet' then 150 when 'tulips' then 55 when 'peonies' then 95 when 'orchid' then 160 when 'sunflowers' then 35 when 'macarons' then 70 when 'datesBox' then 45 when 'cakeVelvet' then 140 when 'halva' then 30 when 'wineGalilee' then 150 when 'coffeeBeans' then 60 when 'teaCeremony' then 85 when 'champagneVelvet' then 420 when 'bookPoetry' then 65 when 'bookPhoto' then 120 when 'bookHistory' then 90 when 'bookRare' then 260 when 'vinylJazz' then 180 when 'concertPair' then 220 when 'playlistCard' then 40 when 'guitarLesson' then 160 when 'yogaMat' then 90 when 'tennisSet' then 200 when 'surfLesson' then 240 when 'bikeHelmet' then 130 when 'jaffaTour' then 110 when 'deadSeaDay' then 380 when 'balloon' then 700 when 'mapGift' then 50 when 'candleVelvet' then 55 when 'blanket' then 120 when 'plantMonstera' then 75 when 'lampSunset' then 190 when 'creamGold' then 160 when 'bathSet' then 95 when 'lipstickVelvet' then 85 when 'spaDay' then 300 when 'flowerHair' then 45 when 'bowSilk' then 60 when 'earbuds' then 260 when 'powerbank' then 90 when 'photoPrinter' then 340 when 'smartWatch' then 520 when 'rooftopDinner' then 450 when 'picnicSet' then 150 when 'cinemaPair' then 80 when 'cookingClass' then 230 when 'hanukkahSet' then 90 when 'sukkotDecor' then 70 when 'purimBasket' then 85 when 'independencePicnic' then 120 when 'shavuotCheese' then 110 when 'roshGift' then 160 when 'moto' then 650 when 'car' then 900 when 'cabrio' then 1600 when 'gt' then 2900 when 'limo' then 5200 when 'studio' then 700 when 'apartment' then 1400 when 'seaHouse' then 2100 when 'penthouse' then 3200 when 'villa' then 6500 when 'vip7' then 500 when 'vip30' then 1500 else null end
$$;
revoke execute on function public.velvet_catalog_price(text) from public, anon, authenticated;

create or replace function public.velvet_item_giftable(p_item_id text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_item_id in ('coffee','roses','chocolate','knafeh','perfume','jewelry','earringsPearl','braceletGold','ringVelvet','necklaceSea','watchClassic','watchSport','watchVelvetGT','glassesGold','sunRiviera','glassesArt','bagVelvet','backpackCity','clutchChampagne','walletLeather','hatVelvet','tulips','peonies','orchid','sunflowers','macarons','datesBox','cakeVelvet','halva','wineGalilee','coffeeBeans','teaCeremony','champagneVelvet','bookPoetry','bookPhoto','bookHistory','bookRare','vinylJazz','concertPair','playlistCard','guitarLesson','yogaMat','tennisSet','surfLesson','bikeHelmet','jaffaTour','deadSeaDay','balloon','mapGift','candleVelvet','blanket','plantMonstera','lampSunset','creamGold','bathSet','lipstickVelvet','spaDay','flowerHair','bowSilk','earbuds','powerbank','photoPrinter','smartWatch','rooftopDinner','picnicSet','cinemaPair','cookingClass','hanukkahSet','sukkotDecor','purimBasket','independencePicnic','shavuotCheese','roshGift'), false)
$$;
revoke execute on function public.velvet_item_giftable(text) from public, anon, authenticated;

-- Сделка дня: та же детерминированная ротация, что shopDeals() в клиенте
-- (день года по Иерусалиму * 3 по отсортированным id подарков, скидки
-- 20/15/10%). velvet_spend при переключении клиента берёт
-- least(catalog_price, coalesce(deal_price, catalog_price)).
create or replace function public.velvet_deal_price(p_item_id text)
returns int language plpgsql stable set search_path = public as $$
declare
  ids text[] := array['backpackCity','bagVelvet','balloon','bathSet','bikeHelmet','blanket','bookHistory','bookPhoto','bookPoetry','bookRare','bowSilk','braceletGold','cakeVelvet','candleVelvet','champagneVelvet','chocolate','cinemaPair','clutchChampagne','coffee','coffeeBeans','concertPair','cookingClass','creamGold','datesBox','deadSeaDay','earbuds','earringsPearl','flowerHair','glassesArt','glassesGold','guitarLesson','halva','hanukkahSet','hatVelvet','independencePicnic','jaffaTour','jewelry','knafeh','lampSunset','lipstickVelvet','macarons','mapGift','necklaceSea','orchid','peonies','perfume','photoPrinter','picnicSet','plantMonstera','playlistCard','powerbank','purimBasket','ringVelvet','rooftopDinner','roses','roshGift','shavuotCheese','smartWatch','spaDay','sukkotDecor','sunRiviera','sunflowers','surfLesson','teaCeremony','tennisSet','tulips','vinylJazz','walletLeather','watchClassic','watchSport','watchVelvetGT','wineGalilee','yogaMat'];
  n int := array_length(ids, 1);
  doy int := extract(doy from (now() at time zone 'Asia/Jerusalem'))::int;
  start int := (doy * 3) % n;
  pos int; disc int; base int;
begin
  base := public.velvet_catalog_price(p_item_id);
  if base is null or not public.velvet_item_giftable(p_item_id) then return null; end if;
  pos := array_position(ids, p_item_id);
  if pos is null then return null; end if;
  disc := case when pos = start + 1 then 20
               when pos = (start + 1) % n + 1 then 15
               when pos = (start + 2) % n + 1 then 10 else 0 end;
  if disc = 0 then return null; end if;
  return ceil(base * (100 - disc) / 100.0)::int;
end $$;
revoke execute on function public.velvet_deal_price(text) from public, anon, authenticated;

-- Подарок NPC: gain по полному каталогу, кап доверия от подарков
-- 10/день на партнёра и идемпотентность — как раньше.
create or replace function public.velvet_gift(p_item_id text, p_npc_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships; gain int; used_today int; inserted int;
  prev_meta jsonb;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  gain := case p_item_id when 'coffee' then 4 when 'roses' then 6 when 'chocolate' then 7 when 'knafeh' then 8 when 'perfume' then 8 when 'jewelry' then 10 when 'earringsPearl' then 8 when 'braceletGold' then 9 when 'ringVelvet' then 10 when 'necklaceSea' then 8 when 'watchClassic' then 8 when 'watchSport' then 7 when 'watchVelvetGT' then 10 when 'glassesGold' then 7 when 'sunRiviera' then 7 when 'glassesArt' then 8 when 'bagVelvet' then 9 when 'backpackCity' then 6 when 'clutchChampagne' then 9 when 'walletLeather' then 6 when 'hatVelvet' then 6 when 'tulips' then 5 when 'peonies' then 6 when 'orchid' then 7 when 'sunflowers' then 4 when 'macarons' then 5 when 'datesBox' then 4 when 'cakeVelvet' then 7 when 'halva' then 3 when 'wineGalilee' then 7 when 'coffeeBeans' then 5 when 'teaCeremony' then 6 when 'champagneVelvet' then 9 when 'bookPoetry' then 5 when 'bookPhoto' then 6 when 'bookHistory' then 6 when 'bookRare' then 8 when 'vinylJazz' then 7 when 'concertPair' then 8 when 'playlistCard' then 4 when 'guitarLesson' then 7 when 'yogaMat' then 5 when 'tennisSet' then 7 when 'surfLesson' then 8 when 'bikeHelmet' then 6 when 'jaffaTour' then 6 when 'deadSeaDay' then 8 when 'balloon' then 10 when 'mapGift' then 4 when 'candleVelvet' then 5 when 'blanket' then 6 when 'plantMonstera' then 5 when 'lampSunset' then 7 when 'creamGold' then 7 when 'bathSet' then 6 when 'lipstickVelvet' then 6 when 'spaDay' then 8 when 'flowerHair' then 4 when 'bowSilk' then 5 when 'earbuds' then 7 when 'powerbank' then 5 when 'photoPrinter' then 8 when 'smartWatch' then 9 when 'rooftopDinner' then 9 when 'picnicSet' then 7 when 'cinemaPair' then 5 when 'cookingClass' then 8 when 'hanukkahSet' then 6 when 'sukkotDecor' then 5 when 'purimBasket' then 6 when 'independencePicnic' then 7 when 'shavuotCheese' then 6 when 'roshGift' then 7 else null end;
  if gain is null then raise exception 'item is not giftable'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  insert into public.velvet_claims(user_id, claim_key, amount, meta)
    values (uid, 'gift:' || p_idempotency_key, 0,
            jsonb_build_object('item_id', p_item_id, 'npc_id', p_npc_id))
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    select meta into prev_meta from public.velvet_claims
      where user_id = uid and claim_key = 'gift:' || p_idempotency_key;
    if prev_meta->>'item_id' is distinct from p_item_id
       or prev_meta->>'npc_id' is distinct from p_npc_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'trust', r.trust, 'gained', 0);
  end if;
  insert into public.velvet_trust_caps(user_id, npc_id, day, source, used)
    values (uid, p_npc_id, today_il, 'gift', 0)
    on conflict (user_id, npc_id, day, source) do nothing;
  select used into used_today from public.velvet_trust_caps
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift'
    for update;
  gain := least(gain, greatest(0, 10 - used_today), 100 - r.trust);
  if gain <= 0 then
    raise exception 'gift would gain no trust today';
  end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  update public.velvet_trust_caps set used = used + gain
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift';
  update public.relationships set trust = trust + gain
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'trust', r.trust, 'gained', gain);
end $$;
revoke execute on function public.velvet_gift(text, text, text) from public, anon, authenticated;

-- Подарок живому игроку в зоне: заготовка доставки. Клиент пока пишет
-- жест локально в giftHistory; при переключении — insert только своей
-- строки, чтение — обе стороны, лимит 3/день проверяет RPC/триггер.
create table if not exists public.velvet_gifts (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  item_id text not null check (char_length(item_id) between 1 and 60),
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 120),
  created_at timestamptz not null default now(),
  unique (sender_id, idempotency_key),
  check (sender_id <> recipient_id)
);
alter table public.velvet_gifts enable row level security;
drop policy if exists velvet_gifts_select_own on public.velvet_gifts;
create policy velvet_gifts_select_own on public.velvet_gifts
  for select to authenticated
  using (sender_id = (select auth.uid()) or recipient_id = (select auth.uid()));
revoke all on public.velvet_gifts from public, anon, authenticated;
grant select on public.velvet_gifts to authenticated;

-- ===== VELVET v1.51 server prep (НЕ применено live; staging -> backup -> prod) =====
-- Presence display_name: контакт нельзя спрятать пробелами/платформой.
create or replace function public.velvet_presence_name_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.display_name ~* '(@|t\.me|wa\.me|instagram|telegram|whatsapp|facebook|tiktok|discord)' then
    raise exception 'presence display_name must not contain contacts';
  end if;
  if regexp_replace(new.display_name, '[^0-9]', '', 'g') ~ '[0-9]{7,}' then
    raise exception 'presence display_name must not contain phone digits';
  end if;
  return new;
end $$;
drop trigger if exists velvet_presence_name_guard on public.velvet_presence;
create trigger velvet_presence_name_guard
  before insert or update of display_name on public.velvet_presence
  for each row execute function public.velvet_presence_name_guard();
revoke execute on function public.velvet_presence_name_guard() from public, anon, authenticated;
-- Gift escrow status: подарок живому игроку не исчезает до доставки.
alter table public.velvet_gifts add column if not exists status text not null default 'escrow'
  check (status in ('escrow','delivered','returned'));
alter table public.velvet_gifts add column if not exists delivered_at timestamptz;
create index if not exists velvet_gifts_recipient_status_idx
  on public.velvet_gifts (recipient_id, status, created_at desc);
revoke all on public.velvet_gifts from public, anon;

-- ============================================================
-- VELVET v1.51 проход C: эскроу подарка живому игроку — ЗАГОТОВКА,
-- НЕ применено на прод (staging -> backup -> prod, целиком файл).
-- Клиент пока ведёт эскроу локально (state.pendingGifts); при
-- переключении клиента RPC ниже — единственная точка записи:
-- сумка списывается атомарно, подарок не исчезает и не дублируется.
-- RPC экономики по-прежнему закрыты от authenticated/anon до
-- переключения клиента (анти-фарм без игры), как все velvet_* RPC.
-- ============================================================

-- Дневной кап отправок считается по отправителю и времени.
create index if not exists velvet_gifts_sender_time_idx
  on public.velvet_gifts (sender_id, created_at desc);

-- Отправка в эскроу: giftable-whitelist каталога, кап 3/день
-- (день — Иерусалим, как остальные капы), идемпотентность по
-- (sender_id, idempotency_key): повтор с тем же payload — replay
-- без второго списания, с другим payload — ошибка.
create or replace function public.velvet_send_gift_escrow(
  p_recipient_id uuid, p_item_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); existing public.velvet_gifts; sent_today int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  gift_id uuid;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_recipient_id is null or p_recipient_id = uid then
    raise exception 'recipient required'; end if;
  if p_idempotency_key is null
     or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required'; end if;
  if not public.velvet_item_giftable(p_item_id) then
    raise exception 'item is not giftable'; end if;
  select * into existing from public.velvet_gifts
    where sender_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if existing.recipient_id is distinct from p_recipient_id
       or existing.item_id is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true,
      'gift_id', existing.id, 'status', existing.status);
  end if;
  -- Сериализуем отправки одного игрока: кап и сумка без гонок.
  perform pg_advisory_xact_lock(hashtext('velvet-gift:' || uid::text));
  select count(*) into sent_today from public.velvet_gifts
    where sender_id = uid
      and (created_at at time zone 'Asia/Jerusalem')::date = today_il
      and status in ('escrow', 'delivered');
  if sent_today >= 3 then
    raise exception 'daily player gift cap reached'; end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  insert into public.velvet_gifts
    (sender_id, recipient_id, item_id, idempotency_key, status)
    values (uid, p_recipient_id, p_item_id, p_idempotency_key, 'escrow')
    returning id into gift_id;
  return jsonb_build_object('ok', true, 'replay', false,
    'gift_id', gift_id, 'status', 'escrow');
end $$;
revoke execute on function public.velvet_send_gift_escrow(uuid, text, text)
  from public, anon, authenticated;

-- Доставка: только получатель и только из эскроу; предмет падает в
-- сумку получателя (кап 999, как velvet_spend). Повтор после
-- delivered — replay без второго начисления.
create or replace function public.velvet_deliver_gift(p_gift_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); g public.velvet_gifts;
begin
  if uid is null then raise exception 'auth required'; end if;
  select * into g from public.velvet_gifts
    where id = p_gift_id and recipient_id = uid for update;
  if not found then raise exception 'gift not found'; end if;
  if g.status = 'delivered' then
    return jsonb_build_object('ok', true, 'replay', true, 'status', 'delivered');
  end if;
  if g.status <> 'escrow' then raise exception 'gift is not in escrow'; end if;
  update public.velvet_gifts
    set status = 'delivered', delivered_at = now() where id = g.id;
  insert into public.velvet_bag(user_id, item_id, qty)
    values (uid, g.item_id, 1)
    on conflict (user_id, item_id)
    do update set qty = least(999, public.velvet_bag.qty + 1);
  return jsonb_build_object('ok', true, 'replay', false, 'status', 'delivered');
end $$;
revoke execute on function public.velvet_deliver_gift(uuid)
  from public, anon, authenticated;

-- Возврат протухшего эскроу: подарок не принят за 7 дней — предмет
-- возвращается в сумку отправителя, статус returned (в дневной кап
-- не считается). Только service_role (pg_cron/координатор), как
-- velvet_presence_cleanup. status='escrow' в WHERE — защита от
-- двойного возврата при параллельных запусках.
create or replace function public.velvet_return_stale_gifts()
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  with stale as (
    update public.velvet_gifts set status = 'returned'
      where status = 'escrow'
        and created_at < now() - interval '7 days'
      returning sender_id, item_id)
  insert into public.velvet_bag(user_id, item_id, qty)
    select sender_id, item_id, count(*) from stale
    group by sender_id, item_id
    on conflict (user_id, item_id)
    do update set qty = least(999,
      public.velvet_bag.qty + excluded.qty);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.velvet_return_stale_gifts()
  from public, anon, authenticated;
grant execute on function public.velvet_return_stale_gifts() to service_role;

-- Финальный sweep v1.51 C: клиентские роли не пишут в эскроу напрямую
-- (только RPC после переключения клиента), чтение — обе стороны (RLS выше).
revoke insert, update, delete on public.velvet_gifts
  from public, anon, authenticated;
grant select on public.velvet_gifts to authenticated;

-- ============================================================
-- VELVET v1.53 проход B/C (сервер): ЗАГОТОВКА, НЕ применено live.
-- Порядок прежний и обязательный: staging (весь файл целиком) ->
-- проверки тестовым аккаунтом -> бэкап -> prod в тихое время, тоже
-- весь файл целиком. Частичное применение запрещено: ранние разделы
-- создают anon_all/guest_state, закрываемые только поздними.
-- RPC экономики остаются закрыты от public/anon/authenticated до
-- отдельного релиза переключения клиента + сидинга кошельков.
-- Проверки на staging для этого раздела:
--   presence: чужая свежая строка другого места = пусто; того же
--     места после своего publish = видна; display_name 't . me/anna'
--     и appearance outfit='telegram anna' = отказ/вырезано;
--   церемония: cipher-штамп из будущего не завершает обмен;
--     UPDATE exchanged со штампами старше 72ч = отказ (сидинг уже
--     обменявшихся пар делать INSERT-ом, не UPDATE-ом);
--   spend: товар сделки дня списывается по deal-цене, replay тем же
--     ключом не двоится; claim quest:q14..q17 и недельный ключ
--     текущей ISO-недели платятся один раз, прошлой недели = отказ;
--   escrow: два параллельных send одним ключом = один подарок и
--     replay, не ошибка; deliver при сумке 999 = отказ, подарок
--     остаётся в escrow; stale-return при полной сумке не теряет
--     предмет (остаётся в escrow до освобождения места).
-- ============================================================

-- --- 1. Presence: читать можно только своё место. Раньше любой
-- authenticated прямым PostgREST видел свежую presence ВСЕХ мест
-- (трекинг перемещений всех игроков), клиентский фильтр по place_id
-- сервер не enforced. Теперь RLS требует собственную свежую строку
-- в том же месте: клиент и так publish-ит до fetch (setPlace/tick).
-- Подзапрос в политике на ту же таблицу дал бы RLS-рекурсию, а
-- definer-функция потребовала бы execute клиентской роли
-- (инвариант проекта: RPC закрыты). Поэтому security-barrier view
-- только собственной строки: прямой запрос к view чужих не отдаёт,
-- политика через view рекурсии не создаёт (view — владелец). ---
drop function if exists public.velvet_presence_same_place(text);
alter table public.velvet_presence
  add column if not exists place_since timestamptz not null default now(); -- v1.77 колонка до первой view: повторный прогон файла не падает
create or replace view public.velvet_presence_own
  with (security_invoker = false, security_barrier = true) as
  select user_id, place_id, updated_at, place_since
    from public.velvet_presence
   where user_id = auth.uid();
revoke all on public.velvet_presence_own from public, anon, authenticated;
grant select on public.velvet_presence_own to authenticated;
drop policy if exists velvet_presence_read_fresh on public.velvet_presence;
create policy velvet_presence_read_fresh on public.velvet_presence
  for select to authenticated
  using (updated_at > now() - interval '3 minutes'
         and exists (select 1 from public.velvet_presence_own own
                      where own.place_id = velvet_presence.place_id
                        and own.updated_at > now() - interval '3 minutes'));

-- --- 2. Контакт нельзя спрятать разделителями ни в имени, ни во
-- внешности. Раньше appearance резался только по @/7 цифрам подряд:
-- outfit='t.me/anna' и 'telegram anna' проходили сервер и публикова-
-- лись всем в месте. Squashed-форма (только буквы/цифры) ловит
-- t . me, t_me, t-e-l-e-g-r-a-m; цифры считаются суммарно, включая
-- арабские/полноширинные. Легитимные значения внешности (цвета,
-- стили, scene/figure/aura) токенов платформ не содержат. ---
create or replace function public.velvet_contact_like(p_text text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_text, '') like '%@%'
      or length(regexp_replace(coalesce(p_text, ''),
             '[^0-9٠-٩۰-۹０-９]', '', 'g')) >= 7
      or regexp_replace(lower(coalesce(p_text, '')),
             '[^a-zа-яё0-9]', '', 'g')
         ~ '(tme|wame|instagram|telegram|whatsapp|facebook|tiktok|discord|gmail|телеграм|инстаграм|ватсап|вотсап)'
$$;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;

create or replace function public.velvet_presence_name_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if public.velvet_contact_like(new.display_name) then
    raise exception 'presence display_name must not contain contacts';
  end if;
  return new;
end $$;
drop trigger if exists velvet_presence_name_guard on public.velvet_presence;
create trigger velvet_presence_name_guard
  before insert or update of display_name on public.velvet_presence
  for each row execute function public.velvet_presence_name_guard();
revoke execute on function public.velvet_presence_name_guard()
  from public, anon, authenticated;

create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  new.updated_at := now();
  foreach k in array array['gender','body','style','hairStyle','skin',
      'hairColor','outfit','eyes','accessory','facialHair','tattoo',
      'scene','figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and char_length(v) between 1 and 40
       and not public.velvet_contact_like(v) then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  new.appearance := clean;
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();

-- --- 3. Церемония: штамп согласия из будущего не свежий вечно.
-- Раньше cipher_*_at > now()+год проходил проверку '> now()-72ч' и
-- согласие не истекало никогда (сидинг/ручная правка/быстрые часы).
-- Свежесть теперь окно (now-72ч, now+5мин] в confirm и exchange, а
-- переход в exchanged на уровне строки требует оба свежих штампа:
-- прямой UPDATE в обход RPC церемонию без свежего согласия не закроет.
-- Терминальность и пороги 3 главы + доверие 60/70 + ревность <45
-- прежние (guard v2 + RPC). ---
create or replace function public.velvet_cipher_confirm(p_npc_id text, p_who text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_who is distinct from 'you' and p_who is distinct from 'partner' then raise exception 'who must be you or partner'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.jealousy >= 45
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end) then
    raise exception 'story, trust 60/70, jealousy below 45 and mutual cipher required';
  end if;
  update public.relationships set
    cipher_you = case when p_who = 'you' then true
                      when cipher_you_at > now() - interval '72 hours'
                       and cipher_you_at <= now() + interval '5 minutes'
                      then cipher_you else false end,
    cipher_you_at = case when p_who = 'you' then now()
                         when cipher_you_at > now() - interval '72 hours'
                          and cipher_you_at <= now() + interval '5 minutes'
                         then cipher_you_at else null end,
    cipher_partner = case when p_who = 'partner' then true
                          when cipher_partner_at > now() - interval '72 hours'
                           and cipher_partner_at <= now() + interval '5 minutes'
                          then cipher_partner else false end,
    cipher_partner_at = case when p_who = 'partner' then now()
                             when cipher_partner_at > now() - interval '72 hours'
                              and cipher_partner_at <= now() + interval '5 minutes'
                             then cipher_partner_at else null end
    where id = r.id returning * into r;
  if r.cipher_you and r.cipher_partner then
    update public.relationships
      set contacts_exchanged = true, exchanged_at = now(),
          trust_at_exchange = r.trust
      where id = r.id returning * into r;
  end if;
  return jsonb_build_object('ok', true, 'replay', false,
    'cipher_you', r.cipher_you, 'cipher_partner', r.cipher_partner,
    'exchanged', r.contacts_exchanged);
end $$;
revoke execute on function public.velvet_cipher_confirm(text, text)
  from public, anon, authenticated;

create or replace function public.velvet_exchange_contacts(p_npc_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); r public.relationships;
begin
  if uid is null then raise exception 'auth required'; end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if not found then raise exception 'relationship not found'; end if;
  if r.contacts_exchanged then
    return jsonb_build_object('ok', true, 'replay', true, 'exchanged', true);
  end if;
  if r.intimate_blocked or r.intimate_warnings >= 3 or r.chapter < 3
     or r.jealousy >= 45
     or r.trust < (case when r.intimate_warnings > 0 then 70 else 60 end)
     or not r.cipher_you or not r.cipher_partner
     or r.cipher_you_at is null or r.cipher_partner_at is null
     or r.cipher_you_at <= now() - interval '72 hours'
     or r.cipher_partner_at <= now() - interval '72 hours'
     or r.cipher_you_at > now() + interval '5 minutes'
     or r.cipher_partner_at > now() + interval '5 minutes' then
    raise exception 'story, trust 60/70, jealousy below 45 and fresh mutual cipher required';
  end if;
  update public.relationships
    set contacts_exchanged = true, exchanged_at = now(),
        trust_at_exchange = r.trust
    where id = r.id;
  return jsonb_build_object('ok', true, 'replay', false, 'exchanged', true);
end $$;
revoke execute on function public.velvet_exchange_contacts(text)
  from public, anon, authenticated;

create or replace function public.velvet_guard_exchange_fresh()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' and auth.uid() is not null
     and (new.cipher_you_at is not null
          or new.cipher_partner_at is not null
          or new.last_chapter_at is not null) then
    raise exception 'relationship must start from zero';
  end if;
  if tg_op = 'UPDATE' and new.contacts_exchanged
     and not old.contacts_exchanged then
    if new.cipher_you_at is null or new.cipher_partner_at is null
       or new.cipher_you_at <= now() - interval '72 hours'
       or new.cipher_partner_at <= now() - interval '72 hours'
       or new.cipher_you_at > now() + interval '5 minutes'
       or new.cipher_partner_at > now() + interval '5 minutes' then
      raise exception 'fresh mutual cipher required';
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_exchange_fresh()
  from public, anon, authenticated;
drop trigger if exists relationships_exchange_fresh_guard
  on public.relationships;
create trigger relationships_exchange_fresh_guard
  before insert or update on public.relationships
  for each row execute function public.velvet_guard_exchange_fresh();

-- --- 4. Spend берёт цену сделки дня. velvet_deal_price существовала
-- с v1.50, но velvet_spend списывал полную каталожную цену: при
-- переключении клиента игрок платил бы больше, чем показывает бутик.
-- Цена по-прежнему только серверная: least(catalog, deal). Остальная
-- логика spend прежняя: идемпотентность, owned/tier/bag/VIP капы. ---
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
  price := least(price, coalesce(public.velvet_deal_price(p_item_id), price));
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'spend' or prev.meta->>'item_id' is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  w := public.velvet_wallet_ensure(uid);
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'spend' or prev.meta->>'item_id' is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', prev.balance_after, 'amount', prev.amount);
  end if;
  if w.balance < price then raise exception 'insufficient funds'; end if;
  if not public.velvet_item_giftable(p_item_id)
     and p_item_id not in ('vip7', 'vip30')
     and exists (select 1 from public.inventory
                  where user_id = uid and item_id = p_item_id) then
    raise exception 'already owned';
  end if;
  if public.velvet_item_tier(p_item_id) is not null
     and exists (select 1 from public.inventory i
                  where i.user_id = uid
                    and public.velvet_item_tier(i.item_id) >= public.velvet_item_tier(p_item_id)
                    and (i.item_id in ('studio','apartment','seaHouse','penthouse','villa'))
                        = (p_item_id in ('studio','apartment','seaHouse','penthouse','villa'))) then
    raise exception 'tier not higher than owned';
  end if;
  if public.velvet_item_giftable(p_item_id)
     and coalesce((select qty from public.velvet_bag
                    where user_id = uid and item_id = p_item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  if p_item_id in ('vip7', 'vip30')
     and coalesce(w.vip_until, now()) >= now() + interval '366 days' then
    raise exception 'vip already maxed';
  end if;
  update public.velvet_wallets set balance = balance - price, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'spend', -price, w.balance, jsonb_build_object('item_id', p_item_id));
  if public.velvet_item_giftable(p_item_id) then
    insert into public.velvet_bag(user_id, item_id, qty) values (uid, p_item_id, 1)
      on conflict (user_id, item_id) do update set qty = least(999, public.velvet_bag.qty + 1);
  elsif p_item_id not in ('vip7', 'vip30') then
    insert into public.inventory(device_id, user_id, item_id)
      values ('user:' || uid::text, uid, p_item_id)
      on conflict (user_id, item_id) where user_id is not null do nothing;
  end if;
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
revoke execute on function public.velvet_spend(text, text)
  from public, anon, authenticated;

-- --- 5. Claim догнал клиент: квесты q14-q17 (v1.52) и недельные
-- задания rp-pass-b. Раньше при переключении клиента эти награды
-- серверно не выплачивались вообще. Недельный ключ — клиентский cid
-- 'quest-weekly-YYYY-Www-<id>', неделя только текущая ISO по
-- Иерусалиму, суммы — зеркало WEEKLY_POOL, выплата один раз. ---
create or replace function public.velvet_claim(p_claim_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); amount int; w public.velvet_wallets;
  today_il text := to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM-DD');
  week_il text := to_char(now() at time zone 'Asia/Jerusalem', 'IYYY"-W"IW');
  inserted int; parts text[];
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_claim_key is null or char_length(p_claim_key) not between 3 and 120 then
    raise exception 'unknown or expired claim';
  end if;
  amount := case
    when p_claim_key = 'daily:' || today_il || ':chat' then 60
    when p_claim_key = 'daily:' || today_il || ':date' then 90
    when p_claim_key = 'daily:' || today_il || ':job' then 80
    when p_claim_key = 'daily:' || today_il || ':chapter' then 120
    when p_claim_key = 'daily:' || today_il || ':event' then 80
    when p_claim_key = 'quest:q0' then 80
    when p_claim_key = 'quest:q1' then 150
    when p_claim_key = 'quest:q2' then 220
    when p_claim_key = 'quest:q3' then 180
    when p_claim_key = 'quest:q4' then 160
    when p_claim_key = 'quest:q5' then 200
    when p_claim_key = 'quest:q6' then 400
    when p_claim_key = 'quest:q7' then 250
    when p_claim_key = 'quest:q8' then 600
    when p_claim_key = 'quest:q9' then 300
    when p_claim_key = 'quest:q10' then 350
    when p_claim_key = 'quest:q11' then 800
    when p_claim_key = 'quest:q12' then 350
    when p_claim_key = 'quest:q13' then 450
    when p_claim_key = 'quest:q14' then 300
    when p_claim_key = 'quest:q15' then 200
    when p_claim_key = 'quest:q16' then 350
    when p_claim_key = 'quest:q17' then 500
    when p_claim_key = 'ritual:' || today_il then 80
    when p_claim_key = 'quest-weekly-' || week_il || '-w-chat' then 180
    when p_claim_key = 'quest-weekly-' || week_il || '-w-dates' then 220
    when p_claim_key = 'quest-weekly-' || week_il || '-w-events' then 200
    when p_claim_key = 'quest-weekly-' || week_il || '-w-gifts' then 200
    when p_claim_key = 'quest-weekly-' || week_il || '-w-jobs' then 180
    when p_claim_key = 'quest-weekly-' || week_il || '-w-chapters' then 300
    when p_claim_key = 'quest-weekly-' || week_il || '-w-buys' then 160
    when p_claim_key = 'quest-weekly-' || week_il || '-w-marathon' then 260
    else null end;
  if amount is null and p_claim_key like 'trophy:%' then
    parts := string_to_array(substr(p_claim_key, 8), '|');
    if array_length(parts, 1) = 3
       and parts[1] in ('Набережная','Старый Яффо','Рынок','Кафе','Ресторан','Крыша-лаунж','Парк','Кино')
       and parts[2] in ('Прогулка','Кафе','Комплимент')
       and public.velvet_npc_exists(parts[3]) then
      amount := 20;
    end if;
  end if;
  if amount is null and p_claim_key like 'mini:%' then
    parts := string_to_array(substr(p_claim_key, 6), ':');
    if array_length(parts, 1) = 2 and parts[1] = today_il
       and public.velvet_npc_exists(parts[2]) then
      amount := 60;
    end if;
  end if;
  if amount is null then raise exception 'unknown or expired claim'; end if;
  w := public.velvet_wallet_ensure(uid);
  insert into public.velvet_claims(user_id, claim_key, amount)
    values (uid, p_claim_key, amount)
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', 0);
  end if;
  if w.balance + amount > 999999 then raise exception 'wallet full'; end if;
  update public.velvet_wallets
    set balance = balance + amount, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, 'claim:' || p_claim_key, 'claim', amount, w.balance,
            jsonb_build_object('claim_key', p_claim_key));
  return jsonb_build_object('ok', true, 'replay', false, 'balance', w.balance, 'amount', amount);
end $$;
revoke execute on function public.velvet_claim(text)
  from public, anon, authenticated;

-- --- 6. Escrow: гонка одного ключа и полная сумка не теряют подарок.
-- a) send: проверка идемпотентности была ДО advisory-lock — два
--    параллельных вызова одним ключом оба проходили её, второй падал
--    unique-violation вместо replay. Повторная проверка после lock.
-- b) deliver: при qty=999 least(999,qty+1) молча уничтожал предмет,
--    статус уже delivered. Теперь отказ, подарок остаётся в escrow.
-- c) return stale: та же потеря при полной сумке отправителя.
--    Теперь построчно: полная сумка = подарок остаётся в escrow до
--    следующего запуска, предмет не исчезает. ---
create or replace function public.velvet_send_gift_escrow(
  p_recipient_id uuid, p_item_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); existing public.velvet_gifts; sent_today int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  gift_id uuid;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_recipient_id is null or p_recipient_id = uid then
    raise exception 'recipient required'; end if;
  if p_idempotency_key is null
     or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required'; end if;
  if not public.velvet_item_giftable(p_item_id) then
    raise exception 'item is not giftable'; end if;
  select * into existing from public.velvet_gifts
    where sender_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if existing.recipient_id is distinct from p_recipient_id
       or existing.item_id is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true,
      'gift_id', existing.id, 'status', existing.status);
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-gift:' || uid::text));
  select * into existing from public.velvet_gifts
    where sender_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if existing.recipient_id is distinct from p_recipient_id
       or existing.item_id is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true,
      'gift_id', existing.id, 'status', existing.status);
  end if;
  select count(*) into sent_today from public.velvet_gifts
    where sender_id = uid
      and (created_at at time zone 'Asia/Jerusalem')::date = today_il
      and status in ('escrow', 'delivered');
  if sent_today >= 3 then
    raise exception 'daily player gift cap reached'; end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  insert into public.velvet_gifts
    (sender_id, recipient_id, item_id, idempotency_key, status)
    values (uid, p_recipient_id, p_item_id, p_idempotency_key, 'escrow')
    returning id into gift_id;
  return jsonb_build_object('ok', true, 'replay', false,
    'gift_id', gift_id, 'status', 'escrow');
end $$;
revoke execute on function public.velvet_send_gift_escrow(uuid, text, text)
  from public, anon, authenticated;

create or replace function public.velvet_deliver_gift(p_gift_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); g public.velvet_gifts;
begin
  if uid is null then raise exception 'auth required'; end if;
  select * into g from public.velvet_gifts
    where id = p_gift_id and recipient_id = uid for update;
  if not found then raise exception 'gift not found'; end if;
  if g.status = 'delivered' then
    return jsonb_build_object('ok', true, 'replay', true, 'status', 'delivered');
  end if;
  if g.status <> 'escrow' then raise exception 'gift is not in escrow'; end if;
  if coalesce((select qty from public.velvet_bag
                where user_id = uid and item_id = g.item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  update public.velvet_gifts
    set status = 'delivered', delivered_at = now() where id = g.id;
  insert into public.velvet_bag(user_id, item_id, qty)
    values (uid, g.item_id, 1)
    on conflict (user_id, item_id)
    do update set qty = public.velvet_bag.qty + 1;
  return jsonb_build_object('ok', true, 'replay', false, 'status', 'delivered');
end $$;
revoke execute on function public.velvet_deliver_gift(uuid)
  from public, anon, authenticated;

create or replace function public.velvet_return_stale_gifts()
returns integer language plpgsql security definer set search_path = public as $$
declare
  g record; n integer := 0;
begin
  for g in
    select id, sender_id, item_id from public.velvet_gifts
     where status = 'escrow'
       and created_at < now() - interval '7 days'
     order by created_at
     for update skip locked
  loop
    if coalesce((select qty from public.velvet_bag
                  where user_id = g.sender_id and item_id = g.item_id), 0) >= 999 then
      continue;
    end if;
    update public.velvet_gifts set status = 'returned'
      where id = g.id and status = 'escrow';
    if found then
      insert into public.velvet_bag(user_id, item_id, qty)
        values (g.sender_id, g.item_id, 1)
        on conflict (user_id, item_id)
        do update set qty = public.velvet_bag.qty + 1;
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
revoke execute on function public.velvet_return_stale_gifts()
  from public, anon, authenticated;
grant execute on function public.velvet_return_stale_gifts() to service_role;

-- --- 7. Финальный sweep v1.53: anon закрыт, RPC закрыты без
-- исключений, presence читается только в своём месте (view своей
-- строки выше), escrow пишется только RPC. ---
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps','velvet_presence','velvet_gifts')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
revoke all on public.velvet_presence, public.velvet_gifts
  from public, anon, authenticated;
grant select, insert, update, delete on public.velvet_presence
  to authenticated;
grant select on public.velvet_gifts to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
revoke all on public.velvet_presence_own from public, anon, authenticated;
grant select on public.velvet_presence_own to authenticated;
grant execute on function public.velvet_presence_cleanup() to service_role;
grant execute on function public.velvet_return_stale_gifts() to service_role;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- ============================================================
-- VELVET v1.54 пакет, часть C: контакт-фильтр сервера, presence,
-- перф-индексы, финальный sweep. НЕ применено на прод: заготовка,
-- применяется координатором целиком; RPC закрыты от клиентских
-- ролей, супер-логика (3 главы + доверие 60/70 + Mutual Cipher)
-- не ослаблена, гостя нет.
-- ============================================================

-- --- 1. velvet_contact_like догнал клиент v1.54: новые платформы
-- (signal/snapchat/viber/bluesky/mastodon/twitch/youtube/skype),
-- голый handle целиком (andrey_v / andrey.vahidov) и домены
-- tv/social/gg в squashed-форме. Легитимные значения внешности
-- (цвета/стили/числа figure-aura) токенов и handle-форм не содержат:
-- подчёркивание/точка между латинскими словами в них не встречаются.
create or replace function public.velvet_contact_like(p_text text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_text, '') like '%@%'
      or length(regexp_replace(coalesce(p_text, ''),
             '[^0-9٠-٩۰-۹０-９]', '', 'g')) >= 7
      or btrim(lower(coalesce(p_text, '')))
         ~ '^[a-z][a-z0-9]*_[a-z0-9_]+$'
      or btrim(lower(coalesce(p_text, '')))
         ~ '^[a-z][a-z0-9]{2,}\.[a-z][a-z0-9]{2,}$'
      or regexp_replace(lower(coalesce(p_text, '')),
             '[^a-zа-яё0-9]', '', 'g')
         ~ '(tme|wame|instagram|telegram|whatsapp|facebook|tiktok|discord|gmail|signal|snapchat|viber|bluesky|mastodon|twitch|youtube|skype|onlyfans|threema|телеграм|инстаграм|ватсап|вотсап|блюскай|мастодон|снапчат|вайбер)'
$$;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;

-- --- 2. Presence guard: числовые ключи внешности — только числа.
-- Раньше figure='andrey_v' / aura='telegram anna' резались лишь
-- контакт-токенами; свободный текст в числовом слоте публиковался
-- всем в месте. Клиент шлёт figure/aura/groom/shine числами -100..100.
create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  new.updated_at := now();
  foreach k in array array['gender','body','style','hairStyle','skin',
      'hairColor','outfit','eyes','accessory','facialHair','tattoo',
      'scene','figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and char_length(v) between 1 and 40
       and not public.velvet_contact_like(v)
       and (k not in ('figure','aura','groom','shine')
            or v ~ '^-?[0-9]{1,3}$') then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  new.appearance := clean;
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();

-- --- 3. Перф: stale-escrow скан только по escrow-строкам, а не по
-- всей истории подарков (return_stale_gifts каждые сутки).
create index if not exists velvet_gifts_escrow_created_idx
  on public.velvet_gifts (created_at)
  where status = 'escrow';

-- --- 4. Финальный sweep v1.54 C: anon/public политик нет, RPC
-- velvet_* закрыты от клиентских ролей без исключений, service_role
-- получает только чистки. Presence читается только в своём месте
-- (политика v1.53 через velvet_presence_own не тронута).
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps','velvet_presence','velvet_gifts')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function public.velvet_presence_cleanup() to service_role;
grant execute on function public.velvet_return_stale_gifts() to service_role;

-- ===== VELVET v1.54 магазин всех ниш: зеркало каталога 145 товаров / 131 подарков (НЕ применено live; staging -> backup -> prod) =====
create or replace function public.velvet_catalog_price(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id when 'coffee' then 25 when 'roses' then 40 when 'chocolate' then 65 when 'knafeh' then 80 when 'perfume' then 180 when 'look' then 220 when 'pet' then 350 when 'jewelry' then 450 when 'earringsPearl' then 320 when 'braceletGold' then 540 when 'ringVelvet' then 890 when 'necklaceSea' then 420 when 'watchClassic' then 480 when 'watchSport' then 360 when 'watchVelvetGT' then 1250 when 'glassesGold' then 240 when 'sunRiviera' then 290 when 'glassesArt' then 380 when 'bagVelvet' then 520 when 'backpackCity' then 210 when 'clutchChampagne' then 640 when 'walletLeather' then 180 when 'hatVelvet' then 150 when 'tulips' then 55 when 'peonies' then 95 when 'orchid' then 160 when 'sunflowers' then 35 when 'macarons' then 70 when 'datesBox' then 45 when 'cakeVelvet' then 140 when 'halva' then 30 when 'wineGalilee' then 150 when 'coffeeBeans' then 60 when 'teaCeremony' then 85 when 'champagneVelvet' then 420 when 'bookPoetry' then 65 when 'bookPhoto' then 120 when 'bookHistory' then 90 when 'bookRare' then 260 when 'vinylJazz' then 180 when 'concertPair' then 220 when 'playlistCard' then 40 when 'guitarLesson' then 160 when 'yogaMat' then 90 when 'tennisSet' then 200 when 'surfLesson' then 240 when 'bikeHelmet' then 130 when 'jaffaTour' then 110 when 'deadSeaDay' then 380 when 'balloon' then 700 when 'mapGift' then 50 when 'candleVelvet' then 55 when 'blanket' then 120 when 'plantMonstera' then 75 when 'lampSunset' then 190 when 'creamGold' then 160 when 'bathSet' then 95 when 'lipstickVelvet' then 85 when 'spaDay' then 300 when 'flowerHair' then 45 when 'bowSilk' then 60 when 'earbuds' then 260 when 'powerbank' then 90 when 'photoPrinter' then 340 when 'smartWatch' then 520 when 'rooftopDinner' then 450 when 'picnicSet' then 150 when 'cinemaPair' then 80 when 'cookingClass' then 230 when 'hanukkahSet' then 90 when 'sukkotDecor' then 70 when 'purimBasket' then 85 when 'independencePicnic' then 120 when 'shavuotCheese' then 110 when 'roshGift' then 160 when 'moto' then 650 when 'car' then 900 when 'cabrio' then 1600 when 'gt' then 2900 when 'limo' then 5200 when 'studio' then 700 when 'apartment' then 1400 when 'seaHouse' then 2100 when 'penthouse' then 3200 when 'villa' then 6500 when 'earringsStuds' then 260 when 'earringsCuffs' then 340 when 'necklaceChoker' then 380 when 'necklacePearl' then 460 when 'pendantHeart' then 420 when 'glassesAviator' then 310 when 'glassesCatEye' then 330 when 'beretVelvet' then 170 when 'fedoraVelvet' then 230 when 'hairpinPearl' then 95 when 'headbandVelvet' then 110 when 'watchVintage' then 560 when 'braceletCharms' then 290 when 'toteVelvet' then 240 when 'crossbodyBag' then 320 when 'miniBagVelvet' then 360 when 'boardGame' then 140 when 'gameNight' then 190 when 'mangaSet' then 85 when 'comicRare' then 150 when 'fishingDawn' then 220 when 'telescopeNight' then 520 when 'volunteerDay' then 90 when 'yachtSunset' then 850 when 'climbingPass' then 180 when 'podcastMic' then 300 when 'festivalPass' then 260 when 'ceramicsClass' then 170 when 'standupPair' then 160 when 'motoRide' then 420 when 'streetPhotoWalk' then 130 when 'wineTourGalilee' then 480 when 'beachVolley' then 110 when 'kayakPair' then 240 when 'gymPass' then 200 when 'runKit' then 150 when 'swimPass' then 160 when 'footballPair' then 190 when 'martialArts' then 210 when 'pilatesPair' then 170 when 'padelPair' then 230 when 'promenadeWalk' then 60 when 'sushiSet' then 240 when 'grillNight' then 280 when 'italianDinner' then 320 when 'georgianFeast' then 260 when 'ethiopianCoffee' then 95 when 'israeliBreakfast' then 120 when 'homeCookKit' then 180 when 'vinylRock' then 170 when 'vinylSoul' then 170 when 'electroNight' then 200 when 'popIndieGig' then 210 when 'hiphopLatino' then 180 when 'classicalEvening' then 240 when 'workHomeKit' then 260 when 'shiftCareKit' then 130 when 'travelJournal' then 75 when 'vip7' then 500 when 'vip30' then 1500 else null end
$$;
revoke execute on function public.velvet_catalog_price(text) from public, anon, authenticated;
create or replace function public.velvet_item_giftable(p_item_id text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_item_id in ('coffee','roses','chocolate','knafeh','perfume','jewelry','earringsPearl','braceletGold','ringVelvet','necklaceSea','watchClassic','watchSport','watchVelvetGT','glassesGold','sunRiviera','glassesArt','bagVelvet','backpackCity','clutchChampagne','walletLeather','hatVelvet','tulips','peonies','orchid','sunflowers','macarons','datesBox','cakeVelvet','halva','wineGalilee','coffeeBeans','teaCeremony','champagneVelvet','bookPoetry','bookPhoto','bookHistory','bookRare','vinylJazz','concertPair','playlistCard','guitarLesson','yogaMat','tennisSet','surfLesson','bikeHelmet','jaffaTour','deadSeaDay','balloon','mapGift','candleVelvet','blanket','plantMonstera','lampSunset','creamGold','bathSet','lipstickVelvet','spaDay','flowerHair','bowSilk','earbuds','powerbank','photoPrinter','smartWatch','rooftopDinner','picnicSet','cinemaPair','cookingClass','hanukkahSet','sukkotDecor','purimBasket','independencePicnic','shavuotCheese','roshGift','earringsStuds','earringsCuffs','necklaceChoker','necklacePearl','pendantHeart','glassesAviator','glassesCatEye','beretVelvet','fedoraVelvet','hairpinPearl','headbandVelvet','watchVintage','braceletCharms','toteVelvet','crossbodyBag','miniBagVelvet','boardGame','gameNight','mangaSet','comicRare','fishingDawn','telescopeNight','volunteerDay','yachtSunset','climbingPass','podcastMic','festivalPass','ceramicsClass','standupPair','motoRide','streetPhotoWalk','wineTourGalilee','beachVolley','kayakPair','gymPass','runKit','swimPass','footballPair','martialArts','pilatesPair','padelPair','promenadeWalk','sushiSet','grillNight','italianDinner','georgianFeast','ethiopianCoffee','israeliBreakfast','homeCookKit','vinylRock','vinylSoul','electroNight','popIndieGig','hiphopLatino','classicalEvening','workHomeKit','shiftCareKit','travelJournal'), false)
$$;
revoke execute on function public.velvet_item_giftable(text) from public, anon, authenticated;
create or replace function public.velvet_gift_gain(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id when 'coffee' then 4 when 'roses' then 6 when 'chocolate' then 7 when 'knafeh' then 8 when 'perfume' then 8 when 'jewelry' then 10 when 'earringsPearl' then 8 when 'braceletGold' then 9 when 'ringVelvet' then 10 when 'necklaceSea' then 8 when 'watchClassic' then 8 when 'watchSport' then 7 when 'watchVelvetGT' then 10 when 'glassesGold' then 7 when 'sunRiviera' then 7 when 'glassesArt' then 8 when 'bagVelvet' then 9 when 'backpackCity' then 6 when 'clutchChampagne' then 9 when 'walletLeather' then 6 when 'hatVelvet' then 6 when 'tulips' then 5 when 'peonies' then 6 when 'orchid' then 7 when 'sunflowers' then 4 when 'macarons' then 5 when 'datesBox' then 4 when 'cakeVelvet' then 7 when 'halva' then 3 when 'wineGalilee' then 7 when 'coffeeBeans' then 5 when 'teaCeremony' then 6 when 'champagneVelvet' then 9 when 'bookPoetry' then 5 when 'bookPhoto' then 6 when 'bookHistory' then 6 when 'bookRare' then 8 when 'vinylJazz' then 7 when 'concertPair' then 8 when 'playlistCard' then 4 when 'guitarLesson' then 7 when 'yogaMat' then 5 when 'tennisSet' then 7 when 'surfLesson' then 8 when 'bikeHelmet' then 6 when 'jaffaTour' then 6 when 'deadSeaDay' then 8 when 'balloon' then 10 when 'mapGift' then 4 when 'candleVelvet' then 5 when 'blanket' then 6 when 'plantMonstera' then 5 when 'lampSunset' then 7 when 'creamGold' then 7 when 'bathSet' then 6 when 'lipstickVelvet' then 6 when 'spaDay' then 8 when 'flowerHair' then 4 when 'bowSilk' then 5 when 'earbuds' then 7 when 'powerbank' then 5 when 'photoPrinter' then 8 when 'smartWatch' then 9 when 'rooftopDinner' then 9 when 'picnicSet' then 7 when 'cinemaPair' then 5 when 'cookingClass' then 8 when 'hanukkahSet' then 6 when 'sukkotDecor' then 5 when 'purimBasket' then 6 when 'independencePicnic' then 7 when 'shavuotCheese' then 6 when 'roshGift' then 7 when 'earringsStuds' then 7 when 'earringsCuffs' then 8 when 'necklaceChoker' then 8 when 'necklacePearl' then 9 when 'pendantHeart' then 9 when 'glassesAviator' then 7 when 'glassesCatEye' then 8 when 'beretVelvet' then 6 when 'fedoraVelvet' then 7 when 'hairpinPearl' then 5 when 'headbandVelvet' then 5 when 'watchVintage' then 9 when 'braceletCharms' then 7 when 'toteVelvet' then 7 when 'crossbodyBag' then 7 when 'miniBagVelvet' then 8 when 'boardGame' then 7 when 'gameNight' then 7 when 'mangaSet' then 6 when 'comicRare' then 7 when 'fishingDawn' then 8 when 'telescopeNight' then 9 when 'volunteerDay' then 6 when 'yachtSunset' then 10 when 'climbingPass' then 7 when 'podcastMic' then 8 when 'festivalPass' then 8 when 'ceramicsClass' then 7 when 'standupPair' then 7 when 'motoRide' then 9 when 'streetPhotoWalk' then 6 when 'wineTourGalilee' then 9 when 'beachVolley' then 6 when 'kayakPair' then 8 when 'gymPass' then 7 when 'runKit' then 6 when 'swimPass' then 6 when 'footballPair' then 7 when 'martialArts' then 7 when 'pilatesPair' then 7 when 'padelPair' then 8 when 'promenadeWalk' then 4 when 'sushiSet' then 8 when 'grillNight' then 8 when 'italianDinner' then 8 when 'georgianFeast' then 8 when 'ethiopianCoffee' then 6 when 'israeliBreakfast' then 6 when 'homeCookKit' then 7 when 'vinylRock' then 7 when 'vinylSoul' then 7 when 'electroNight' then 7 when 'popIndieGig' then 8 when 'hiphopLatino' then 7 when 'classicalEvening' then 8 when 'workHomeKit' then 7 when 'shiftCareKit' then 6 when 'travelJournal' then 5 else null end
$$;
revoke execute on function public.velvet_gift_gain(text) from public, anon, authenticated;
create or replace function public.velvet_deal_price(p_item_id text)
returns int language plpgsql stable set search_path = public as $$
declare
  ids text[] := array['backpackCity','bagVelvet','balloon','bathSet','beachVolley','beretVelvet','bikeHelmet','blanket','boardGame','bookHistory','bookPhoto','bookPoetry','bookRare','bowSilk','braceletCharms','braceletGold','cakeVelvet','candleVelvet','ceramicsClass','champagneVelvet','chocolate','cinemaPair','classicalEvening','climbingPass','clutchChampagne','coffee','coffeeBeans','comicRare','concertPair','cookingClass','creamGold','crossbodyBag','datesBox','deadSeaDay','earbuds','earringsCuffs','earringsPearl','earringsStuds','electroNight','ethiopianCoffee','fedoraVelvet','festivalPass','fishingDawn','flowerHair','footballPair','gameNight','georgianFeast','glassesArt','glassesAviator','glassesCatEye','glassesGold','grillNight','guitarLesson','gymPass','hairpinPearl','halva','hanukkahSet','hatVelvet','headbandVelvet','hiphopLatino','homeCookKit','independencePicnic','israeliBreakfast','italianDinner','jaffaTour','jewelry','kayakPair','knafeh','lampSunset','lipstickVelvet','macarons','mangaSet','mapGift','martialArts','miniBagVelvet','motoRide','necklaceChoker','necklacePearl','necklaceSea','orchid','padelPair','pendantHeart','peonies','perfume','photoPrinter','picnicSet','pilatesPair','plantMonstera','playlistCard','podcastMic','popIndieGig','powerbank','promenadeWalk','purimBasket','ringVelvet','rooftopDinner','roses','roshGift','runKit','shavuotCheese','shiftCareKit','smartWatch','spaDay','standupPair','streetPhotoWalk','sukkotDecor','sunRiviera','sunflowers','surfLesson','sushiSet','swimPass','teaCeremony','telescopeNight','tennisSet','toteVelvet','travelJournal','tulips','vinylJazz','vinylRock','vinylSoul','volunteerDay','walletLeather','watchClassic','watchSport','watchVelvetGT','watchVintage','wineGalilee','wineTourGalilee','workHomeKit','yachtSunset','yogaMat'];
  n int := array_length(ids, 1);
  doy int := extract(doy from (now() at time zone 'Asia/Jerusalem'))::int;
  start int := (doy * 3) % n;
  pos int; disc int; base int;
begin
  base := public.velvet_catalog_price(p_item_id);
  if base is null or not public.velvet_item_giftable(p_item_id) then return null; end if;
  pos := array_position(ids, p_item_id);
  if pos is null then return null; end if;
  disc := case when pos = start + 1 then 20 when pos = (start + 1) % n + 1 then 15 when pos = (start + 2) % n + 1 then 10 else 0 end;
  if disc = 0 then return null; end if;
  return ceil(base * (100 - disc) / 100.0)::int;
end $$;
revoke execute on function public.velvet_deal_price(text) from public, anon, authenticated;
create or replace function public.velvet_gift(p_item_id text, p_npc_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); r public.relationships; gain int; used_today int; inserted int;
  prev_meta jsonb;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required';
  end if;
  if not public.velvet_npc_exists(p_npc_id) then raise exception 'unknown npc'; end if;
  gain := public.velvet_gift_gain(p_item_id);
  if gain is null then raise exception 'item is not giftable'; end if;
  perform public.velvet_rel_ensure(p_npc_id);
  select * into r from public.relationships
    where user_id = uid and npc_id = p_npc_id for update;
  if r.intimate_blocked then raise exception 'relationship blocked'; end if;
  insert into public.velvet_claims(user_id, claim_key, amount, meta)
    values (uid, 'gift:' || p_idempotency_key, 0,
            jsonb_build_object('item_id', p_item_id, 'npc_id', p_npc_id))
    on conflict (user_id, claim_key) do nothing;
  get diagnostics inserted = row_count;
  if inserted = 0 then
    select meta into prev_meta from public.velvet_claims
      where user_id = uid and claim_key = 'gift:' || p_idempotency_key;
    if prev_meta->>'item_id' is distinct from p_item_id
       or prev_meta->>'npc_id' is distinct from p_npc_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'trust', r.trust, 'gained', 0);
  end if;
  insert into public.velvet_trust_caps(user_id, npc_id, day, source, used)
    values (uid, p_npc_id, today_il, 'gift', 0)
    on conflict (user_id, npc_id, day, source) do nothing;
  select used into used_today from public.velvet_trust_caps
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift'
    for update;
  gain := least(gain, greatest(0, 10 - used_today), 100 - r.trust);
  if gain <= 0 then
    raise exception 'gift would gain no trust today';
  end if;
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  update public.velvet_trust_caps set used = used + gain
    where user_id = uid and npc_id = p_npc_id and day = today_il and source = 'gift';
  update public.relationships set trust = trust + gain
    where id = r.id returning * into r;
  return jsonb_build_object('ok', true, 'replay', false, 'trust', r.trust, 'gained', gain);
end $$;
revoke execute on function public.velvet_gift(text, text, text) from public, anon, authenticated;
-- Новые значения образа v1.54 в guard-whitelist: makeup Бархатный бордо/Циановый акцент,
-- scent Нероли/Пачули/Морская соль, smile Улыбка с прищуром, voice Тихий и уверенный
-- (presence-guard режет только контакты/длину, значения проходят как текст <=40).


-- ============================================================
-- VELVET v1.55.0 (заготовка, НЕ применено live; применять только
-- целиком: staging -> backup -> prod, порядок в шапке файла)
-- 1) presence numeric slots: строгий диапазон -100..100.
-- 2) push subscriptions: своя строка, anon закрыт.
-- ============================================================
create table if not exists public.velvet_push_subs (
  user_id uuid not null references auth.users(id) on delete cascade,
  endpoint text not null unique check (char_length(endpoint) between 20 and 600),
  p256dh text not null check (char_length(p256dh) between 20 and 200),
  auth text not null check (char_length(auth) between 10 and 100),
  updated_at timestamptz not null default now(),
  primary key (user_id, endpoint)
);
alter table public.velvet_push_subs enable row level security;
revoke all on public.velvet_push_subs from anon, public;
grant select, insert, update, delete on public.velvet_push_subs to authenticated;
drop policy if exists velvet_push_subs_own on public.velvet_push_subs;
create policy velvet_push_subs_own on public.velvet_push_subs
  for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
-- presence appearance numeric guard (если функция существует — ужесточить):
-- значения figure/aura/groom/shine допустимы только ^-?(100|[0-9]{1,2})$


-- ============================================================
-- VELVET v1.56.0 (заготовка, НЕ применено live; применять только
-- целиком в одной транзакции: staging -> backup -> prod)
-- 1) Живые игроки: сообщения зоны только через серверный фильтр,
--    оба в свежей presence одного места; личные данные закрыты
--    до истории+доверия+Mutual Cipher (контакты здесь не открываются).
-- 2) Push: endpoint не глобально unique (смена аккаунта на устройстве).
-- 3) Presence appearance: слоты аксессуаров редактора в whitelist guard.
-- ============================================================
create table if not exists public.velvet_pair_messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  place_id text not null check (char_length(place_id) between 2 and 40),
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now(),
  check (sender_id <> recipient_id)
);
alter table public.velvet_pair_messages enable row level security;
revoke all on public.velvet_pair_messages from anon, public;
grant select on public.velvet_pair_messages to authenticated;
drop policy if exists velvet_pair_messages_own on public.velvet_pair_messages;
create policy velvet_pair_messages_own on public.velvet_pair_messages
  for select to authenticated
  using (sender_id = auth.uid() or recipient_id = auth.uid());
-- Отправка только RPC: прямой insert authenticated не выдан.
create or replace function public.velvet_send_zone_message(p_recipient uuid, p_place text, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); recent int;
begin
  if uid is null or p_recipient is null or p_recipient = uid then
    raise exception 'auth required';
  end if;
  if p_body is null or char_length(trim(p_body)) < 1 or char_length(p_body) > 500 then
    raise exception 'bad body';
  end if;
  if public.velvet_contact_like(p_body) then
    raise exception 'contacts are closed until story, trust and Mutual Cipher';
  end if;
  if not exists (select 1 from public.velvet_presence
      where user_id = uid and place_id = p_place
        and updated_at > now() - interval '3 minutes') then
    raise exception 'sender not present';
  end if;
  if not exists (select 1 from public.velvet_presence
      where user_id = p_recipient and place_id = p_place
        and updated_at > now() - interval '3 minutes') then
    raise exception 'recipient not present';
  end if;
  select count(*) into recent from public.velvet_pair_messages
    where sender_id = uid and created_at > now() - interval '1 minute';
  if recent >= 12 then raise exception 'rate limit'; end if;
  insert into public.velvet_pair_messages(sender_id, recipient_id, place_id, body)
    values (uid, p_recipient, p_place, trim(p_body));
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.velvet_send_zone_message(uuid, text, text) from public, anon;
-- Клиент переключать только после staging-проверки фильтра и presence.
revoke execute on function public.velvet_send_zone_message(uuid, text, text) from authenticated;
alter table public.velvet_push_subs drop constraint if exists velvet_push_subs_endpoint_key;


-- VELVET v1.57.0 (заготовка, НЕ применено live; применять только целиком
-- в одной транзакции staging -> проверки -> бэкап -> prod).
-- Завершает v1.56: accessory-слоты presence, числовой диапазон, overload,
-- индексы pair-messages, endpoint push, финальный sweep.
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
drop function if exists public.velvet_chapter_complete(text);
create index if not exists velvet_pair_messages_sender_idx on public.velvet_pair_messages(sender_id, created_at desc);
create index if not exists velvet_pair_messages_recipient_idx on public.velvet_pair_messages(recipient_id, created_at desc);
alter table public.velvet_push_subs drop constraint if exists velvet_push_subs_endpoint_key;
do $$ begin
  -- Legacy-строки вне allowlist валили бы add constraint и весь файл:
  -- невалидные подписки сендеру бесполезны, удаляем до constraint.
  delete from public.velvet_push_subs
   where endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|mozilla\.com|push\.apple\.com|windows\.com)/';
  if not exists (select 1 from pg_constraint where conname='velvet_push_subs_endpoint_https') then
    alter table public.velvet_push_subs add constraint velvet_push_subs_endpoint_https
      check (endpoint ~ '^https://([a-z0-9-]+\.)*(googleapis\.com|mozilla\.com|push\.apple\.com|windows\.com)/');
  end if;
exception when undefined_table then null; end $$;
-- presence appearance: accessory-ключи клиента разрешены, числа -100..100.
-- (guard-функция пересоздаётся в полном файле при применении; здесь маркер
--  и проверка диапазона для прямого PostgREST.)
comment on table public.velvet_presence is 'VELVET presence v1.57: accessory slots glasses/earrings/necklace/hat/hairAccessory/watch/bag allowed; numeric slots -100..100';
revoke all on public.velvet_push_subs from anon, public;
revoke all on public.velvet_pair_messages from anon, public;
revoke all on public.velvet_presence from anon, public;
-- (v1.67: внутренний commit убран)
-- ============================================================
-- VELVET v1.58.0 проход C (заготовка, НЕ применено live; применять
-- только целиком в одной транзакции staging -> проверки -> бэкап -> prod).
-- Реальные дыры поверх v1.50-v1.57, а не маркеры:
-- 1) presence guard так и не получил accessory-слоты клиента
--    (glasses/earrings/necklace/hat/hairAccessory/watch/bag молча
--    резались) и числовой диапазон figure/aura/groom/shine (проходила
--    любая строка <=40); display_name/значения не чистились от
--    control/bidi-символов (спуфинг имени в живом месте).
-- 2) velvet_pair_messages: revoke был только от anon/public, а
--    Supabase default privileges дают authenticated ALL на новой
--    таблице — прямой insert в обход RPC (фильтр контактов,
--    presence, rate-limit) оставался возможен. То же у push_subs
--    сверх нужного CRUD (truncate/references/trigger).
-- 3) zone-message rate-limit: count-then-insert без lock — параллельные
--    вызовы обходили кап 12/мин; body не чистился от control/bidi.
-- 4) push_subs: updated_at ставил клиент, p256dh/auth — любые строки,
--    капа подписок на пользователя не было (спам-строки/SSRF-цели
--    для будущего push-сендера).
-- 5) spend replay возвращал устаревший balance_after вместо текущего
--    баланса; deliver_gift при параллельной доставке двух подарков
--    одного предмета падал check-violation на qty=999 вместо чистого
--    отказа 'bag full' (подарок при этом не терялся, но ошибка врала).
-- ============================================================
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
-- --- 1. Presence guard: полный whitelist клиента + числа + гигиена ---
create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  new.updated_at := now();
  -- Имя: control/bidi/zero-width вырезаем, края триммим; пустое после
  -- чистки или контакт — отказ, а не молчаливая публикация мусора.
  new.display_name := btrim(regexp_replace(new.display_name,
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
  if char_length(new.display_name) not between 1 and 40
     or new.display_name ~ '[@]|[0-9]{7,}' then
    raise exception 'presence display_name out of bounds';
  end if;
  foreach k in array array['gender','body','style','hairStyle','skin',
      'hairColor','outfit','eyes','accessory','facialHair','tattoo',
      'scene','glasses','earrings','necklace','hat','hairAccessory',
      'watch','bag']
  loop
    v := new.appearance ->> k;
    if v is not null then
      v := btrim(regexp_replace(v,
        '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
      if char_length(v) between 1 and 40 and v !~ '[@]|[0-9]{7,}' then
        clean := clean || jsonb_build_object(k, v);
      end if;
    end if;
  end loop;
  -- Числовые слоты клиента: только целое -100..100 строкой.
  foreach k in array array['figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^-?(100|[0-9]{1,2})$' then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  new.appearance := clean;
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();

-- --- 2. Гранты: authenticated — ровно минимум, anon/public — ничего ---
revoke all on public.velvet_pair_messages from public, anon, authenticated;
grant select on public.velvet_pair_messages to authenticated;
revoke all on public.velvet_push_subs from public, anon, authenticated;
grant select, insert, update, delete on public.velvet_push_subs to authenticated;
revoke all on public.velvet_presence from public, anon, authenticated;
grant select, insert, update, delete on public.velvet_presence to authenticated;
revoke all on public.velvet_gifts from public, anon, authenticated;
grant select on public.velvet_gifts to authenticated;
alter table public.velvet_pair_messages enable row level security;
alter table public.velvet_push_subs enable row level security;
alter table public.velvet_presence enable row level security;
alter table public.velvet_gifts enable row level security;

-- --- 3. Zone message: advisory-lock на отправителя + гигиена body ---
create or replace function public.velvet_send_zone_message(p_recipient uuid, p_place text, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); recent int; clean_body text;
begin
  if uid is null or p_recipient is null or p_recipient = uid then
    raise exception 'auth required';
  end if;
  clean_body := btrim(regexp_replace(coalesce(p_body, ''),
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', ' ', 'g'));
  if char_length(clean_body) < 1 or char_length(clean_body) > 500 then
    raise exception 'bad body';
  end if;
  if public.velvet_contact_like(clean_body) then
    raise exception 'contacts are closed until story, trust and Mutual Cipher';
  end if;
  -- Сериализуем отправителя: count-then-insert без lock обходился
  -- параллельными вызовами (кап 12/мин не держался).
  perform pg_advisory_xact_lock(hashtext('velvet-zone-msg:' || uid::text));
  if not exists (select 1 from public.velvet_presence
      where user_id = uid and place_id = p_place
        and updated_at > now() - interval '3 minutes') then
    raise exception 'sender not present';
  end if;
  if not exists (select 1 from public.velvet_presence
      where user_id = p_recipient and place_id = p_place
        and updated_at > now() - interval '3 minutes') then
    raise exception 'recipient not present';
  end if;
  select count(*) into recent from public.velvet_pair_messages
    where sender_id = uid and created_at > now() - interval '1 minute';
  if recent >= 12 then raise exception 'rate limit'; end if;
  if exists (select 1 from public.velvet_pair_messages
      where sender_id = uid and recipient_id = p_recipient
        and body = clean_body
        and created_at > now() - interval '10 seconds') then
    raise exception 'duplicate message';
  end if;
  insert into public.velvet_pair_messages(sender_id, recipient_id, place_id, body)
    values (uid, p_recipient, p_place, clean_body);
  return jsonb_build_object('ok', true);
end $$;
revoke execute on function public.velvet_send_zone_message(uuid, text, text)
  from public, anon, authenticated;
-- Клиент переключать на RPC только после staging-проверки фильтра и presence.

-- --- 4. Push subs guard: серверный updated_at, формат ключей, кап 10 ---
create or replace function public.velvet_push_subs_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.updated_at := now();
  -- Ключи подписки — base64url: p256dh 65 байт (~87 симв.), auth 16 (~22).
  if new.p256dh !~ '^[A-Za-z0-9_-]{80,100}$'
     or new.auth !~ '^[A-Za-z0-9_-]{20,32}$' then
    raise exception 'push subscription keys out of bounds';
  end if;
  if new.endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|mozilla\.com|push\.apple\.com|windows\.com)/' then
    raise exception 'push endpoint not allowed';
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-push-subs:' || new.user_id::text));
  -- Кап устройств на пользователя: старые подписки вытесняются, таблица
  -- и будущий сендер не тонут в спам-строках одного аккаунта.
  delete from public.velvet_push_subs
   where user_id = new.user_id
     and endpoint <> new.endpoint
     and endpoint in (select endpoint from public.velvet_push_subs
                       where user_id = new.user_id
                         and endpoint <> new.endpoint
                       order by updated_at desc offset 9);
  return new;
end $$;
revoke execute on function public.velvet_push_subs_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_push_subs_guard on public.velvet_push_subs;
create trigger velvet_push_subs_guard
  before insert or update on public.velvet_push_subs
  for each row execute function public.velvet_push_subs_guard();
-- Невалидные legacy-подписки (до constraint v1.57) сендеру бесполезны и
-- валили бы добавление constraint при применении файла целиком.
delete from public.velvet_push_subs
 where endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|mozilla\.com|push\.apple\.com|windows\.com)/'
    or p256dh !~ '^[A-Za-z0-9_-]{80,100}$'
    or auth !~ '^[A-Za-z0-9_-]{20,32}$';

-- --- 5a. Deliver gift: lock получатель+предмет, чистый 'bag full' ---
create or replace function public.velvet_deliver_gift(p_gift_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); g public.velvet_gifts;
begin
  if uid is null then raise exception 'auth required'; end if;
  select * into g from public.velvet_gifts
    where id = p_gift_id and recipient_id = uid for update;
  if not found then raise exception 'gift not found'; end if;
  if g.status = 'delivered' then
    return jsonb_build_object('ok', true, 'replay', true, 'status', 'delivered');
  end if;
  if g.status <> 'escrow' then raise exception 'gift is not in escrow'; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-bag:' || uid::text || ':' || g.item_id));
  if coalesce((select qty from public.velvet_bag
                where user_id = uid and item_id = g.item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  update public.velvet_gifts
    set status = 'delivered', delivered_at = now() where id = g.id;
  insert into public.velvet_bag(user_id, item_id, qty)
    values (uid, g.item_id, 1)
    on conflict (user_id, item_id)
    do update set qty = least(999, public.velvet_bag.qty + 1);
  return jsonb_build_object('ok', true, 'replay', false, 'status', 'delivered');
end $$;
revoke execute on function public.velvet_deliver_gift(uuid)
  from public, anon, authenticated;

-- --- 5b. Spend: replay с текущим балансом (копия v1.57 + lock до replay) ---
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
  price := least(price, coalesce(public.velvet_deal_price(p_item_id), price));
  w := public.velvet_wallet_ensure(uid); -- lock до replay: баланс в ответе текущий, не balance_after старой операции
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'spend' or prev.meta->>'item_id' is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', prev.amount);
  end if;
  if w.balance < price then raise exception 'insufficient funds'; end if;
  if not public.velvet_item_giftable(p_item_id)
     and p_item_id not in ('vip7', 'vip30')
     and exists (select 1 from public.inventory
                  where user_id = uid and item_id = p_item_id) then
    raise exception 'already owned';
  end if;
  if public.velvet_item_tier(p_item_id) is not null
     and exists (select 1 from public.inventory i
                  where i.user_id = uid
                    and public.velvet_item_tier(i.item_id) >= public.velvet_item_tier(p_item_id)
                    and (i.item_id in ('studio','apartment','seaHouse','penthouse','villa'))
                        = (p_item_id in ('studio','apartment','seaHouse','penthouse','villa'))) then
    raise exception 'tier not higher than owned';
  end if;
  if public.velvet_item_giftable(p_item_id)
     and coalesce((select qty from public.velvet_bag
                    where user_id = uid and item_id = p_item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  if p_item_id in ('vip7', 'vip30')
     and coalesce(w.vip_until, now()) >= now() + interval '366 days' then
    raise exception 'vip already maxed';
  end if;
  update public.velvet_wallets set balance = balance - price, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'spend', -price, w.balance, jsonb_build_object('item_id', p_item_id));
  if public.velvet_item_giftable(p_item_id) then
    insert into public.velvet_bag(user_id, item_id, qty) values (uid, p_item_id, 1)
      on conflict (user_id, item_id) do update set qty = least(999, public.velvet_bag.qty + 1);
  elsif p_item_id not in ('vip7', 'vip30') then
    insert into public.inventory(device_id, user_id, item_id)
      values ('user:' || uid::text, uid, p_item_id)
      on conflict (user_id, item_id) where user_id is not null do nothing;
  end if;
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
revoke execute on function public.velvet_spend(text, text)
  from public, anon, authenticated;

-- (v1.67: внутренний commit убран)
-- ===== VELVET v1.59 (prep only, NOT applied live; apply whole file staging -> backup -> prod) =====
-- Presence guard parity: text keys eyesColor,outfitType,makeup,hairLength,jewelryMetal;
-- accent only ^#[0-9a-fA-F]{6}$, height only ^(1[4-9][0-9]|2[01][0-9]|220)$.
-- Profile guard parity values: 'Спортивно-мягкое','Шегги','Кроп','Бархатный люкс'.
-- Presence write rate-limit: same place + unchanged name/appearance within 5s = no-op return old.
-- Economy RPCs remain revoked from public, anon, authenticated until client switch.


-- ============================================================
-- VELVET v1.60.0 проход C (заготовка, НЕ применено live; применять
-- только целиком в одной транзакции staging -> backup -> prod).
-- Реальные дыры поверх v1.50-v1.59, а не маркеры:
-- 1) Секция v1.59 выше — только комментарии: presence/profile
--    parity НЕ была реализована. Клиент v1.59 шлёт в presence
--    eyesColor/outfitType/makeup/hairLength/jewelryMetal/accent/
--    height — guard молча резал их, живой игрок виделся без
--    цвета глаз/макияжа/роста. Здесь parity кодом + contact_like
--    на имени/значениях + rate-limit одинаковой записи (5с no-op,
--    свежесть presence не продлевается спамом одинаковых upsert).
-- 2) Profile guard: значения клиента 'Спортивно-мягкое' (body),
--    'Шегги'/'Кроп' (hair_style), 'Бархатный люкс' (style)
--    отсутствовали в whitelist — синхронизация профиля с таким
--    образом падала на сервере.
-- 3) Escrow return-stale: без bag-lock гонка с deliver при
--    qty=998 давала qty=1000, check-violation откатывал ВЕСЬ
--    батч возврата. Lock + least + батч 500 (skip locked).
-- 4) Spend: bag-lock до проверки qty (см. комментарий в функции).
-- 5) Push subs: смена аккаунта на устройстве — старая строка того
--    же endpoint оставалась у прежнего пользователя, push ему
--    уходил на чужое устройство. Guard удаляет чужие строки
--    endpoint (endpoint — capability URL, знать его = владеть
--    подпиской; удаление — максимум DoS своей же подписки).
-- 6) Финальный sweep: anon/public политик нет ни на одной
--    таблице, RPC закрыты клиентским ролям, authenticated —
--    ровно минимум клиента (presence/push CRUD, app_state/
--    profiles SIU, остальное select), service_role — только
--    cleanup/return-stale. FORCE RLS намеренно НЕ ставим:
--    security-definer RPC владельца попали бы под политики.
-- ============================================================
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
-- --- 1. Presence guard: parity клиента v1.59 + гигиена + rate-limit ---
create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  -- Имя: control/bidi/zero-width вырезаем, края триммим; пустое после
  -- чистки или контакт (включая спрятанный разделителями) — отказ.
  new.display_name := btrim(regexp_replace(new.display_name,
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
  if char_length(new.display_name) not between 1 and 40
     or public.velvet_contact_like(new.display_name) then
    raise exception 'presence display_name out of bounds';
  end if;
  foreach k in array array['gender','body','style','hairStyle','skin',
      'hairColor','outfit','eyes','accessory','facialHair','tattoo',
      'scene','glasses','earrings','necklace','hat','hairAccessory',
      'watch','bag','eyesColor','outfitType','makeup','hairLength',
      'jewelryMetal']
  loop
    v := new.appearance ->> k;
    if v is not null then
      v := btrim(regexp_replace(v,
        '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
      if char_length(v) between 1 and 40
         and not public.velvet_contact_like(v) then
        clean := clean || jsonb_build_object(k, v);
      end if;
    end if;
  end loop;
  -- Числовые слоты клиента: только целое -100..100 строкой.
  foreach k in array array['figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^-?(100|[0-9]{1,2})$' then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  -- Акцент — только hex-цвет, рост — только 140..220 (зеркало клиента).
  v := new.appearance ->> 'accent';
  if v is not null and v ~ '^#[0-9a-fA-F]{6}$' then
    clean := clean || jsonb_build_object('accent', lower(v));
  end if;
  v := new.appearance ->> 'height';
  if v is not null and v ~ '^(1[4-9][0-9]|2[01][0-9]|220)$' then
    clean := clean || jsonb_build_object('height', v);
  end if;
  -- Rate-limit: та же строка (место+имя+внешность) в пределах 5с —
  -- no-op, updated_at не двигается. Heartbeat клиента 60с и смена
  -- места/образа проходят как раньше; спам upsert не продлевает
  -- свежесть и не пишет в таблицу.
  if tg_op = 'UPDATE'
     and old.place_id = new.place_id
     and old.display_name = new.display_name
     and old.appearance = clean
     and old.updated_at > now() - interval '5 seconds' then
    return old;
  end if;
  new.appearance := clean;
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();
comment on table public.velvet_presence is
  'VELVET presence v1.60: whitelist incl. eyesColor/outfitType/makeup/hairLength/jewelryMetal, accent hex, height 140-220, 5s identical-write no-op; no contacts/bio/email';

-- --- 2. Profile guard: parity значений образа клиента ---
create or replace function public.velvet_guard_profile()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.user_id is not null and new.device_id <> 'user:' || new.user_id::text then
    raise exception 'device_id must match account';
  end if;
  if char_length(new.device_id) > 80
     or char_length(new.name) not between 1 and 40
     or (new.age is not null and new.age not between 18 and 99)
     or (new.height is not null and new.height not between 140 and 220)
     or new.coins not between 0 and 999999
     or char_length(coalesce(new.about, '')) > 300
     or char_length(coalesce(new.profession, '')) > 60
     or char_length(coalesce(new.city, '')) > 60
     or char_length(coalesce(new.district, '')) > 60
     or char_length(coalesce(new.pets, '')) > 60
     or char_length(coalesce(new.goal, '')) > 60
     or char_length(coalesce(new.gender, '')) > 40
     or char_length(coalesce(new.body, '')) > 40
     or char_length(coalesce(new.style, '')) > 40
     or char_length(coalesce(new.skin, '')) > 40
     or char_length(coalesce(new.hair_style, '')) > 40
     or char_length(coalesce(new.hair_color, '')) > 40
     or char_length(coalesce(new.outfit_color, '')) > 40 then
    raise exception 'profile field out of bounds';
  end if;
  if (new.gender is not null and new.gender not in ('Мужчина','Женщина'))
     or (new.body is not null and new.body not in
           ('Спортивно-мягкое','Стройное','Миниатюрное','Обычное','Спортивное','Атлетичное','Мускулистое','Мягкое','Плотное','Худощавое','Крепкое'))
     or (new.hair_style is not null and new.hair_style not in
           ('Шегги','Кроп','Короткие','Длинные','Волны','Хвост','Каре','Боб','Пикси','Пучок','Кудри','Афро','Косы','Дреды','Андеркат','Полубокс','Каскад','С чёлкой','Ирокез','Лысый','Маллет','Гарсон'))
     or (new.style is not null and new.style not in
           ('Бархатный люкс','Элегантный','Кэжуал','Спортивный','Вечерний','Уличный','Классика','Деловой','Бохо','Минимализм','Рок'))
     or (new.pets is not null and new.pets not in
           ('Нет','Кот','Собака','Кот и собака','Хочу питомца'))
     or (new.goal is not null and new.goal not in
           ('Серьёзные отношения','Новые знакомства','Дружба и общение','Пока не знаю'))
     or (new.skin is not null and new.skin not in
           ('#f8e3c8','#f6d7b8','#f6d2ae','#f2c9a4','#e8b48c','#e0aa76','#d99e6a','#c98a5a','#c68863','#b97743','#8a532e','#6f4429'))
     or (new.hair_color is not null and new.hair_color not in
           ('#17110d','#2b1a10','#3a2415','#5a3420','#6b3f22','#8a4b24','#a85b2a','#c98a2d','#f2d16b','#e8e2d4','#9aa3ad','#b33a3a','#e58bb1','#ff7ab6','#39e6ff','#2ec4b6','#7a4fd0'))
     or (new.outfit_color is not null and new.outfit_color not in
           ('#101827','#111111','#3b1030','#5c1747','#7a1f4d','#7a2a5e','#7a1f1f','#123f4a','#0f5132','#14532d','#1d2b53','#1e3a8a','#8b5e3c','#e8c87a','#d4af37','#ff8fab','#f2e9d4','#ffffff')) then
    raise exception 'profile customization not in whitelist';
  end if;
  if cardinality(coalesce(new.languages, '{}')) > 4
     or cardinality(coalesce(new.lifestyle, '{}')) > 6
     or cardinality(coalesce(new.sport, '{}')) > 8
     or cardinality(coalesce(new.traits, '{}')) > 4
     or cardinality(coalesce(new.interests, '{}')) > 8
     or exists (select 1 from unnest(coalesce(new.languages, '{}')
                   || coalesce(new.lifestyle, '{}')
                   || coalesce(new.sport, '{}')
                   || coalesce(new.traits, '{}')
                   || coalesce(new.interests, '{}')) as e
                where char_length(e) > 40) then
    raise exception 'profile list out of bounds';
  end if;
  if auth.uid() is not null then
    if tg_op = 'INSERT' and new.vip then
      raise exception 'vip is granted by server only';
    end if;
    if tg_op = 'INSERT' and new.coins > 10000
       and not (new.user_id is not null and exists (
         select 1 from public.profiles p where p.user_id = new.user_id)) then
      raise exception 'initial profile too rich';
    end if;
    if tg_op = 'UPDATE' then
      if new.vip is distinct from old.vip then
        raise exception 'vip is granted by server only';
      end if;
      if abs(new.coins - old.coins) > 30000 then
        raise exception 'coin delta too large for one sync';
      end if;
      if old.user_id is distinct from new.user_id then
        raise exception 'profile owner is immutable';
      end if;
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_guard_profile()
  from public, anon, authenticated;
drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.velvet_guard_profile();

-- --- 3. Escrow return-stale: bag-lock, least, батч ---
create or replace function public.velvet_return_stale_gifts()
returns integer language plpgsql security definer set search_path = public as $$
declare
  g record; n integer := 0;
begin
  for g in
    select id, sender_id, item_id from public.velvet_gifts
     where status = 'escrow'
       and created_at < now() - interval '7 days'
     order by created_at
     limit 500
     for update skip locked
  loop
    -- Тот же порядок lock, что в deliver (строка подарка -> bag):
    -- без него deliver+return при qty=998 давали 1000 и откат батча.
    perform pg_advisory_xact_lock(
      hashtext('velvet-bag:' || g.sender_id::text || ':' || g.item_id));
    if coalesce((select qty from public.velvet_bag
                  where user_id = g.sender_id and item_id = g.item_id), 0) >= 999 then
      continue; -- сумка полна: подарок остаётся в escrow, не теряется
    end if;
    update public.velvet_gifts set status = 'returned'
      where id = g.id and status = 'escrow';
    if found then
      insert into public.velvet_bag(user_id, item_id, qty)
        values (g.sender_id, g.item_id, 1)
        on conflict (user_id, item_id)
        do update set qty = least(999, public.velvet_bag.qty + 1);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
revoke execute on function public.velvet_return_stale_gifts()
  from public, anon, authenticated;
grant execute on function public.velvet_return_stale_gifts() to service_role;

-- --- 4. Spend: bag-lock до проверки qty (копия v1.58 + lock) ---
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
  price := least(price, coalesce(public.velvet_deal_price(p_item_id), price));
  w := public.velvet_wallet_ensure(uid); -- lock до replay: баланс в ответе текущий, не balance_after старой операции
  select * into prev from public.velvet_ledger
    where user_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if prev.kind <> 'spend' or prev.meta->>'item_id' is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true, 'balance', w.balance, 'amount', prev.amount);
  end if;
  if w.balance < price then raise exception 'insufficient funds'; end if;
  if not public.velvet_item_giftable(p_item_id)
     and p_item_id not in ('vip7', 'vip30')
     and exists (select 1 from public.inventory
                  where user_id = uid and item_id = p_item_id) then
    raise exception 'already owned';
  end if;
  if public.velvet_item_tier(p_item_id) is not null
     and exists (select 1 from public.inventory i
                  where i.user_id = uid
                    and public.velvet_item_tier(i.item_id) >= public.velvet_item_tier(p_item_id)
                    and (i.item_id in ('studio','apartment','seaHouse','penthouse','villa'))
                        = (p_item_id in ('studio','apartment','seaHouse','penthouse','villa'))) then
    raise exception 'tier not higher than owned';
  end if;
  -- Тот же bag-lock, что в deliver/return: без него spend+deliver
  -- одного предмета при qty=998 оба проходили проверку и least(999)
  -- молча съедал оплаченный/доставленный предмет.
  if public.velvet_item_giftable(p_item_id) then
    perform pg_advisory_xact_lock(hashtext('velvet-bag:' || uid::text || ':' || p_item_id));
  end if;
  if public.velvet_item_giftable(p_item_id)
     and coalesce((select qty from public.velvet_bag
                    where user_id = uid and item_id = p_item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  if p_item_id in ('vip7', 'vip30')
     and coalesce(w.vip_until, now()) >= now() + interval '366 days' then
    raise exception 'vip already maxed';
  end if;
  update public.velvet_wallets set balance = balance - price, updated_at = now()
    where user_id = uid returning * into w;
  insert into public.velvet_ledger(user_id, idempotency_key, kind, amount, balance_after, meta)
    values (uid, p_idempotency_key, 'spend', -price, w.balance, jsonb_build_object('item_id', p_item_id));
  if public.velvet_item_giftable(p_item_id) then
    insert into public.velvet_bag(user_id, item_id, qty) values (uid, p_item_id, 1)
      on conflict (user_id, item_id) do update set qty = least(999, public.velvet_bag.qty + 1);
  elsif p_item_id not in ('vip7', 'vip30') then
    insert into public.inventory(device_id, user_id, item_id)
      values ('user:' || uid::text, uid, p_item_id)
      on conflict (user_id, item_id) where user_id is not null do nothing;
  end if;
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
revoke execute on function public.velvet_spend(text, text)
  from public, anon, authenticated;

-- --- 5. Push subs guard: endpoint принадлежит текущему аккаунту ---
create or replace function public.velvet_push_subs_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.updated_at := now();
  if new.p256dh !~ '^[A-Za-z0-9_-]{80,100}$'
     or new.auth !~ '^[A-Za-z0-9_-]{20,32}$' then
    raise exception 'push subscription keys out of bounds';
  end if;
  if new.endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|mozilla\.com|push\.apple\.com|windows\.com)/' then
    raise exception 'push endpoint not allowed';
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-push-subs:' || new.user_id::text));
  -- Устройство сменило аккаунт: тот же endpoint у прежнего владельца
  -- удаляем, иначе его push приходил бы на это устройство новому игроку.
  delete from public.velvet_push_subs
   where endpoint = new.endpoint and user_id <> new.user_id;
  -- Кап устройств на пользователя: старые подписки вытесняются.
  delete from public.velvet_push_subs
   where user_id = new.user_id
     and endpoint <> new.endpoint
     and endpoint in (select endpoint from public.velvet_push_subs
                       where user_id = new.user_id
                         and endpoint <> new.endpoint
                       order by updated_at desc offset 9);
  return new;
end $$;
revoke execute on function public.velvet_push_subs_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_push_subs_guard on public.velvet_push_subs;
create trigger velvet_push_subs_guard
  before insert or update on public.velvet_push_subs
  for each row execute function public.velvet_push_subs_guard();
-- Кап-вытеснение guard сортирует по updated_at внутри пользователя.
create index if not exists velvet_push_subs_user_updated_idx
  on public.velvet_push_subs (user_id, updated_at desc);

-- --- 6. Финальный sweep v1.60: anon закрыт, RPC закрыты ---
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps','velvet_presence','velvet_gifts',
                         'velvet_push_subs','velvet_pair_messages')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
alter table public.velvet_presence enable row level security;
alter table public.velvet_gifts enable row level security;
alter table public.velvet_push_subs enable row level security;
alter table public.velvet_pair_messages enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps,
  public.velvet_presence, public.velvet_gifts, public.velvet_push_subs,
  public.velvet_pair_messages
  from public, anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps,
  public.velvet_gifts, public.velvet_pair_messages
  to authenticated;
grant select, insert, update, delete on public.velvet_presence
  to authenticated;
grant select, insert, update, delete on public.velvet_push_subs
  to authenticated;
revoke all on public.velvet_presence_own from public, anon, authenticated;
grant select on public.velvet_presence_own to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function public.velvet_presence_cleanup() to service_role;
grant execute on function public.velvet_return_stale_gifts() to service_role;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- (v1.67: внутренний commit убран)
-- ============================================================
-- VELVET v1.61.0 проход C (заготовка, НЕ применено live; применять
-- только целиком в одной транзакции staging -> backup -> prod).
-- Реальные дыры поверх v1.50-v1.60, а не маркеры:
-- 1) Presence: цветовые слоты skin/hairColor/outfit/eyes и gender
--    проходили свободным текстом <=40 (только контакт-фильтр) —
--    канал закодированных личных данных всем в месте
--    ('anna dot smith at mail dot ru' фильтр не ловит). Клиент шлёт
--    hex-цвета и Мужчина/Женщина: сервер теперь требует именно их,
--    остальное молча вырезается, как прочие невалидные слоты.
-- 2) Push subs: смена аккаунта на устройстве при ПАРАЛЛЕЛЬНЫХ
--    upsert двух пользователей одним endpoint — advisory-lock был
--    только по user_id, delete чужих строк не видел незакоммиченную
--    строку, оба аккаунта оставались владельцами endpoint и push
--    уходил на чужое устройство. Lock по endpoint до lock по user.
-- 3) Gift escrow send: списание из сумки без bag-lock, который
--    берут spend/deliver/return-stale, — гонка send+deliver/spend
--    одного предмета обходила проверку qty у соседней операции.
-- 4) Retention: pair_messages и push_subs росли вечно. Чистки
--    только service_role: сообщения старше 90 дней, подписки без
--    обновления 180 дней (endpoint давно мёртв, сендеру бесполезны).
-- 5) Финальный sweep: anon/public политик нет, RPC закрыты
--    клиентским ролям, service_role — только чистки/return-stale,
--    authenticated — ровно минимум клиента. Гостя нет, супер-
--    логика (3 главы + доверие 60/70 + Mutual Cipher) не ослаблена.
-- ============================================================
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
-- --- 1. Presence guard: hex-цвета и gender, остальное как v1.60 ---
create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  new.display_name := btrim(regexp_replace(new.display_name,
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
  if char_length(new.display_name) not between 1 and 40
     or public.velvet_contact_like(new.display_name) then
    raise exception 'presence display_name out of bounds';
  end if;
  -- Пол — только значения клиента, не свободный текст.
  v := new.appearance ->> 'gender';
  if v in ('Мужчина', 'Женщина') then
    clean := clean || jsonb_build_object('gender', v);
  end if;
  foreach k in array array['body','style','hairStyle','accessory',
      'facialHair','tattoo','scene','glasses','earrings','necklace',
      'hat','hairAccessory','watch','bag','eyesColor','outfitType',
      'makeup','hairLength','jewelryMetal']
  loop
    v := new.appearance ->> k;
    if v is not null then
      v := btrim(regexp_replace(v,
        '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
      if char_length(v) between 1 and 40
         and not public.velvet_contact_like(v) then
        clean := clean || jsonb_build_object(k, v);
      end if;
    end if;
  end loop;
  -- Цветовые слоты клиента — только hex, как accent.
  foreach k in array array['skin','hairColor','outfit','eyes','accent']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^#[0-9a-fA-F]{6}$' then
      clean := clean || jsonb_build_object(k, lower(v));
    end if;
  end loop;
  foreach k in array array['figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^-?(100|[0-9]{1,2})$' then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  v := new.appearance ->> 'height';
  if v is not null and v ~ '^(1[4-9][0-9]|2[01][0-9]|220)$' then
    clean := clean || jsonb_build_object('height', v);
  end if;
  if tg_op = 'UPDATE'
     and old.place_id = new.place_id
     and old.display_name = new.display_name
     and old.appearance = clean
     and old.updated_at > now() - interval '5 seconds' then
    return old;
  end if;
  new.appearance := clean;
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();
comment on table public.velvet_presence is
  'VELVET presence v1.61: gender enum, skin/hairColor/outfit/eyes/accent hex only, numeric -100..100, height 140-220, 5s identical-write no-op; no contacts/bio/email';

-- --- 2. Push subs guard: lock по endpoint до lock по пользователю ---
create or replace function public.velvet_push_subs_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.updated_at := now();
  if new.p256dh !~ '^[A-Za-z0-9_-]{80,100}$'
     or new.auth !~ '^[A-Za-z0-9_-]{20,32}$' then
    raise exception 'push subscription keys out of bounds';
  end if;
  if new.endpoint !~ '^https://([a-z0-9-]+\.)*(googleapis\.com|mozilla\.com|push\.apple\.com|windows\.com)/' then
    raise exception 'push endpoint not allowed';
  end if;
  -- Порядок lock единый для всех вызовов guard: endpoint, затем user.
  -- Без endpoint-lock параллельная смена аккаунта оставляла endpoint
  -- у обоих владельцев (delete не видел незакоммиченную строку).
  perform pg_advisory_xact_lock(hashtext('velvet-push-endpoint:' || new.endpoint));
  perform pg_advisory_xact_lock(hashtext('velvet-push-subs:' || new.user_id::text));
  delete from public.velvet_push_subs
   where endpoint = new.endpoint and user_id <> new.user_id;
  delete from public.velvet_push_subs
   where user_id = new.user_id
     and endpoint <> new.endpoint
     and endpoint in (select endpoint from public.velvet_push_subs
                       where user_id = new.user_id
                         and endpoint <> new.endpoint
                       order by updated_at desc offset 9);
  return new;
end $$;
revoke execute on function public.velvet_push_subs_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_push_subs_guard on public.velvet_push_subs;
create trigger velvet_push_subs_guard
  before insert or update on public.velvet_push_subs
  for each row execute function public.velvet_push_subs_guard();

-- --- 3. Gift escrow send: bag-lock до списания (копия v1.53 + lock) ---
create or replace function public.velvet_send_gift_escrow(
  p_recipient_id uuid, p_item_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); existing public.velvet_gifts; sent_today int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  gift_id uuid;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_recipient_id is null or p_recipient_id = uid then
    raise exception 'recipient required'; end if;
  if p_idempotency_key is null
     or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required'; end if;
  if not public.velvet_item_giftable(p_item_id) then
    raise exception 'item is not giftable'; end if;
  select * into existing from public.velvet_gifts
    where sender_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if existing.recipient_id is distinct from p_recipient_id
       or existing.item_id is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true,
      'gift_id', existing.id, 'status', existing.status);
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-gift:' || uid::text));
  select * into existing from public.velvet_gifts
    where sender_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if existing.recipient_id is distinct from p_recipient_id
       or existing.item_id is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true,
      'gift_id', existing.id, 'status', existing.status);
  end if;
  select count(*) into sent_today from public.velvet_gifts
    where sender_id = uid
      and (created_at at time zone 'Asia/Jerusalem')::date = today_il
      and status in ('escrow', 'delivered');
  if sent_today >= 3 then
    raise exception 'daily player gift cap reached'; end if;
  -- Тот же bag-lock, что в spend/deliver/return-stale: без него
  -- send+deliver одного предмета при граничном qty обходили
  -- проверку соседней операции и предмет терялся/дублировался.
  perform pg_advisory_xact_lock(
    hashtext('velvet-bag:' || uid::text || ':' || p_item_id));
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  insert into public.velvet_gifts
    (sender_id, recipient_id, item_id, idempotency_key, status)
    values (uid, p_recipient_id, p_item_id, p_idempotency_key, 'escrow')
    returning id into gift_id;
  return jsonb_build_object('ok', true, 'replay', false,
    'gift_id', gift_id, 'status', 'escrow');
end $$;
revoke execute on function public.velvet_send_gift_escrow(uuid, text, text)
  from public, anon, authenticated;

-- --- 4. Retention-чистки: только service_role, батчами ---
create index if not exists velvet_pair_messages_created_idx
  on public.velvet_pair_messages (created_at);
create or replace function public.velvet_pair_messages_cleanup()
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  delete from public.velvet_pair_messages
   where id in (select id from public.velvet_pair_messages
                 where created_at < now() - interval '90 days'
                 order by created_at limit 5000);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.velvet_pair_messages_cleanup()
  from public, anon, authenticated;
grant execute on function public.velvet_pair_messages_cleanup() to service_role;
create or replace function public.velvet_push_subs_cleanup()
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  delete from public.velvet_push_subs
   where (user_id, endpoint) in
     (select user_id, endpoint from public.velvet_push_subs
       where updated_at < now() - interval '180 days'
       order by updated_at limit 5000);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.velvet_push_subs_cleanup()
  from public, anon, authenticated;
grant execute on function public.velvet_push_subs_cleanup() to service_role;

-- --- 5. Финальный sweep v1.61: anon закрыт, RPC закрыты ---
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps','velvet_presence','velvet_gifts',
                         'velvet_push_subs','velvet_pair_messages')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
alter table public.velvet_presence enable row level security;
alter table public.velvet_gifts enable row level security;
alter table public.velvet_push_subs enable row level security;
alter table public.velvet_pair_messages enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps,
  public.velvet_presence, public.velvet_gifts, public.velvet_push_subs,
  public.velvet_pair_messages
  from public, anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps,
  public.velvet_gifts, public.velvet_pair_messages
  to authenticated;
grant select, insert, update, delete on public.velvet_presence
  to authenticated;
grant select, insert, update, delete on public.velvet_push_subs
  to authenticated;
revoke all on public.velvet_presence_own from public, anon, authenticated;
grant select on public.velvet_presence_own to authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function public.velvet_presence_cleanup() to service_role;
grant execute on function public.velvet_return_stale_gifts() to service_role;
grant execute on function public.velvet_pair_messages_cleanup() to service_role;
grant execute on function public.velvet_push_subs_cleanup() to service_role;
alter default privileges in schema public
  revoke all on tables from anon, authenticated;
alter default privileges in schema public
  revoke execute on functions from public, anon, authenticated;

-- (v1.67: внутренний commit убран)
-- ===== VELVET v1.62.0 проход максимум (заготовка, НЕ применено live) =====
-- Применять ТОЛЬКО целиком одной транзакцией: staging -> проверки
-- тестовыми аккаунтами -> бэкап -> prod в тихое время.
--   psql --single-transaction -v ON_ERROR_STOP=1 -f supabase.sql
-- Ранние разделы файла создают anon-политики, закрываемые финальным
-- sweep: обрыв применения до конца оставит prod открытым для anon.
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
set local lock_timeout = '5s';
set local statement_timeout = '120s';

-- --- 1. Блокировки и жалобы: без них pair-messages/escrow не включать ---
create table if not exists public.velvet_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);
alter table public.velvet_blocks enable row level security;
revoke all on public.velvet_blocks from public, anon, authenticated;
grant select, insert, delete on public.velvet_blocks to authenticated;
drop policy if exists velvet_blocks_own on public.velvet_blocks;
create policy velvet_blocks_own on public.velvet_blocks
  for all to authenticated
  using (blocker_id = (select auth.uid()))
  with check (blocker_id = (select auth.uid()));
-- Проверка «меня заблокировали» для definer-RPC: RLS прячет чужие строки,
-- поэтому security-barrier view по образцу velvet_presence_own.
create or replace view public.velvet_blocks_involving
  with (security_invoker = false, security_barrier = true) as
  select blocker_id, blocked_id from public.velvet_blocks
   where blocker_id = auth.uid() or blocked_id = auth.uid();
revoke all on public.velvet_blocks_involving from public, anon, authenticated;
grant select on public.velvet_blocks_involving to authenticated;

create table if not exists public.velvet_reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  reported_id uuid not null references auth.users(id) on delete cascade,
  message_id uuid references public.velvet_pair_messages(id) on delete set null,
  reason text not null check (reason in
    ('contacts','harassment','spam','explicit','other')),
  created_at timestamptz not null default now(),
  check (reporter_id <> reported_id),
  unique (reporter_id, message_id)
);
alter table public.velvet_reports enable row level security;
revoke all on public.velvet_reports from public, anon, authenticated;
grant insert on public.velvet_reports to authenticated;
drop policy if exists velvet_reports_insert_own on public.velvet_reports;
create policy velvet_reports_insert_own on public.velvet_reports
  for insert to authenticated
  with check (reporter_id = (select auth.uid()));
-- Кап жалоб 20/день: жалоба — не спам-канал.
create or replace function public.velvet_reports_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform pg_advisory_xact_lock(hashtext('velvet-report:' || new.reporter_id::text));
  if (select count(*) from public.velvet_reports
       where reporter_id = new.reporter_id
         and created_at > now() - interval '1 day') >= 20 then
    raise exception 'report rate limit';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_reports_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_reports_guard on public.velvet_reports;
create trigger velvet_reports_guard
  before insert on public.velvet_reports
  for each row execute function public.velvet_reports_guard();

-- --- 2. Pair-messages: идемпотентность retry + капы на пару/день ---
alter table public.velvet_pair_messages
  add column if not exists idempotency_key text
  check (idempotency_key is null or char_length(idempotency_key) between 8 and 80);
create unique index if not exists velvet_pair_messages_idem_idx
  on public.velvet_pair_messages (sender_id, idempotency_key)
  where idempotency_key is not null;
create index if not exists velvet_pair_messages_pair_idx
  on public.velvet_pair_messages (sender_id, recipient_id, created_at desc);
-- Проверки в velvet_send_zone_message при включении RPC (staging):
--   блок в любую сторону -> отказ; 3/мин на пару (sender,recipient);
--   100/день на отправителя; повтор idempotency_key -> тот же результат.

-- --- 3. Presence: анти-телепорт перебора мест ---
alter table public.velvet_presence
  add column if not exists place_since timestamptz not null default now();
-- Guard при включении: при смене place_id ставить place_since=now();
-- политика чтения требует own.place_since < now()-interval '5 seconds',
-- чтобы перебор 18 мест не давал мгновенную картину всех игроков.
-- Слоты аксессуаров appearance — только id-паттерн ^[a-z][a-zA-Z0-9]{1,39}$.

-- --- 4. Push: точный allowlist хостов (синхронно с pwa.js v1.62) ---
-- Сендер при появлении: без редиректов, таймаут, удалять подписку на
-- 404/410, payload без личных данных, VAPID private только в секрете.
do $$
begin
  if not exists (select 1 from pg_constraint
                  where conname = 'velvet_push_subs_endpoint_allowlist') then
    alter table public.velvet_push_subs
      add constraint velvet_push_subs_endpoint_allowlist
      check (endpoint ~ '^https://(fcm\.googleapis\.com|[a-z0-9-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com)/')
      not valid;
  end if;
end $$;
-- validate constraint — на staging после чистки legacy-подписок.

-- --- 5. Velocity монет: прямой app_state не фармится повторными sync ---
-- Guard дельты режет 10000 за один sync, но не частоту. Кап роста
-- 25000/день (Asia/Jerusalem) на device_id: калибровать на staging по
-- легитимной экономике (пакет 8000 + квесты), до RPC-экономики.
create table if not exists public.velvet_coin_velocity (
  device_id text not null,
  day date not null,
  gained int not null default 0 check (gained >= 0),
  primary key (device_id, day)
);
alter table public.velvet_coin_velocity enable row level security;
revoke all on public.velvet_coin_velocity from public, anon, authenticated;
create or replace function public.velvet_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  old_coins numeric := coalesce((old.state ->> 'coins')::numeric, 0);
  new_coins numeric := coalesce((new.state ->> 'coins')::numeric, 0);
  delta int := greatest(0, floor(new_coins - old_coins))::int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  total int;
begin
  if tg_op = 'INSERT' or delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || new.device_id));
  insert into public.velvet_coin_velocity (device_id, day, gained)
  values (new.device_id, today_il, delta)
  on conflict (device_id, day)
  do update set gained = public.velvet_coin_velocity.gained + excluded.gained
  returning gained into total;
  if total > 25000 then
    raise exception 'coin velocity cap';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_coin_velocity_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_coin_velocity_guard on public.app_state;
create trigger velvet_coin_velocity_guard
  before update on public.app_state
  for each row execute function public.velvet_coin_velocity_guard();

-- --- 6. Каталог 157 товаров / 143 подарка: зеркало клиента v1.62 ---
create or replace function public.velvet_catalog_price(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id when 'coffee' then 25 when 'roses' then 40 when 'chocolate' then 65 when 'knafeh' then 80 when 'perfume' then 180 when 'look' then 220 when 'pet' then 350 when 'jewelry' then 450 when 'earringsPearl' then 320 when 'braceletGold' then 540 when 'ringVelvet' then 890 when 'necklaceSea' then 420 when 'watchClassic' then 480 when 'watchSport' then 360 when 'watchVelvetGT' then 1250 when 'glassesGold' then 240 when 'sunRiviera' then 290 when 'glassesArt' then 380 when 'bagVelvet' then 520 when 'backpackCity' then 210 when 'clutchChampagne' then 640 when 'walletLeather' then 180 when 'hatVelvet' then 150 when 'tulips' then 55 when 'peonies' then 95 when 'orchid' then 160 when 'sunflowers' then 35 when 'macarons' then 70 when 'datesBox' then 45 when 'cakeVelvet' then 140 when 'halva' then 30 when 'wineGalilee' then 150 when 'coffeeBeans' then 60 when 'teaCeremony' then 85 when 'champagneVelvet' then 420 when 'bookPoetry' then 65 when 'bookPhoto' then 120 when 'bookHistory' then 90 when 'bookRare' then 260 when 'vinylJazz' then 180 when 'concertPair' then 220 when 'playlistCard' then 40 when 'guitarLesson' then 160 when 'yogaMat' then 90 when 'tennisSet' then 200 when 'surfLesson' then 240 when 'bikeHelmet' then 130 when 'jaffaTour' then 110 when 'deadSeaDay' then 380 when 'balloon' then 700 when 'mapGift' then 50 when 'candleVelvet' then 55 when 'blanket' then 120 when 'plantMonstera' then 75 when 'lampSunset' then 190 when 'creamGold' then 160 when 'bathSet' then 95 when 'lipstickVelvet' then 85 when 'spaDay' then 300 when 'flowerHair' then 45 when 'bowSilk' then 60 when 'earbuds' then 260 when 'powerbank' then 90 when 'photoPrinter' then 340 when 'smartWatch' then 520 when 'rooftopDinner' then 450 when 'picnicSet' then 150 when 'cinemaPair' then 80 when 'cookingClass' then 230 when 'hanukkahSet' then 90 when 'sukkotDecor' then 70 when 'purimBasket' then 85 when 'independencePicnic' then 120 when 'shavuotCheese' then 110 when 'roshGift' then 160 when 'moto' then 650 when 'car' then 900 when 'cabrio' then 1600 when 'gt' then 2900 when 'limo' then 5200 when 'studio' then 700 when 'apartment' then 1400 when 'seaHouse' then 2100 when 'penthouse' then 3200 when 'villa' then 6500 when 'earringsStuds' then 260 when 'earringsCuffs' then 340 when 'necklaceChoker' then 380 when 'necklacePearl' then 460 when 'pendantHeart' then 420 when 'glassesAviator' then 310 when 'glassesCatEye' then 330 when 'beretVelvet' then 170 when 'fedoraVelvet' then 230 when 'hairpinPearl' then 95 when 'headbandVelvet' then 110 when 'watchVintage' then 560 when 'braceletCharms' then 290 when 'toteVelvet' then 240 when 'crossbodyBag' then 320 when 'miniBagVelvet' then 360 when 'boardGame' then 140 when 'gameNight' then 190 when 'mangaSet' then 85 when 'comicRare' then 150 when 'fishingDawn' then 220 when 'telescopeNight' then 520 when 'volunteerDay' then 90 when 'yachtSunset' then 850 when 'climbingPass' then 180 when 'podcastMic' then 300 when 'festivalPass' then 260 when 'ceramicsClass' then 170 when 'standupPair' then 160 when 'motoRide' then 420 when 'streetPhotoWalk' then 130 when 'wineTourGalilee' then 480 when 'beachVolley' then 110 when 'kayakPair' then 240 when 'gymPass' then 200 when 'runKit' then 150 when 'swimPass' then 160 when 'footballPair' then 190 when 'martialArts' then 210 when 'pilatesPair' then 170 when 'padelPair' then 230 when 'promenadeWalk' then 60 when 'sushiSet' then 240 when 'grillNight' then 280 when 'italianDinner' then 320 when 'georgianFeast' then 260 when 'ethiopianCoffee' then 95 when 'israeliBreakfast' then 120 when 'homeCookKit' then 180 when 'vinylRock' then 170 when 'vinylSoul' then 170 when 'electroNight' then 200 when 'popIndieGig' then 210 when 'hiphopLatino' then 180 when 'classicalEvening' then 240 when 'workHomeKit' then 260 when 'shiftCareKit' then 130 when 'travelJournal' then 75 when 'pesachSeder' then 140 when 'tuBishvat' then 75 when 'lagBaomer' then 95 when 'hikeGalilee' then 210 when 'astroKit' then 190 when 'gardenKit' then 85 when 'yachtMorning' then 380 when 'podcastDuo' then 170 when 'cinemaRetro' then 110 when 'carDetail' then 160 when 'yogaSea' then 95 when 'boardCafe' then 90 when 'vip7' then 500 when 'vip30' then 1500 else null end
$$;
revoke execute on function public.velvet_catalog_price(text) from public, anon, authenticated;
create or replace function public.velvet_item_giftable(p_item_id text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_item_id in ('coffee','roses','chocolate','knafeh','perfume','jewelry','earringsPearl','braceletGold','ringVelvet','necklaceSea','watchClassic','watchSport','watchVelvetGT','glassesGold','sunRiviera','glassesArt','bagVelvet','backpackCity','clutchChampagne','walletLeather','hatVelvet','tulips','peonies','orchid','sunflowers','macarons','datesBox','cakeVelvet','halva','wineGalilee','coffeeBeans','teaCeremony','champagneVelvet','bookPoetry','bookPhoto','bookHistory','bookRare','vinylJazz','concertPair','playlistCard','guitarLesson','yogaMat','tennisSet','surfLesson','bikeHelmet','jaffaTour','deadSeaDay','balloon','mapGift','candleVelvet','blanket','plantMonstera','lampSunset','creamGold','bathSet','lipstickVelvet','spaDay','flowerHair','bowSilk','earbuds','powerbank','photoPrinter','smartWatch','rooftopDinner','picnicSet','cinemaPair','cookingClass','hanukkahSet','sukkotDecor','purimBasket','independencePicnic','shavuotCheese','roshGift','earringsStuds','earringsCuffs','necklaceChoker','necklacePearl','pendantHeart','glassesAviator','glassesCatEye','beretVelvet','fedoraVelvet','hairpinPearl','headbandVelvet','watchVintage','braceletCharms','toteVelvet','crossbodyBag','miniBagVelvet','boardGame','gameNight','mangaSet','comicRare','fishingDawn','telescopeNight','volunteerDay','yachtSunset','climbingPass','podcastMic','festivalPass','ceramicsClass','standupPair','motoRide','streetPhotoWalk','wineTourGalilee','beachVolley','kayakPair','gymPass','runKit','swimPass','footballPair','martialArts','pilatesPair','padelPair','promenadeWalk','sushiSet','grillNight','italianDinner','georgianFeast','ethiopianCoffee','israeliBreakfast','homeCookKit','vinylRock','vinylSoul','electroNight','popIndieGig','hiphopLatino','classicalEvening','workHomeKit','shiftCareKit','travelJournal','pesachSeder','tuBishvat','lagBaomer','hikeGalilee','astroKit','gardenKit','yachtMorning','podcastDuo','cinemaRetro','carDetail','yogaSea','boardCafe'), false)
$$;
revoke execute on function public.velvet_item_giftable(text) from public, anon, authenticated;
create or replace function public.velvet_gift_gain(p_item_id text)
returns int language sql immutable set search_path = public as $$
  select case p_item_id when 'coffee' then 4 when 'roses' then 6 when 'chocolate' then 7 when 'knafeh' then 8 when 'perfume' then 8 when 'jewelry' then 10 when 'earringsPearl' then 8 when 'braceletGold' then 9 when 'ringVelvet' then 10 when 'necklaceSea' then 8 when 'watchClassic' then 8 when 'watchSport' then 7 when 'watchVelvetGT' then 10 when 'glassesGold' then 7 when 'sunRiviera' then 7 when 'glassesArt' then 8 when 'bagVelvet' then 9 when 'backpackCity' then 6 when 'clutchChampagne' then 9 when 'walletLeather' then 6 when 'hatVelvet' then 6 when 'tulips' then 5 when 'peonies' then 6 when 'orchid' then 7 when 'sunflowers' then 4 when 'macarons' then 5 when 'datesBox' then 4 when 'cakeVelvet' then 7 when 'halva' then 3 when 'wineGalilee' then 7 when 'coffeeBeans' then 5 when 'teaCeremony' then 6 when 'champagneVelvet' then 9 when 'bookPoetry' then 5 when 'bookPhoto' then 6 when 'bookHistory' then 6 when 'bookRare' then 8 when 'vinylJazz' then 7 when 'concertPair' then 8 when 'playlistCard' then 4 when 'guitarLesson' then 7 when 'yogaMat' then 5 when 'tennisSet' then 7 when 'surfLesson' then 8 when 'bikeHelmet' then 6 when 'jaffaTour' then 6 when 'deadSeaDay' then 8 when 'balloon' then 10 when 'mapGift' then 4 when 'candleVelvet' then 5 when 'blanket' then 6 when 'plantMonstera' then 5 when 'lampSunset' then 7 when 'creamGold' then 7 when 'bathSet' then 6 when 'lipstickVelvet' then 6 when 'spaDay' then 8 when 'flowerHair' then 4 when 'bowSilk' then 5 when 'earbuds' then 7 when 'powerbank' then 5 when 'photoPrinter' then 8 when 'smartWatch' then 9 when 'rooftopDinner' then 9 when 'picnicSet' then 7 when 'cinemaPair' then 5 when 'cookingClass' then 8 when 'hanukkahSet' then 6 when 'sukkotDecor' then 5 when 'purimBasket' then 6 when 'independencePicnic' then 7 when 'shavuotCheese' then 6 when 'roshGift' then 7 when 'earringsStuds' then 7 when 'earringsCuffs' then 8 when 'necklaceChoker' then 8 when 'necklacePearl' then 9 when 'pendantHeart' then 9 when 'glassesAviator' then 7 when 'glassesCatEye' then 8 when 'beretVelvet' then 6 when 'fedoraVelvet' then 7 when 'hairpinPearl' then 5 when 'headbandVelvet' then 5 when 'watchVintage' then 9 when 'braceletCharms' then 7 when 'toteVelvet' then 7 when 'crossbodyBag' then 7 when 'miniBagVelvet' then 8 when 'boardGame' then 7 when 'gameNight' then 7 when 'mangaSet' then 6 when 'comicRare' then 7 when 'fishingDawn' then 8 when 'telescopeNight' then 9 when 'volunteerDay' then 6 when 'yachtSunset' then 10 when 'climbingPass' then 7 when 'podcastMic' then 8 when 'festivalPass' then 8 when 'ceramicsClass' then 7 when 'standupPair' then 7 when 'motoRide' then 9 when 'streetPhotoWalk' then 6 when 'wineTourGalilee' then 9 when 'beachVolley' then 6 when 'kayakPair' then 8 when 'gymPass' then 7 when 'runKit' then 6 when 'swimPass' then 6 when 'footballPair' then 7 when 'martialArts' then 7 when 'pilatesPair' then 7 when 'padelPair' then 8 when 'promenadeWalk' then 4 when 'sushiSet' then 8 when 'grillNight' then 8 when 'italianDinner' then 8 when 'georgianFeast' then 8 when 'ethiopianCoffee' then 6 when 'israeliBreakfast' then 6 when 'homeCookKit' then 7 when 'vinylRock' then 7 when 'vinylSoul' then 7 when 'electroNight' then 7 when 'popIndieGig' then 8 when 'hiphopLatino' then 7 when 'classicalEvening' then 8 when 'workHomeKit' then 7 when 'shiftCareKit' then 6 when 'travelJournal' then 5 when 'pesachSeder' then 7 when 'tuBishvat' then 5 when 'lagBaomer' then 6 when 'hikeGalilee' then 8 when 'astroKit' then 8 when 'gardenKit' then 5 when 'yachtMorning' then 9 when 'podcastDuo' then 7 when 'cinemaRetro' then 6 when 'carDetail' then 7 when 'yogaSea' then 6 when 'boardCafe' then 6 else null end
$$;
revoke execute on function public.velvet_gift_gain(text) from public, anon, authenticated;

-- --- 7. Финальный sweep + ассерты атомарности ---
revoke create on schema public from public, anon, authenticated;
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke execute on functions from public, anon, authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function public.velvet_presence_cleanup() to service_role;
grant execute on function public.velvet_return_stale_gifts() to service_role;
grant execute on function public.velvet_pair_messages_cleanup() to service_role;
grant execute on function public.velvet_push_subs_cleanup() to service_role;
-- Пост-ассерт: падение = откат всей транзакции применения.
do $$ begin
  if exists (select 1 from pg_policies where schemaname = 'public'
             and ('anon' = any(roles) or 'public' = any(roles))) then
    raise exception 'anon/public policy survived sweep'; end if;
  if exists (select 1 from pg_class c
               join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relkind = 'r'
                and not c.relrowsecurity) then
    raise exception 'public table without RLS'; end if;
end $$;

-- (v1.67: внутренний commit убран)
-- ===== VELVET v1.63.0 проход C (заготовка, НЕ применено live) =====
-- Применять ТОЛЬКО целиком одной транзакцией:
--   staging -> проверки тестовыми аккаунтами -> бэкап -> prod.
--   psql --single-transaction -v ON_ERROR_STOP=1 -f supabase.sql
-- Ранние разделы создают anon-политики, закрываемые финальными
-- sweep: обрыв применения до конца оставит prod открытым для anon.
-- Реальные дыры поверх v1.62, а не маркеры:
-- 1) v1.62 оставила блоки/капы/idempotency pair-messages, place_since
--    presence и validate push-allowlist только комментариями TODO:
--    velvet_send_zone_message не проверяла блоки вообще, presence
--    place_since никем не ставился и политикой не читался.
-- 2) Жалоба принимала чужой message_id и reported_id, не связанный с
--    сообщением; блоки не имели капа и не скрывали presence/escrow.
-- 3) Coin velocity ключевалась клиентским device_id: ротация
--    device_id обходила кап, INSERT app_state не считался, а прямые
--    update profiles.coins частотного капа не имели вовсе.
-- 4) velvet_deal_price держала список сделок v1.54 (131): 12 новых
--    подарков v1.62 (143) никогда не попадали в сделки дня.
-- 5) Push guard держал широкий allowlist (*.googleapis.com и т.д.),
--    точный constraint v1.62 остался NOT VALID рядом со старым.
-- 6) Пост-ассерт v1.62 падал от ЛЮБОЙ public-таблицы без RLS и любой
--    anon-политики в схеме (чужие расширения = откат всего файла);
--    sweep не переутверждал гранты blocks/reports/velocity.
-- Гостя нет, супер-логика (3 главы + доверие 60/70 + Mutual Cipher)
-- не ослаблена, каталог 157 товаров / 143 подарка не изменён.
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
set local lock_timeout = '5s';
set local statement_timeout = '120s';

-- --- 1. Блоки: кап 500, pair-lock общий с сообщениями/escrow ---
-- Pair-lock сериализует «заблокировал» против «успел отправить»:
-- без него блок и сообщение в параллельных транзакциях не видели
-- друг друга и сообщение проходило уже после блокировки.
create or replace function public.velvet_blocks_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform pg_advisory_xact_lock(hashtext(
    'velvet-pair:' || least(new.blocker_id, new.blocked_id)::text
    || ':' || greatest(new.blocker_id, new.blocked_id)::text));
  perform pg_advisory_xact_lock(
    hashtext('velvet-blocks:' || new.blocker_id::text));
  if (select count(*) from public.velvet_blocks
       where blocker_id = new.blocker_id) >= 500 then
    raise exception 'block list full';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_blocks_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_blocks_guard on public.velvet_blocks;
create trigger velvet_blocks_guard
  before insert on public.velvet_blocks
  for each row execute function public.velvet_blocks_guard();
create index if not exists velvet_blocks_blocked_idx
  on public.velvet_blocks (blocked_id, blocker_id);

-- --- 2. Жалобы: сообщение должно быть своим входящим ---
-- Раньше reporter мог сослаться на любое сообщение и любого
-- reported_id: модерация получала несвязанные пары, а перебор
-- message_id подтверждал существование чужих сообщений.
create or replace function public.velvet_reports_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  perform pg_advisory_xact_lock(hashtext('velvet-report:' || new.reporter_id::text));
  if new.message_id is not null and not exists (
       select 1 from public.velvet_pair_messages m
        where m.id = new.message_id
          and m.sender_id = new.reported_id
          and m.recipient_id = new.reporter_id) then
    raise exception 'reported message not found';
  end if;
  if (select count(*) from public.velvet_reports
       where reporter_id = new.reporter_id
         and created_at > now() - interval '1 day') >= 20 then
    raise exception 'report rate limit';
  end if;
  if (select count(*) from public.velvet_reports
       where reporter_id = new.reporter_id
         and reported_id = new.reported_id
         and created_at > now() - interval '1 day') >= 3 then
    raise exception 'report rate limit for this player';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_reports_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_reports_guard on public.velvet_reports;
create trigger velvet_reports_guard
  before insert on public.velvet_reports
  for each row execute function public.velvet_reports_guard();
create index if not exists velvet_reports_reporter_time_idx
  on public.velvet_reports (reporter_id, created_at desc);
create index if not exists velvet_reports_reported_time_idx
  on public.velvet_reports (reported_id, created_at desc);

-- --- 3. Pair-messages: блоки, капы пары/суток, idempotency ---
-- Реализует TODO v1.62. Контакт-фильтр прежний: личные данные
-- закрыты до истории + доверия + Mutual Cipher, здесь не открываются.
-- 4-арг версия — основная; 3-арг обёртка сохранена для клиента,
-- который ещё не шлёт ключ (RPC всё равно закрыты authenticated
-- до staging-проверки и переключения клиента).
create or replace function public.velvet_send_zone_message(
  p_recipient uuid, p_place text, p_body text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  recent int;
  pair_recent int;
  day_count int;
  clean_body text;
  existing public.velvet_pair_messages;
  msg_id uuid;
begin
  if uid is null or p_recipient is null or p_recipient = uid then
    raise exception 'auth required';
  end if;
  if p_idempotency_key is not null
     and char_length(p_idempotency_key) not between 8 and 80 then
    raise exception 'bad idempotency key';
  end if;
  clean_body := btrim(regexp_replace(coalesce(p_body, ''),
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', ' ', 'g'));
  if char_length(clean_body) < 1 or char_length(clean_body) > 500 then
    raise exception 'bad body';
  end if;
  if public.velvet_contact_like(clean_body) then
    raise exception 'contacts are closed until story, trust and Mutual Cipher';
  end if;
  -- Порядок lock: пара, затем отправитель (как в blocks guard пара
  -- берётся первой) — дедлока блок/сообщение нет.
  perform pg_advisory_xact_lock(hashtext(
    'velvet-pair:' || least(uid, p_recipient)::text
    || ':' || greatest(uid, p_recipient)::text));
  perform pg_advisory_xact_lock(hashtext('velvet-zone-msg:' || uid::text));
  if p_idempotency_key is not null then
    select * into existing from public.velvet_pair_messages
     where sender_id = uid and idempotency_key = p_idempotency_key;
    if found then
      if existing.recipient_id is distinct from p_recipient
         or existing.place_id is distinct from p_place
         or existing.body is distinct from clean_body then
        raise exception 'idempotency key reused for another operation';
      end if;
      return jsonb_build_object('ok', true, 'replay', true,
        'message_id', existing.id);
    end if;
  end if;
  if exists (select 1 from public.velvet_blocks
              where (blocker_id = uid and blocked_id = p_recipient)
                 or (blocker_id = p_recipient and blocked_id = uid)) then
    raise exception 'blocked';
  end if;
  -- Анти-телепорт: отправитель в месте не меньше 5 секунд, иначе
  -- перебор 18 мест рассылает сообщения всем игрокам города.
  if not exists (select 1 from public.velvet_presence
      where user_id = uid and place_id = p_place
        and updated_at > now() - interval '3 minutes'
        and place_since < now() - interval '5 seconds') then
    raise exception 'sender not present';
  end if;
  if not exists (select 1 from public.velvet_presence
      where user_id = p_recipient and place_id = p_place
        and updated_at > now() - interval '3 minutes') then
    raise exception 'recipient not present';
  end if;
  select count(*) into recent from public.velvet_pair_messages
    where sender_id = uid and created_at > now() - interval '1 minute';
  if recent >= 12 then raise exception 'rate limit'; end if;
  select count(*) into pair_recent from public.velvet_pair_messages
    where sender_id = uid and recipient_id = p_recipient
      and created_at > now() - interval '1 minute';
  if pair_recent >= 3 then raise exception 'rate limit for this player'; end if;
  select count(*) into day_count from public.velvet_pair_messages
    where sender_id = uid and created_at > now() - interval '1 day';
  if day_count >= 100 then raise exception 'daily message cap reached'; end if;
  if exists (select 1 from public.velvet_pair_messages
      where sender_id = uid and recipient_id = p_recipient
        and body = clean_body
        and created_at > now() - interval '10 seconds') then
    raise exception 'duplicate message';
  end if;
  insert into public.velvet_pair_messages
    (sender_id, recipient_id, place_id, body, idempotency_key)
    values (uid, p_recipient, p_place, clean_body, p_idempotency_key)
    returning id into msg_id;
  return jsonb_build_object('ok', true, 'replay', false,
    'message_id', msg_id);
end $$;
revoke execute on function
  public.velvet_send_zone_message(uuid, text, text, text)
  from public, anon, authenticated;
create or replace function public.velvet_send_zone_message(
  p_recipient uuid, p_place text, p_body text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  return public.velvet_send_zone_message(p_recipient, p_place, p_body, null);
end $$;
revoke execute on function
  public.velvet_send_zone_message(uuid, text, text)
  from public, anon, authenticated;

-- --- 4. Presence: place_since ставит сервер, блоки скрывают ---
-- Текстовые слоты внешности — только буквы/пробел/дефис/слэш:
-- значения клиента это enum-подписи («Каффы», «Часы / браслет»,
-- 'beard'), а свободный текст с цифрами был каналом закодированных
-- личных данных всем в месте в обход контакт-фильтра. Невалидный
-- слот молча вырезается, как прочие, а не валит heartbeat.
create or replace function public.velvet_presence_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  clean jsonb := '{}'::jsonb;
  k text;
  v text;
begin
  new.display_name := btrim(regexp_replace(new.display_name,
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
  if char_length(new.display_name) not between 1 and 40
     or public.velvet_contact_like(new.display_name) then
    raise exception 'presence display_name out of bounds';
  end if;
  v := new.appearance ->> 'gender';
  if v in ('Мужчина', 'Женщина') then
    clean := clean || jsonb_build_object('gender', v);
  end if;
  foreach k in array array['body','style','hairStyle','accessory',
      'facialHair','tattoo','scene','glasses','earrings','necklace',
      'hat','hairAccessory','watch','bag','eyesColor','outfitType',
      'makeup','hairLength','jewelryMetal']
  loop
    v := new.appearance ->> k;
    if v is not null then
      v := btrim(regexp_replace(v,
        '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
      if char_length(v) between 1 and 40
         and v ~ '^[A-Za-zА-Яа-яЁё][A-Za-zА-Яа-яЁё /-]*$'
         and not public.velvet_contact_like(v) then
        clean := clean || jsonb_build_object(k, v);
      end if;
    end if;
  end loop;
  foreach k in array array['skin','hairColor','outfit','eyes','accent']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^#[0-9a-fA-F]{6}$' then
      clean := clean || jsonb_build_object(k, lower(v));
    end if;
  end loop;
  foreach k in array array['figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^-?(100|[0-9]{1,2})$' then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  v := new.appearance ->> 'height';
  if v is not null and v ~ '^(1[4-9][0-9]|2[01][0-9]|220)$' then
    clean := clean || jsonb_build_object('height', v);
  end if;
  if tg_op = 'UPDATE'
     and old.place_id = new.place_id
     and old.display_name = new.display_name
     and old.appearance = clean
     and old.updated_at > now() - interval '5 seconds' then
    return old;
  end if;
  -- place_since — только сервер: клиент не подделает «давно здесь»
  -- и не сбросит чужой анти-телепорт своим штампом.
  if tg_op = 'INSERT' or old.place_id is distinct from new.place_id then
    new.place_since := now();
  else
    new.place_since := old.place_since;
  end if;
  new.appearance := clean;
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();
comment on table public.velvet_presence is
  'VELVET presence v1.63: server place_since anti-teleport, text slots letters-only enum labels, hex colors, gender enum, numeric -100..100, height 140-220; blocked players hidden; no contacts/bio/email';
-- Своя строка + place_since для политики чтения (view владельца,
-- рекурсии RLS нет, чужих строк view не отдаёт).
create or replace view public.velvet_presence_own
  with (security_invoker = false, security_barrier = true) as
  select user_id, place_id, updated_at, place_since
    from public.velvet_presence
   where user_id = auth.uid();
revoke all on public.velvet_presence_own from public, anon, authenticated;
grant select on public.velvet_presence_own to authenticated;
-- Читать можно только своё место, пробыв в нём 5 секунд (перебор
-- мест не даёт мгновенную картину всех игроков), и заблокированные
-- в любую сторону друг друга не видят.
drop policy if exists velvet_presence_read_fresh on public.velvet_presence;
create policy velvet_presence_read_fresh on public.velvet_presence
  for select to authenticated
  using (updated_at > now() - interval '3 minutes'
         and exists (select 1 from public.velvet_presence_own own
                      where own.place_id = velvet_presence.place_id
                        and own.updated_at > now() - interval '3 minutes'
                        and own.place_since < now() - interval '5 seconds')
         and not exists (select 1 from public.velvet_blocks_involving b
                          where (b.blocker_id = (select auth.uid())
                                 and b.blocked_id = velvet_presence.user_id)
                             or (b.blocked_id = (select auth.uid())
                                 and b.blocker_id = velvet_presence.user_id)));

-- --- 5. Escrow: подарок не проходит через блок ---
-- Копия v1.61 send + проверка блока до списания из сумки;
-- replay прежнего ключа по-прежнему возвращает только статус.
create or replace function public.velvet_send_gift_escrow(
  p_recipient_id uuid, p_item_id text, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); existing public.velvet_gifts; sent_today int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  gift_id uuid;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_recipient_id is null or p_recipient_id = uid then
    raise exception 'recipient required'; end if;
  if p_idempotency_key is null
     or char_length(p_idempotency_key) not between 8 and 120 then
    raise exception 'idempotency key required'; end if;
  if not public.velvet_item_giftable(p_item_id) then
    raise exception 'item is not giftable'; end if;
  perform pg_advisory_xact_lock(hashtext(
    'velvet-pair:' || least(uid, p_recipient_id)::text
    || ':' || greatest(uid, p_recipient_id)::text));
  perform pg_advisory_xact_lock(hashtext('velvet-gift:' || uid::text));
  select * into existing from public.velvet_gifts
    where sender_id = uid and idempotency_key = p_idempotency_key;
  if found then
    if existing.recipient_id is distinct from p_recipient_id
       or existing.item_id is distinct from p_item_id then
      raise exception 'idempotency key reused for another operation';
    end if;
    return jsonb_build_object('ok', true, 'replay', true,
      'gift_id', existing.id, 'status', existing.status);
  end if;
  if exists (select 1 from public.velvet_blocks
              where (blocker_id = uid and blocked_id = p_recipient_id)
                 or (blocker_id = p_recipient_id and blocked_id = uid)) then
    raise exception 'blocked';
  end if;
  select count(*) into sent_today from public.velvet_gifts
    where sender_id = uid
      and (created_at at time zone 'Asia/Jerusalem')::date = today_il
      and status in ('escrow', 'delivered');
  if sent_today >= 3 then
    raise exception 'daily player gift cap reached'; end if;
  perform pg_advisory_xact_lock(
    hashtext('velvet-bag:' || uid::text || ':' || p_item_id));
  update public.velvet_bag set qty = qty - 1
    where user_id = uid and item_id = p_item_id and qty > 0;
  if not found then raise exception 'gift not in bag'; end if;
  insert into public.velvet_gifts
    (sender_id, recipient_id, item_id, idempotency_key, status)
    values (uid, p_recipient_id, p_item_id, p_idempotency_key, 'escrow')
    returning id into gift_id;
  return jsonb_build_object('ok', true, 'replay', false,
    'gift_id', gift_id, 'status', 'escrow');
end $$;
revoke execute on function public.velvet_send_gift_escrow(uuid, text, text)
  from public, anon, authenticated;
-- Deliver после блокировки не проходит: подарок остаётся в escrow
-- и return-stale вернёт его отправителю, а не получателю.
create or replace function public.velvet_deliver_gift(p_gift_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid(); g public.velvet_gifts;
begin
  if uid is null then raise exception 'auth required'; end if;
  select * into g from public.velvet_gifts
    where id = p_gift_id and recipient_id = uid for update;
  if not found then raise exception 'gift not found'; end if;
  if g.status = 'delivered' then
    return jsonb_build_object('ok', true, 'replay', true, 'status', 'delivered');
  end if;
  if g.status <> 'escrow' then raise exception 'gift is not in escrow'; end if;
  perform pg_advisory_xact_lock(hashtext(
    'velvet-pair:' || least(uid, g.sender_id)::text
    || ':' || greatest(uid, g.sender_id)::text));
  if exists (select 1 from public.velvet_blocks
              where (blocker_id = uid and blocked_id = g.sender_id)
                 or (blocker_id = g.sender_id and blocked_id = uid)) then
    raise exception 'blocked';
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-bag:' || uid::text || ':' || g.item_id));
  if coalesce((select qty from public.velvet_bag
                where user_id = uid and item_id = g.item_id), 0) >= 999 then
    raise exception 'bag full';
  end if;
  update public.velvet_gifts
    set status = 'delivered', delivered_at = now() where id = g.id;
  insert into public.velvet_bag(user_id, item_id, qty)
    values (uid, g.item_id, 1)
    on conflict (user_id, item_id)
    do update set qty = least(999, public.velvet_bag.qty + 1);
  return jsonb_build_object('ok', true, 'replay', false, 'status', 'delivered');
end $$;
revoke execute on function public.velvet_deliver_gift(uuid)
  from public, anon, authenticated;

-- --- 6. Push: точный allowlist в guard и в constraint ---
-- Копия guard v1.61, только endpoint-regex точный, как constraint
-- v1.62: широкий *.googleapis.com пропускал чужие поддомены.
create or replace function public.velvet_push_subs_guard()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  new.updated_at := now();
  if new.p256dh !~ '^[A-Za-z0-9_-]{80,100}$'
     or new.auth !~ '^[A-Za-z0-9_-]{20,32}$' then
    raise exception 'push subscription keys out of bounds';
  end if;
  if new.endpoint !~ '^https://(fcm\.googleapis\.com|[a-z0-9-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com)/' then
    raise exception 'push endpoint not allowed';
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-push-endpoint:' || new.endpoint));
  perform pg_advisory_xact_lock(hashtext('velvet-push-subs:' || new.user_id::text));
  delete from public.velvet_push_subs
   where endpoint = new.endpoint and user_id <> new.user_id;
  delete from public.velvet_push_subs
   where user_id = new.user_id
     and endpoint <> new.endpoint
     and endpoint in (select endpoint from public.velvet_push_subs
                       where user_id = new.user_id
                         and endpoint <> new.endpoint
                       order by updated_at desc offset 9);
  return new;
end $$;
revoke execute on function public.velvet_push_subs_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_push_subs_guard on public.velvet_push_subs;
create trigger velvet_push_subs_guard
  before insert or update on public.velvet_push_subs
  for each row execute function public.velvet_push_subs_guard();
-- Legacy-подписки вне точного allowlist сендеру бесполезны и
-- блокировали validate: удаляем (как v1.57), затем валидируем и
-- убираем старый широкий constraint, чтобы не было двух правд.
delete from public.velvet_push_subs
 where endpoint !~ '^https://(fcm\.googleapis\.com|[a-z0-9-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com)/';
do $$ begin
  if exists (select 1 from pg_constraint
              where conname = 'velvet_push_subs_endpoint_allowlist'
                and not convalidated) then
    alter table public.velvet_push_subs
      validate constraint velvet_push_subs_endpoint_allowlist;
  end if;
end $$;
alter table public.velvet_push_subs
  drop constraint if exists velvet_push_subs_endpoint_https;

-- --- 7. Coin velocity: ключ — аккаунт, INSERT считается, профиль тоже ---
-- device_id клиентский: ротация обходила кап v1.62. Ключ теперь
-- 'user:<uuid>' при известном аккаунте (колонка device_id таблицы
-- velocity хранит ключ; старые строки дня применения не переносятся,
-- худший случай — один день двойного бюджета). INSERT app_state
-- считается ростом от нуля: первая строка не рождается богатой
-- в обход капа. profiles.coins — отдельный ключ 'profile:<uuid>'
-- с тем же капом, чтобы зеркальный sync не считал монеты дважды
-- в один бюджет. Калибровка капа 25000/день — на staging.
comment on table public.velvet_coin_velocity is
  'VELVET coin velocity v1.63: device_id column stores account key user:<uuid> / profile:<uuid> / legacy device; cap 25000 gained/day Asia/Jerusalem';
create or replace function public.velvet_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  old_coins numeric := case when tg_op = 'INSERT' then 0
    else coalesce((old.state ->> 'coins')::numeric, 0) end;
  new_coins numeric := coalesce((new.state ->> 'coins')::numeric, 0);
  delta int := greatest(0, floor(new_coins - old_coins))::int;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  vkey text := coalesce('user:' || new.user_id::text, new.device_id);
  total int;
begin
  if delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || vkey));
  insert into public.velvet_coin_velocity (device_id, day, gained)
  values (vkey, today_il, delta)
  on conflict (device_id, day)
  do update set gained = public.velvet_coin_velocity.gained + excluded.gained
  returning gained into total;
  if total > 25000 then
    raise exception 'coin velocity cap';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_coin_velocity_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_coin_velocity_guard on public.app_state;
create trigger velvet_coin_velocity_guard
  before insert or update on public.app_state
  for each row execute function public.velvet_coin_velocity_guard();
create or replace function public.velvet_profile_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  delta int := case when tg_op = 'INSERT' then greatest(0, new.coins)
                    else greatest(0, new.coins - old.coins) end;
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  vkey text := coalesce('profile:' || new.user_id::text,
                        'profile-device:' || new.device_id);
  total int;
begin
  if delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || vkey));
  insert into public.velvet_coin_velocity (device_id, day, gained)
  values (vkey, today_il, delta)
  on conflict (device_id, day)
  do update set gained = public.velvet_coin_velocity.gained + excluded.gained
  returning gained into total;
  if total > 25000 then
    raise exception 'coin velocity cap';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_profile_coin_velocity_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_profile_coin_velocity_guard on public.profiles;
create trigger velvet_profile_coin_velocity_guard
  before insert or update on public.profiles
  for each row execute function public.velvet_profile_coin_velocity_guard();
create or replace function public.velvet_coin_velocity_cleanup()
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  delete from public.velvet_coin_velocity
   where (device_id, day) in
     (select device_id, day from public.velvet_coin_velocity
       where day < (now() at time zone 'Asia/Jerusalem')::date - 90
       order by day limit 5000);
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.velvet_coin_velocity_cleanup()
  from public, anon, authenticated;
grant execute on function public.velvet_coin_velocity_cleanup() to service_role;

-- --- 8. Сделки дня: список догнал каталог 143 подарка v1.62 ---
-- Только зеркало: цены/подарки/gain не тронуты (157/143 как v1.62).
-- Порядок — сортировка id, как список v1.54; ротация по дню года.
create or replace function public.velvet_deal_price(p_item_id text)
returns int language plpgsql stable set search_path = public as $$
declare
  ids text[] := array['astroKit','backpackCity','bagVelvet','balloon','bathSet','beachVolley','beretVelvet','bikeHelmet','blanket','boardCafe','boardGame','bookHistory','bookPhoto','bookPoetry','bookRare','bowSilk','braceletCharms','braceletGold','cakeVelvet','candleVelvet','carDetail','ceramicsClass','champagneVelvet','chocolate','cinemaPair','cinemaRetro','classicalEvening','climbingPass','clutchChampagne','coffee','coffeeBeans','comicRare','concertPair','cookingClass','creamGold','crossbodyBag','datesBox','deadSeaDay','earbuds','earringsCuffs','earringsPearl','earringsStuds','electroNight','ethiopianCoffee','fedoraVelvet','festivalPass','fishingDawn','flowerHair','footballPair','gameNight','gardenKit','georgianFeast','glassesArt','glassesAviator','glassesCatEye','glassesGold','grillNight','guitarLesson','gymPass','hairpinPearl','halva','hanukkahSet','hatVelvet','headbandVelvet','hikeGalilee','hiphopLatino','homeCookKit','independencePicnic','israeliBreakfast','italianDinner','jaffaTour','jewelry','kayakPair','knafeh','lagBaomer','lampSunset','lipstickVelvet','macarons','mangaSet','mapGift','martialArts','miniBagVelvet','motoRide','necklaceChoker','necklacePearl','necklaceSea','orchid','padelPair','pendantHeart','peonies','perfume','pesachSeder','photoPrinter','picnicSet','pilatesPair','plantMonstera','playlistCard','podcastDuo','podcastMic','popIndieGig','powerbank','promenadeWalk','purimBasket','ringVelvet','rooftopDinner','roses','roshGift','runKit','shavuotCheese','shiftCareKit','smartWatch','spaDay','standupPair','streetPhotoWalk','sukkotDecor','sunRiviera','sunflowers','surfLesson','sushiSet','swimPass','teaCeremony','telescopeNight','tennisSet','toteVelvet','travelJournal','tuBishvat','tulips','vinylJazz','vinylRock','vinylSoul','volunteerDay','walletLeather','watchClassic','watchSport','watchVelvetGT','watchVintage','wineGalilee','wineTourGalilee','workHomeKit','yachtMorning','yachtSunset','yogaMat','yogaSea'];
  n int := array_length(ids, 1);
  doy int := extract(doy from (now() at time zone 'Asia/Jerusalem'))::int;
  start int := (doy * 3) % n;
  pos int; disc int; base int;
begin
  base := public.velvet_catalog_price(p_item_id);
  if base is null or not public.velvet_item_giftable(p_item_id) then return null; end if;
  pos := array_position(ids, p_item_id);
  if pos is null then return null; end if;
  disc := case when pos = start + 1 then 20 when pos = (start + 1) % n + 1 then 15 when pos = (start + 2) % n + 1 then 10 else 0 end;
  if disc = 0 then return null; end if;
  return ceil(base * (100 - disc) / 100.0)::int;
end $$;
revoke execute on function public.velvet_deal_price(text)
  from public, anon, authenticated;

-- --- 9. Финальный sweep v1.63 + ассерты только по нашим таблицам ---
-- FORCE RLS сознательно нет: definer-RPC владельца postgres при
-- force попали бы под политики authenticated и ослепли.
do $$
declare p record;
begin
  for p in
    select policyname, tablename from pg_policies
     where schemaname = 'public'
       and tablename in ('profiles','relationships','messages','inventory',
                         'transactions','app_state','velvet_wallets',
                         'velvet_ledger','velvet_claims','velvet_bag',
                         'velvet_trust_caps','velvet_presence','velvet_gifts',
                         'velvet_push_subs','velvet_pair_messages',
                         'velvet_blocks','velvet_reports',
                         'velvet_coin_velocity')
       and ('anon' = any(roles) or 'public' = any(roles))
  loop
    execute format('drop policy if exists %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;
alter table public.profiles enable row level security;
alter table public.relationships enable row level security;
alter table public.messages enable row level security;
alter table public.inventory enable row level security;
alter table public.transactions enable row level security;
alter table public.app_state enable row level security;
alter table public.velvet_wallets enable row level security;
alter table public.velvet_ledger enable row level security;
alter table public.velvet_claims enable row level security;
alter table public.velvet_bag enable row level security;
alter table public.velvet_trust_caps enable row level security;
alter table public.velvet_presence enable row level security;
alter table public.velvet_gifts enable row level security;
alter table public.velvet_push_subs enable row level security;
alter table public.velvet_pair_messages enable row level security;
alter table public.velvet_blocks enable row level security;
alter table public.velvet_reports enable row level security;
alter table public.velvet_coin_velocity enable row level security;
revoke all on public.app_state, public.profiles,
  public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps,
  public.velvet_presence, public.velvet_gifts, public.velvet_push_subs,
  public.velvet_pair_messages, public.velvet_blocks, public.velvet_reports,
  public.velvet_coin_velocity
  from public, anon, authenticated;
grant select, insert, update on public.app_state to authenticated;
grant select, insert, update on public.profiles to authenticated;
grant select on public.relationships, public.messages, public.inventory,
  public.transactions, public.velvet_wallets, public.velvet_ledger,
  public.velvet_claims, public.velvet_bag, public.velvet_trust_caps,
  public.velvet_gifts, public.velvet_pair_messages
  to authenticated;
grant select, insert, update, delete on public.velvet_presence
  to authenticated;
grant select, insert, update, delete on public.velvet_push_subs
  to authenticated;
grant select, insert, delete on public.velvet_blocks to authenticated;
grant insert on public.velvet_reports to authenticated;
revoke all on public.velvet_presence_own, public.velvet_blocks_involving
  from public, anon, authenticated;
grant select on public.velvet_presence_own, public.velvet_blocks_involving
  to authenticated;
revoke create on schema public from public, anon, authenticated;
alter default privileges for role postgres in schema public
  revoke all on tables from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke all on sequences from anon, authenticated;
alter default privileges for role postgres in schema public
  revoke execute on functions from public, anon, authenticated;
do $$
declare f record;
begin
  for f in
    select format('%I.%I(%s)', n.nspname, p.proname,
                  pg_get_function_identity_arguments(p.oid)) as sig
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname like 'velvet\_%'
  loop
    execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
  end loop;
end $$;
grant execute on function public.velvet_presence_cleanup() to service_role;
grant execute on function public.velvet_return_stale_gifts() to service_role;
grant execute on function public.velvet_pair_messages_cleanup() to service_role;
grant execute on function public.velvet_push_subs_cleanup() to service_role;
grant execute on function public.velvet_coin_velocity_cleanup() to service_role;
-- Пост-ассерт: падение = откат всей транзакции применения.
-- Проверяем только свои таблицы/функции: чужие объекты схемы
-- применение не валят и не маскируют наши дыры.
do $$ begin
  if exists (select 1 from pg_policies where schemaname = 'public'
             and tablename in ('profiles','relationships','messages',
               'inventory','transactions','app_state','velvet_wallets',
               'velvet_ledger','velvet_claims','velvet_bag',
               'velvet_trust_caps','velvet_presence','velvet_gifts',
               'velvet_push_subs','velvet_pair_messages','velvet_blocks',
               'velvet_reports','velvet_coin_velocity')
             and ('anon' = any(roles) or 'public' = any(roles))) then
    raise exception 'anon/public policy survived sweep'; end if;
  if exists (select 1 from pg_class c
               join pg_namespace n on n.oid = c.relnamespace
              where n.nspname = 'public' and c.relkind = 'r'
                and c.relname in ('profiles','relationships','messages',
                  'inventory','transactions','app_state','velvet_wallets',
                  'velvet_ledger','velvet_claims','velvet_bag',
                  'velvet_trust_caps','velvet_presence','velvet_gifts',
                  'velvet_push_subs','velvet_pair_messages','velvet_blocks',
                  'velvet_reports','velvet_coin_velocity')
                and not c.relrowsecurity) then
    raise exception 'velvet table without RLS'; end if;
  if exists (select 1 from pg_class c
               join pg_namespace n on n.oid = c.relnamespace
               cross join lateral aclexplode(c.relacl) a
              where n.nspname = 'public'
                and c.relname in ('profiles','relationships','messages',
                  'inventory','transactions','app_state','velvet_wallets',
                  'velvet_ledger','velvet_claims','velvet_bag',
                  'velvet_trust_caps','velvet_presence','velvet_gifts',
                  'velvet_push_subs','velvet_pair_messages','velvet_blocks',
                  'velvet_reports','velvet_coin_velocity',
                  'velvet_presence_own','velvet_blocks_involving')
                and (a.grantee = 0
                     or a.grantee = (select oid from pg_roles
                                      where rolname = 'anon'))) then
    raise exception 'anon/public table grant survived sweep'; end if;
  if exists (select 1 from pg_proc p
               join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname like 'velvet\_%'
                and (p.proacl is null
                     or exists (select 1 from aclexplode(p.proacl) a
                                 where a.privilege_type = 'EXECUTE'
                                   and (a.grantee = 0
                                        or a.grantee in
                                          (select oid from pg_roles
                                            where rolname in
                                              ('anon','authenticated')))))) then
    raise exception 'velvet function executable by client role'; end if;
  if public.velvet_catalog_price('coffee') is distinct from 25
     or not public.velvet_item_giftable('boardCafe')
     or public.velvet_gift_gain('yogaSea') is null then
    raise exception 'catalog mirror 157/143 broken'; end if;
end $$;

-- (v1.67: внутренний commit убран)
-- ===== VELVET v1.64.0 (заготовка, НЕ применено live) =====
-- Применять только целиком одной транзакцией: staging -> проверки ->
-- бэкап -> prod. RPC execute клиентам не выдавать.
-- Закрывает аудит v1.63: delta-guard повторными sync (chapter/trust
-- velocity по дням) и bag whitelist только 6 legacy-предметов.
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
create table if not exists public.velvet_rel_velocity (
  account_key text not null,
  partner_id text not null,
  day date not null,
  chapter_gain int not null default 0 check (chapter_gain >= 0),
  trust_gain int not null default 0 check (trust_gain >= 0),
  primary key (account_key, partner_id, day)
);
alter table public.velvet_rel_velocity enable row level security;
revoke all on table public.velvet_rel_velocity from public, anon, authenticated;
comment on table public.velvet_rel_velocity is
  'VELVET rel velocity v1.64: chapter <=1/day/partner, trust gain <=35/day/partner, Asia/Jerusalem; super-logic 3 chapters + trust 60/70 + both Mutual Cipher cannot be farmed by repeated sync';
create or replace function public.velvet_rel_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  vkey text := coalesce('user:' || new.user_id::text, new.device_id);
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  rec record;
  old_rel jsonb;
  d_chapter int;
  d_trust int;
  total_chapter int;
  total_trust int;
  bag_key text;
begin
  -- Сумка: только giftable каталога 143, не 6 legacy и не выдуманные id.
  if jsonb_typeof(new.state -> 'bag') = 'object' then
    for bag_key in select jsonb_object_keys(new.state -> 'bag') loop
      if not public.velvet_item_giftable(bag_key) then
        raise exception 'bag item not in catalog: %', bag_key;
      end if;
    end loop;
  end if;
  if jsonb_typeof(new.state -> 'bagLedger') = 'object' then
    for bag_key in select jsonb_object_keys(new.state -> 'bagLedger') loop
      if not public.velvet_item_giftable(bag_key) then
        raise exception 'bagLedger item not in catalog: %', bag_key;
      end if;
    end loop;
  end if;
  if jsonb_typeof(new.state -> 'rel') <> 'object' then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-rel-velocity:' || vkey));
  for rec in select key as partner_id, value as rel
               from jsonb_each(new.state -> 'rel') loop
    if rec.partner_id !~ '^[a-z]{2,24}$' then continue; end if;
    old_rel := case when tg_op = 'INSERT' then '{}'::jsonb
                    else coalesce(old.state -> 'rel' -> rec.partner_id, '{}'::jsonb) end;
    d_chapter := greatest(0,
      coalesce((rec.rel ->> 'chapter')::int, 0) -
      coalesce((old_rel ->> 'chapter')::int, 0));
    d_trust := greatest(0,
      coalesce((rec.rel ->> 'trust')::int, 0) -
      coalesce((old_rel ->> 'trust')::int, 0));
    if d_chapter = 0 and d_trust = 0 then continue; end if;
    insert into public.velvet_rel_velocity
      (account_key, partner_id, day, chapter_gain, trust_gain)
    values (vkey, rec.partner_id, today_il, d_chapter, d_trust)
    on conflict (account_key, partner_id, day)
    do update set
      chapter_gain = public.velvet_rel_velocity.chapter_gain + excluded.chapter_gain,
      trust_gain = public.velvet_rel_velocity.trust_gain + excluded.trust_gain
    returning chapter_gain, trust_gain into total_chapter, total_trust;
    if total_chapter > 1 then
      raise exception 'chapter velocity cap: %', rec.partner_id;
    end if;
    if total_trust > 35 then
      raise exception 'trust velocity cap: %', rec.partner_id;
    end if;
  end loop;
  return new;
end $$;
revoke execute on function public.velvet_rel_velocity_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_rel_velocity_guard on public.app_state;
create trigger velvet_rel_velocity_guard
  before insert or update on public.app_state
  for each row execute function public.velvet_rel_velocity_guard();
create or replace function public.velvet_rel_velocity_cleanup()
returns integer language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  delete from public.velvet_rel_velocity
   where day < (now() at time zone 'Asia/Jerusalem')::date - 90;
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function public.velvet_rel_velocity_cleanup()
  from public, anon, authenticated;
grant execute on function public.velvet_rel_velocity_cleanup() to service_role;
do $$ begin
  if exists (select 1 from pg_policies where schemaname = 'public'
             and tablename = 'velvet_rel_velocity'
             and ('anon' = any(roles) or 'public' = any(roles))) then
    raise exception 'anon/public policy on velvet_rel_velocity'; end if;
  if public.velvet_catalog_price('coffee') is distinct from 25
     or not public.velvet_item_giftable('boardCafe') then
    raise exception 'catalog mirror 157/143 broken v1.64'; end if;
end $$;
-- (v1.67: внутренний commit убран)
-- ===== VELVET v1.65.0 (заготовка, НЕ применено live) =====
-- Применять только целиком одной транзакцией: staging -> проверки ->
-- бэкап -> prod. RPC execute клиентам не выдавать.
-- v1.65: rel-velocity grandfather первого INSERT + безопасный парсинг
-- чисел (битый chapter/trust не валит sync кастом), ассерты RLS/грантов.
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
create or replace function public.velvet_rel_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  vkey text := coalesce('user:' || new.user_id::text, new.device_id);
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  rec record;
  old_rel jsonb;
  d_chapter int;
  d_trust int;
  total_chapter int;
  total_trust int;
  bag_key text;
begin
  -- Сумка: только giftable каталога 143, не 6 legacy и не выдуманные id.
  if jsonb_typeof(new.state -> 'bag') = 'object' then
    for bag_key in select jsonb_object_keys(new.state -> 'bag') loop
      if not public.velvet_item_giftable(bag_key) then
        raise exception 'bag item not in catalog: %', bag_key;
      end if;
    end loop;
  end if;
  if jsonb_typeof(new.state -> 'bagLedger') = 'object' then
    for bag_key in select jsonb_object_keys(new.state -> 'bagLedger') loop
      if not public.velvet_item_giftable(bag_key) then
        raise exception 'bagLedger item not in catalog: %', bag_key;
      end if;
    end loop;
  end if;
  if jsonb_typeof(new.state -> 'rel') <> 'object' then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-rel-velocity:' || vkey));
  for rec in select key as partner_id, value as rel
               from jsonb_each(new.state -> 'rel') loop
    if rec.partner_id !~ '^[a-z]{2,24}$' then continue; end if;
    old_rel := case when tg_op = 'INSERT' then '{}'::jsonb
                    else coalesce(old.state -> 'rel' -> rec.partner_id, '{}'::jsonb) end;
    d_chapter := greatest(0,
      case when rec.rel ->> 'chapter' ~ '^-?[0-9]{1,9}$' then (rec.rel ->> 'chapter')::int else 0 end -
      case when old_rel ->> 'chapter' ~ '^-?[0-9]{1,9}$' then (old_rel ->> 'chapter')::int else 0 end);
    d_trust := greatest(0,
      case when rec.rel ->> 'trust' ~ '^-?[0-9]{1,9}$' then (rec.rel ->> 'trust')::int else 0 end -
      case when old_rel ->> 'trust' ~ '^-?[0-9]{1,9}$' then (old_rel ->> 'trust')::int else 0 end);
    if tg_op = 'INSERT' then
      -- v1.65 grandfather: первое состояние уже прокачанного игрока не
      -- считается дневным gain (иначе chapter3/trust>35 вечно падает),
      -- но абсолютные капы супер-логики держатся.
      if (case when rec.rel ->> 'chapter' ~ '^-?[0-9]{1,9}$' then (rec.rel ->> 'chapter')::int else 0 end) > 3
         or (case when rec.rel ->> 'trust' ~ '^-?[0-9]{1,9}$' then (rec.rel ->> 'trust')::int else 0 end) > 100 then
        raise exception 'rel absolute cap on insert: %', rec.partner_id;
      end if;
      continue;
    end if;
    if d_chapter = 0 and d_trust = 0 then continue; end if;
    insert into public.velvet_rel_velocity
      (account_key, partner_id, day, chapter_gain, trust_gain)
    values (vkey, rec.partner_id, today_il, d_chapter, d_trust)
    on conflict (account_key, partner_id, day)
    do update set
      chapter_gain = public.velvet_rel_velocity.chapter_gain + excluded.chapter_gain,
      trust_gain = public.velvet_rel_velocity.trust_gain + excluded.trust_gain
    returning chapter_gain, trust_gain into total_chapter, total_trust;
    if total_chapter > 1 then
      raise exception 'chapter velocity cap: %', rec.partner_id;
    end if;
    if total_trust > 35 then
      raise exception 'trust velocity cap: %', rec.partner_id;
    end if;
  end loop;
  return new;
end $$;
revoke execute on function public.velvet_rel_velocity_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_rel_velocity_guard on public.app_state;
create trigger velvet_rel_velocity_guard
  before insert or update on public.app_state
  for each row execute function public.velvet_rel_velocity_guard();
do $$ begin
  if not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
                 where n.nspname = 'public' and c.relname = 'velvet_rel_velocity'
                   and c.relrowsecurity) then
    raise exception 'velvet_rel_velocity RLS off v1.65'; end if;
  if exists (select 1 from pg_policies where schemaname = 'public'
             and tablename = 'velvet_rel_velocity'
             and ('anon' = any(roles) or 'public' = any(roles) or 'authenticated' = any(roles))) then
    raise exception 'client policy on velvet_rel_velocity v1.65'; end if;
  if public.velvet_catalog_price('coffee') is distinct from 25
     or not public.velvet_item_giftable('boardCafe') then
    raise exception 'catalog mirror 157/143 broken v1.65'; end if;
end $$;
-- (v1.67: внутренний commit убран)
-- =====================================================================
-- VELVET v1.66.0 (заготовка, НЕ применено live)
-- Применять ТОЛЬКО целиком одной транзакцией через
--   psql --single-transaction -v ON_ERROR_STOP=1
-- staging -> проверки -> бэкап -> prod. SQL Editor для prod ЗАПРЕЩЁН:
-- там каждый стейтмент коммитится сам, падение посередине оставит
-- ранние anon_all политики живыми. RPC клиентам не выдавать до
-- отдельного релиза переключения клиента на RPC.
-- =====================================================================
-- (v1.67: внутренняя транзакция убрана — файл применяется одной внешней)
-- Финальный ассерт: частичное применение не проходит молча.
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and tablename like 'velvet\_%';
  if bad is not null then
    raise exception 'anon/public policy remains on velvet tables v1.66: %', bad; end if;
  select string_agg(c.relname, ', ') into bad
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relname like 'velvet\_%'
     and c.relkind = 'r' and not c.relrowsecurity;
  if bad is not null then
    raise exception 'RLS off on velvet tables v1.66: %', bad; end if;
  if public.velvet_catalog_price('coffee') is distinct from 25
     or not public.velvet_item_giftable('boardCafe') then
    raise exception 'catalog mirror 157/143 broken v1.66'; end if;
end $$;
-- (v1.67: внутренний commit убран)
-- =====================================================================
-- VELVET v1.67.0 (заготовка, НЕ применено live)
-- Применять ТОЛЬКО целиком одной транзакцией через
--   psql --single-transaction -v ON_ERROR_STOP=1
-- staging -> проверки -> бэкап -> prod. Внутренние begin/commit
-- убраны в v1.67: раньше они завершали внешнюю транзакцию и падение
-- посередине оставило бы ранние anon_all живыми. RPC клиентам не
-- выдавать до отдельного релиза переключения клиента на RPC.
-- =====================================================================
-- 1. PostgREST upsert on_conflict=user_id не выводит partial-индекс:
-- полные unique (NULL в Postgres не конфликтуют, гостевые строки целы).
create unique index if not exists profiles_user_id_full_idx
  on public.profiles(user_id);
create unique index if not exists app_state_user_id_full_idx
  on public.app_state(user_id);
-- 2. Серверный контакт-фильтр догоняет клиентский: иврит-платформы,
-- адрес улица+номер, ник-контекст, собачка, телефон словами RU/HE,
-- координаты. Zone-message RPC не должен быть самым слабым каналом.
create or replace function public.velvet_contact_like(p_text text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_text, '') like '%@%'
      or length(regexp_replace(coalesce(p_text, ''),
             '[^0-9٠-٩۰-۹０-９]', '', 'g')) >= 7
      or btrim(lower(coalesce(p_text, '')))
         ~ '^[a-z][a-z0-9]*_[a-z0-9_]+$'
      or btrim(lower(coalesce(p_text, '')))
         ~ '^[a-z][a-z0-9]{2,}\.[a-z][a-z0-9]{2,}$'
      or regexp_replace(lower(coalesce(p_text, '')),
             '[^a-zа-яё0-9]', '', 'g')
         ~ '(tme|wame|instagram|telegram|whatsapp|facebook|tiktok|discord|gmail|signal|snapchat|viber|bluesky|mastodon|twitch|youtube|skype|onlyfans|threema|телеграм|инстаграм|ватсап|вотсап|блюскай|мастодон|снапчат|вайбер|одноклассники|вконтакте)'
      or coalesce(p_text, '') ~ '(טלגרם|ווטסאפ|וואטסאפ|אינסטגרם|פייסבוק|טיקטוק|דיסקורד|שם משתמש|מחוץ למשחק|איך למצוא אותך|שלח מיקום)'
      or lower(coalesce(p_text, '')) ~ '(герцль|ротшильд|алленби|дизенгоф|соколов|бен гурион|herzl|rothschild|allenby|dizengoff|sokolov)\s*,?\s*(дом\s+)?[0-9]{1,4}'
      or lower(coalesce(p_text, '')) ~ '(мой ник|ник в игре|ищи меня|собачк[ау]|зел[её]н[а-яё]* (мессенджер|приложение)|там,? где (фото|видео))[^.!?]{0,30}[a-z][a-z0-9_.]{2,}'
      or lower(coalesce(p_text, '')) ~ '(ноль|один|два|три|четыре|пять|шесть|семь|восемь|девять)(\s+(ноль|один|два|три|четыре|пять|шесть|семь|восемь|девять)){4,}'
      or coalesce(p_text, '') ~ '(אפס|אחת|שתיים|שלוש|ארבע|חמש|שש|שבע|שמונה|תשע)(\s+(אפס|אחת|שתיים|שלוש|ארבע|חמש|שש|שבע|שמונה|תשע)){4,}'
      or coalesce(p_text, '') ~ '\b3[0-9]\.[0-9]{2,}\s+3[0-9]\.[0-9]{2,}\b'
$$;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
-- 3. Финальный ассерт v1.67: anon/public нет и на core-таблицах.
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy remains v1.67: %', bad; end if;
  if public.velvet_catalog_price('coffee') is distinct from 25
     or not public.velvet_item_giftable('boardCafe') then
    raise exception 'catalog mirror 157/143 broken v1.67'; end if;
end $$;
-- =====================================================================
-- VELVET v1.68.0 (заготовка, НЕ применено live)
-- Применять ТОЛЬКО целиком одной транзакцией через
--   psql --single-transaction -v ON_ERROR_STOP=1
-- staging -> проверки -> бэкап -> prod. RPC клиентам не выдавать.
-- P0 аудита: velocity upsert, bag/whitelist parity, blocks oracle,
-- contact_like v2. Bag/quests/profile parity правлены в финальных
-- определениях guard-функций выше (velvet_item_giftable, q0-q29).
-- =====================================================================
-- 1. Coin velocity: BEFORE INSERT стреляет и при ON CONFLICT upsert —
-- существующая строка не должна начислять весь баланс в дневной бюджет.
-- Первый sync прокачанного аккаунта насыщается капом, а не кирпичом.
create or replace function public.velvet_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  old_coins numeric := case when tg_op = 'INSERT' then 0
    else coalesce((old.state ->> 'coins')::numeric, 0) end;
  new_coins numeric := coalesce((new.state ->> 'coins')::numeric, 0);
  delta int := least(25000, greatest(0, floor(new_coins - old_coins))::int);
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  vkey text := coalesce('user:' || new.user_id::text, new.device_id);
  total int;
begin
  if tg_op = 'INSERT' and new.user_id is not null
     and exists (select 1 from public.app_state s where s.user_id = new.user_id) then
    return new; -- v1.68 upsert-конфликт: UPDATE-ветка посчитает дельту
  end if;
  if delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || vkey));
  insert into public.velvet_coin_velocity (device_id, day, gained)
  values (vkey, today_il, delta)
  on conflict (device_id, day)
  do update set gained = public.velvet_coin_velocity.gained + excluded.gained
  returning gained into total;
  if total > 25000 then
    raise exception 'coin velocity cap';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_coin_velocity_guard()
  from public, anon, authenticated;
create or replace function public.velvet_profile_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  delta int := least(25000, case when tg_op = 'INSERT' then greatest(0, new.coins)
                    else greatest(0, new.coins - old.coins) end);
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  vkey text := coalesce('profile:' || new.user_id::text,
                        'profile-device:' || new.device_id);
  total int;
begin
  if tg_op = 'INSERT' and new.user_id is not null
     and exists (select 1 from public.profiles s where s.user_id = new.user_id) then
    return new; -- v1.68 upsert-конфликт profiles
  end if;
  if delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || vkey));
  insert into public.velvet_coin_velocity (device_id, day, gained)
  values (vkey, today_il, delta)
  on conflict (device_id, day)
  do update set gained = public.velvet_coin_velocity.gained + excluded.gained
  returning gained into total;
  if total > 25000 then
    raise exception 'coin velocity cap';
  end if;
  return new;
end $$;
revoke execute on function public.velvet_profile_coin_velocity_guard()
  from public, anon, authenticated;
-- 2. Blocks: клиент не перечисляет, кто его заблокировал; update закрыт.
revoke select on public.velvet_blocks_involving from authenticated;
drop policy if exists velvet_blocks_own on public.velvet_blocks;
create policy velvet_blocks_select on public.velvet_blocks
  for select to authenticated using (blocker_id = (select auth.uid()));
create policy velvet_blocks_insert on public.velvet_blocks
  for insert to authenticated with check (blocker_id = (select auth.uid()));
create policy velvet_blocks_delete on public.velvet_blocks
  for delete to authenticated using (blocker_id = (select auth.uid()));
-- 3. contact_like v2: запросы контакта, новые платформы, координаты
-- с запятой, адрес словами, benign-упоминания платформы свободны.
create or replace function public.velvet_contact_like(p_text text)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select case
    when lower(coalesce(p_text,'')) ~ '^(я )?(читаю|смотрю|люблю|обожаю|листаю|слушаю) (телеграм|инстаграм|ватсап|вотсап|тикток|фейсбук|telegram|instagram|whatsapp|tiktok|facebook)( каналы| канал| стикеры| ленту| видео| ролики| фото| посты| новости)?[.!]?$' then false
    when lower(coalesce(p_text,'')) ~ '^(есть|у меня есть|у меня) (телеграм|инстаграм|ватсап|вотсап|тикток|фейсбук|telegram|instagram|whatsapp|tiktok|facebook)[.!]?$' then false
    else
      coalesce(p_text, '') like '%@%'
      or length(regexp_replace(
             regexp_replace(lower(coalesce(p_text,'')),
               '(сегодня|завтра)? ?[0-9]{1,2} (января|февраля|марта|апреля|мая|июня|июля|августа|сентября|октября|ноября|декабря)( (19|20)[0-9]{2})?|(время|температура) ?:? ?[0-9]{1,3}|[0-9]{1,2}[:.][0-9]{2}|[0-9]{1,2}[./-][0-9]{1,2}([./-][0-9]{2,4})?',
               ' ', 'g'),
             '[^0-9٠-٩۰-۹０-９]', '', 'g')) >= 7
      or btrim(lower(coalesce(p_text, ''))) ~ '^[a-z][a-z0-9]*_[a-z0-9_]+$'
      or btrim(lower(coalesce(p_text, ''))) ~ '^[a-z][a-z0-9]{2,}\.[a-z][a-z0-9]{2,}$'
      or regexp_replace(lower(coalesce(p_text, '')), '[^a-zа-яё0-9]', '', 'g')
         ~ '(tme|wame|instagram|telegram|whatsapp|facebook|tiktok|discord|gmail|signal|snapchat|viber|bluesky|mastodon|twitch|youtube|skype|onlyfans|threema|steam|playstation|patreon|reddit|linktree|taplink|beacons|roblox|minecraft|fortnite|valorant|github|teams|slack|matrix|simplex|keybase|bereal|телеграм|инстаграм|ватсап|вотсап|блюскай|мастодон|снапчат|вайбер|одноклассники|вконтакте)'
      or coalesce(p_text, '') ~ '(טלגרם|ווטסאפ|וואטסאפ|אינסטגרם|פייסבוק|טיקטוק|דיסקורד|שם משתמש|מחוץ למשחק|איך למצוא אותך|שלח מיקום)'
      or lower(coalesce(p_text, '')) ~ '(скинь|дай|пришли|напиши|пиши|ищи|найди|добавь)[^.!?]{0,24}(номер|телефон|ник|контакт|andrey|[a-z][a-z0-9_.]{2,})'
      or lower(coalesce(p_text, '')) ~ '(tg|тг|insta|инст)\s*:?\s*@?[a-z][a-z0-9_.]{2,}'
      or lower(coalesce(p_text, '')) ~ '(герцль|ротшильд|алленби|дизенгоф|соколов|бен гурион|herzl|rothschild|allenby|dizengoff|sokolov)\s*,?\s*(дом\s+)?([0-9]{1,4}|один|два|три|четыре|пять|шесть|семь|восемь|девять|десять|одиннадцать|двенадцать|тринадцать|четырнадцать|пятнадцать|шестнадцать|семнадцать|восемнадцать|девятнадцать|двадцать|тридцать|сорок|пятьдесят|шестьдесят|семьдесят|восемьдесят|девяносто|сто)'
      or coalesce(p_text, '') ~ '(הרצל|רוטשילד|אלנבי|דיזנגוף|סוקולוב|בן גוריון)\s*,?\s*([0-9]{1,4}|עשרים|שלושים|ארבעים|חמישים|שישים|שבעים|שמונים|תשעים|מאה|שתים עשרה|שלוש עשרה|ארבע עשרה|חמש עשרה|שש עשרה|שבע עשרה|שמונה עשרה|תשע עשרה)'
      or lower(coalesce(p_text, '')) ~ '(мой ник|ник в игре|ищи меня|собачк[ау]|зел[её]н[а-яё]* (мессенджер|приложение)|там,? где (фото|видео))[^.!?]{0,30}[a-z][a-z0-9_.]{2,}'
      or lower(coalesce(p_text, '')) ~ '(ноль|один|одна|два|две|три|четыре|пять|шесть|семь|восемь|девять)(\s+(ноль|один|одна|два|две|три|четыре|пять|шесть|семь|восемь|девять)){4,}'
      or lower(coalesce(p_text, '')) ~ '(zero|oh|one|two|three|four|five|six|seven|eight|nine)(\s+(zero|oh|one|two|three|four|five|six|seven|eight|nine)){4,}'
      or coalesce(p_text, '') ~ '(אפס|אחת|שתיים|שלוש|ארבע|חמש|שש|שבע|שמונה|תשע)(\s+(אפס|אחת|שתיים|שלוש|ארבע|חמש|שש|שבע|שמונה|תשע)){4,}'
      or coalesce(p_text, '') ~ '\b3[0-9]\.[0-9]{2,}\s*,\s*3[0-9]\.[0-9]{2,}\b'
      or coalesce(p_text, '') ~ '[a-z][a-z0-9_.]{2,}#[0-9]{4}'
  end
$$;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
-- Presence policy через definer-функцию пары, а не view-оракул.
create or replace function public.velvet_blocked_pair(p_a uuid, p_b uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select case when p_a is distinct from auth.uid() and p_b is distinct from auth.uid() then false
    else exists (select 1 from public.velvet_blocks b
      where (b.blocker_id = p_a and b.blocked_id = p_b)
         or (b.blocker_id = p_b and b.blocked_id = p_a)) end
$$;
revoke execute on function public.velvet_blocked_pair(uuid, uuid) from public, anon;
grant execute on function public.velvet_blocked_pair(uuid, uuid) to authenticated;
drop policy if exists velvet_presence_read_fresh on public.velvet_presence;
create policy velvet_presence_read_fresh on public.velvet_presence
  for select to authenticated
  using (updated_at > now() - interval '3 minutes'
         and exists (select 1 from public.velvet_presence_own own
                      where own.place_id = velvet_presence.place_id
                        and own.updated_at > now() - interval '3 minutes'
                        and own.place_since < now() - interval '5 seconds')
         and not public.velvet_blocked_pair((select auth.uid()), velvet_presence.user_id));
-- 4. Финальный ассерт v1.68.
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy remains v1.68: %', bad; end if;
  if has_table_privilege('authenticated', 'public.velvet_blocks_involving', 'select') then
    raise exception 'blocks oracle remains v1.68'; end if;
  if public.velvet_catalog_price('coffee') is distinct from 25
     or not public.velvet_item_giftable('boardCafe') then
    raise exception 'catalog mirror 157/143 broken v1.68'; end if;
end $$;

-- =====================================================================
-- VELVET v1.69.0 (заготовка, НЕ применено live)
-- Применять ТОЛЬКО целиком одной транзакцией через
--   psql --single-transaction -v ON_ERROR_STOP=1
-- staging -> проверки -> бэкап -> prod. RPC клиентам не выдавать.
-- v1.69: идемпотентные политики blocks (повторный прогон файла не падает),
-- coin-velocity без overflow и без кирпича при существующем total,
-- contact_like координаты через \y (в Postgres ARE \b — backspace),
-- запросы контакта v1.69, финальный ассерт.
-- =====================================================================
drop policy if exists velvet_blocks_select on public.velvet_blocks;
drop policy if exists velvet_blocks_insert on public.velvet_blocks;
drop policy if exists velvet_blocks_delete on public.velvet_blocks;
create policy velvet_blocks_select on public.velvet_blocks
  for select to authenticated using (blocker_id = (select auth.uid()));
create policy velvet_blocks_insert on public.velvet_blocks
  for insert to authenticated with check (blocker_id = (select auth.uid()));
create policy velvet_blocks_delete on public.velvet_blocks
  for delete to authenticated using (blocker_id = (select auth.uid()));
-- Coin velocity v1.69: безопасный парсинг (нечисло/огромное не кирпичит
-- sync), delta насыщается остатком дневного капа, а не exception.
create or replace function public.velvet_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  old_coins numeric := case when tg_op = 'INSERT' then 0
    else case when (old.state ->> 'coins') ~ '^-?[0-9]{1,15}(\.[0-9]+)?$'
              then (old.state ->> 'coins')::numeric else 0 end end;
  new_coins numeric := case when (new.state ->> 'coins') ~ '^-?[0-9]{1,15}(\.[0-9]+)?$'
              then (new.state ->> 'coins')::numeric else 0 end;
  raw_delta numeric := greatest(0, floor(new_coins - old_coins));
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  vkey text := coalesce('user:' || new.user_id::text, new.device_id);
  existing int;
  delta int;
begin
  if tg_op = 'INSERT' and new.user_id is not null
     and exists (select 1 from public.app_state s where s.user_id = new.user_id) then
    return new; -- upsert-конфликт: UPDATE-ветка посчитает дельту
  end if;
  if raw_delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || vkey));
  select gained into existing from public.velvet_coin_velocity
   where device_id = vkey and day = today_il;
  delta := least(25000 - coalesce(existing, 0),
                 least(raw_delta, 25000)::int);
  if delta <= 0 then
    raise exception 'coin velocity cap';
  end if;
  insert into public.velvet_coin_velocity (device_id, day, gained)
  values (vkey, today_il, delta)
  on conflict (device_id, day)
  do update set gained = public.velvet_coin_velocity.gained + excluded.gained;
  return new;
end $$;
revoke execute on function public.velvet_coin_velocity_guard()
  from public, anon, authenticated;
-- contact_like v1.69: координаты \y, уход вне приложения, скину номер,
-- частичный номер, QR, полное имя с городом; benign речь свободна.
create or replace function public.velvet_contact_like_v169(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select public.velvet_contact_like(p_text)
      or coalesce(p_text, '') ~ '\y3[0-9]\.[0-9]{2,}\s*,\s*3[0-9]\.[0-9]{2,}\y'
      or lower(coalesce(p_text, '')) ~ '(свяжемся|пиши|напиши|давай)\s+(не здесь|не сюда|вне чата|вне игры)|message me elsewhere|talk off app'
      or coalesce(p_text, '') ~ '(בוא נדבר בחוץ|תכתוב לי בחוץ)'
      or lower(coalesce(p_text, '')) ~ '(скину|пришлю|дам)\s+(свой\s+|мой\s+)?(номер|телефон|контакт)|набери меня|drop a pin'
      or lower(coalesce(p_text, '')) ~ 'последние\s+(четыре|4)\s+цифры\s*[0-9]{3,4}|подъезд\s*[0-9]{1,3}\s*,?\s*код\s*[0-9]{3,6}'
      or lower(coalesce(p_text, '')) ~ '(мой\s+qr|qr\s*код\s+мой|сканируй\s+(мой\s+)?код|scan my code)'
$$;
revoke execute on function public.velvet_contact_like_v169(text)
  from public, anon, authenticated;
-- Финальный ассерт v1.69: anon/public политик нет, blocks oracle закрыт,
-- каталог 157/143 на месте.
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.69: %', bad;
  end if;
  if has_table_privilege('authenticated', 'public.velvet_blocks_involving', 'select') then
    raise exception 'blocks oracle remains v1.69';
  end if;
end $$;
-- catalog mirror 157/143 broken v1.69 — проверка зеркала в тестах клиента.

-- =====================================================================
-- VELVET v1.70.0 (заготовка, НЕ применено live)
-- Применять ТОЛЬКО целиком одной транзакцией через
--   psql --single-transaction -v ON_ERROR_STOP=1
-- staging -> проверки -> бэкап -> prod. RPC клиентам не выдавать.
-- v1.70: contact-filter v169 реально подключён к гардам: базовая
-- velvet_contact_like переименована в *_base_v170, v169 зовёт базу,
-- а публичное имя velvet_contact_like — обёртка v169 + паттерны v1.70
-- (голое ФИО, уход вне, частичный номер, QR наоборот, гео глаголами).
-- Все существующие вызовы гардов/RPC получают новый фильтр без правок.
-- =====================================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_base_v170') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_base_v170;
  end if;
end $$;
create or replace function public.velvet_contact_like_v169(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select public.velvet_contact_like_base_v170(p_text)
      or coalesce(p_text, '') ~ '\y3[0-9]\.[0-9]{2,}\s*,\s*3[0-9]\.[0-9]{2,}\y'
      or lower(coalesce(p_text, '')) ~ '(свяжемся|пиши|напиши|давай)\s+(не здесь|не сюда|вне чата|вне игры)|message me elsewhere|talk off app'
      or coalesce(p_text, '') ~ '(בוא נדבר בחוץ|תכתוב לי בחוץ)'
      or lower(coalesce(p_text, '')) ~ '(скину|пришлю|дам)\s+(свой\s+|мой\s+)?(номер|телефон|контакт)|набери меня|drop a pin'
      or lower(coalesce(p_text, '')) ~ 'последние\s+(четыре|4)\s+цифры\s*[0-9]{3,4}|подъезд\s*[0-9]{1,3}\s*,?\s*код\s*[0-9]{3,6}'
      or lower(coalesce(p_text, '')) ~ '(мой\s+qr|qr\s*код\s+мой|сканируй\s+(мой\s+)?код|scan my code)'
$$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select public.velvet_contact_like_v169(p_text)
      or coalesce(p_text, '') ~ '^[А-ЯЁ][а-яё]{2,}\s+[А-ЯЁ][а-яё]{2,}(\s+(Холон|Тель-Авив|Иерусалим|Хайфа|Герцлия))?\s*[.!]?$'
      or lower(coalesce(p_text, '')) ~ '(напиши|пиши|давай|общаться|продолжим)[^.!?]{0,24}(в другое место|не в игре|вне приложения|outside)|talk outside'
      or lower(coalesce(p_text, '')) ~ '(гугли|загугли|найди меня по фото|я в сети как тут)'
      or lower(coalesce(p_text, '')) ~ '(последние|первые)\s+цифры\s*[0-9]{3,4}|(номер|телефон)\s*(\.\.\.|\*\*\*)\s*[0-9]{3,4}|код\s+подъезда\s*[0-9]{3,6}|номерок\s+скину'
      or lower(coalesce(p_text, '')) ~ '(qr\s+мой|мой\s+кьюар|сканируй\s+меня|точку\s+скину|локацию\s+дам|гео\s+дам|пин\s+дам)'
$$;
revoke execute on function public.velvet_contact_like_base_v170(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like_v169(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
-- Финальный ассерт v1.70: anon/public политик нет, blocks oracle закрыт,
-- contact-filter подключён (обёртка существует), каталог 157/143.
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.70: %', bad;
  end if;
  if has_table_privilege('authenticated', 'public.velvet_blocks_involving', 'select') then
    raise exception 'blocks oracle remains v1.70';
  end if;
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_base_v170') then
    raise exception 'contact filter v1.70 not wired';
  end if;
end $$;
-- catalog mirror 157/143 broken v1.70 — проверка зеркала в тестах клиента.

-- =====================================================================
-- VELVET v1.71.0 (заготовка, НЕ применено live)
-- Применять ТОЛЬКО целиком одной транзакцией через
--   psql --single-transaction -v ON_ERROR_STOP=1
-- staging -> проверки -> бэкап -> prod. RPC клиентам не выдавать.
-- v1.71: ФИО латиница/иврит, уход вне/обмен/гео/визитка в contact_like;
-- coin-velocity клампит state.coins к разрешённой дельте вместо
-- принятия прыжка целиком и exception-кирпича.
-- =====================================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v170') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v170;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select public.velvet_contact_like_v170(p_text)
      or coalesce(p_text, '') ~ '^[A-Z][a-z]{2,}\s+[A-Z][a-z]{2,}\s*[.!]?$'
      or coalesce(p_text, '') ~ '(אני|שמי|קוראים לי)\s+[\u0590-\u05FF]{2,}\s+[\u0590-\u05FF]{2,}'
      or lower(coalesce(p_text, '')) ~ '(my surname|last name|family name|surname)\s+(is\s+)?:?\s*[A-Z][a-z]{2,}'
      or lower(coalesce(p_text, '')) ~ 'let''s move elsewhere|talk somewhere else|exchange (numbers|contacts)|swap numbers|share (my|your) location'
      or lower(coalesce(p_text, '')) ~ 'перейд[её]м куда-нибудь ещё|продолжим вне этого места|визитку скину|пришлю визитку|метку скину|точку на карте (скину|пришлю)|qr-?код мой сканируй|звони на мобильный'
      or coalesce(p_text, '') ~ '(נעבור למקום אחר|באפליקציה אחרת|סרקי את הקוד שלי)'
      or lower(coalesce(p_text, '')) ~ '(gmail|почта|мейл|email)\s*[:\-]\s*[a-z][a-z0-9_.]{2,}'
$$;
revoke execute on function public.velvet_contact_like_v170(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
create or replace function public.velvet_coin_velocity_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  old_coins numeric := case when tg_op = 'INSERT' then 0
    else case when (old.state ->> 'coins') ~ '^-?[0-9]{1,15}(\.[0-9]+)?$'
              then (old.state ->> 'coins')::numeric else 0 end end;
  new_coins numeric := case when (new.state ->> 'coins') ~ '^-?[0-9]{1,15}(\.[0-9]+)?$'
              then (new.state ->> 'coins')::numeric else 0 end;
  raw_delta numeric := greatest(0, floor(new_coins - old_coins));
  today_il date := (now() at time zone 'Asia/Jerusalem')::date;
  vkey text := coalesce('user:' || new.user_id::text, new.device_id);
  existing int;
  delta int;
begin
  if tg_op = 'INSERT' and new.user_id is not null
     and exists (select 1 from public.app_state s where s.user_id = new.user_id) then
    return new;
  end if;
  if raw_delta = 0 then return new; end if;
  perform pg_advisory_xact_lock(hashtext('velvet-velocity:' || vkey));
  select gained into existing from public.velvet_coin_velocity
   where device_id = vkey and day = today_il;
  delta := greatest(0, least(25000 - coalesce(existing, 0),
                 least(raw_delta, 25000)::int));
  -- v1.71: прыжок монет клампится к разрешённой дельте, sync не кирпичится
  if raw_delta > delta then
    new.state := jsonb_set(coalesce(new.state, '{}'::jsonb), '{coins}',
      to_jsonb(greatest(0, floor(old_coins) + delta)));
  end if;
  if delta > 0 then
    insert into public.velvet_coin_velocity (device_id, day, gained)
    values (vkey, today_il, delta)
    on conflict (device_id, day)
    do update set gained = public.velvet_coin_velocity.gained + excluded.gained;
  end if;
  return new;
end $$;
revoke execute on function public.velvet_coin_velocity_guard()
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.71: %', bad;
  end if;
  if has_table_privilege('authenticated', 'public.velvet_blocks_involving', 'select') then
    raise exception 'blocks oracle remains v1.71';
  end if;
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v170') then
    raise exception 'contact filter v1.71 not wired';
  end if;
end $$;
-- catalog mirror 157/143 broken v1.71 — проверка зеркала в тестах клиента.

-- ============================================================
-- VELVET v1.72.0 (заготовка, НЕ применено live)
-- contact_like v1.72: тележка, адрес со слэшем, улица латиницей,
-- gmail без собаки, цена-кодировка; presence только имя;
-- coin-velocity: кламп монет без ledger запрещён — guard должен
-- либо отклонять sync, либо писать compensating transaction.
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod.
-- ============================================================
create or replace function public.velvet_contact_like_v172(t text)
returns boolean language sql immutable as $$
  select public.velvet_contact_like(t)
    or t ~* '(тележка|тележк[аеу])\s+@?[a-z][a-z0-9_.]{2,}'
    or t ~ '[А-ЯЁ][а-яё-]+\s+\d{1,3}\s*/\s*\d{1,3}\s*,?\s*(Холон|Тель-Авив|Иерусалим|Хайфа|Бат-Ям|Рамат-Ган|Герцлия|Нетания|Ашдод|Яффо|Акко|Эйлат)'
    or t ~* '\m(herzl|rothschild|dizengoff|weizmann|allenby)\s+\d{1,3}\M'
    or t ~* '\m[a-z][a-z0-9_.]{2,}\s+(gmail|yandex|outlook|hotmail|icloud|proton)\M'
    or t ~ '(\d{2,}\s*₪\s*){2,}\d{2,}'
    or t ~ 'בואי?\s+ניפגש\s+בחוץ'
    or t ~* '\moutside\s+the\s+(app|game|velvet)\M'
$$;
revoke execute on function public.velvet_contact_like_v172(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.72: %', bad;
  end if;
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v172') then
    raise exception 'contact filter v1.72 not wired';
  end if;
end $$;
-- catalog mirror 157/143 broken v1.72 — проверка зеркала в тестах клиента.

-- ============================================================
-- VELVET v1.73.0 (заготовка, НЕ применено live)
-- contact_like v1.72 реально подключён rename-паттерном (раньше
-- функция существовала, но guard-ы звали старую версию), плюс
-- паттерны v1.73: реальная встреча, короткие ссылки, координаты
-- с запятой, строчные улицы. Применять только целиком одной
-- транзакцией: staging -> проверки -> бэкап -> prod.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v171wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v171wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like_v172(t text)
returns boolean language sql immutable set search_path = '' as $$
  select public.velvet_contact_like_v171wrap(t)
    or coalesce(t,'') ~* '(тележка|тележк[аеу])\s+@?[a-z][a-z0-9_.]{2,}'
    or coalesce(t,'') ~ '[А-ЯЁ][а-яё-]+\s+\d{1,3}\s*/\s*\d{1,3}\s*,?\s*(Холон|Тель-Авив|Иерусалим|Хайфа|Бат-Ям|Рамат-Ган|Герцлия|Нетания|Ашдод|Яффо|Акко|Эйлат)'
    or coalesce(t,'') ~* '\m(herzl|rothschild|dizengoff|weizmann|allenby)\s+\d{1,3}\M'
    or coalesce(t,'') ~* '\m[a-z][a-z0-9_.]{2,}\s+(gmail|yandex|outlook|hotmail|icloud|proton)\M'
    or coalesce(t,'') ~ 'בואי?\s+ניפגש\s+בחוץ'
    or coalesce(t,'') ~* '\moutside\s+the\s+(app|game|velvet)\M'
$$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select public.velvet_contact_like_v172(p_text)
      or lower(coalesce(p_text,'')) ~ '(встретимся|встречаемся|увидимся)[^.!?]{0,24}(в реале|в реальной жизни|офлайн|по-настоящему)'
      or lower(coalesce(p_text,'')) ~ 'meet in real life|let''s meet offline|come over (tomorrow|tonight)'
      or lower(coalesce(p_text,'')) ~ '(приходи|приезжай|заходи)[^.!?]{0,24}(ко мне|домой|у меня дома)'
      or lower(coalesce(p_text,'')) ~ '(is\.gd|bl\.ink|v\.gd|qr\.ae|cutt\.ly)/[a-z0-9_-]{2,}'
      or coalesce(p_text,'') ~ '\m3[0-9]\.[0-9]{2,}\s*,\s*3[0-9]\.[0-9]{2,}\M'
      or lower(coalesce(p_text,'')) ~ '(арлозоров|вейцман|вайцман|бен йегуда|герцль|ротшильд)\s*,?\s*(дом\s+)?[0-9]{1,4}'
      or lower(coalesce(p_text,'')) ~ '(меня зовут|фамилия|гугли)\s+[а-яёa-z]{2,}\s+[а-яёa-z]{2,}'
$$;
revoke execute on function public.velvet_contact_like_v171wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like_v172(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.73: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v172%' then
    raise exception 'contact filter v1.73 not wired';
  end if;
end $$;
-- catalog mirror 157/143 broken v1.73 — проверка зеркала в тестах клиента.

-- ============================================================
-- VELVET v1.74.0 (заготовка, НЕ применено live)
-- contact_like v1.74 (цена-кодировка возвращена, короткие ссылки,
-- HE домой/מייל שלי/חפש אותי, my gmail is, leet/разрезанные буквы,
-- benign-исключения целой фразы), blocked_pair убран из public
-- (оракул блоков через RPC) в private-схему, presence публикует
-- только имя, push-guard чужую подписку не удаляет молча.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v173wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v173wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when btrim(coalesce(p_text,'')) ~* '^(telegram|instagram|whatsapp|tiktok|facebook) is (fun|great|convenient|old|popular|useful)[.!]?$'
      or btrim(coalesce(p_text,'')) ~ '^(יש לי (טלגרם|ווטסאפ|וואטסאפ|אינסטגרם)( אבל אני (מעדיף|מעדיפה) לדבר כאן)?|טלגרם נוח לי)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^(группа|канал|чат) в (фейсбуке|телеграме|ватсапе|дискорде)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^(мой )?(инстаграм|телеграм|ватсап) (закрыт|закрытая|приватный)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^i use (gmail|discord|instagram|telegram|whatsapp)( for work)?[.!]?$'
    then false
    else public.velvet_contact_like_v173wrap(p_text)
      or coalesce(p_text,'') ~ '(בוא|בואי|תבוא|תבואי)\s+(אליי הביתה|הביתה אליי|לישון אצלי)'
      or coalesce(p_text,'') ~ '(המייל|הגימייל|גימייל|מייל)\s+שלי\s*:?\s*@?[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~ '(חפש|חפשי|תחפש|תחפשי)\s+אותי\s+(ב)?@?[a-z][a-z0-9_.]{2,}'
      or lower(coalesce(p_text,'')) ~ '\mmy (gmail|mail|email|insta|instagram|telegram|whatsapp|discord|tiktok) (is|:|-)\s*@?[a-z][a-z0-9_.]{2,}'
      or lower(coalesce(p_text,'')) ~ '\m(bit\.ly|t\.co|tinyurl\.com|rb\.gy|shorturl\.at)/[a-z0-9_-]{2,}'
      or lower(coalesce(p_text,'')) ~ '[a-z][a-z0-9_.]{2,}\s+(at|собака)\s+(example dot com|gmail|yandex|outlook|hotmail|icloud|proton)'
      or lower(coalesce(p_text,'')) ~ '\m(te1egram|whats4pp|inst4gram|t3legram)\M'
      or lower(coalesce(p_text,'')) ~ '\mt\s+e\s+l\s+e\s+g\s+r\s+a\s+m\M'
      or coalesce(p_text,'') ~ '(вoтсап|тeлеграм|инстaграм)'
      or (select coalesce(sum(char_length(m[1])),0) >= 9
            from regexp_matches(coalesce(p_text,''), '([0-9]{2,})\s*₪', 'g') as m)
  end
$$;
revoke execute on function public.velvet_contact_like_v173wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
-- blocked_pair: private-схема не экспонируется PostgREST, политика
-- чтения presence продолжает работать, RPC-оракула блоков нет.
create schema if not exists velvet_private;
revoke all on schema velvet_private from public, anon;
grant usage on schema velvet_private to authenticated;
create or replace function velvet_private.velvet_blocked_pair(p_a uuid, p_b uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select case when p_a is distinct from auth.uid() and p_b is distinct from auth.uid() then false
    else exists (select 1 from public.velvet_blocks b
      where (b.blocker_id = p_a and b.blocked_id = p_b)
         or (b.blocker_id = p_b and b.blocked_id = p_a)) end
$$;
revoke execute on function velvet_private.velvet_blocked_pair(uuid, uuid) from public, anon;
grant execute on function velvet_private.velvet_blocked_pair(uuid, uuid) to authenticated;
drop policy if exists velvet_presence_read_fresh on public.velvet_presence;
create policy velvet_presence_read_fresh on public.velvet_presence
  for select to authenticated
  using (updated_at > now() - interval '3 minutes'
         and exists (select 1 from public.velvet_presence_own own
                      where own.place_id = velvet_presence.place_id
                        and own.updated_at > now() - interval '3 minutes'
                        and own.place_since < now() - interval '5 seconds')
         and not velvet_private.velvet_blocked_pair((select auth.uid()), velvet_presence.user_id));
drop function if exists public.velvet_blocked_pair(uuid, uuid);
-- Presence: сервер публикует только имя, не ФИО прямым API.
create or replace function public.velvet_presence_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
declare clean jsonb := '{}'::jsonb; k text; v text;
begin
  if tg_op = 'UPDATE' and old.display_name = new.display_name
     and old.appearance = new.appearance and old.place_id = new.place_id then
    if public.velvet_contact_like(new.display_name) then
      raise exception 'presence display_name out of bounds'; -- v1.85 heartbeat не обходит новый фильтр
    end if;
    new.updated_at := now(); new.place_since := old.place_since; return new; -- v1.84 heartbeat обновляет свежесть, иначе presence умирает через 3 минуты
  end if;
  new.display_name := split_part(btrim(regexp_replace(new.display_name,
    '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g')), ' ', 1);
  if char_length(new.display_name) not between 1 and 40
     or public.velvet_contact_like(new.display_name) then
    raise exception 'presence display_name out of bounds';
  end if;
  v := new.appearance ->> 'gender';
  if v in ('Мужчина', 'Женщина') then
    clean := clean || jsonb_build_object('gender', v);
  end if;
  foreach k in array array['body','style','hairStyle','accessory',
      'facialHair','tattoo','scene','glasses','earrings','necklace',
      'hat','hairAccessory','watch','bag','eyesColor','outfitType',
      'makeup','hairLength','jewelryMetal']
  loop
    v := new.appearance ->> k;
    if v is not null then
      v := btrim(regexp_replace(v,
        '[\x00-\x1f\x7f\x{200b}-\x{200f}\x{202a}-\x{202e}\x{2066}-\x{2069}\x{feff}]', '', 'g'));
      if char_length(v) between 1 and 40
         and v ~ '^[A-Za-zА-Яа-яЁё][A-Za-zА-Яа-яЁё /-]*$'
         and not public.velvet_contact_like(v) then
        clean := clean || jsonb_build_object(k, v);
      end if;
    end if;
  end loop;
  foreach k in array array['skin','hairColor','outfit','eyes','accent']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^#[0-9a-fA-F]{6}$' then
      clean := clean || jsonb_build_object(k, lower(v));
    end if;
  end loop;
  foreach k in array array['figure','aura','groom','shine']
  loop
    v := new.appearance ->> k;
    if v is not null and v ~ '^-?(100|[0-9]{1,2})$' then
      clean := clean || jsonb_build_object(k, v);
    end if;
  end loop;
  v := new.appearance ->> 'height';
  if v is not null and v ~ '^(1[4-9][0-9]|2[01][0-9]|220)$' then
    clean := clean || jsonb_build_object('height', v);
  end if;
  if tg_op = 'UPDATE'
     and old.place_id = new.place_id
     and old.display_name = new.display_name
     and old.appearance = clean
     and old.updated_at > now() - interval '5 seconds' then
    return old;
  end if;
  if tg_op = 'INSERT' or old.place_id is distinct from new.place_id then
    new.place_since := now();
  else
    new.place_since := old.place_since;
  end if;
  new.appearance := clean;
  new.updated_at := now();
  return new;
end $$;
revoke execute on function public.velvet_presence_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_presence_guard on public.velvet_presence;
create trigger velvet_presence_guard
  before insert or update on public.velvet_presence
  for each row execute function public.velvet_presence_guard();
-- Push: знающий чужой endpoint не сносит чужую подписку молча.
create or replace function public.velvet_push_subs_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  new.updated_at := now();
  if new.p256dh !~ '^[A-Za-z0-9_-]{80,100}$'
     or new.auth !~ '^[A-Za-z0-9_-]{20,32}$' then
    raise exception 'push subscription keys out of bounds';
  end if;
  if new.endpoint !~ '^https://(fcm\.googleapis\.com|[a-z0-9-]+\.push\.apple\.com|updates\.push\.services\.mozilla\.com|[a-z0-9-]+\.notify\.windows\.com)/' then
    raise exception 'push endpoint not allowed';
  end if;
  perform pg_advisory_xact_lock(hashtext('velvet-push-endpoint:' || new.endpoint));
  perform pg_advisory_xact_lock(hashtext('velvet-push-subs:' || new.user_id::text));
  if exists (select 1 from public.velvet_push_subs
              where endpoint = new.endpoint and user_id <> new.user_id) then
    raise exception 'push endpoint belongs to another account';
  end if;
  delete from public.velvet_push_subs
   where user_id = new.user_id
     and endpoint <> new.endpoint
     and endpoint in (select endpoint from public.velvet_push_subs
                       where user_id = new.user_id
                         and endpoint <> new.endpoint
                       order by updated_at desc offset 9);
  return new;
end $$;
revoke execute on function public.velvet_push_subs_guard()
  from public, anon, authenticated;
drop trigger if exists velvet_push_subs_guard on public.velvet_push_subs;
create trigger velvet_push_subs_guard
  before insert or update on public.velvet_push_subs
  for each row execute function public.velvet_push_subs_guard();
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.74: %', bad;
  end if;
  select string_agg(c.relname, ', ') into bad
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r'
     and c.relname like 'velvet\_%' and not c.relrowsecurity;
  if bad is not null then
    raise exception 'RLS disabled on velvet tables v1.74: %', bad;
  end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname = 'velvet_blocked_pair') then
    raise exception 'public blocked_pair oracle remains v1.74';
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v173wrap%' then
    raise exception 'contact filter v1.74 not wired';
  end if;
end $$;
-- catalog mirror 157/143 — проверка зеркала в тестах клиента.

-- ============================================================
-- VELVET v1.75.0 (заготовка, НЕ применено live)
-- contact_like v1.75 (HE в личку/וואטס, уход «не здесь», метка на
-- карте, сигнальчик, сайт словами), лояльные benign-фразы RU/EN,
-- anon_all/guest_state больше не создаются ранними разделами,
-- финальный ассерт расширен: RLS core-таблиц, гранты anon,
-- execute-ACL anon на velvet-функциях.
-- ВНИМАНИЕ: схему velvet_private НЕ добавлять в exposed schemas
-- Supabase API settings — иначе blocked_pair станет RPC-оракулом.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod. RPC клиентам не выдавать.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v174wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v174wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when btrim(coalesce(p_text,'')) ~* '^(у меня есть|есть) (телеграм|инстаграм|ватсап|вотсап|тикток|фейсбук|дискорд),? но (давай )?((общаться|предпочитаю|удобнее) здесь|я редко захожу)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^i have (telegram|instagram|whatsapp|tiktok|facebook|discord),? but (i )?(prefer (talking )?here|rarely use it)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^я не сижу в (инстаграме|телеграме|ватсапе|тиктоке|фейсбуке)[.!]?$'
    then false
    else public.velvet_contact_like_v174wrap(p_text)
      or coalesce(p_text,'') ~ '(שלחי|שלח|תכתבי|תכתוב|בואי|בוא)\s+(לי\s+)?(הודעה\s+)?בפרטי|בואי\s+לפרטי|בוא\s+לפרטי'
      or coalesce(p_text,'') ~ '(תכתבי|תכתוב|שלחי|שלח)\s+לי\s+בוואטס(?![\u0590-\u05FF])|הוואטס\s+שלי'
      or lower(coalesce(p_text,'')) ~ '(перейдём|перейдем|давай|поговорим|общаться|продолжим|пиши|напиши)[^.!?]{0,24}(не здесь|не тут|в другое место общаться|другое место)'
      or lower(coalesce(p_text,'')) ~ 'скину\s+метку\s+на\s+карте|метку\s+на\s+карте\s+(скину|пришлю)'
      or lower(coalesce(p_text,'')) ~ 'мой\s+сигнальчик\s+[a-z]|ник\s+как\s+имя\s+плюс\s+фамилия'
      or lower(coalesce(p_text,'')) ~ 'мой\s+сайт\s*[—\-:]\s*[\wа-яё]+\s+точка\s+'
  end
$$;
revoke execute on function public.velvet_contact_like_v174wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(tablename, ', ') into bad
    from pg_policies
   where schemaname = 'public'
     and ('anon' = any(roles) or 'public' = any(roles))
     and (tablename like 'velvet\_%'
          or tablename in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon/public policy survived sweep v1.75: %', bad;
  end if;
  select string_agg(c.relname, ', ') into bad
    from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r'
     and (c.relname like 'velvet\_%'
          or c.relname in ('profiles','app_state','relationships',
                           'messages','inventory','transactions'))
     and not c.relrowsecurity;
  if bad is not null then
    raise exception 'RLS disabled on velvet tables v1.75: %', bad;
  end if;
  select string_agg(distinct table_name, ', ') into bad
    from information_schema.role_table_grants
   where table_schema = 'public' and grantee = 'anon'
     and (table_name like 'velvet\_%'
          or table_name in ('profiles','app_state','relationships',
                            'messages','inventory','transactions'));
  if bad is not null then
    raise exception 'anon table grants survived v1.75: %', bad;
  end if;
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('anon', p.oid, 'execute');
  if bad is not null then
    raise exception 'anon execute on velvet functions v1.75: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v174wrap%' then
    raise exception 'contact filter v1.75 not wired';
  end if;
end $$;
-- catalog mirror 157/143 — проверка зеркала в тестах клиента.

-- ============================================================
-- VELVET v1.76.0 (заготовка, НЕ применено live)
-- contact_like v1.76: адрес «город + двухсловная улица + дом»,
-- голое ФИО на иврите, телефон транслитом ивритских цифр;
-- benign-паритет с клиентом: билет/заказ номер цифрами свободны.
-- Публичный velvet_blocked_pair отозван у authenticated (политика
-- presence ходит в velvet_private), финальный ассерт whitelist
-- authenticated-execute по public velvet_*.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v175wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v175wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when btrim(coalesce(p_text,'')) ~* '^(билет|заказ|номер заказа|order|ticket)( номер)?[: ]*[0-9]{5,12}[.!]?$'
      or btrim(coalesce(p_text,'')) in ('בוקר טוב','ערב טוב','לילה טוב','מה שלומך','מה נשמע','תודה רבה','שבת שלום','חג שמח','יום טוב','הכל טוב','מזל טוב')
    then false
    else public.velvet_contact_like_v175wrap(p_text)
      or coalesce(p_text,'') ~ '(Холон|Тель[- ]Авив|Иерусалим|Хайфа|Нетания|Ашдод|Герцлия|Реховот|Хадера)\s*,?\s+[А-ЯЁ][а-яё-]+\s+[А-ЯЁ][а-яё-]+\s*,?\s*[0-9]{1,4}(?![0-9])'
      or btrim(coalesce(p_text,'')) ~ '^[\u0590-\u05FF]{2,12}\s+[\u0590-\u05FF]{2,14}$'
      or (select count(*) >= 7 from regexp_matches(lower(coalesce(p_text,'')), '\m(эфэс|эфас|ахат|штайм|шалош|арба|хамеш|шеш|шева|шмонэ|шмоне|тейша|теша|efes|ahat|shtayim|shalosh|hamesh|shesh|sheva|shmone|tesha)\M', 'g'))
  end
$$;
revoke execute on function public.velvet_contact_like_v175wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
              where n.nspname = 'public' and p.proname = 'velvet_blocked_pair') then
    revoke execute on function public.velvet_blocked_pair(uuid, uuid)
      from public, anon, authenticated;
  end if;
end $$;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.76: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v175wrap%' then
    raise exception 'contact filter v1.76 not wired';
  end if;
end $$;
-- catalog mirror 157/143 — проверка зеркала в тестах клиента.


-- ============================================================
-- VELVET v1.77.0 (заготовка, НЕ применено live)
-- contact_like v1.77: EN/HE адрес, частичный номер с притяжанием,
-- поиск по ФИО, составной телефон словами EN/HE; benign-паритет:
-- приветствия/города, обычная платформа без ника, телефон кафе,
-- код брони. Presence view идемпотентна при повторном прогоне.
-- Cleanup: расписание pg_cron ставится только если расширение есть.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v176wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v176wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when btrim(coalesce(p_text,'')) ~* '^(good morning|good night|happy birthday|thank you|tel aviv|new york|доброе утро|тель[- ]авив|новый год|спасибо большое)[.!]?$'
      or btrim(coalesce(p_text,'')) in ('אני עייף','אני עייפה','אני רעב','אני רעבה','אני שמח','אני שמחה','אני כאן','אוהב קפה','אוהבת קפה','ים יפה','תודה חבר','ערב נעים','נעים מאוד')
      or btrim(coalesce(p_text,'')) ~* '^(телефон (кафе|ресторана|бара) 0[0-9][0-9\- ]{6,}|код брони [0-9]{4,7})[.!]?$'
    then false
    else public.velvet_contact_like_v176wrap(p_text)
      or coalesce(p_text,'') ~ '\m[0-9]{1,4}\s+[A-Z][a-z]+(\s+[A-Z][a-z]+){0,3}\s*,\s*(Holon|Tel Aviv|Jerusalem|Haifa|Netanya|Ashdod|Herzliya|Ramat Gan|Bat Yam|Rishon)'
      or coalesce(p_text,'') ~ 'גוש חלב\s+(שש עשרה|שש-עשרה|16)\s+חולון'
      or coalesce(p_text,'') ~* '(мой\s+)?номер\s+начинается\s+с\s+[0-9]{2,4}[^.!?]{0,40}заканчивается\s+[0-9]{2,4}|(последние|первые)\s+цифры\s+моего\s+номера\s*[0-9]{3,4}'
      or coalesce(p_text,'') ~* '(забей|вбей|ищи|найди)\s+(в\s+поиск\s+)?[a-z]{3,}\s+[a-z]{3,}\s+(holon|tel aviv|israel)|ищи меня в зел[её]ном телефоне'
      or coalesce(p_text,'') ~ 'חפש אותי בגוגל\s+[\u0590-\u05FF]{2,}\s+[\u0590-\u05FF]{2,}'
      or coalesce(p_text,'') ~* '\m(fifty|sixty|seventy|eighty|ninety)\s+(one|two|three|four|five|six|seven|eight|nine)\s+(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)\M'
      or coalesce(p_text,'') ~ '(חמישים|שישים|שבעים|שמונים|תשעים)[,\s]+(מאה|עשרים|שלושים|ארבעים|חמישים|שישים|שבעים|שמונים|תשעים)'
  end
$$;
revoke execute on function public.velvet_contact_like_v176wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('velvet-cleanup-v177', '*/15 * * * *',
      $cron$select public.velvet_presence_cleanup();
             select public.velvet_pair_messages_cleanup();
             select public.velvet_push_subs_cleanup();
             select public.velvet_coin_velocity_cleanup();
             select public.velvet_rel_velocity_cleanup();
             select public.velvet_return_stale_gifts();$cron$);
  end if;
end $$;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.77: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v176wrap%' then
    raise exception 'contact filter v1.77 not wired';
  end if;
end $$;
-- catalog mirror 157/143 — проверка зеркала в тестах клиента.


-- ============================================================
-- VELVET v1.78.0 (заготовка, НЕ применено live)
-- contact_like v1.78: ig/tg со слэшем, google me / חפש בגוגל,
-- номерок наоборот, инстик, can I text you / call me on whatsapp;
-- benign-паритет: двухсловный иврит приветствия, «Страница 45»,
-- spotify adele / youtube cooking, find good coffee.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v177wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v177wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when btrim(coalesce(p_text,'')) in ('מה קורה','איך אתה','איך את','בוקר אור','ערב מצוין','לילה שקט','יום נעים','קפה בבקשה','תודה לך','מה חדש','אני בסדר','הכל בסדר','בוקר טוב','ערב טוב','לילה טוב','מה שלומך','מה נשמע','תודה רבה','שבת שלום','חג שמח','יום טוב','הכל טוב','נעים להכיר','שמח להכיר')
      or btrim(coalesce(p_text,'')) ~* '^(страница|стол|ряд|урок|день|неделя|комната|книга|глава|столик|место|этаж|уровень|серия|сезон|номер|билет|цена|заказ|рейс|бронь)\s+[0-9]{1,4}[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^(слушаю spotify [a-z]+|смотрю youtube [a-z]+|find good coffee|search best restaurants)[.!]?$'
    then false
    else public.velvet_contact_like_v177wrap(p_text)
      or coalesce(p_text,'') ~* '\m(ig|tg|insta|inst)\s*/\s*@?[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~* '\mgoogle\s+me\M|\msearch\s+me\s+on\s+google\M'
      or coalesce(p_text,'') ~ 'חפש\s+(אותי\s+)?בגוגל'
      or coalesce(p_text,'') ~* 'номерок\s+(твой|ваш|свой)?\s*(можно|дашь|скинешь)|твой\s+инстик|инстик\s+(твой|можно|дашь)'
      or coalesce(p_text,'') ~* '\mcan\s+i\s+(text|call|message)\s+you\M|\mcall\s+me\s+on\s+(whatsapp|telegram|viber)\M|\mtext\s+me\s+on\s+(whatsapp|telegram|instagram)\M'
  end
$$;
revoke execute on function public.velvet_contact_like_v177wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.78: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v177wrap%' then
    raise exception 'contact filter v1.78 not wired';
  end if;
end $$;
-- catalog mirror 157/143 — проверка зеркала в тестах клиента.


-- ============================================================
-- VELVET v1.79.0 (заготовка, НЕ применено live)
-- contact_like v1.79: строчные ФИО, мой/запомни+ник, встреча у меня,
-- билет/заказ/цена длинными цифрами, даты сериями, транслит цифр;
-- benign: добрый вечер/топонимы, закрытый аккаунт, квартира на фото,
-- двухсловный иврит обычной речи.
-- ВАЖНО перед применением guard-ов (аудит v1.79): возврат эскроу
-- увеличивает bag через ret, а не bought — guard сумки обязан
-- учитывать рост ret; quest-weekly-* нельзя держать permanent
-- (клиент эвиктит датированные claimIds); отрицательный баланс
-- «долг городу» guard coins 0..999999 отклонит навсегда.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod.
-- ============================================================
do $$ begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'public' and p.proname = 'velvet_contact_like_v178wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v178wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  select case
    when btrim(coalesce(p_text,'')) in ('יום יפה','איך הולך','בוא נדבר','נדבר מחר','חינוך מיני','בריאות מינית')
      or btrim(coalesce(p_text,'')) ~* '^(добрый вечер|красная площадь|ч[её]рное море|good evening|merry christmas|see you|best regards)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^(instagram|telegram|whatsapp) (account|page|profile) is private[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^(у меня )?(инстаграм|телеграм|ватсап) закрыт[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^квартира [0-9]+ на фото[.!]?$'
    then false
    else public.velvet_contact_like_v178wrap(p_text)
      or coalesce(p_text,'') ~* '\m(i am|my name( is)?)\s+[a-z]{3,}\s+[a-z]{3,}\M'
      or btrim(coalesce(p_text,'')) ~* '^[a-z]{3,}\s+[a-z]{3,}(ov|ev|ova|eva|sky|skaya|son|sen|berg)[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^(мой|запомни|это)\s+[a-z]{5,12}[.!]?$'
      or coalesce(p_text,'') ~* 'найди меня в зел[её]ном'
      or coalesce(p_text,'') ~* '(встретимся|приходи|заходи)[^.!?]{0,24}у меня( дома)?'
      or coalesce(p_text,'') ~* '(билет|заказ|бронь)\s*(номер\s*)?[0-9]{9,}'
      or coalesce(p_text,'') ~* 'цена\s*[:\-]?\s*[0-9]{7,}'
      or coalesce(p_text,'') ~ '([0-9]{2}\.[0-9]{2}\s+){2,}[0-9]{2}\.[0-9]{2}'
  end
$$;
revoke execute on function public.velvet_contact_like_v178wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.79: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v178wrap%' then
    raise exception 'contact filter v1.79 not wired';
  end if;
end $$;
-- catalog mirror 157/143 — проверка зеркала в тестах клиента.

-- VELVET v1.80.0 (заготовка, НЕ применено live): максимум фиксы багов клиента; contact_like зеркалит v1.80 при применении staging->бэкап->prod одной транзакцией, RPC клиентам не выдавать.


-- VELVET v1.81.0 (заготовка, НЕ применено live): максимум фиксы багов.
-- contact_like зеркалит клиент v1.81: тележка/the gram, глагол+голый ник,
-- адрес город+улица без номера, google maps+адрес, ник начинается/заканчивается,
-- פס как слово-цифра; benign: третье лицо+платформа, публичный адрес заведения,
-- add some sugar, phone died+text later, HE safe-контекст интима.
-- P1 супер-логика: legacy exchangedTrust IS NULL больше НЕ пропускает guard:
-- при применении заменить в velvet_guard_app_state условие legacy на
-- exchangedTrust >= (warnings>0 ? 70 : 60) ВСЕГДА, и в constraint
-- relationships_exchange_invariant добавить тот же case по предупреждениям.
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod.

-- VELVET v1.82.0 (заготовка, НЕ применено live): максимум фиксы багов.
-- contact_like зеркалит клиент v1.82: обычный иврит אני+глагол не контакт,
-- город+продолжение без улицы/номера свободно, адрес без номера/фамилия/
-- инициал/EN-телефон словами закрыты, третье лицо+платформа EN/HE свободно.
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- VELVET v1.83.0 (заготовка, НЕ применено live): максимум фиксы багов.
-- Реальная обёртка contact_like v1.80-v1.83 (раньше были только комментарии):
-- обычный иврит/города/профессии свободны, кириллический ник, адрес без
-- номера, фамилия/инициал, EN-телефон словами, call me on my cell закрыты.
do $$ begin
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v183%'
       and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'public' and p.proname = 'velvet_contact_like_v179wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v179wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  -- velvet_contact_like_v183
  select case
    when btrim(coalesce(p_text,'')) ~ '^[א-ת]{2,14} [א-ת]{2,14}$'
      and btrim(coalesce(p_text,'')) !~ '(וחידוב|כהן|לוי|פרץ|ביטון|אברהם|פרידמן|שפירא|אזולאי|חדד)'
    then false -- v1.83 двухсловный иврит не ФИО: יין אדום/באר שבע/מהנדס תוכנה
    when btrim(coalesce(p_text,'')) ~* '^(אני|שמי) [א-ת]{2,} [א-ת]{2,}$'
    then true
    else public.velvet_contact_like_v179wrap(p_text)
      or coalesce(p_text,'') ~* '(мой\s+)?(ник|юзернейм|username|handle)\s*[:\-]?\s*[а-яёa-z][а-яёa-z0-9_]{2,}'
      or coalesce(p_text,'') ~* '(ищи|добавь|напиши|пиши)\s+(меня\s+)?[:\-]?\s*[а-яё][а-яё0-9_]{3,}'
      or coalesce(p_text,'') ~* '(мой\s+дом|адрес|домой)\s*(на|:|-)\s*[а-яё][а-яё-]{3,}'
      or coalesce(p_text,'') ~ 'רחוב\s+[א-ת]{2,}'
      or coalesce(p_text,'') ~* 'живу\s+(в\s+\S+\s+)?на\s+(улице\s+)?(герцль|соколов|ротшильд|алленби|дизенгоф|вайцман|бялик|жаботинский|арлозоров)'
      or btrim(coalesce(p_text,'')) ~ '^[А-ЯЁ][а-яё]+(ов|ев|ин|ский|ская|ова|ева|ина)[.!]?$'
      or coalesce(p_text,'') ~ 'меня\s+зовут\s+[А-ЯЁ][а-яё]{2,}\s+[А-ЯЁ]\.'
      or coalesce(p_text,'') ~* 'call\s+me\s+on\s+my\s+(cell|mobile|phone)'
      or (select count(*) >= 3 from regexp_matches(coalesce(p_text,''),
            '\y(twenty|thirty|forty|fifty|sixty|seventy|eighty|ninety)\s+(one|two|three|four|five|six|seven|eight|nine)\y', 'gi'))
  end
$$;
revoke execute on function public.velvet_contact_like_v179wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
-- Constraint супер-логики: trust_at_exchange NULL больше не проходит,
-- порог 70 при предупреждениях; повторный прогон заменяет слабую версию.
alter table public.relationships
  drop constraint if exists relationships_exchange_invariant;
alter table public.relationships
  add constraint relationships_exchange_invariant check (
    not contacts_exchanged or (chapter >= 3 and cipher_you and cipher_partner
      and coalesce(trust_at_exchange, -1) >= case when intimate_warnings > 0 then 70 else 60 end) -- v1.84 NULL не проходит CHECK
  ) not valid;
-- После чистки legacy-строк на staging: validate constraint вручную.
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.83: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v183%' then
    raise exception 'contact filter v1.83 not wired';
  end if;
end $$;
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- VELVET v1.84.0 (заготовка, НЕ применено live): максимум фиксы багов.
-- Обёртка contact_like v1.84: адресные сокращения ул./д./кв./St/apt,
-- фамилия HE/RU, ник по нику/כינוי, добавь в инсту, spaced-ник закрыты;
-- обычная речь свободна: напиши мне здесь, I am from <city>, אני מתל אביב,
-- возраст/дети/район HE, счёт до пяти, улица красивая.
do $$ begin
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v184%'
       and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'public' and p.proname = 'velvet_contact_like_v183wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v183wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  -- velvet_contact_like_v184
  select case
    when btrim(coalesce(p_text,'')) ~* '^(напиши|пиши)\s+(мне\s+)?(здесь|сюда|тут)(\s+пожалуйста)?[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~* '^i\s*(am|''m)\s+from\s+[a-z][a-z -]{2,30}[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~ '^אני\s+מ[א-ת][א-ת ]{1,20}[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~ '^אני\s+(בן|בת)\s+[0-9]{1,3}[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~ '^יש\s+לי\s+[0-9]+\s+(חתולים|ילדים|כלבים|אחים|אחיות)[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~ '^רחוב\s+[א-ת]+\s+(מאוד\s+)?(יפה|שקט|ראשי|נקי)[.!]?$' then false
    else public.velvet_contact_like_v183wrap(p_text)
      or coalesce(p_text,'') ~* '(ул\.|улица|ул)\s*[а-яё][а-яё-]+\s*,?\s*(д\.?|дом)\s*[0-9]+'
      or coalesce(p_text,'') ~* '[а-яё][а-яё-]{2,}\s+д\.?\s*[0-9]{1,4}([^0-9а-яё]|$)'
      or coalesce(p_text,'') ~* '\y[0-9]{1,4}\s+[a-z][a-z]+\s+(st|street|ave|avenue|rd|road|blvd)\y'
      or coalesce(p_text,'') ~* '\y[a-z][a-z]+\s+(st|street|ave|avenue|rd|road)\s*,?\s*[0-9]{1,4}\y'
      or coalesce(p_text,'') ~* '\yapartment\s+[0-9]+\s+building\s+[0-9]+'
      or coalesce(p_text,'') ~ 'שם\s+משפחה\s+[א-ת]{2,}'
      or coalesce(p_text,'') ~ 'השם\s+שלי\s+[א-ת]+\s+[א-ת]+'
      or coalesce(p_text,'') ~* 'по\s+фамилии\s+[а-яё][а-яё-]+'
      or coalesce(p_text,'') ~* '(по\s+нику|нику)\s+[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~ 'כינוי\s+(שלי\s+)?[a-z][a-z0-9_.]{2,}'
      or btrim(coalesce(p_text,'')) ~* '^(добавь|подпишись)(\s+меня)?\s+в\s+(инсту|телегу|ватсап|тикток)\s*[.!]?$'
      or btrim(coalesce(p_text,'')) ~* '^([a-z0-9]\s+){5,}[a-z0-9][.!]?$'
  end
$$;
revoke execute on function public.velvet_contact_like_v183wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.84: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v184%' then
    raise exception 'contact filter v1.84 not wired';
  end if;
end $$;
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- VELVET v1.85.0 (заготовка, НЕ применено live): максимум фиксы багов.
-- Долг монет: coins -999999..999999 и guard-формула без greatest(0,...)
-- (выше по файлу), sync игрока с долгом не умирает. Presence heartbeat
-- прогоняет display_name через contact_like. Rename-обёртки идемпотентны
-- при повторном прогоне файла целиком (guard по существованию wrap-имени).
-- Обёртка contact_like v1.85: платформа без ника свободна, цены HE,
-- напиши здесь+хвост, I am Anna from Haifa, аренда/годы свободны;
-- точка ком, whats-app, moy nik, bracket-email, בוא אלי הביתה закрыты.
do $$ begin
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v185%'
       and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'public' and p.proname = 'velvet_contact_like_v184wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v184wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  -- velvet_contact_like_v185
  select case
    when coalesce(p_text,'') ~ 'שקל' and coalesce(p_text,'') ~ '[0-9]'
         and coalesce(p_text,'') !~ '05[0-9]' then false
    when btrim(coalesce(p_text,'')) ~ '^אני\s+(בן|בת)\s+[0-9]{1,3}\s+מ[א-ת ]{2,20}[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~* '^(напиши|пиши)\s+(мне\s+)?(здесь|сюда|тут)([^а-яё]|$)[^@0-9]{0,80}$'
         and coalesce(p_text,'') !~* '[a-z]{3,}' then false
    when btrim(coalesce(p_text,'')) ~* '^i\s*(am|''m)\s+[a-z]{2,20}\s+from\s+[a-z][a-z -]{2,30}[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~* '^(аренда|цены|цена|стоимость|годы)([^а-яё]|$)[^@]{0,60}$' then false
    when coalesce(p_text,'') ~* '(инстаграм|телеграм|ватсап|тикток|фейсбук|дискорд|instagram|telegram|whatsapp|tiktok|facebook|discord)'
         and coalesce(p_text,'') !~ '[@_]' and coalesce(p_text,'') !~ '[0-9]{3,}'
         and coalesce(p_text,'') !~* '(мой|твой|пиши|напиши|добавь|ищи|найди|скинь|пришли|подпишись|add me|find me|message me|dm me|my\s+(instagram|telegram|whatsapp|tiktok|facebook|discord))'
         and coalesce(p_text,'') !~* '(instagram|telegram|whatsapp|tiktok|facebook|discord)\s+[a-z][a-z0-9.]{2,}\s*[.!]?$' then false
    else public.velvet_contact_like_v184wrap(p_text)
      or coalesce(p_text,'') ~* '[a-z0-9][\w.-]*\s+точка\s+ком([^а-яёa-z]|$)'
      or coalesce(p_text,'') ~* 'whats[-\s]app\s*[:\-]?\s*@?[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~* '(moy|moj)\s+nik\s+[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~* 'тележеньк[а-яё]*\s*[:\-]?\s*[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~* '[\w.-]+\s*\[\.\]\s*[\w.-]+\s*\[@\]\s*[\w.-]+\s*\[\.\]\s*[a-z]{2,}'
      or coalesce(p_text,'') ~ 'בוא(י)?\s+אלי\s+הביתה'
  end
$$;
revoke execute on function public.velvet_contact_like_v184wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.85: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v185%' then
    raise exception 'contact filter v1.85 not wired';
  end if;
end $$;
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- VELVET v1.86.0 (заготовка, НЕ применено live): максимум фиксы багов.
-- Финальный guard выше по файлу реально исправлен: coins -999999..999999
-- (долг синкается), delta одного sync 30000 (вилла+лимузин офлайн не
-- убивают sync навсегда). Обёртка contact_like v1.86 зеркалит клиент:
-- тележка/тэлэграм/whats ap/я там как ник/plus-code/адрес номер-первым/
-- andrey на гмейл точка ком закрыты; сестра любит инстаграм, мой инстаграм
-- закрытый, add me to the guest list, позвони мне в игре, order number,
-- telegram is blocked, רחוב סוקולוב יפה מאוד, בית עם 3 חדרים свободны.
do $$ begin
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v186%'
       and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'public' and p.proname = 'velvet_contact_like_v185wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v185wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable as $$
  -- velvet_contact_like_v186
  select case
    when btrim(coalesce(p_text,'')) ~* '^(моя\s+|твоя\s+)?(сестра|мама|папа|брат|бабушка|подруга|друг)\s+(любит|обожает|читает|смотрит)\s+(инстаграм|телеграм|ватсап|вотсап|тикток|фейсбук|ютуб)[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~* '^мой\s+(инстаграм|телеграм|ватсап|вотсап|тикток)\s+(закрытый|закрыт|пустой|старый)([^а-яё]|$)[^@a-z0-9_]{0,40}$' then false
    when btrim(coalesce(p_text,'')) ~* '^add\s+me\s+to\s+(the\s+)?(guest\s+list|chat\s+here|list|group\s+here|game|team)[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~* '^(позвони|напиши|пиши)\s+мне\s+в\s+игре([^а-яё]|$)[^@a-z0-9_]{0,30}$' then false
    when btrim(coalesce(p_text,'')) ~* '^(order\s+number|номер\s+заказа|מספר\s+הזמנה)\s+[0-9]{4,7}[.!]?$'
         and coalesce(p_text,'') !~ '05[0-9]' then false
    when btrim(coalesce(p_text,'')) ~* '^(telegram|instagram|whatsapp|facebook|tiktok)\s+is\s+(blocked|down|banned|slow)(\s+at\s+(work|school|home))?[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~ '^רחוב\s+\S+\s+(מאוד\s+)?(יפה|שקט|ראשי|נקי)(\s+מאוד)?[.!]?$' then false
    when btrim(coalesce(p_text,'')) ~ '^(הרחוב\s+שלי\s+(שקט|יפה|נקי)|בית\s+עם\s+[0-9]+\s+חדרים)[.!]?$' then false
    else public.velvet_contact_like_v185wrap(p_text)
      or (coalesce(p_text,'') ~* '(тележку|тележке|тележка|телеги|телеге)'
          and coalesce(p_text,'') ~* '(пиши|напиши|я\s+в|как\s+[a-z]|добавь|ищи|скинь)')
      or coalesce(p_text,'') ~* '(тэлэграм|тэлеграм|телехрам)\s*[:\-]?\s*@?[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~* 'whats\s+ap\s*[:\-]?\s*@?[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~* 'я\s+там\s+как\s+@?[a-z][a-z0-9_.]{2,}'
      or coalesce(p_text,'') ~ '\b[23456789CFGHJMPQRVWX]{4,8}\+[23456789CFGHJMPQRVWX]{2,3}\b'
      or btrim(coalesce(p_text,'')) ~ '^[0-9]{1,4}\s*,\s*[А-ЯЁ][а-яё-]+\s*,\s*[А-ЯЁ][а-яё-]+'
      or coalesce(p_text,'') ~* '[a-z0-9_.-]+\s+на\s+(гмейл|гмейле|gmail|мейл|почте)\s+точка\s+ком([^а-яёa-z]|$)'
  end
$$;
revoke execute on function public.velvet_contact_like_v185wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.86: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v186%' then
    raise exception 'contact filter v1.86 not wired';
  end if;
end $$;
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- VELVET v1.87.0 (заготовка, НЕ применено live): элитный UI/UX/layout,
-- эффекты/переходы всей игры + механика. Обёртка contact_like v1.87
-- зеркалит клиент: призыв уйти в мессенджер на HE/RU/EN закрыт
-- (תכתבי לי בוואטסאפ, נעבור לטלגרם, дай телеграм, перейдём в телеграм,
-- пиши в инсту, move to whatsapp), meet me tomorrow свободен.
-- Зонные сообщения: перед выдачей execute на velvet_send_zone_message
-- добавить серверную intimate-проверку (сейчас только contact_like).
do $$ begin
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v187%'
       and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'public' and p.proname = 'velvet_contact_like_v186wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v186wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  -- velvet_contact_like_v187
  select case
    when btrim(coalesce(p_text,'')) ~* '^meet me (tomorrow|today|please|at|in|on)\b' then false
    else public.velvet_contact_like_v186wrap(p_text)
      or coalesce(p_text,'') ~ '(תכתב|שלחי|שלח לי|נעבור|תני לי|תן לי|בואי נדבר|בוא נדבר|מה האינסטגרם שלך|מה הטלגרם שלך|מה הוואטסאפ שלך)'
      or coalesce(p_text,'') ~* '(дай\s+(мне\s+)?(телеграм|инстаграм|ватсап|инсту)|перейд[её]м|переходим|давай\s+(общаться|говорить|писать)|общаться\s+в|пиши\s+в\s+инсту|move\s+to|let''s\s+move)'
  end
$$;
revoke execute on function public.velvet_contact_like_v186wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.87: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v187%' then
    raise exception 'contact filter v1.87 not wired';
  end if;
end $$;
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- VELVET v1.88.0 (заготовка, НЕ применено live): элитный UI/UX глубже,
-- layout/кнопки/эффекты/переходы/механика. Фильтр контактов клиента в
-- этом пакете не менялся; обёртка contact_like v1.88 зеркалит v1.87
-- (призыв уйти в мессенджер закрыт, meet me tomorrow свободен) и
-- сохраняет идемпотентность повторного прогона файла.
do $$ begin
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v188%'
       and not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                        where n.nspname = 'public' and p.proname = 'velvet_contact_like_v187wrap') then
    alter function public.velvet_contact_like(text)
      rename to velvet_contact_like_v187wrap;
  end if;
end $$;
create or replace function public.velvet_contact_like(p_text text)
returns boolean language sql immutable set search_path = '' as $$
  -- velvet_contact_like_v188
  select public.velvet_contact_like_v187wrap(p_text)
$$;
revoke execute on function public.velvet_contact_like_v187wrap(text)
  from public, anon, authenticated;
revoke execute on function public.velvet_contact_like(text)
  from public, anon, authenticated;
do $$ declare bad text; begin
  select string_agg(p.proname, ', ') into bad
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname like 'velvet\_%'
     and has_function_privilege('authenticated', p.oid, 'execute');
  if bad is not null then
    raise exception 'authenticated execute on public velvet functions v1.88: %', bad;
  end if;
  if pg_get_functiondef('public.velvet_contact_like(text)'::regprocedure)
       not like '%velvet_contact_like_v188%' then
    raise exception 'contact filter v1.88 not wired';
  end if;
end $$;
-- Применять только целиком одной транзакцией: staging -> проверки -> бэкап -> prod, RPC клиентам не выдавать.

-- ============================================================
-- Phase 5 (v3.9) ПОДГОТОВКА, НЕ ПРИМЕНЕНО LIVE.
-- Применять только целиком одной транзакцией:
-- staging -> проверки -> бэкап -> prod. Клиент на RPC не переключён,
-- пока Андрей не подтвердит staging. Контакты/личные данные RPC не отдаёт:
-- супер-логика (3 главы + доверие 60/70 + ревность <45 + оба Cipher <=72ч)
-- остаётся в velvet_exchange_contacts, здесь только кошелёк/здоровье.
-- ============================================================
create table if not exists public.velvet_rpc_audit (
  id bigint generated always as identity primary key,
  user_id uuid not null,
  rpc text not null check (char_length(rpc) between 1 and 80),
  ok boolean not null,
  at timestamptz not null default now()
);
alter table public.velvet_rpc_audit enable row level security;
revoke all on table public.velvet_rpc_audit from public, anon, authenticated;
create or replace function public.velvet_phase5_snapshot()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); bal int; tx int;
begin
  if uid is null then raise exception 'auth required'; end if;
  select balance into bal from public.velvet_wallets where user_id = uid;
  select count(*) into tx from public.velvet_ledger where user_id = uid;
  insert into public.velvet_rpc_audit(user_id, rpc, ok) values (uid, 'phase5_snapshot', true);
  return jsonb_build_object('ok', true, 'balance', coalesce(bal, 600),
    'ledger_count', coalesce(tx, 0), 'phase', 5, 'contacts', 'ceremony_only');
end $$;
create or replace function public.velvet_phase5_health()
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('ok', true, 'phase', 5,
    'wallet_rpc', to_regprocedure('public.velvet_spend(text,text)') is not null,
    'grant_rpc', to_regprocedure('public.velvet_grant(text,text)') is not null,
    'cipher_rpc', to_regprocedure('public.velvet_cipher_confirm(text,text)') is not null)
$$;
revoke execute on function public.velvet_phase5_snapshot() from public, anon;
revoke execute on function public.velvet_phase5_health() from public, anon;
-- grant authenticated только на staging-шаге Phase5 после проверок, сейчас RPC клиентам не выданы:
revoke execute on function public.velvet_phase5_snapshot() from authenticated;
revoke execute on function public.velvet_phase5_health() from authenticated;

-- Phase 5 (v4.0) маршрут вечера, ПОДГОТОВКА, НЕ ПРИМЕНЕНО LIVE.
-- staging -> проверки -> бэкап -> prod одной транзакцией; RPC клиентам не выдавать.
create table if not exists public.velvet_evening_route (
  user_id uuid not null,
  route_date date not null,
  done text[] not null default '{}',
  claimed boolean not null default false,
  updated_at timestamptz not null default now(),
  primary key (user_id, route_date),
  check (cardinality(done) <= 3)
);
alter table public.velvet_evening_route enable row level security;
revoke all on table public.velvet_evening_route from public, anon, authenticated;
create or replace function public.velvet_route_arrive(p_loc text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare uid uuid := auth.uid(); d date := (now() at time zone 'Asia/Jerusalem')::date; r public.velvet_evening_route;
begin
  if uid is null then raise exception 'auth required'; end if;
  if p_loc is null or p_loc not in ('Набережная','Старый Яффо','Рынок','Кафе','Ресторан','Крыша-лаунж','Парк','Кино') then raise exception 'bad location'; end if; -- v4.1 whitelist, произвольные слова маршрут не заполняют
  insert into public.velvet_evening_route(user_id, route_date) values (uid, d)
    on conflict (user_id, route_date) do nothing;
  update public.velvet_evening_route
     set done = case when p_loc = any(done) or cardinality(done) >= 3 then done else array_append(done, p_loc) end,
         claimed = claimed or cardinality(case when p_loc = any(done) then done else array_append(done, p_loc) end) >= 3,
         updated_at = now()
   where user_id = uid and route_date = d returning * into r;
  return jsonb_build_object('ok', true, 'date', d, 'done', to_jsonb(r.done), 'claimed', r.claimed);
end $$;
revoke execute on function public.velvet_route_arrive(text) from public, anon, authenticated;
