-- Issue #154: Isolated PostgreSQL 17 regression & performance suite for Backtesting profitable teams filter.
-- Synthetic accounts, synthetic fixtures, zero production data.
-- Designed to run in a fresh disposable database; tested both directly via psql and via real PostgREST HTTP RPC.

\set ON_ERROR_STOP on

-- 0. Roles and schemas matching Supabase auth/PostgREST runtime.
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then
    create role anon nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    create role authenticated nologin;
  end if;
  if not exists (select 1 from pg_roles where rolname = 'authenticator') then
    create role authenticator noinherit login password 'authenticator_test';
  end if;
  grant anon, authenticated to authenticator;
end $$;

create schema if not exists auth;
create schema if not exists scanner;
create schema if not exists vault;

grant usage on schema public to anon, authenticated;

-- 1. Core tables mirroring production schema for the 11 patched functions.
create table auth.users (
  id uuid primary key,
  deleted_at timestamptz null,
  is_anonymous boolean not null default false
);

create table vault.decrypted_secrets (
  name text primary key,
  decrypted_secret text not null
);
insert into vault.decrypted_secrets(name, decrypted_secret) values ('scanner_token', 'synthetic-scanner-token');

create table public.sc_leagues (
  id integer primary key,
  name text not null,
  country text not null,
  season integer not null,
  active boolean not null default true
);

create table public.sc_games (
  id integer primary key,
  lid integer not null,
  season integer not null,
  kick timestamptz not null,
  status text not null,
  h integer null,
  a integer null,
  home text null,
  away text null,
  hg integer null,
  ag integer null
);

create table public.sc_bots (
  id uuid primary key default gen_random_uuid(),
  owner uuid not null,
  name text not null,
  leagues integer[] not null,
  markets text[] not null,
  pmin numeric not null default 50,
  pmax numeric not null default 100,
  omin numeric not null default 1.2,
  omax numeric not null default 10,
  emin numeric not null default 0,
  emax numeric not null default 100,
  mode text not null default 'all',
  active boolean not null default true,
  stake numeric not null default 2,
  stake_unit text not null default 'u',
  scan_mode text not null default 'continuous48',
  scan_hours integer[] not null default '{}'::integer[],
  deleted_at timestamptz null,
  model text not null default 'geo_poisson_v1',
  telegram_muted boolean not null default false,
  bookmaker text null,
  muted_leagues integer[] not null default '{}'::integer[],
  auto_mute boolean not null default false,
  mute_sample integer not null default 50,
  mute_yield numeric not null default 3,
  mute_wait boolean not null default true,
  frequency_rules jsonb not null default '{}'::jsonb,
  poisson_window integer not null default 0
);

create table public.sc_picks (
  bot uuid not null,
  fid integer not null,
  market text not null,
  price numeric not null,
  book text not null,
  prob numeric null,
  ev numeric null,
  seen timestamptz not null,
  rules jsonb not null default '{}'::jsonb,
  entry_kick timestamptz not null,
  profit numeric null,
  eval_state text not null default 'eligible',
  created timestamptz not null default now(),
  primary key (bot, fid, market, entry_kick)
);

create table public.sc_prices (
  fid integer not null,
  market text not null,
  price numeric not null,
  book text not null,
  seen timestamptz not null
);

create table public.sc_board (
  id integer primary key,
  lid integer not null,
  season integer not null,
  kick timestamptz not null,
  status text not null,
  h integer null,
  a integer null,
  home text null,
  away text null,
  hg integer null,
  ag integer null,
  hn bigint not null default 10,
  an bigint not null default 10,
  probs jsonb not null default '{}'::jsonb,
  force_probs jsonb not null default '{}'::jsonb,
  maher_probs jsonb not null default '{}'::jsonb,
  maher_home_n integer default 10,
  maher_away_n integer default 10,
  dixon_probs jsonb not null default '{}'::jsonb,
  dixon_home_n integer default 10,
  dixon_away_n integer default 10,
  dixon_rho double precision default 0,
  dixon_trained_at timestamptz default now(),
  cmp_probs jsonb not null default '{}'::jsonb,
  cmp_home_n integer default 10,
  cmp_away_n integer default 10,
  cmp_nu double precision default 1,
  cmp_trained_at timestamptz default now(),
  cmp_source_maher_at timestamptz default now(),
  consensus_probs jsonb not null default '{}'::jsonb,
  consensus_weights jsonb default '{}'::jsonb,
  consensus_trained_at timestamptz default now()
);

create table scanner.account_access (
  account_id uuid primary key,
  vip boolean not null default false,
  consensus boolean not null default false,
  frequency boolean not null default false,
  league_profit boolean not null default false,
  comparisons boolean not null default false,
  yield_filter boolean not null default false,
  league_mutes boolean not null default false,
  ev_filter boolean not null default false,
  revision bigint not null default 1,
  updated_at timestamptz not null default now(),
  updated_by uuid null
);
alter table scanner.account_access enable row level security;
revoke all on scanner.account_access from public, anon, authenticated;

create table scanner.bt_league_scope (
  bot uuid primary key references public.sc_bots(id) on delete cascade,
  selection jsonb null,
  source jsonb null,
  revision bigint not null default 1,
  updated_at timestamptz not null default now()
);
alter table scanner.bt_league_scope enable row level security;
revoke all on scanner.bt_league_scope from public, anon, authenticated;

create table scanner.bot_ev_filter (
  bot uuid primary key references public.sc_bots(id) on delete cascade,
  enabled boolean not null default false
);

create table scanner.odds_checks (
  fid integer not null,
  kickoff timestamptz not null,
  minutes_before integer not null,
  target timestamptz not null,
  requested timestamptz not null,
  finished timestamptz not null,
  error text null,
  quotes jsonb null,
  book_prices jsonb null,
  evaluated_at timestamptz null,
  model_snapshot jsonb null,
  frequency_snapshot jsonb null,
  provider_checked boolean default true,
  provider_updated_at timestamptz null
);

create table scanner.market_history (
  fid integer not null,
  lid integer not null,
  kick timestamptz not null,
  market text not null,
  price numeric not null,
  book text not null,
  seen timestamptz not null,
  prob numeric null,
  lo numeric null,
  hi numeric null,
  cnt integer null,
  observed timestamptz not null,
  slot integer null,
  in_window boolean not null default true,
  model text not null,
  home_n bigint null,
  away_n bigint null,
  frequency_snapshot jsonb null
);

create table scanner.bt_results (
  fid integer not null,
  kick timestamptz not null,
  hg integer not null,
  ag integer not null,
  known_at timestamptz not null,
  source text not null default 'synthetic'
);

create table scanner.alerts (
  id bigserial primary key,
  bot uuid not null,
  fid integer not null,
  market text not null,
  price numeric not null,
  book text not null,
  prob numeric null,
  ev numeric null,
  seen timestamptz not null,
  kick timestamptz not null,
  model text not null,
  state text not null default 'queued',
  created timestamptz not null default now(),
  due timestamptz not null default now(),
  attempts integer not null default 0,
  message_id bigint null,
  sent_at timestamptz null,
  last_error_code integer null,
  original_signal jsonb null,
  result_attempts integer not null default 0,
  result_due timestamptz null,
  result_at timestamptz null,
  result_failed boolean not null default false,
  unique (bot, fid, market, kick)
);

create table scanner.telegram_links (
  account_id uuid primary key,
  chat_id bigint not null,
  linked_at timestamptz not null default now()
);

create table scanner.telegram_agenda_blocked (
  account_id uuid not null,
  chat_id bigint not null
);

create table scanner.band_config (
  bot uuid not null,
  dim text not null,
  enabled boolean not null default false
);

