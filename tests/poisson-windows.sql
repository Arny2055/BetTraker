-- Ephemeral PostgreSQL behavioral test for Issue #109 (Poisson historical venue windows 5/10/15).
-- Synthetic data only. Verifies schema, ACLs, constraints, temporal cutoff, cross-season venue pool,
-- zero silent fallback, all 6 models, scanner/possibles/backtest/yield/profit separation, and full rollback.
\set ON_ERROR_STOP on

create schema scanner;
do $$begin
  if not exists (select from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
end$$;

-- Minimal production-equivalent schema tables
create table public.sc_leagues (
  id integer primary key,
  season integer not null,
  active boolean not null default true,
  loaded timestamptz,
  rank integer not null default 1
);

create table public.sc_games (
  id integer primary key,
  lid integer not null,
  season integer not null,
  kick timestamptz not null,
  status text not null,
  h integer not null,
  a integer not null,
  home text not null default 'Home',
  away text not null default 'Away',
  hg integer,
  ag integer
);

create table scanner.prev_season_fixtures (
  id integer primary key,
  lid integer not null,
  season integer not null,
  kick timestamptz not null,
  status text not null,
  h integer not null,
  a integer not null,
  hg integer,
  ag integer
);

create table scanner.bt_results (
  fid integer primary key,
  kick timestamptz not null,
  hg integer not null,
  ag integer not null,
  known_at timestamptz not null,
  source text default 'api'
);

create table public.sc_bots (
  id uuid primary key,
  owner uuid not null,
  name text not null default 'Bot',
  active boolean not null default true,
  deleted_at timestamptz,
  model text not null default 'geo_poisson_v1',
  bookmaker text,
  leagues integer[] not null default array[10],
  muted_leagues integer[] not null default '{}',
  markets text[] not null default array['1','O'],
  pmin numeric not null default 1,
  pmax numeric not null default 100,
  omin numeric not null default 1.01,
  omax numeric not null default 100,
  emin numeric not null default -100,
  emax numeric not null default 1000,
  mode text not null default 'all',
  scan_mode text not null default 'continuous48',
  scan_hours integer[] not null default '{}',
  frequency_rules jsonb not null default '{}'::jsonb,
  telegram_muted boolean not null default false,
  auto_mute boolean not null default false,
  mute_sample integer not null default 3,
  mute_yield numeric not null default 0,
  mute_wait boolean not null default false,
  stake numeric not null default 1,
  stake_unit text not null default 'u'
);

grant select(id,owner,name,active,deleted_at,model,bookmaker,leagues,markets),
      insert(id,owner,name,active,model,bookmaker,leagues,markets),
      update(name,active,model,bookmaker,leagues,markets)
on public.sc_bots to authenticated;

create table public.sc_prices (
  fid integer not null,
  market text not null,
  price numeric not null,
  book text not null,
  seen timestamptz not null,
  primary key (fid, market)
);

create table scanner.odds_checks (
  fid integer not null,
  kickoff timestamptz not null,
  minutes_before integer not null,
  target timestamptz not null,
  requested timestamptz not null,
  finished timestamptz not null,
  evaluated_at timestamptz,
  error text,
  book_prices jsonb,
  quotes jsonb,
  probabilities jsonb,
  model_snapshot jsonb,
  frequency_snapshot jsonb,
  provider_checked timestamptz,
  provider_updated_at timestamptz
);

create table scanner.market_history (
  fid integer not null,
  lid integer not null,
  kick timestamptz not null,
  market text not null,
  price numeric not null,
  book text not null,
  seen timestamptz not null,
  prob numeric,
  lo numeric,
  hi numeric,
  cnt integer,
  observed timestamptz not null,
  slot integer,
  in_window boolean,
  model text not null,
  home_n bigint,
  away_n bigint,
  frequency_snapshot jsonb,
  primary key (fid, kick, market, model, observed)
);

create table public.sc_picks (
  bot uuid not null,
  fid integer not null,
  market text not null,
  entry_kick timestamptz not null,
  price numeric not null,
  book text,
  prob numeric,
  ev numeric,
  seen timestamptz,
  rules jsonb not null,
  created timestamptz not null default now(),
  eval_state text not null default 'eligible',
  profit numeric,
  primary key (bot, fid, market, entry_kick)
);

create table scanner.alerts (
  bot uuid not null,
  fid integer not null,
  market text not null,
  kick timestamptz not null,
  model text not null,
  price numeric not null,
  book text,
  prob numeric,
  ev numeric,
  seen timestamptz,
  state text not null default 'queued',
  sent_at timestamptz,
  message_id bigint,
  primary key (bot, fid, market, kick)
);

create table scanner.telegram_links (account_id uuid primary key);
create table scanner.bt_league_scope (bot uuid primary key, selection jsonb);
create table scanner.bot_ev_filter (bot uuid primary key, enabled boolean not null default false, revision bigint not null default 1);
create table scanner.bot_ev_decisions (
  bot uuid not null,
  fid integer not null,
  market text not null,
  entry_kick timestamptz not null,
  model text not null,
  price numeric not null,
  book text,
  ev numeric,
  seen timestamptz,
  decision text,
  decided_at timestamptz,
  last_decision text,
  last_decided_at timestamptz
);
create table scanner.band_config (bot uuid not null, dim text not null, enabled boolean not null default false, primary key (bot, dim));
create table scanner.band_log (
  bot uuid not null,
  fid integer not null,
  market text not null,
  kick timestamptz not null,
  model text not null,
  sig text not null,
  mask integer not null,
  passed integer not null,
  observed_at timestamptz not null,
  primary key (bot, fid, market, kick)
);
create table scanner.maher_fits (lid integer not null, season integer not null, source_signature text, primary key (lid, season));
create table public.sc_board (
  id integer primary key,
  lid integer,
  season integer,
  h integer,
  a integer,
  home text,
  away text,
  kick timestamptz,
  status text,
  x float8, y float8, hn integer, an integer,
  probs jsonb,
  force_home float8, force_away float8, mu_home float8, mu_away float8, force_probs jsonb,
  maher_home float8, maher_away float8, maher_home_n integer, maher_away_n integer, maher_trained_at timestamptz, maher_probs jsonb,
  dixon_home float8, dixon_away float8, dixon_home_n integer, dixon_away_n integer, dixon_rho float8, dixon_trained_at timestamptz, dixon_source_maher_at timestamptz, dixon_probs jsonb,
  cmp_home float8, cmp_away float8, cmp_home_n integer, cmp_away_n integer, cmp_nu float8, cmp_trained_at timestamptz, cmp_source_maher_at timestamptz, cmp_probs jsonb,
  consensus_probs jsonb, consensus_weights jsonb, consensus_trained_at timestamptz
);

create view scanner.training_games as
select g.id, g.lid, g.season, g.kick, g.status, g.h, g.a, g.hg, g.ag, t.known_at as result_known_at
from public.sc_games g
left join scanner.bt_results t on t.fid = g.id and t.kick = g.kick and t.hg = g.hg and t.ag = g.ag
where g.status = 'FT' and g.hg is not null and g.ag is not null;

-- Minimal faithful math & helper functions
create function scanner.verified_account() returns uuid language sql stable as $$
  select nullif(current_setting('test.uid', true), '')::uuid
$$;
create function scanner.has_access(uuid, text) returns boolean language sql stable as $$select true$$;
create function scanner.bot_access_ok(public.sc_bots) returns boolean language sql stable as $$select true$$;
create function scanner.odds_source_usable(timestamptz, timestamptz, timestamptz, timestamptz) returns boolean language sql immutable as $$select true$$;
create function scanner.book_price(jsonb, jsonb, text, text) returns numeric language sql immutable as $$
  select coalesce(($1->$3->>$4)::numeric, ($2->>$4)::numeric)
$$;
create function scanner.frequency_pass_v2(jsonb, text, jsonb) returns boolean language sql immutable as $$select true$$;
create function scanner.frequency_bayes_v1(jsonb) returns jsonb language sql immutable as $$select null::jsonb$$;
create function scanner.scan_hours_slots(integer[]) returns integer[] language sql immutable as $$
  select coalesce(array_agg(x * 60), '{}'::integer[]) from unnest(coalesce($1, '{}'::integer[])) x
$$;
create function scanner.ev_bucket_key(numeric) returns text language sql immutable as $$
  select case when $1 is null then null when $1 >= 0 then '0_3' else '-3_0' end
$$;
create function scanner.ev_range_silent(public.sc_bots, text, numeric) returns boolean language sql stable as $$select false$$;
create function scanner.band_range_silent(public.sc_bots, text, text, numeric, numeric) returns boolean language sql stable as $$select false$$;

create function public.sc_poisson(x float8, y float8) returns jsonb language plpgsql immutable as $$
declare
  p1 float8 := 0; px float8 := 0; p2 float8 := 0; po float8 := 0; py float8 := 0;
  i int; j int; pi float8; pj float8; p float8;
  fi float8 := 1; fj float8;
begin
  for i in 0..8 loop
    if i > 0 then fi := fi * i; end if;
    pi := exp(-x) * power(x, i) / fi;
    fj := 1;
    for j in 0..8 loop
      if j > 0 then fj := fj * j; end if;
      pj := exp(-y) * power(y, j) / fj;
      p := pi * pj;
      if i > j then p1 := p1 + p; elsif i = j then px := px + p; else p2 := p2 + p; end if;
      if i + j >= 3 then po := po + p; end if;
      if i > 0 and j > 0 then py := py + p; end if;
    end loop;
  end loop;
  return jsonb_build_object('1', round(p1::numeric, 6), 'X', round(px::numeric, 6), '2', round(p2::numeric, 6),
    'O', round(po::numeric, 6), 'U', round((1 - po)::numeric, 6), 'Y', round(py::numeric, 6), 'N', round((1 - py)::numeric, 6));
end $$;

create function scanner.dixon_probabilities(base jsonb, x float8, y float8, rho float8) returns jsonb language sql immutable as $$
  select case when base is null or rho is null then null else base end
$$;
create function scanner.cmp_variance(mu float8, nu float8) returns float8 language sql immutable as $$
  select mu / greatest(nu, 0.25)
$$;
create function scanner.cmp_market_probs(x float8, y float8, nu float8) returns jsonb language sql immutable as $$
  select public.sc_poisson(x, y)
$$;
create function scanner.valid_market_probabilities(p jsonb) returns boolean language sql immutable as $$
  select p is not null and p ?& array['1','X','2','O','U','Y','N']
$$;
create function scanner.consensus_fit(n int, losses float8[]) returns jsonb language sql immutable as $$
  select jsonb_build_object('n', coalesce(n, 0), 'w', jsonb_build_array(0.2, 0.2, 0.2, 0.2, 0.2))
$$;
create function public.sc_consensus_probs(p1 jsonb, p2 jsonb, p3 jsonb, p4 jsonb, p5 jsonb, w jsonb) returns jsonb language sql immutable as $$
  select case when p1 is null or p2 is null or p3 is null or p4 is null or p5 is null or w is null then null else p3 end
$$;
create function scanner.archive_start_for(p_model text, p_house text default null) returns timestamptz language sql stable as $$
  select min(observed) from scanner.market_history where model = p_model
$$;
create function scanner.r2_history_for_kicks(p_model text, p_markets text[], p_kicks timestamptz[], p_include_freq boolean default false)
returns table(fid int, lid int, kick timestamptz, observed timestamptz, seen timestamptz, slot int, market text, prob numeric, lo numeric, hi numeric, cnt int, book text, price numeric, in_window boolean, home_n bigint, away_n bigint, frequency_snapshot jsonb)
language sql stable as $$
  select null::int,null::int,null::timestamptz,null::timestamptz,null::timestamptz,null::int,null::text,null::numeric,null::numeric,null::numeric,null::int,null::text,null::numeric,null::boolean,null::bigint,null::bigint,null::jsonb where false
$$;

-- Pre-109 stubs for patched routines (exact markers expected by bot-poisson-windows.sql)
create function scanner.yield_silent(b public.sc_bots, l integer, m text) returns boolean language sql stable set search_path = '' as $$
  select case when not b.auto_mute then false else
  (select case when count(*) < b.mute_sample then b.mute_wait else sum(p.profit) * 100 < b.mute_yield * count(*) end
   from public.sc_picks p join public.sc_games g on g.id = p.fid
   where p.bot = b.id and g.lid = l and p.rules->>'model' = m and p.eval_state = 'eligible' and p.profit <> 0) end
$$;

create function scanner.scan() returns void language plpgsql security definer set search_path = '' as $function$
begin
  with authorized_bots as materialized (
    select * from public.sc_bots b where active and deleted_at is null and scanner.bot_access_ok(b)
  )
  insert into scanner.alerts (bot, fid, market, price, book, prob, ev, seen, kick, model)
  select b.id, 0, '1', 2.0, 'B', 0.5, 0, now(), now(), b.model from authorized_bots b where false
  on conflict do nothing;
end$function$;

create function scanner.refresh_maher(p_limit integer default 5) returns jsonb language plpgsql set search_path = '' as $function$
declare done integer := 0; pairs integer := 0;
begin
  return jsonb_build_object('leagues',done,'matchups',pairs);
end$function$;

create function scanner.refresh_consensus() returns integer language plpgsql set search_path = '' as $function$
declare num int := 0;
begin
  perform 1;
  get diagnostics num=row_count;return num;
end$function$;

create function public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer default 0)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
declare
  b public.sc_bots%rowtype;
  start_at timestamptz;
  end_at timestamptz;
  output jsonb;