-- 2. Helper functions matching live Supabase runtime (using JWT sub or test GUC for verified_account).
create or replace function scanner.verified_account()
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    nullif(current_setting('test.uid', true), '')::uuid,
    nullif((nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'), '')::uuid
  )
$$;

create or replace function scanner.has_access(account_id uuid, feature text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
select case when feature not in ('vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter') or feature is null then false
 when account_id='11111111-1111-4111-8111-111111111111'::uuid then true
 else coalesce((select (to_jsonb(a)->>feature)::boolean from scanner.account_access a where a.account_id=$1),false) end
$$;

create or replace function scanner.account_access_json(account_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
select jsonb_build_object('vip',scanner.has_access($1,'vip'),'consensus',scanner.has_access($1,'consensus'),
'frequency',scanner.has_access($1,'frequency'),'league_profit',scanner.has_access($1,'league_profit'),
'comparisons',scanner.has_access($1,'comparisons'),'yield_filter',scanner.has_access($1,'yield_filter'),
'league_mutes',scanner.has_access($1,'league_mutes'),'ev_filter',scanner.has_access($1,'ev_filter'),'revision',coalesce((select revision from scanner.account_access a where a.account_id=$1),0))
$$;

create or replace function scanner.bot_cap(account_id uuid)
returns integer
language sql
stable
set search_path = ''
as $$
  select case when account_id='11111111-1111-4111-8111-111111111111'::uuid then 50
              when scanner.has_access(account_id,'vip') then 10 else 2 end
$$;

create or replace function scanner.bot_access_ok(b public.sc_bots)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
select (b.model<>'consensus_v1' or scanner.has_access(b.owner,'consensus'))
 and ((b.model not in ('frequency_pure_v1','frequency_bayes_v1') and b.frequency_rules='{}'::jsonb) or scanner.has_access(b.owner,'frequency'))
 and ((not b.auto_mute and b.mute_sample=50 and b.mute_yield=3 and b.mute_wait) or scanner.has_access(b.owner,'yield_filter'))
 and (cardinality(b.muted_leagues)=0 or scanner.has_access(b.owner,'league_mutes'))
 and (not exists(select 1 from scanner.bt_league_scope s where s.bot=b.id and s.selection is not null)
      or (scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes')))
 and (scanner.has_access(b.owner,'ev_filter') or not exists(select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled))
$$;

create or replace function scanner.bt_scope_status(b public.sc_bots)
returns jsonb
language sql
stable
set search_path = ''
as $$
 select jsonb_build_object('permitted',scanner.has_access(b.owner,'league_profit') and scanner.has_access(b.owner,'league_mutes'),
  'signature',md5(to_jsonb(b)::text),'revision',coalesce(s.revision,0),'selection',s.selection,'source',s.source,'updated_at',s.updated_at)
 from (select 1) x left join scanner.bt_league_scope s on s.bot=b.id
$$;

create or replace function scanner.model_history_key(m text, w int) returns text language sql immutable as $$
  select case when coalesce(w,0)=0 then m else m||':w'||w::text end
$$;
create or replace function scanner.model_min_samples(w int) returns int language sql immutable as $$ select case when coalesce(w,0)=0 then 4 else w end $$;
create or replace function scanner.r2_require_market(a timestamptz, b timestamptz) returns void language sql immutable as $$ select null::void $$;
create or replace function scanner.archive_start_for(m text, h text) returns date language sql immutable as $$ select date '2026-01-01' $$;
create or replace function scanner.odds_source_usable(pc boolean, pu timestamptz, fin timestamptz, obs timestamptz) returns boolean language sql immutable as $$ select true $$;
create or replace function scanner.frequency_pass_v2(rules jsonb, m text, snap jsonb) returns boolean language sql immutable as $$ select true $$;
create or replace function scanner.frequency_bayes_v1(snap jsonb) returns jsonb language sql immutable as $$ select null::jsonb $$;
create or replace function scanner.history_slot_match(h int[], slot int, fid int, kick timestamptz, seen timestamptz, obs timestamptz) returns boolean language sql immutable as $$ select true $$;
create or replace function scanner.scan_hours_slots(h int[]) returns int[] language sql immutable as $$ select coalesce(h,'{}'::int[]) $$;
create or replace function scanner.book_price(bp jsonb, q jsonb, book text, market text) returns numeric language sql immutable as $$
  select coalesce((bp->book->>market)::numeric, (select (el->>'price')::numeric from jsonb_array_elements(coalesce(q,'[]'::jsonb)) el where el->>'book'=book and el->>'market'=market limit 1))
$$;
create or replace function scanner.r2_history_for_kicks_raw(m text, ms text[], kicks timestamptz[], inc_freq boolean)
returns table(fid int, lid int, kick timestamptz, observed timestamptz, seen timestamptz, slot int, market text, prob numeric, lo numeric, hi numeric, cnt int, book text, price numeric, in_window boolean, home_n bigint, away_n bigint, frequency_snapshot json)
language sql immutable as $$ select null::int,null::int,null::timestamptz,null::timestamptz,null::timestamptz,null::int,null::text,null::numeric,null::numeric,null::numeric,null::int,null::text,null::numeric,null::boolean,null::bigint,null::bigint,null::json where false $$;
create or replace function scanner.yield_silent(b public.sc_bots, lid int, m text) returns boolean language sql immutable as $$ select false $$;
create or replace function scanner.ev_bucket_key(ev numeric) returns text language sql immutable as $$ select '0_10' $$;
create or replace function scanner.ev_range_silent(b public.sc_bots, m text, ev numeric) returns boolean language sql immutable as $$ select false $$;
create or replace function scanner.ev_gate_observed(b public.sc_bots, a scanner.alerts) returns boolean language sql immutable as $$ select false $$;
create or replace function scanner.band_block(b public.sc_bots, a scanner.alerts) returns boolean language sql immutable as $$ select false $$;
create or replace function scanner.band_range_silent(b public.sc_bots, dim text, m text, prob numeric, price numeric) returns boolean language sql immutable as $$ select false $$;
create or replace function scanner.copilot_block_prematch() returns void language sql immutable as $$ select null::void $$;
create or replace function scanner.copilot_log_prematch(p_id bigint) returns void language sql immutable as $$ select null::void $$;
create or replace function scanner.alert_league_profit(p_bot uuid, p_model text, p_lid int, p_market text, p_fid int) returns jsonb language sql immutable as $$ select '{}'::jsonb $$;
create or replace function scanner.table_poisson_stats(lid int, season int, win int, as_of timestamptz) returns jsonb language sql immutable as $$ select null::jsonb $$;
create or replace function scanner.table_poisson_all_stats(lid int, season int, wins int[], as_of timestamptz) returns jsonb language sql immutable as $$ select null::jsonb $$;
create or replace function scanner.table_poisson_prediction(stats jsonb, h int, a int, win int) returns jsonb language sql immutable as $$ select null::jsonb $$;
create or replace function scanner.poisson_window_fixture(p_lid int, p_season int, p_h int, p_a int, p_kick timestamptz, p_win int, p_as_of timestamptz)
returns table(
  home_n int, away_n int, maher_home_n int, maher_away_n int,
  geo_probs jsonb, force_probs jsonb, maher_probs jsonb, dixon_probs jsonb, cmp_probs jsonb, consensus_probs jsonb,
  consensus_weights jsonb, consensus_trained_at timestamptz, cmp_nu double precision, cmp_trained_at timestamptz, dixon_rho double precision, dixon_trained_at timestamptz
)
language sql stable as $$
  select p_win, p_win, p_win, p_win,
    '{"O":0.65,"Y":0.65,"1":0.65}'::jsonb, '{"O":0.65}'::jsonb, '{"O":0.65}'::jsonb, '{"O":0.65}'::jsonb, '{"O":0.65}'::jsonb, '{"O":0.65}'::jsonb,
    '{}'::jsonb, now(), 1.0::double precision, now(), 0.0::double precision, now()
  where p_win in (5,10,15)
$$;

-- 3. Pre-patch definitions of the 11 functions (exact anchors matching live Supabase).
create or replace function public.sc_owner_permissions(target uuid, expected_revision bigint, permissions jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare current_revision bigint; paused int:=0; capacity int; paused_ids uuid[]; who uuid:=scanner.verified_account(); k text;
begin
 if who is distinct from '11111111-1111-4111-8111-111111111111'::uuid then raise insufficient_privilege;end if;
 if target is null or target=who or not exists(select from auth.users where id=target and deleted_at is null and not is_anonymous) then raise exception 'No puedes modificar esta cuenta';end if;
 if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter']) or (select count(*) from jsonb_object_keys(permissions))<>8 then raise exception 'Permisos inválidos';end if;
 foreach k in array array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes','ev_filter'] loop
  if jsonb_typeof(permissions->k) is distinct from 'boolean' then raise exception 'Permisos inválidos';end if;
 end loop;
 perform pg_advisory_xact_lock(hashtextextended(target::text,1));
 perform pg_advisory_xact_lock(712092);
 perform pg_advisory_xact_lock(712093);
 select coalesce((select revision from scanner.account_access where account_id=target),0) into current_revision;
 if expected_revision is distinct from current_revision then raise exception 'Los permisos cambiaron. Actualiza antes de guardar.';end if;
 insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,ev_filter,updated_by)
 values(target,(permissions->>'vip')::boolean,(permissions->>'consensus')::boolean,(permissions->>'frequency')::boolean,(permissions->>'league_profit')::boolean,(permissions->>'comparisons')::boolean,(permissions->>'yield_filter')::boolean,(permissions->>'league_mutes')::boolean,(permissions->>'ev_filter')::boolean,who)
 on conflict(account_id) do update set vip=excluded.vip,consensus=excluded.consensus,frequency=excluded.frequency,league_profit=excluded.league_profit,comparisons=excluded.comparisons,yield_filter=excluded.yield_filter,league_mutes=excluded.league_mutes,ev_filter=excluded.ev_filter,revision=scanner.account_access.revision+1,updated_at=now(),updated_by=who;
 capacity:=scanner.bot_cap(target);
 with changed as (
 update public.sc_bots b set active=false
 where b.owner=target and b.deleted_at is null and b.active and
 (not scanner.bot_access_ok(b) or (select count(*) from public.sc_bots t where t.owner=target and t.deleted_at is null and t.active)>capacity)
 returning b.id)
 select coalesce(array_agg(id),'{}'::uuid[]) into paused_ids from changed;
 paused:=cardinality(paused_ids);
 update scanner.alerts set state='expired' where bot=any(paused_ids) and state='queued';
 return jsonb_build_object('permissions',scanner.account_access_json(target),'bot_limit',capacity,'paused',paused);
end $function$;

create or replace function public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer default 0)
returns jsonb language plpgsql stable security definer set search_path = '' set statement_timeout = '60s' as $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; can_frequency boolean; can_consensus boolean; can_comparisons boolean; can_yield boolean; can_leagues boolean;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then raise exception 'Bot no disponible';end if;
can_frequency:=scanner.has_access(b.owner,'frequency');can_consensus:=scanner.has_access(b.owner,'consensus');can_comparisons:=scanner.has_access(b.owner,'comparisons');can_yield:=scanner.has_access(b.owner,'yield_filter');can_leagues:=scanner.has_access(b.owner,'league_profit');
if (b.model='consensus_v1' and not can_consensus) or ((b.model in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules<>'{}'::jsonb) and not can_frequency) then raise exception 'Esta estrategia requiere un permiso activo. Edita el bot o solicita acceso.' using errcode='42501';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
perform scanner.r2_require_market(start_at,end_at);
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from games g join scanner.market_history h on h.fid=g.id and h.kick=g.kick and h.lid=g.lid
where h.model=scanner.model_history_key(b.model,b.poisson_window) and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from observations h
), chosen as (
select distinct on (fid,market) * from candidates
where prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax and price between b.omin and b.omax
order by fid,market,observed,seen desc,book,price desc
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,g.home,g.away,g.hg,g.ag,
case when g.hg=99 and g.ag=99 then 0::numeric
     when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit
from chosen r join games g on g.id=r.fid
)
select jsonb_build_object(
'model',b.model,'poisson_window',b.poisson_window,'house',house,
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'stake',b.stake,'unit',b.stake_unit,
'series',coalesce((select jsonb_agg(jsonb_build_array(
 r.fid,g.lid,r.market,r.profit,r.prob,extract(epoch from r.kick),extract(epoch from r.observed),null,null,jsonb_build_array(r.price,r.ev,r.book)
 ) order by r.kick,r.fid,r.market)
 from results r join games g on r.fid=g.id),'[]'::jsonb),
'rows',coalesce((select jsonb_agg(to_jsonb(p) order by p.kick desc,p.fid,p.market)
 from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
if can_leagues and scanner.has_access(b.owner,'league_mutes') then
 output:=output||jsonb_build_object('league_scope',scanner.bt_scope_status(b),'league_snapshot',md5((output->'series')::text));
end if;
return output;
end$function$;

create or replace function public.sc_bt_league_scope(target uuid, operation text default 'get', first_day date default null, last_day date default null, house text default null, snapshot text default null, signature text default null, expected_revision bigint default null, selected jsonb default null, min_sample integer default 10, min_yield numeric default 0)
returns jsonb language plpgsql security definer set search_path = '' set statement_timeout = '60s' as $function$
declare uid uuid:=scanner.verified_account(); b public.sc_bots%rowtype; current_status jsonb; report jsonb; new_selection jsonb; evidence jsonb; expected_count int; matched_count int; paused_alerts int:=0;
begin
 if uid is null then raise insufficient_privilege;end if;
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null;
 if not found then raise exception 'Bot no disponible' using errcode='42501';end if;
 current_status:=scanner.bt_scope_status(b);
 if operation='get' then return current_status; end if;
 if operation not in ('apply','reset') then raise exception 'Acción no válida'; end if;
 if expected_revision is null or expected_revision<>(current_status->>'revision')::bigint then raise exception 'La selección cambió. Actualiza el bot.'; end if;
 if operation='apply' then
  if not (current_status->>'permitted')::boolean then raise insufficient_privilege;end if;
  if signature is distinct from current_status->>'signature' then raise exception 'Las reglas del bot cambiaron. Ejecuta de nuevo el backtesting.';end if;
  expected_count:=jsonb_array_length(selected);
  report:=public.sc_backtest_prices(target,first_day,last_day,house,0);
  if snapshot is null or snapshot is distinct from report->>'league_snapshot' or signature is distinct from report->'league_scope'->>'signature' then
   raise exception 'Los datos del backtesting cambiaron. Ejecuta de nuevo la simulación.';
  end if;
  with asked as (select distinct lid,market from jsonb_to_recordset(selected) as a(lid int,market text)),
  stats as (select (v->>1)::int lid,v->>2 market,count(distinct (v->>0)::int) n,count(*) signals,sum((v->>3)::numeric) net from jsonb_array_elements(report->'series') v group by 1,2),
  valid as materialized (select s.* from stats s join asked a using(lid,market) where s.lid=any(b.leagues) and s.market=any(b.markets) and s.n>=min_sample and s.net>0 and 100*s.net>=min_yield*s.signals),
  by_market as (select market,jsonb_agg(lid order by lid) lids from valid group by market)
  select (select count(*) from valid), (select jsonb_object_agg(market,lids) from by_market), '[]'::jsonb
  into matched_count,new_selection,evidence;
  if matched_count<>expected_count or new_selection is null then raise exception 'Alguna selección no cumple la muestra o el yield mínimo. Ejecuta de nuevo el backtesting.';end if;
 end if;
 perform pg_advisory_xact_lock(712092);
 perform pg_advisory_xact_lock(712093);
 select * into b from public.sc_bots where id=target and owner=uid and deleted_at is null for update;
 insert into scanner.bt_league_scope(bot,selection,source)
 values(target,new_selection,case when operation='apply' then jsonb_build_object('first_day',first_day,'last_day',last_day) end)
 on conflict(bot) do update set selection=excluded.selection,source=excluded.source,revision=scanner.bt_league_scope.revision+1,updated_at=clock_timestamp();
 if operation='apply' then
  update scanner.alerts a set state='expired' from public.sc_games g where a.bot=target and a.state='queued' and g.id=a.fid
  and not coalesce((new_selection->a.market) @> to_jsonb(array[g.lid]),false);
  get diagnostics paused_alerts=row_count;
 end if;
 return scanner.bt_scope_status(b)||jsonb_build_object('expired_unsent',paused_alerts);
end $function$;

create or replace function public.sc_bot_possibles(target uuid)
returns jsonb language plpgsql stable security definer set search_path = '' set statement_timeout = '10s' as $function$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots%rowtype;
  as_of timestamptz := now();
  local_day date := (as_of at time zone 'America/Mexico_City')::date;
  end_at timestamptz := (local_day + 3)::timestamp at time zone 'America/Mexico_City';
  result jsonb;
begin
  if uid is null then raise insufficient_privilege; end if;
  select * into b from public.sc_bots x where x.id = target and x.owner = uid and x.deleted_at is null;
  if not found then raise insufficient_privilege; end if;
  if not b.active or not coalesce(scanner.bot_access_ok(b), false) then
    return jsonb_build_object('as_of', as_of, 'state', 'paused', 'rows', '[]'::jsonb);
  end if;
  with boards_season as materialized (
    select g.id, g.lid, g.home, g.away, g.kick, g.hn, g.an, g.probs as model_probs
    from public.sc_board g
    where b.poisson_window = 0 and b.model <> 'table_poisson_v1'
      and g.status = 'NS' and g.kick > as_of and g.kick < end_at and g.lid = any(b.leagues)
  ),
  boards_window as materialized (
    select g.id, g.lid, g.home, g.away, g.kick,
      case when b.model='table_poisson_v1' then 0 else wf.home_n end as hn,
      case when b.model='table_poisson_v1' then 0 else wf.away_n end as an,
      wf.geo_probs as model_probs
    from public.sc_games g
    join public.sc_leagues l on l.id = g.lid and l.season = g.season and l.active
    left join lateral scanner.poisson_window_fixture(g.lid,g.season,g.h,g.a,g.kick,b.poisson_window,as_of) wf on true
    where (b.poisson_window in (5,10,15) or b.model='table_poisson_v1')
      and g.status = 'NS' and g.kick > as_of and g.kick < end_at and g.lid = any(b.leagues)
  ),
  boards as (
    select * from boards_season
    union all
    select id,lid,home,away,kick,hn,an,model_probs from boards_window where model_probs is not null
  ),
  raw_quotes as materialized (
    select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot
    from boards g join public.sc_prices p on p.fid = g.id
    cross join lateral (select null::jsonb as frequency_snapshot) c
    where b.bookmaker is null and p.price > 1
    union all
    select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot
    from boards g cross join lateral (
      select s.finished, s.book_prices, s.frequency_snapshot from scanner.odds_checks s
      where s.fid = g.id and s.error is null order by s.finished desc limit 1
    ) c cross join lateral (
      select key as market, value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker) where value::numeric > 1
    ) p
    where b.bookmaker is not null
  ),
  ranked as (
    select q.*, (q.model_probs->>q.market)::numeric as prob, 100*(q.price*(q.model_probs->>q.market)::numeric - 1) as ev
    from raw_quotes q where q.model_probs is not null
  ),
  eligible as materialized (
    select r.* from ranked r
    left join scanner.bt_league_scope bt_scope on bt_scope.bot = b.id
    where r.market = any(b.markets)
      and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and r.prob * 100 between b.pmin and b.pmax and r.ev between b.emin and b.emax and r.price between b.omin and b.omax
      and not exists (select 1 from public.sc_picks p where p.bot = b.id and p.fid = r.id and p.market = r.market and p.entry_kick = r.kick)
  )
  select coalesce(jsonb_agg(jsonb_build_object('fid',r.id,'lid',r.lid,'market',r.market,'home',r.home,'away',r.away) order by r.kick,r.id,r.market),'[]'::jsonb)
  into result from eligible r;
  return jsonb_build_object('as_of', as_of, 'state', 'ok', 'rows', result);
end $function$;

create or replace function scanner.scan_poisson_windows(p_as_of timestamptz default now())
returns void language plpgsql security definer set search_path = '' as $function$
begin
  with authorized_bots as materialized (
    select * from public.sc_bots b where b.active and b.deleted_at is null and b.poisson_window in (5,10,15) and scanner.bot_access_ok(b)
  ),
  fixtures as materialized (
    select g.id, g.lid, g.season, g.h, g.a, g.kick, 5 as win, wf.geo_probs
    from public.sc_games g
    join public.sc_leagues l on l.id = g.lid and l.season = g.season and l.active
    cross join lateral scanner.poisson_window_fixture(g.lid,g.season,g.h,g.a,g.kick,5,p_as_of) wf
    where g.status = 'NS' and g.kick > p_as_of and g.kick <= p_as_of + interval '48 hours'
  ),
  ranked as (
    select f.id, f.lid, f.kick, f.win, p.market, p.price, p.book, p.seen, 'geo_poisson_v1'::text as engine,
      (f.geo_probs->>p.market)::numeric as prob, 100*(p.price*(f.geo_probs->>p.market)::numeric - 1) as ev
    from fixtures f join public.sc_prices p on p.fid = f.id
  ),
  eligible as materialized (
    select b.id as bot, r.id as fid, r.market, r.price, r.book, r.prob, r.ev, r.seen, '{}'::jsonb as rules, b.owner, b.telegram_muted, r.kick, r.engine
    from ranked r
    join fixtures src on src.id = r.id and src.win = r.win
    join authorized_bots b on b.model = r.engine and b.poisson_window = r.win and r.lid = any(b.leagues) and r.market = any(b.markets)
    left join scanner.bt_league_scope bt_scope on bt_scope.bot = b.id
    where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and r.prob * 100 between b.pmin and b.pmax and r.ev between b.emin and b.emax and r.price between b.omin and b.omax
  ),
  recorded as (
    insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules,entry_kick)
    select bot,fid,market,price,book,prob,ev,seen,rules,kick from eligible on conflict do nothing returning bot,fid,market,entry_kick
  )
  insert into scanner.alerts(bot,fid,market,price,book,prob,ev,seen,kick,model)
  select e.bot,e.fid,e.market,e.price,e.book,e.prob,e.ev,e.seen,e.kick,e.engine from eligible e
  join recorded new_pick on (new_pick.bot,new_pick.fid,new_pick.market,new_pick.entry_kick)=(e.bot,e.fid,e.market,e.kick)
  join scanner.telegram_links s on s.account_id=e.owner
  where not e.telegram_muted on conflict do nothing;
end $function$;

create or replace function scanner.scan()
returns void language plpgsql security definer set search_path = '' as $function$
begin
perform pg_advisory_xact_lock(712092);
with boards as materialized (
select id,lid,kick,probs,hn,an from public.sc_board where kick>now() and kick<=now()+interval '48 hours' and status='NS'
), authorized_bots as materialized (
select * from public.sc_bots b where active and deleted_at is null and coalesce(b.poisson_window,0)=0 and scanner.bot_access_ok(b)
), ranked as (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,'geo_poisson_v1'::text as engine,(g.probs->>p.market)::numeric prob,100*(p.price*(g.probs->>p.market)::numeric-1) ev
from boards g join public.sc_prices p on p.fid=g.id
), eligible as materialized (
select b.id as bot,r.id as fid,r.market,r.price,r.book,r.prob,r.ev,r.seen,jsonb_build_object('home_n',src.hn,'away_n',src.an) as rules,b.owner,b.telegram_muted,r.kick,r.engine
from ranked r join boards src on src.id=r.id join authorized_bots b on b.model=r.engine and r.lid=any(b.leagues) and r.market=any(b.markets)
left join scanner.bt_league_scope bt_scope on bt_scope.bot=b.id
where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))
and r.prob*100 between b.pmin and b.pmax and r.ev between b.emin and b.emax and r.price between b.omin and b.omax
), recorded as (
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules,entry_kick)
select bot,fid,market,price,book,prob,ev,seen,rules,kick from eligible on conflict do nothing returning bot,fid,market,entry_kick
)
insert into scanner.alerts(bot,fid,market,price,book,prob,ev,seen,kick,model)
select e.bot,e.fid,e.market,e.price,e.book,e.prob,e.ev,e.seen,e.kick,e.engine from eligible e
join recorded new_pick on (new_pick.bot,new_pick.fid,new_pick.market,new_pick.entry_kick)=(e.bot,e.fid,e.market,e.kick)
join scanner.telegram_links s on s.account_id=e.owner where not e.telegram_muted on conflict do nothing;
perform scanner.scan_poisson_windows();
end $function$;

create or replace function scanner.filter_league_queue()
returns trigger language plpgsql set search_path = '' as $function$
begin
 if exists(select from public.sc_bots b join public.sc_games g on g.id=new.fid where b.id=new.bot and (g.lid=any(b.muted_leagues) or scanner.yield_silent(b,g.lid,new.model))) then
  if tg_op='INSERT' then return null; end if;
  new.state:='expired';
 end if;
 return new;
end $function$;

create trigger filter_league_queue
before insert or update of state on scanner.alerts
for each row when (new.state = 'queued')
execute function scanner.filter_league_queue();

create or replace function public.sc_telegram(token text, action text, item bigint, mid bigint, delay integer)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare payload jsonb;
begin
if token is null or token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
perform pg_advisory_xact_lock(712093);
if action='claim' then
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and b.auto_mute and scanner.yield_silent(b,g.lid,a.model);
 update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.ev_gate_observed(b,a);
 update scanner.alerts a set state='expired' from public.sc_bots b
 where a.state='queued' and b.id=a.bot and scanner.band_block(b,a);
 select jsonb_build_object('id',a.id,'bot',b.id,'fid',a.fid,'market',a.market) into payload
 from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active and not b.telegram_muted and scanner.bot_access_ok(b)
 join public.sc_games g on g.id=a.fid and g.kick=a.kick and g.status='NS'
 where a.state='queued' and a.due<=now() order by a.kick,a.id limit 1;
 return payload;
end if;
return null;
end $function$;

revoke all on function public.sc_backtest_prices(uuid,date,date,text,integer) from public, anon, authenticated;
grant execute on function public.sc_backtest_prices(uuid,date,date,text,integer) to authenticated;
revoke all on function public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric) from public, anon, authenticated;
grant execute on function public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric) to authenticated;
revoke all on function public.sc_bot_possibles(uuid) from public, anon, authenticated;
grant execute on function public.sc_bot_possibles(uuid) to authenticated;
revoke all on function public.sc_owner_permissions(uuid,bigint,jsonb) from public, anon, authenticated;
grant execute on function public.sc_owner_permissions(uuid,bigint,jsonb) to authenticated;