begin
  select * into b from public.sc_bots where id = target and deleted_at is null and owner = scanner.verified_account();
  if not found then raise exception 'Bot no disponible'; end if;
  house := case when house is null then b.bookmaker else nullif(house, '') end;
  start_at := first_day::timestamp at time zone 'America/Mexico_City';
  end_at := (last_day + 1)::timestamp at time zone 'America/Mexico_City';
  with games as materialized (
    select g.id, g.lid, g.kick, g.hg, g.ag from public.sc_games g
    where g.lid = any(b.leagues) and g.kick >= start_at and g.kick < end_at and g.kick < now()
      and g.status in ('FT', 'AET', 'PEN') and g.hg is not null and g.ag is not null
  ), game_kicks as materialized (
    select coalesce(array_agg(distinct kick), '{}'::timestamptz[]) as kicks from games
  ), r2_rows as materialized (
    select * from scanner.r2_history_for_kicks(b.model,b.markets,(select kicks from game_kicks),false)
  ), history_src as (
    select h.fid,h.lid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.in_window,h.home_n,h.away_n,h.frequency_snapshot,h.model
    from games g join scanner.market_history h on h.fid=g.id and h.kick=g.kick and h.lid=g.lid and h.model=b.model and h.market=any(b.markets)
    where h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
    union all
    select r.fid,r.lid,r.kick,r.observed,r.seen,r.slot,r.market,r.prob,r.lo,r.hi,r.cnt,r.book,r.price,r.in_window,r.home_n,r.away_n,r.frequency_snapshot,b.model as model
    from r2_rows r join games g on g.id=r.fid and g.lid=r.lid and g.kick=r.kick
  ), observations as (
    select h.* from history_src h
    where h.model=b.model
      and ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and false))
  )
  select jsonb_build_object(
    'model',b.model,'house',house,
    'archive_start',scanner.archive_start_for(b.model,house),
    'total',count(*)
  ) into output from observations;
  return output;