-- 4. Seed synthetic accounts, leagues, bots, historical fixtures (>50 rows + edge cases), and upcoming fixtures.
insert into auth.users(id) values
  ('11111111-1111-4111-8111-111111111111'),
  ('22222222-2222-4222-8222-222222222222'),
  ('33333333-3333-4333-8333-333333333333');

insert into scanner.telegram_links(account_id, chat_id) values
  ('22222222-2222-4222-8222-222222222222', 900001),
  ('33333333-3333-4333-8333-333333333333', 900002);

insert into scanner.account_access(account_id, vip, league_profit, league_mutes, revision) values
  ('22222222-2222-4222-8222-222222222222', true, true, true, 1),
  ('33333333-3333-4333-8333-333333333333', true, true, true, 1);

insert into public.sc_leagues(id, name, country, season, active) values
  (101, 'Liga Alfa', 'ES', 2026, true),
  (102, 'Liga Beta', 'EN', 2026, true);

insert into public.sc_bots(id, owner, name, leagues, markets, stake, poisson_window, active) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154', '22222222-2222-4222-8222-222222222222', 'Bot A Team Scope', array[101,102], array['O','Y'], 2, 0, true),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0154', '22222222-2222-4bbb-8bbb-bbbbbbbb0154'::uuid, 'Ignore', array[101], array['O'], 1, 0, false)
on conflict do nothing;
delete from public.sc_bots where id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0154';

insert into public.sc_bots(id, owner, name, leagues, markets, stake, poisson_window, active) values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0154', '22222222-2222-4222-8222-222222222222', 'Bot Legacy Untouched', array[101,102], array['O','Y'], 1, 0, true),
  ('cccccccc-cccc-4ccc-8ccc-cccccccc0154', '22222222-2222-4222-8222-222222222222', 'Bot Window 5', array[101], array['O'], 1, 5, true);

-- Pre-existing settled historical pick (MUST remain 100% untouched through all team-scope actions & rollback!).
insert into public.sc_picks(bot, fid, market, price, book, prob, ev, seen, rules, entry_kick, profit, eval_state)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154', 999001, 'O', 2.10, 'BookA', 0.60, 26.0, now() - interval '10 days', '{"legacy":true}'::jsonb, now() - interval '9 days', 1.10, 'eligible');

-- Historical FT fixtures (2026-01-02..2026-01-25, strictly in past relative to 2027) covering:
--  * Team 501 in Liga 101 (seasons 2025 & 2026) and Liga 102 (season 2026, league change), both home & away, markets O & Y.
--  * fid 1001: 501 (home) vs 502 (away), 2-1 (O win +1.2, Y win +0.9) — BOTH teams match!
--  * fid 1002: 501 (home) vs 503 (away), 3-0 (O win +0.8, Y loss -1.0)
--  * fid 1003: 501 (home) vs 502 (away), 1-0 (O loss -1.0)
--  * fid 1004: 504 (home) vs 502 (away), 2-2 (O win +1.5)
--  * fid 1005: 503 (home) vs 501 (away), 0-0 (O loss -1.0) — 501 as AWAY loses!
--  * fid 1006: 505 (home) vs 506 (away), 99-99 (synthetic void profit = 0)
--  * fid 1007: h=NULL (missing team ID!) -> excluded_missing_id = 1!
--  * fid 2001..2002: Liga 102 where team 501 plays -> losses (-1, -1)
--  * fid 3001..3055: 55 extra fixtures in Liga 101 (> 1 page of 50 rows!) to prove full-report aggregation & fast performance.
insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag) values
  (1001, 101, 2025, timestamptz '2026-01-02 18:00:00+00', 'FT', 501, 502, 'Alfa FC Old', 'Beta SC', 2, 1),
  (1002, 101, 2026, timestamptz '2026-01-03 18:00:00+00', 'FT', 501, 503, 'Alfa FC', 'Gamma CF', 3, 0),
  (1003, 101, 2026, timestamptz '2026-01-04 18:00:00+00', 'FT', 501, 502, 'Alfa FC', 'Beta SC', 1, 0),
  (1004, 101, 2026, timestamptz '2026-01-05 18:00:00+00', 'FT', 504, 502, 'Delta CD', 'Beta SC', 2, 2),
  (1005, 101, 2026, timestamptz '2026-01-06 18:00:00+00', 'FT', 503, 501, 'Gamma CF', 'Alfa FC', 0, 0),
  (1006, 101, 2026, timestamptz '2026-01-07 18:00:00+00', 'FT', 505, 506, 'Void Home', 'Void Away', 99, 99),
  (1007, 101, 2026, timestamptz '2026-01-08 18:00:00+00', 'FT', null, 502, 'Unknown', 'Beta SC', 3, 1),
  (2001, 102, 2026, timestamptz '2026-01-09 18:00:00+00', 'FT', 501, 601, 'Alfa FC', 'Eng One', 0, 0),
  (2002, 102, 2026, timestamptz '2026-01-10 18:00:00+00', 'FT', 501, 602, 'Alfa FC', 'Eng Two', 1, 0);