end$function$;

create function public.sc_ev_profit_by_model() returns jsonb language sql stable as $$select '{}'::jsonb$$;
create function public.sc_filter_combination_profit() returns jsonb language sql stable as $$select '{}'::jsonb$$;

-- Apply proposal (and verify idempotency by applying a second time!)
\ir ../docs/proposals/bot-poisson-windows.sql
\ir ../docs/proposals/bot-poisson-windows.sql

-- 1. Verify ACLs & CHECK constraints
do $$
declare
  u1 uuid := '00000000-0000-0000-0000-000000000001';
begin
  assert has_column_privilege('authenticated', 'public.sc_bots', 'poisson_window', 'SELECT');
  assert has_column_privilege('authenticated', 'public.sc_bots', 'poisson_window', 'INSERT');
  assert has_column_privilege('authenticated', 'public.sc_bots', 'poisson_window', 'UPDATE');
  assert not has_column_privilege('anon', 'public.sc_bots', 'poisson_window', 'SELECT');
  assert not has_function_privilege('authenticated', 'scanner.fit_poisson_window(integer,integer,integer)', 'EXECUTE');
  assert not has_function_privilege('authenticated', 'scanner.scan_poisson_windows(timestamptz)', 'EXECUTE');

  -- Invalid window value rejected
  begin
    insert into public.sc_bots(id, owner, model, poisson_window) values (gen_random_uuid(), u1, 'geo_poisson_v1', 7);
    raise exception 'invalid window allowed';
  exception when check_violation then null; end;

  -- Frequency model with non-zero window rejected
  begin
    insert into public.sc_bots(id, owner, model, poisson_window) values (gen_random_uuid(), u1, 'frequency_pure_v1', 5);
    raise exception 'frequency pure window allowed';
  exception when check_violation then null; end;

  begin
    insert into public.sc_bots(id, owner, model, poisson_window) values (gen_random_uuid(), u1, 'frequency_bayes_v1', 10);
    raise exception 'frequency bayes window allowed';
  exception when check_violation then null; end;

  -- Signature parity for w=0 / omitted vs strict separation for w=5/10/15
  assert scanner.ev_rules_signature('{"model":"geo_poisson_v1"}'::jsonb) = scanner.ev_rules_signature('{"model":"geo_poisson_v1","poisson_window":0}'::jsonb);
  assert scanner.ev_rules_signature('{"model":"geo_poisson_v1","poisson_window":0}'::jsonb) <> scanner.ev_rules_signature('{"model":"geo_poisson_v1","poisson_window":5}'::jsonb);
  assert scanner.ev_rules_signature('{"model":"geo_poisson_v1","poisson_window":5}'::jsonb) <> scanner.ev_rules_signature('{"model":"geo_poisson_v1","poisson_window":10}'::jsonb);
  assert scanner.copilot_strategy_signature('{"model":"maher_poisson_v1"}'::jsonb) = scanner.copilot_strategy_signature('{"model":"maher_poisson_v1","poisson_window":0}'::jsonb);
  assert scanner.copilot_strategy_signature('{"model":"maher_poisson_v1","poisson_window":0}'::jsonb) <> scanner.copilot_strategy_signature('{"model":"maher_poisson_v1","poisson_window":15}'::jsonb);
  assert scanner.model_history_key('geo_poisson_v1', 0) = 'geo_poisson_v1';
  assert scanner.model_history_key('geo_poisson_v1', 5) = 'geo_poisson_v1:w5';
  assert scanner.model_min_samples(0) = 4 and scanner.model_min_samples(5) = 5 and scanner.model_min_samples(10) = 10 and scanner.model_min_samples(15) = 15;
end$$;

-- 2. Seed synthetic league 10 (6 teams: 1..6) spanning prev_season (2025) + current season (2026)
--    Each team 1..6 plays 5 home games & 5 away games (30 distinct fixtures) -> meets exact w=5.
--    Team 7 only plays 4 home games -> MUST return NULL for w=5 (zero silent fallback!).
insert into public.sc_leagues(id, season, active, loaded, rank) values (10, 2026, true, now() - interval '1 hour', 1);

do $$
declare
  fid int := 100;
  t_home int;
  t_away int;
  round_idx int;
  k_time timestamptz;
  v_hg int;
  v_ag int;
begin
  -- 30 clean FT fixtures for teams 1..6 (each team plays every other team once at home and once away = 5H & 5A)
  -- Put first 2 rounds in prev_season_fixtures (2025) and last 3 rounds in sc_games (2026) to prove cross-season stitching!
  for t_home in 1..6 loop
    for t_away in 1..6 loop
      if t_home <> t_away then
        fid := fid + 1;
        round_idx := ((t_home + t_away) % 5) + 1;
        k_time := now() - make_interval(days => (40 - round_idx * 5));
        -- Deterministic scores with rich low-score distribution (0-0, 1-0, 0-1, 1-1, 2-1, 3-1) so Dixon & CMP converge
        v_hg := case when t_home = 1 then 2 when (t_home + t_away) % 4 = 0 then 0 when (t_home + t_away) % 3 = 0 then 1 else 2 end;
        v_ag := case when t_away = 2 then 1 when (t_home + t_away) % 5 = 0 then 0 else 1 end;
        if round_idx <= 2 then
          insert into scanner.prev_season_fixtures(id, lid, season, kick, status, h, a, hg, ag)
          values (fid, 10, 2025, k_time, 'FT', t_home, t_away, v_hg, v_ag);
        else
          insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
          values (fid, 10, 2026, k_time, 'FT', t_home, t_away, 'T'||t_home, 'T'||t_away, v_hg, v_ag);
        end if;
        insert into scanner.bt_results(fid, kick, hg, ag, known_at)
        values (fid, k_time, v_hg, v_ag, k_time + interval '2 hours');
      end if;
    end loop;
  end loop;

  -- Duplicate identical row across both tables (id=101 -> deduplicated cleanly to 1)
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  select id, lid, season, kick, status, h, a, 'T'||h, 'T'||a, hg, ag
  from scanner.prev_season_fixtures where id = 101
  on conflict do nothing;

  -- Conflicting duplicate row (id=9001 has different score across tables -> MUST be excluded!)
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (9001, 10, 2026, now() - interval '2 days', 'FT', 1, 2, 'T1', 'T2', 9, 0);
  insert into scanner.prev_season_fixtures(id, lid, season, kick, status, h, a, hg, ag)
  values (9001, 10, 2025, now() - interval '2 days', 'FT', 1, 2, 0, 9);

  -- Future / too-recent FT game (kick = now() - 30 min -> fails kick <= cutoff - 90m -> MUST be excluded!)
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (9002, 10, 2026, now() - interval '30 minutes', 'FT', 1, 2, 'T1', 'T2', 8, 8);

  -- Late-confirmed FT game (known_at > now() -> fails temporal confirmation -> MUST be excluded!)
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (9003, 10, 2026, now() - interval '1 day', 'FT', 1, 2, 'T1', 'T2', 7, 7);
  insert into scanner.bt_results(fid, kick, hg, ag, known_at)
  values (9003, now() - interval '1 day', 7, 7, now() + interval '1 hour');

  -- Team 7 with only 4 home games (and 0 away games): strictly < 5 -> MUST NEVER fall back!
  for round_idx in 1..4 loop
    insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
    values (8000 + round_idx, 10, 2026, now() - make_interval(days => 3 + round_idx), 'FT', 7, round_idx + 1, 'T7', 'T'||(round_idx+1), 1, 1);
  end loop;
end$$;