insert into scanner.market_history(fid, lid, kick, market, price, book, seen, prob, lo, hi, cnt, observed, slot, in_window, model, home_n, away_n) values
  (1001, 101, timestamptz '2026-01-02 18:00:00+00', 'O', 2.20, 'BookA', timestamptz '2026-01-02 17:00:00+00', 0.60, 1.70, 2.20, 2, timestamptz '2026-01-02 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1001, 101, timestamptz '2026-01-02 18:00:00+00', 'Y', 1.90, 'BookA', timestamptz '2026-01-02 17:00:00+00', 0.60, 1.80, 1.90, 2, timestamptz '2026-01-02 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1002, 101, timestamptz '2026-01-03 18:00:00+00', 'O', 1.80, 'BookA', timestamptz '2026-01-03 17:00:00+00', 0.65, 1.80, 2.00, 2, timestamptz '2026-01-03 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1002, 101, timestamptz '2026-01-03 18:00:00+00', 'Y', 1.90, 'BookA', timestamptz '2026-01-03 17:00:00+00', 0.60, 1.80, 1.90, 2, timestamptz '2026-01-03 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1003, 101, timestamptz '2026-01-04 18:00:00+00', 'O', 1.90, 'BookA', timestamptz '2026-01-04 17:00:00+00', 0.60, 1.90, 1.95, 2, timestamptz '2026-01-04 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1004, 101, timestamptz '2026-01-05 18:00:00+00', 'O', 2.50, 'BookA', timestamptz '2026-01-05 17:00:00+00', 0.55, 1.60, 2.50, 2, timestamptz '2026-01-05 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1005, 101, timestamptz '2026-01-06 18:00:00+00', 'O', 1.90, 'BookA', timestamptz '2026-01-06 17:00:00+00', 0.60, 1.90, 1.95, 2, timestamptz '2026-01-06 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1006, 101, timestamptz '2026-01-07 18:00:00+00', 'O', 2.00, 'BookA', timestamptz '2026-01-07 17:00:00+00', 0.60, 1.90, 2.00, 2, timestamptz '2026-01-07 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (1007, 101, timestamptz '2026-01-08 18:00:00+00', 'O', 2.00, 'BookA', timestamptz '2026-01-08 17:00:00+00', 0.60, 1.90, 2.00, 2, timestamptz '2026-01-08 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (2001, 102, timestamptz '2026-01-09 18:00:00+00', 'O', 2.00, 'BookA', timestamptz '2026-01-09 17:00:00+00', 0.60, 1.90, 2.00, 2, timestamptz '2026-01-09 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10),
  (2002, 102, timestamptz '2026-01-10 18:00:00+00', 'O', 2.00, 'BookA', timestamptz '2026-01-10 17:00:00+00', 0.60, 1.90, 2.00, 2, timestamptz '2026-01-10 17:05:00+00', 60, true, 'geo_poisson_v1', 10, 10);

-- Add 55 extra fixtures (fid 3001..3055) in Liga 101 so report exceeds 1 page (>50 rows).
-- Team 701 (home) wins 40 / 55 at price 2.00 -> net = +25 (matches=55, signals=55).
insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
select 3000 + i, 101, 2026, timestamptz '2026-01-11 12:00:00+00' + make_interval(hours => i * 4), 'FT',
       701, 800 + (i % 5), 'PageHome FC', 'Opp ' || (i % 5),
       case when i <= 40 then 3 else 0 end, 0
from generate_series(1, 55) i;

insert into scanner.market_history(fid, lid, kick, market, price, book, seen, prob, lo, hi, cnt, observed, slot, in_window, model, home_n, away_n)
select 3000 + i, 101, timestamptz '2026-01-11 12:00:00+00' + make_interval(hours => i * 4), 'O', 2.00, 'BookA',
       timestamptz '2026-01-11 11:00:00+00' + make_interval(hours => i * 4), 0.60, 1.90, 2.00, 2,
       timestamptz '2026-01-11 11:05:00+00' + make_interval(hours => i * 4), 60, true, 'geo_poisson_v1', 10, 10
from generate_series(1, 55) i;

-- Upcoming NS fixtures for scanner / possibles / dispatch enforcement tests:
--  * fid 9001: Liga 101, 501 (home) vs 502 (away) -> BOTH match!
--  * fid 9002: Liga 101, 501 (home) vs 503 (away) -> ONLY home matches!
--  * fid 9003: Liga 101, 504 (home) vs 502 (away) -> ONLY away matches!
--  * fid 9004: Liga 101, 502 (home) vs 501 (away) -> INVERTED sides! MUST NOT match!
--  * fid 9005: Liga 102, 501 (home) vs 502 (away) -> WRONG league (102 not in scope)! MUST NOT match!
--  * fid 9006: Liga 101, h=NULL vs 502 (away)     -> MISSING ID! MUST NOT match!
insert into public.sc_games(id, lid, season, kick, status, h, a, home, away) values
  (9001, 101, 2026, now() + interval '4 hours', 'NS', 501, 502, 'Alfa FC', 'Beta SC'),
  (9002, 101, 2026, now() + interval '5 hours', 'NS', 501, 503, 'Alfa FC', 'Gamma CF'),
  (9003, 101, 2026, now() + interval '6 hours', 'NS', 504, 502, 'Delta CD', 'Beta SC'),
  (9004, 101, 2026, now() + interval '7 hours', 'NS', 502, 501, 'Beta SC', 'Alfa FC'),
  (9005, 102, 2026, now() + interval '8 hours', 'NS', 501, 502, 'Alfa FC', 'Beta SC'),
  (9006, 101, 2026, now() + interval '9 hours', 'NS', null, 502, 'Unknown', 'Beta SC');

insert into public.sc_board(id, lid, season, kick, status, h, a, home, away, probs)
select id, lid, season, kick, status, h, a, home, away, '{"O":0.65,"Y":0.65}'::jsonb
from public.sc_games where id between 9001 and 9006;

insert into public.sc_prices(fid, market, price, book, seen)
select g.id, m, 2.00, 'BookA', now() - interval '10 minutes'
from public.sc_games g cross join unnest(array['O','Y']) m
where g.id between 9001 and 9006;

-- Capture pre-patch league_snapshot for parity assertion!
create temp table pre_patch_snap as
select (
  (select set_config('test.uid', '22222222-2222-4222-8222-222222222222', false)) is not null
  and true
) as ok,
(public.sc_backtest_prices('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154', date '2026-01-01', date '2026-01-31', null, 0)->>'league_snapshot') as snap;

-- 5. Apply Fase A proposal SQL!
\i docs/proposals/backtest-team-scope.sql

-- 6. Comprehensive behavioral, security, concurrency, enforcement, and history assertions.
do $$
declare
  owner_id constant uuid := '11111111-1111-4111-8111-111111111111';
  acct_a constant uuid := '22222222-2222-4222-8222-222222222222';
  acct_b constant uuid := '33333333-3333-4333-8333-333333333333';
  bot_a constant uuid := 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154';
  bot_legacy constant uuid := 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbb0154';
  bot_pw constant uuid := 'cccccccc-cccc-4ccc-8ccc-cccccccc0154';
  base_perms jsonb := '{"vip":true,"consensus":false,"frequency":false,"league_profit":true,"comparisons":false,"yield_filter":false,"league_mutes":true,"ev_filter":false,"team_scope":false}';
  r jsonb;
  ls jsonb;
  ts jsonb;
  poss jsonb;
  claim jsonb;
  b_row public.sc_bots%rowtype;
  old_snap text;
  g501 jsonb;
  g502 jsonb;
  g701 jsonb;
  v_err text;
begin
  -- A. ACLs and default OFF checks
  assert not has_function_privilege('anon', 'public.sc_bt_team_scope(uuid,text,date,date,text,text,text,text,bigint,bigint,text,jsonb,integer,numeric,numeric)', 'EXECUTE'), 'anon must not execute sc_bt_team_scope';
  assert has_function_privilege('authenticated', 'public.sc_bt_team_scope(uuid,text,date,date,text,text,text,text,bigint,bigint,text,jsonb,integer,numeric,numeric)', 'EXECUTE'), 'authenticated must execute sc_bt_team_scope';
  assert not has_table_privilege('anon', 'scanner.bt_team_scope', 'SELECT'), 'anon must not read bt_team_scope';
  assert not has_table_privilege('authenticated', 'scanner.bt_team_scope', 'SELECT'), 'authenticated must not directly read bt_team_scope';
  assert not has_function_privilege('authenticated', 'scanner.bt_team_scope_match(public.sc_bots,integer,text,integer,integer)', 'EXECUTE'), 'internal helper must stay private';

  assert scanner.has_access(owner_id, 'team_scope'), 'owner always has team_scope';
  assert not scanner.has_access(acct_a, 'team_scope'), 'non-owner defaults to team_scope=false';
  assert not scanner.has_access(acct_b, 'team_scope'), 'other non-owner defaults to team_scope=false';

  -- B. Without permission, sc_backtest_prices omits team_scope/team_report and preserves exact league_snapshot parity!
  perform set_config('test.uid', acct_a::text, true);
  select snap into old_snap from pre_patch_snap;
  r := public.sc_backtest_prices(bot_a, date '2026-01-01', date '2026-01-31', null, 0);
  assert r->>'league_snapshot' = old_snap, 'league_snapshot must remain byte-for-byte unchanged';
  assert not (r ? 'team_scope') and not (r ? 'team_report'), 'non-permitted user must not receive team_scope payload';

  -- Confirm league scope first: League 101 + Market O only (Liga 102 is losing, Market Y is excluded!).
  ls := public.sc_bt_league_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'league_scope'->>'signature', 0, '[{"lid":101,"market":"O"}]'::jsonb, 2, 0);
  assert (ls->>'revision')::bigint = 1;

  -- Non-permitted apply must fail with insufficient_privilege (42501)
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', 'x', r->'league_scope'->>'signature', 0, 1, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"}]'::jsonb, 2, 0, 0);
    raise exception 'Expected insufficient_privilege';
  exception when insufficient_privilege then null; end;

  -- C. Admin grants team_scope ONLY to acct_a via sc_owner_permissions (also verify unknown key rejected)
  perform set_config('test.uid', owner_id::text, true);
  begin
    perform public.sc_owner_permissions(acct_a, 1, base_perms || '{"bogus":true}'::jsonb);
    raise exception 'Expected invalid permission key rejection';
  exception when others then
    if sqlerrm <> 'Permisos inválidos' then raise; end if;
  end;
  perform public.sc_owner_permissions(acct_a, 1, base_perms || '{"team_scope":true}'::jsonb);
  assert scanner.has_access(acct_a, 'team_scope');
  assert not scanner.has_access(acct_b, 'team_scope');

  -- D. Single-pass sc_backtest_prices with permission verifies exact manual reference math + coverage!
  perform set_config('test.uid', acct_a::text, true);
  r := public.sc_backtest_prices(bot_a, date '2026-01-01', date '2026-01-31', null, 0);
  assert r->>'league_snapshot' = old_snap, 'league_snapshot unchanged even when team_report is included';
  assert (r->'team_report'->>'has_league_scope')::boolean;
  assert (r->'team_report'->>'league_revision')::bigint = 1;
  -- Total signals in Liga 101 Market O = 7 (1001..1007) + 55 (3001..3055) = 62.
  -- fid 1007 has h=NULL -> excluded_missing_id = 1, resolved_signals = 61!
  assert (r->'team_report'->'coverage'->>'total_in_league_scope')::int = 62, 'expected 62 signals in league scope, got ' || (r->'team_report'->'coverage'->>'total_in_league_scope');
  assert (r->'team_report'->'coverage'->>'resolved_signals')::int = 61;
  assert (r->'team_report'->'coverage'->>'excluded_missing_id')::int = 1;
  assert (r->'team_report'->'coverage'->'seasons')::text = '[2025, 2026]';
  -- Verify manual reference for Team 501 home in (101, O):
  -- fids 1001 (+1.2), 1002 (+0.8), 1003 (-1.0) -> matches=3, signals=3, wins=2, losses=1, voids=0, net=1.0, profit=2.0 (stake=2), yield=33.3333, team_name='Alfa FC' (latest), seasons=[2025,2026]
  select el into g501 from jsonb_array_elements(r->'team_report'->'groups') el
  where (el->>'lid')::int=101 and el->>'market'='O' and (el->>'team_id')::int=501 and el->>'side'='home';
  assert g501 is not null;
  assert (g501->>'matches')::int = 3 and (g501->>'signals')::int = 3 and (g501->>'wins')::int = 2 and (g501->>'losses')::int = 1;
  assert (g501->>'net')::numeric = 1.0 and (g501->>'profit')::numeric = 2.0 and (g501->>'yield')::numeric = 33.3333;
  assert g501->>'team_name' = 'Alfa FC' and (g501->'seasons')::text = '[2025, 2026]';
  -- Verify Team 502 away in (101, O): fids 1001 (+1.2), 1003 (-1.0), 1004 (+1.5) -> matches=3, net=1.7, profit=3.4, yield=56.6667
  select el into g502 from jsonb_array_elements(r->'team_report'->'groups') el
  where (el->>'lid')::int=101 and el->>'market'='O' and (el->>'team_id')::int=502 and el->>'side'='away';
  assert (g502->>'matches')::int = 3 and (g502->>'net')::numeric = 1.7 and (g502->>'profit')::numeric = 3.4;
  -- Verify PageHome FC (701) across >50 rows (55 matches, 40 wins, 15 losses, net=+25, profit=+50)
  select el into g701 from jsonb_array_elements(r->'team_report'->'groups') el
  where (el->>'lid')::int=101 and el->>'market'='O' and (el->>'team_id')::int=701 and el->>'side'='home';
  assert (g701->>'matches')::int = 55 and (g701->>'wins')::int = 40 and (g701->>'net')::numeric = 25;
  -- Verify League 102 and Market Y (NOT in confirmed bt_league_scope) do NOT appear in team_report!
  assert not exists (select 1 from jsonb_array_elements(r->'team_report'->'groups') el where (el->>'lid')::int = 102 or el->>'market' = 'Y');

  -- E. Cross-account rejection (acct_b cannot read or modify bot_a!)
  perform set_config('test.uid', acct_b::text, true);
  begin
    perform public.sc_bt_team_scope(bot_a, 'get');
    raise exception 'Cross-account get accepted';
  exception when insufficient_privilege then null; end;

  -- F. Atomic rejection checks (ZERO partial writes!)
  perform set_config('test.uid', acct_a::text, true);
  -- 1. Missing/implicit match_mode rejected
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 0, 1, null, '[{"lid":101,"market":"O","team_id":501,"side":"home"}]'::jsonb, 2, 0, 0);
    raise exception 'Null match_mode accepted';
  exception when others then if sqlerrm not like '%modo de coincidencia%' then raise; end if; end;
  -- 2. Tampered signature rejected
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', 'tampered-sig', 0, 1, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"}]'::jsonb, 2, 0, 0);
    raise exception 'Tampered signature accepted';
  exception when others then if sqlerrm not like '%reglas del bot cambiaron%' then raise; end if; end;
  -- 3. Tampered team_snapshot rejected
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', 'tampered-team-snap', r->'league_scope'->>'signature', 0, 1, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"}]'::jsonb, 2, 0, 0);
    raise exception 'Tampered team_snapshot accepted';
  exception when others then if sqlerrm not like '%backtesting cambiaron%' then raise; end if; end;
  -- 4. Stale expected_league_revision rejected
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 0, 99, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"}]'::jsonb, 2, 0, 0);
    raise exception 'Stale league_revision accepted';
  exception when others then if sqlerrm not like '%selección de ligas cambió%' then raise; end if; end;
  -- 5. Duplicate selection entry rejected
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 0, 1, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"},{"lid":101,"market":"O","team_id":501,"side":"home"}]'::jsonb, 2, 0, 0);
    raise exception 'Duplicate selection accepted';
  exception when others then if sqlerrm not like '%duplicados%' then raise; end if; end;
  -- 6. Mix valid + ineligible (501 away has profit < 0, or 505 home has profit = 0) -> atomic reject!
  begin
    perform public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 0, 1, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"},{"lid":101,"market":"O","team_id":501,"side":"away"}]'::jsonb, 1, 0, 0);
    raise exception 'Ineligible team accepted';
  exception when others then if sqlerrm not like '%no cumple los umbrales%' then raise; end if; end;
  assert not exists (select 1 from scanner.bt_team_scope where bot = bot_a), 'No partial write allowed on rejected apply';

  -- G. Queue two pending alerts before apply: fid 9001 (matches) and fid 9004 (inverted sides, does NOT match)
  insert into scanner.alerts(bot, fid, market, price, book, prob, ev, seen, kick, model, state)
  select bot_a, g.id, 'O', 2.00, 'BookA', 0.65, 30.0, now() - interval '5 minutes', g.kick, 'geo_poisson_v1', 'queued'
  from public.sc_games g where g.id in (9001, 9004);

  -- Apply valid OR ('any') selection: 501-home AND 502-away in (101, O)
  ts := public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 0, 1, 'any', '[{"lid":101,"market":"O","team_id":501,"side":"home"},{"lid":101,"market":"O","team_id":502,"side":"away"}]'::jsonb, 2, 1.0, 10);
  assert (ts->>'enabled')::boolean and ts->>'effective_state' = 'active' and ts->>'match_mode' = 'any' and (ts->>'revision')::bigint = 1;
  assert (ts->>'expired_unsent')::int = 1, 'fid 9004 queued alert must expire on apply';
  assert (select state from scanner.alerts where bot=bot_a and fid=9001 and market='O') = 'queued';
  assert (select state from scanner.alerts where bot=bot_a and fid=9004 and market='O') = 'expired';

  -- H. Check sc_bot_possibles in OR ('any') mode: ONLY 9001, 9002, 9003 in market O! (NOT 9004 inverted, NOT 9005 wrong league, NOT 9006 null h, NOT market Y!)
  poss := public.sc_bot_possibles(bot_a);
  assert (select array_agg((x->>'fid')::int order by (x->>'fid')::int) from jsonb_array_elements(poss->'rows') x) = array[9001, 9002, 9003],
    'OR possibles mismatch: ' || (poss->'rows')::text;

  -- I. Run scanner.scan() -> creates picks ONLY for 9001, 9002, 9003 (1 pick each, NO duplicate on 9001 where both match!)
  -- while untouched bot_legacy creates picks for ALL 6 fixtures x 2 markets = 12 picks!
  perform scanner.scan();
  assert (select array_agg(fid order by fid) from public.sc_picks where bot = bot_a and fid between 9000 and 9999) = array[9001, 9002, 9003],
    'scanner.scan OR mismatch';
  assert (select count(*) from public.sc_picks where bot = bot_legacy and fid between 9000 and 9999) = 12,
    'unmodified legacy bot must keep exact behavior';
  -- Verify filter_league_queue blocks out-of-scope alert insertion (fid 9004)
  insert into scanner.alerts(bot, fid, market, price, book, prob, ev, seen, kick, model, state)
  select bot_a, g.id, 'O', 2.00, 'BookA', 0.65, 30.0, now() - interval '5 minutes', g.kick, 'geo_poisson_v1', 'queued'
  from public.sc_games g where g.id = 9004 on conflict do nothing;
  assert (select state from scanner.alerts where bot = bot_a and fid = 9004 and market = 'O') = 'expired', 'filter_league_queue must block out-of-scope alert';

  -- J. Switch to AND ('both') mode -> ONLY 9001 qualifies!
  delete from public.sc_picks where bot = bot_a and fid between 9000 and 9999;
  delete from scanner.alerts where bot = bot_a;
  insert into scanner.alerts(bot, fid, market, price, book, prob, ev, seen, kick, model, state)
  select bot_a, g.id, 'O', 2.00, 'BookA', 0.65, 30.0, now() - interval '5 minutes', g.kick, 'geo_poisson_v1', 'queued'
  from public.sc_games g where g.id in (9001, 9002);

  ts := public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 1, 1, 'both', '[{"lid":101,"market":"O","team_id":501,"side":"home"},{"lid":101,"market":"O","team_id":502,"side":"away"}]'::jsonb, 2, 1.0, 10);
  assert ts->>'match_mode' = 'both' and (ts->>'revision')::bigint = 2 and (ts->>'expired_unsent')::int = 1;
  assert (select state from scanner.alerts where bot=bot_a and fid=9002 and market='O') = 'expired';
  poss := public.sc_bot_possibles(bot_a);
  assert (select array_agg((x->>'fid')::int) from jsonb_array_elements(poss->'rows') x) = array[9001], 'AND possibles must only include 9001';
  perform scanner.scan();
  assert (select array_agg(fid) from public.sc_picks where bot = bot_a and fid between 9000 and 9999) = array[9001], 'AND scanner.scan must only create 9001';

  -- K. Verify scan_poisson_windows enforcement too!
  insert into scanner.bt_league_scope(bot, selection, revision) values (bot_pw, '{"O":[101]}'::jsonb, 1);
  select * into b_row from public.sc_bots where id = bot_pw;
  insert into scanner.bt_team_scope(bot, enabled, match_mode, selection, rules_signature, league_revision, version, revision)
  values (bot_pw, true, 'both', '{"O":{"101":{"home":[501],"away":[502]}}}'::jsonb, scanner.bt_team_rules_signature(b_row), 1, 1, 1);
  delete from public.sc_picks where bot = bot_pw;
  perform scanner.scan_poisson_windows(now());
  assert (select array_agg(fid) from public.sc_picks where bot = bot_pw) = array[9001], 'scan_poisson_windows must enforce team scope';

  -- L. Operational toggle (telegram_muted) keeps team scope active; strategy rule edit invalidates fail-closed!
  update public.sc_bots set telegram_muted = true where id = bot_a;
  assert public.sc_bt_team_scope(bot_a, 'get')->>'effective_state' = 'active', 'Operational mute must not invalidate team scope';
  update public.sc_bots set telegram_muted = false where id = bot_a;

  update public.sc_bots set pmin = 55 where id = bot_a;
  assert public.sc_bt_team_scope(bot_a, 'get')->>'effective_state' = 'invalidated_rules', 'Rule edit must invalidate team scope';
  select * into b_row from public.sc_bots where id = bot_a;
  assert not scanner.bt_team_scope_match(b_row, 101, 'O', 501, 502), 'Invalidated rules must fail-closed';
  -- Queued alert for 9001 must expire on sc_telegram('claim') when invalidated!
  claim := public.sc_telegram('synthetic-scanner-token', 'claim', null, null, null);
  assert (select state from scanner.alerts where bot=bot_a and fid=9001 and market='O') = 'expired', 'sc_telegram claim must expire alerts invalidated by rule drift';
  update public.sc_bots set pmin = 50 where id = bot_a;
  assert public.sc_bt_team_scope(bot_a, 'get')->>'effective_state' = 'active';

  -- M. League scope reset puts team scope in invalidated_league_reset (fail-closed, NOT auto-deleted, NOT silently widened!)
  perform public.sc_bt_league_scope(bot_a, 'reset', expected_revision => 1);
  ts := public.sc_bt_team_scope(bot_a, 'get');
  assert (ts->>'enabled')::boolean and ts->>'effective_state' = 'invalidated_league_reset', 'League reset must leave team scope explicitly invalidated (fail-closed)';
  select * into b_row from public.sc_bots where id = bot_a;
  assert not scanner.bt_team_scope_match(b_row, 101, 'O', 501, 502), 'League reset must NEVER widen team scope silently';

  -- N. Independent team scope reset clears ONLY team scope while preserving restored/confirmed bt_league_scope!
  r := public.sc_backtest_prices(bot_a, date '2026-01-01', date '2026-01-31', null, 0);
  ls := public.sc_bt_league_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'league_scope'->>'signature', 2, '[{"lid":101,"market":"O"}]'::jsonb, 2, 0);
  assert (ls->>'revision')::bigint = 3;
  ts := public.sc_bt_team_scope(bot_a, 'reset', expected_revision => 2);
  assert not (ts->>'enabled')::boolean and ts->>'effective_state' = 'off' and (ts->>'revision')::bigint = 3;
  assert (public.sc_bt_league_scope(bot_a, 'get')->'selection'->>'O') = '[101]', 'Team reset must preserve bt_league_scope!';

  -- O. Re-apply team scope, then revoke team_scope permission via sc_owner_permissions -> pauses bot & expires alerts!
  r := public.sc_backtest_prices(bot_a, date '2026-01-01', date '2026-01-31', null, 0);
  ts := public.sc_bt_team_scope(bot_a, 'apply', date '2026-01-01', date '2026-01-31', null, r->>'league_snapshot', r->'team_report'->>'team_snapshot', r->'league_scope'->>'signature', 3, 3, 'both', '[{"lid":101,"market":"O","team_id":501,"side":"home"},{"lid":101,"market":"O","team_id":502,"side":"away"}]'::jsonb, 2, 1.0, 10);
  assert (ts->>'revision')::bigint = 4;
  delete from scanner.alerts where bot = bot_a;
  insert into scanner.alerts(bot, fid, market, price, book, prob, ev, seen, kick, model, state)
  select bot_a, g.id, 'O', 2.00, 'BookA', 0.65, 30.0, now() - interval '5 minutes', g.kick, 'geo_poisson_v1', 'queued'
  from public.sc_games g where g.id = 9001;
  perform set_config('test.uid', owner_id::text, true);
  r := public.sc_owner_permissions(acct_a, 2, base_perms);
  assert (r->>'paused')::int >= 1, 'Revoking team_scope must pause active bots using bt_team_scope';
  assert not (select active from public.sc_bots where id = bot_a), 'bot_a must be paused on permission revoke';
  assert (select state from scanner.alerts where bot = bot_a and fid = 9001 and market = 'O') = 'expired';
  -- Re-grant so PostgREST stage (if run before rollback) has clean active state!
  perform public.sc_owner_permissions(acct_a, 3, base_perms || '{"team_scope":true}'::jsonb);
  update public.sc_bots set active = true where id = bot_a;

  -- P. Verify pre-existing settled historical pick remained 100% intact!
  assert (select profit = 1.10 and eval_state = 'eligible' and rules->>'legacy' = 'true' from public.sc_picks where bot = bot_a and fid = 999001),
    'Historical pick must remain 100% unchanged';