-- Create bots: one active w=5 bot, one active w=0 bot, one extra w=5 bot for possibles preview
do $$
declare
  u1 uuid := '00000000-0000-0000-0000-000000000001';
  b_w5 uuid := '11111111-1111-1111-1111-111111111115';
  b_w5_pos uuid := '11111111-1111-1111-1111-111111111116';
  b_w5_cons uuid := '11111111-1111-1111-1111-111111111117';
  b_w0 uuid := '11111111-1111-1111-1111-111111111110';
begin
  insert into scanner.telegram_links(account_id) values (u1);
  insert into public.sc_bots(id, owner, name, active, model, poisson_window, leagues, markets)
  values
    (b_w5,      u1, 'Geo W5',   true, 'geo_poisson_v1',  5, array[10], array['1','O']),
    (b_w5_pos,  u1, 'Maher W5', true, 'maher_poisson_v1',5, array[10], array['1','O']),
    (b_w5_cons, u1, 'Cons W5',  true, 'consensus_v1',    5, array[10], array['1','O']),
    (b_w0,      u1, 'Geo Szn',  true, 'geo_poisson_v1',  0, array[10], array['1','O']);
end$$;

\ir ../docs/proposals/poisson-window-integrity.sql
\ir ../docs/proposals/poisson-window-integrity.sql

-- 3. Fit rolling windows via refresh_maher (which calls refresh_poisson_windows)
do $$
declare
  res jsonb;
  wf record;
  wf_short record;
  fit_cnt int;
  expected_gx float8;
  expected_gy float8;
begin
  res := scanner.refresh_maher(10);
  -- Only w=5 is configured on bots; w=10 and w=15 must NOT be fitted (zero bloat!)
  select count(*) into fit_cnt from scanner.poisson_window_fits where lid = 10 and season = 2026;
  assert fit_cnt = 1, 'Expected only active w=5 fit, got ' || fit_cnt;
  assert exists (select 1 from scanner.poisson_window_fits where lid = 10 and season = 2026 and win = 5 and maher_status = 'ready');

  -- Verify team 1 (5H) vs team 2 (5A) returns ALL 6 models on w=5 and matches exact venue means!
  select * into wf from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 5, now());
  assert wf.home_n = 5 and wf.away_n = 5, 'Expected exact 5/5 samples';
  assert wf.geo_probs is not null and wf.force_probs is not null, 'Expected geo & force probs';
  assert wf.maher_probs is not null and wf.maher_home_n = 5 and wf.maher_away_n = 5, 'Expected maher probs';
  assert wf.dixon_probs is not null and wf.dixon_rho is not null, 'Expected dixon probs';
  assert wf.cmp_probs is not null and wf.cmp_nu is not null, 'Expected cmp probs';
  assert wf.consensus_probs is not null, 'Expected consensus probs';

  -- Team 2 has an extra away game against team 7, without a bt_results row.
  -- First hide the oldest outing outside the fitted five, then invalidate one
  -- inside the window. Roll each venue back before testing the other side.
  for side_idx in 1..2 loop
    begin
      assert (select count(*) from scanner.window_training_games(10, now()) where h = 1) = 5;
      assert (select count(*) from scanner.window_training_games(10, now()) where a = 2) = 6;
      if side_idx = 2 then
        update scanner.bt_results set known_at = now() + interval '1 hour'
        where fid = (select id from scanner.window_training_games(10, now())
                     where a = 2 order by kick, id limit 1);
        assert found, 'Missing confirmation for oldest away game';
        assert (select count(*) from scanner.window_training_games(10, now()) where a = 2) = 5;
        select * into strict wf_short from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 5, now());
        assert wf_short.away_n = 5 and wf_short.maher_probs is not null and wf_short.consensus_probs is not null,
          'A complete window must remain usable';
      end if;

      insert into scanner.bt_results(fid, kick, hg, ag, known_at)
      select id, kick, hg, ag, now() + interval '1 hour' from scanner.window_training_games(10, now())
      where (side_idx = 1 and h = 1 and a <> 2)
         or (side_idx = 2 and a = 2 and h = 7)
      order by kick desc, id desc limit 1
      on conflict (fid) do update set known_at = excluded.known_at;
      assert found, 'Expected one late confirmation';
      select * into strict wf_short from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 5, now());
      assert wf_short.home_n = 5 - (side_idx = 1)::int and wf_short.away_n = 5 - (side_idx = 2)::int;
      assert wf_short.geo_probs is null and wf_short.force_probs is null
         and wf_short.maher_probs is null and wf_short.dixon_probs is null
         and wf_short.cmp_probs is null and wf_short.consensus_probs is null,
         'Cached fit bypassed current sample counts';
      raise sqlstate 'ZX113';
    exception when sqlstate 'ZX113' then null;
    end;
  end loop;

  -- Exact formula check: team 1 scored 2 in all 5 clean home games (9001/9002/9003 excluded!),
  -- team 2 conceded in its 5 clean away games -> verify geo_home matches sqrt(avg_hg * avg_ac)
  select sqrt(
    (select avg(hg)::float8 from (select hg from scanner.window_training_games(10, now()) where h = 1 order by kick desc, id desc limit 5) a) *
    (select avg(hg)::float8 from (select hg from scanner.window_training_games(10, now()) where a = 2 order by kick desc, id desc limit 5) b)
  ) into expected_gx;
  assert abs(wf.geo_home - expected_gx) < 1e-9, 'Geo home lambda mismatch';

  -- ZERO SILENT FALLBACK check: team 7 has only 4 home games -> ALL 6 models MUST be NULL on w=5!
  select * into wf_short from scanner.poisson_window_fixture(10, 2026, 7, 2, now() + interval '6 hours', 5, now());
  assert wf_short.home_n = 4 and wf_short.away_n = 5;
  assert wf_short.geo_probs is null and wf_short.force_probs is null
     and wf_short.maher_probs is null and wf_short.dixon_probs is null
     and wf_short.cmp_probs is null and wf_short.consensus_probs is null,
     'Silent fallback occurred when home_n < 5!';

  -- Unused window 10 when team 1 only has 5 games -> MUST return NULL (zero fallback!)
  select * into wf_short from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 10, now());
  assert wf_short.home_n = 5 and wf_short.geo_probs is null and wf_short.maher_probs is null;
end$$;

-- #111: prioritize leagues used by active bots, preserve one background slot and the cap.
\ir ../docs/proposals/poisson-window-possibles.sql
do $$
declare chosen jsonb; u uuid:='00000000-0000-0000-0000-000000000001';
begin
 insert into public.sc_leagues(id,season,active,loaded,rank) values
  (11,2026,true,now()-interval '1 hour',1),(12,2026,true,now()-interval '1 hour',2),
  (13,2026,true,now()-interval '1 hour',99);
 insert into public.sc_games(id,lid,season,kick,status,h,a) values
  (9913,13,2026,now()+interval '2 hours','NS',101,102);
 insert into public.sc_bots(id,owner,active,model,poisson_window,leagues,markets)
 values ('11111111-1111-1111-1111-111111111199',u,true,'cmp_poisson_v1',5,array[13],array['O']);
 chosen:=scanner.refresh_poisson_windows(2);
 assert (chosen->>'fitted')::int=2;
 assert exists(select 1 from scanner.poisson_window_fits where lid=13 and win=5), 'active imminent league not prioritized';
 assert exists(select 1 from scanner.poisson_window_fits where lid=11 and win=5), 'background slot lost';
 assert not exists(select 1 from scanner.poisson_window_fits where lid=12 and win=5), 'cap exceeded';
 chosen:=scanner.refresh_poisson_windows(1);
 assert (chosen->>'fitted')::int=1 and exists(select 1 from scanner.poisson_window_fits where lid=12 and win=5);
 delete from public.sc_bots where id='11111111-1111-1111-1111-111111111199';
 delete from scanner.poisson_window_fits where lid in (11,12,13);
 delete from public.sc_games where id=9913;
 delete from public.sc_leagues where id in (11,12,13);
 assert not has_function_privilege('authenticated','scanner.refresh_poisson_windows(integer)','execute');
 assert has_function_privilege('authenticated','public.sc_bot_possibles(uuid)','execute');
 assert not has_function_privilege('anon','public.sc_bot_possibles(uuid)','execute');
end$$;

-- 4. Verify freeze_model trigger, scan(), possibles(), yield_silent(), backtest(), and profit RPCs
create trigger trg_freeze_model before insert on scanner.odds_checks for each row execute function scanner.freeze_model();

do $$
declare
  u1 uuid := '00000000-0000-0000-0000-000000000001';
  b_w5 uuid := '11111111-1111-1111-1111-111111111115';
  b_w5_pos uuid := '11111111-1111-1111-1111-111111111116';
  b_w0 uuid := '11111111-1111-1111-1111-111111111110';
  k_ok timestamptz := now() + interval '6 hours';
  k_short timestamptz := now() + interval '7 hours';
  t_seen timestamptz := now() - interval '2 minutes';
  snap jsonb;
  pos jsonb;
  bt jsonb;
  prof jsonb;
  comb jsonb;
  b_row public.sc_bots%rowtype;