end $$;

-- 7. Performance check (single-pass bulk aggregation plan on >60 signals, zero N+1).
do $$
declare
  t0 timestamptz := clock_timestamp();
  r jsonb;
  ms numeric;
begin
  perform set_config('test.uid', '22222222-2222-4222-8222-222222222222', true);
  r := public.sc_backtest_prices('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154', date '2026-01-01', date '2026-01-31', null, 0);
  ms := extract(epoch from (clock_timestamp() - t0)) * 1000;
  assert (r->'team_report'->'coverage'->>'resolved_signals')::int = 61;
  assert ms < 5000, 'Single-pass backtest with team_report exceeded latency guard: ' || ms || ' ms';
  raise notice 'PG17 BACKTEST TEAM SCOPE SINGLE-PASS TIMING: % ms (61 resolved signals across >1 page)', round(ms, 2);
end $$;

-- 8. Verify EXPLAIN (ANALYZE, BUFFERS) on the bulk team aggregation query uses PK index on sc_games (0 sequential N+1 scans).
explain (analyze, buffers)
with ls as (select selection, revision from scanner.bt_league_scope where bot = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaa0154'),
raw_series as (
  select h.fid, h.lid, h.market, (h.price - 1)::numeric as profit, extract(epoch from h.kick) as kick_epoch
  from scanner.market_history h where h.lid = 101 and h.market = 'O'
)
select rs.fid, g.h, g.a, g.season
from raw_series rs
join ls on ls.selection is not null
left join public.sc_games g on g.id = rs.fid and g.lid = rs.lid and abs(extract(epoch from g.kick) - rs.kick_epoch) < 1
where coalesce((ls.selection -> rs.market) @> to_jsonb(array[rs.lid]), false);