begin
  -- Two upcoming NS matches: 5001 (team 1 vs 2, eligible 5/5) and 5002 (team 7 vs 2, ineligible 4/5)
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away)
  values
    (5001, 10, 2026, k_ok, 'NS', 1, 2, 'T1', 'T2'),
    (5002, 10, 2026, k_short, 'NS', 7, 2, 'T7', 'T2');

  insert into public.sc_board(id, lid, season, h, a, home, away, kick, status, x, y, hn, an, probs)
  values
    (5001, 10, 2026, 1, 2, 'T1', 'T2', k_ok, 'NS', 1.5, 1.0, 5, 5, public.sc_poisson(1.5, 1.0)),
    (5002, 10, 2026, 7, 2, 'T7', 'T2', k_short, 'NS', 1.1, 1.0, 4, 5, public.sc_poisson(1.1, 1.0));

  insert into scanner.odds_checks(fid, kickoff, minutes_before, target, requested, finished, book_prices, quotes)
  values
    (5001, k_ok, 360, t_seen - interval '1 minute', t_seen - interval '30 seconds', t_seen, '{"BookA":{"1":2.2,"X":3.4,"2":3.2,"O":2.1,"U":1.8}}'::jsonb, '{"1":2.2,"O":2.1}'::jsonb),
    (5002, k_short, 360, t_seen - interval '1 minute', t_seen - interval '30 seconds', t_seen, '{"BookA":{"1":2.2,"X":3.4,"2":3.2,"O":2.1,"U":1.8}}'::jsonb, '{"1":2.2,"O":2.1}'::jsonb);

  -- #111: distinguish unavailable model, insufficient sample and missing quotes.
  perform set_config('test.uid', u1::text, true);
  pos:=public.sc_bot_possibles(b_w5_pos);
  assert (pos#>>'{diagnostics,fixtures}')::int=2;
  assert (pos#>>'{diagnostics,sample_insufficient}')::int=1;
  assert (pos#>>'{diagnostics,model_ready}')::int=1;
  assert (pos#>>'{diagnostics,quoted}')::int=0;
  update scanner.poisson_window_fits set maher_status='insufficient_league_samples' where lid=10 and win=5;
  pos:=public.sc_bot_possibles(b_w5_pos);
  assert (pos#>>'{diagnostics,model_pending}')::int=1 and jsonb_array_length(pos->'rows')=0;
  update scanner.poisson_window_fits set maher_status='ready' where lid=10 and win=5;
  assert not (public.sc_bot_possibles(b_w0) ? 'diagnostics'), 'legacy response changed';
 
  -- freeze_model populated windows->w5 for 5001 with all 6 models, and left 5002 probs NULL
  select model_snapshot into snap from scanner.odds_checks where fid = 5001;
  assert snap #> '{windows,w5,geo_poisson_v1,probabilities}' is not null;
  assert snap #> '{windows,w5,consensus_v1,probabilities}' is not null;
  assert not (snap -> 'windows' ? 'w10');

  select model_snapshot into snap from scanner.odds_checks where fid = 5002;
  assert (snap #> '{windows,w5,geo_poisson_v1,probabilities}') = 'null'::jsonb;

  insert into public.sc_prices(fid, market, price, book, seen)
  values
    (5001, '1', 2.2, 'BookA', t_seen),
    (5001, 'O', 2.1, 'BookA', t_seen),
    (5002, '1', 2.2, 'BookA', t_seen),
    (5002, 'O', 2.1, 'BookA', t_seen);

  -- Before scanner.scan(): test possibles() for Maher W5 bot (authenticated user)
  perform set_config('test.uid', u1::text, true);
  pos := public.sc_bot_possibles(b_w5_pos);
  assert (pos->>'poisson_window')::int = 5;
  assert jsonb_array_length(pos->'rows') = 2, 'Expected 2 markets on eligible match 5001 only';
  assert (pos->'rows'->0->>'fid')::int = 5001 and (pos->'rows'->1->>'fid')::int = 5001;
  assert (pos#>>'{diagnostics,quoted}')::int=1 and (pos#>>'{diagnostics,pre_gates}')::int=2;
  -- Fixed bookmaker uses its own valid capture, without fallback.
  update public.sc_bots set bookmaker='BookA' where id=b_w5_pos;
  pos:=public.sc_bot_possibles(b_w5_pos);
  assert jsonb_array_length(pos->'rows')=2 and (pos#>>'{diagnostics,quoted}')::int=1;
  update public.sc_bots set bookmaker='Missing' where id=b_w5_pos;
  pos:=public.sc_bot_possibles(b_w5_pos);
  assert jsonb_array_length(pos->'rows')=0 and (pos#>>'{diagnostics,quoted}')::int=0;
  update public.sc_bots set bookmaker=null where id=b_w5_pos;
  update public.sc_bots set pmin=100 where id=b_w5_pos;
  pos:=public.sc_bot_possibles(b_w5_pos);
  assert jsonb_array_length(pos->'rows')=0 and (pos#>>'{diagnostics,quoted}')::int=1 and (pos#>>'{diagnostics,pre_gates}')::int=0;
  update public.sc_bots set pmin=1 where id=b_w5_pos;


  -- Run scanner.scan() -> triggers scanner.scan_poisson_windows()
  perform scanner.scan();

  -- Verify market_history separation
  assert exists (select 1 from scanner.market_history where fid = 5001 and model = 'geo_poisson_v1:w5' and home_n = 5 and away_n = 5);
  assert not exists (select 1 from scanner.market_history where fid = 5002 and model = 'geo_poisson_v1:w5');
  assert not exists (select 1 from scanner.market_history where model like '%:w10');

  -- Verify sc_picks & scanner.alerts recorded for w=5 bot on 5001 ONLY, with poisson_window=5 in rules
  assert (select count(*) from public.sc_picks where bot = b_w5 and fid = 5001 and (rules->>'poisson_window')::int = 5) = 2;
  assert not exists (select 1 from public.sc_picks where bot = b_w5 and fid = 5002);
  assert (select count(*) from scanner.alerts where bot = b_w5 and fid = 5001 and model = 'geo_poisson_v1') = 2;

  -- Verify yield_silent separates w=5 from w=0 picks on the same bot
  update public.sc_bots set auto_mute = true, mute_sample = 2, mute_yield = 0, mute_wait = false where id = b_w5;
  insert into public.sc_picks(bot, fid, market, entry_kick, price, book, prob, ev, seen, rules, profit)
  values
    (b_w5, 102, '1', now() - interval '10 days', 2.0, 'BookA', 0.55, 10, now() - interval '10 days', '{"model":"geo_poisson_v1","poisson_window":0}'::jsonb, -1),
    (b_w5, 103, '1', now() - interval '9 days',  2.0, 'BookA', 0.55, 10, now() - interval '9 days',  '{"model":"geo_poisson_v1","poisson_window":0}'::jsonb, -1);
  select * into b_row from public.sc_bots where id = b_w5;
  assert not scanner.yield_silent(b_row, 10, 'geo_poisson_v1'), 'w=0 losses leaked into w=5 yield_silent!';

  -- Verify sc_backtest_prices isolates w=5 from w=0 and rejects <5 sample rows
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (6001, 10, 2026, now() - interval '1 day', 'FT', 1, 2, 'T1', 'T2', 2, 1);
  insert into scanner.market_history(fid, lid, kick, market, price, book, seen, prob, lo, hi, cnt, observed, slot, in_window, model, home_n, away_n)
  values
    (6001, 10, now() - interval '1 day', '1', 2.0, 'BookA', now() - interval '25 hours', 0.6, 2.0, 3.0, 3, now() - interval '25 hours', 60, true, 'geo_poisson_v1:w5', 5, 5),
    (6001, 10, now() - interval '1 day', 'O', 2.0, 'BookA', now() - interval '25 hours', 0.6, 2.0, 2.0, 2, now() - interval '25 hours', 60, true, 'geo_poisson_v1:w5', 4, 5),
    (6001, 10, now() - interval '1 day', '1', 2.0, 'BookA', now() - interval '25 hours', 0.6, 2.0, 3.0, 3, now() - interval '25 hours', 60, true, 'geo_poisson_v1',    4, 4);

  bt := public.sc_backtest_prices(b_w5, (current_date - 3), current_date, null, 0);
  assert (bt->>'poisson_window')::int = 5;
  assert (bt->>'total')::int = 1, 'Expected exactly 1 valid w=5 backtest row (4/5 row rejected), got ' || (bt->>'total');

  -- Keep the synthetic season row and the original bot unchanged after each case.
  for test_win in 5..15 by 5 loop
    begin
      update public.sc_bots set poisson_window = test_win where id = b_w5;
      for side_idx in 0..2 loop
        update scanner.market_history set model = 'geo_poisson_v1:w' || test_win,
          home_n = test_win + (side_idx = 1)::int, away_n = test_win + (side_idx = 2)::int
        where fid = 6001 and market = '1' and model like 'geo_poisson_v1:w%';
        bt := public.sc_backtest_prices(b_w5, current_date - 3, current_date, null, 0);
        assert (bt->>'total')::int = (side_idx = 0)::int, 'Unexpected sample for window ' || test_win;
      end loop;
      raise sqlstate 'ZX113';
    exception when sqlstate 'ZX113' then null;
    end;
  end loop;

  bt := public.sc_backtest_prices(b_w0, (current_date - 3), current_date, null, 0);
  assert (bt->>'poisson_window')::int = 0;
  assert (bt->>'total')::int = 1;

  -- Verify profit reporting RPCs separate geo_poisson_v1 vs geo_poisson_v1:w5
  insert into scanner.bot_ev_filter(bot, enabled, revision) values (b_w5, true, 1), (b_w0, true, 1);
  insert into public.sc_picks(bot, fid, market, entry_kick, price, book, prob, ev, seen, rules, created, profit)
  values (b_w0, 6001, '1', now() - interval '1 day', 2.0, 'BookA', 0.6, 20, now() - interval '25 hours', '{"model":"geo_poisson_v1"}'::jsonb, now() - interval '25 hours', 1.0);
  update public.sc_picks set profit = 1.2 where bot = b_w5 and fid = 5001 and market = '1';
  insert into scanner.alerts(bot, fid, market, kick, model, price, book, prob, ev, seen, state, sent_at, message_id)
  values (b_w0, 6001, '1', now() - interval '1 day', 'geo_poisson_v1', 2.0, 'BookA', 0.6, 20, now() - interval '25 hours', 'sent', now() - interval '24 hours', 999);
  update scanner.alerts set state = 'sent', sent_at = now(), message_id = 1000 where bot = b_w5 and fid = 5001 and market = '1';

  insert into scanner.bot_ev_decisions(bot, fid, market, entry_kick, model, price, book, ev, seen, decision, decided_at)
  select p.bot, p.fid, p.market, p.entry_kick, 'geo_poisson_v1', p.price, p.book, p.ev, p.seen, 'pass', p.created
  from public.sc_picks p where (p.bot = b_w0 and p.fid = 6001) or (p.bot = b_w5 and p.fid = 5001 and p.market = '1');

  prof := public.sc_ev_profit_by_model();
  assert jsonb_array_length(prof->'rows') = 2, 'Expected separate profit rows for season vs w5, got ' || prof::text;
  assert exists (select 1 from jsonb_array_elements(prof->'rows') x where x->>'model' = 'geo_poisson_v1');
  assert exists (select 1 from jsonb_array_elements(prof->'rows') x where x->>'model' = 'geo_poisson_v1:w5');

  insert into scanner.band_log(bot, fid, market, kick, model, sig, mask, passed, observed_at)
  select p.bot, p.fid, p.market, p.entry_kick, 'geo_poisson_v1', scanner.ev_rules_signature(p.rules), 1, 1, p.created
  from public.sc_picks p where (p.bot = b_w0 and p.fid = 6001) or (p.bot = b_w5 and p.fid = 5001 and p.market = '1');

  comb := public.sc_filter_combination_profit();
  assert jsonb_array_length(comb->'rows') = 2, 'Expected separate combination profit rows for season vs w5, got ' || comb::text;
  assert exists (select 1 from jsonb_array_elements(comb->'rows') x where x->>'model' = 'geo_poisson_v1');
  assert exists (select 1 from jsonb_array_elements(comb->'rows') x where x->>'model' = 'geo_poisson_v1:w5');

  -- Refresh consensus windows executes cleanly
  perform scanner.refresh_consensus();
end$$;

-- #133: test independent model on the same ephemeral schema, then reverse its own changes.
\ir table-poisson-bots.sql

-- 5. Full rollback verification
\ir ../docs/proposals/poisson-window-possibles-rollback.sql
\ir ../docs/proposals/poisson-window-integrity-rollback.sql
\ir ../docs/proposals/poisson-window-integrity-rollback.sql
\ir ../docs/proposals/bot-poisson-windows-rollback.sql

do $$
declare
  u1 uuid := '00000000-0000-0000-0000-000000000001';
  b_w0 uuid := '11111111-1111-1111-1111-111111111110';
begin
  assert to_regclass('scanner.poisson_window_fits') is null, 'poisson_window_fits still exists after rollback';
  assert to_regprocedure('scanner.poisson_window_fixture(integer,integer,integer,integer,timestamptz,integer,timestamptz)') is null;
  assert to_regprocedure('scanner.model_history_key(text,integer)') is null;
  assert not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'sc_bots' and column_name = 'poisson_window'
  ), 'poisson_window column still exists after rollback';

  -- Post-rollback core routines execute cleanly
  perform set_config('test.uid', u1::text, true);
  perform scanner.scan();
  perform scanner.refresh_maher(5);
  perform scanner.refresh_consensus();
  perform public.sc_bot_possibles(b_w0);
  perform public.sc_backtest_prices(b_w0, current_date - 3, current_date, null, 0);
  perform public.sc_ev_profit_by_model();
  perform public.sc_filter_combination_profit();
end$$;
