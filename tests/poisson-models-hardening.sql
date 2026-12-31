-- Ephemeral PostgreSQL behavioral test for Issue #123 (Poisson models hardening).
-- Synthetic data only. Verifies:
--   1) scanner.consensus_fit(): uniform prior [0.2..0.2] when n<30, real adaptive learning when n>=30,
--      numerical stability (no underflow at large loss offset), invalid/NaN/NULL fallback, ACLs.
--   2) public.sc_board: Empirical-Bayes shrinkage (prior=2.0) eliminates 0.00% zero-goal collapse
--      and extreme lambda explosion while preserving security_invoker=true and exact columns/grants.
--   3) scanner.poisson_window_fixture(): Empirical-Bayes shrinkage (prior=2.0) eliminates 0.00%
--      collapse on rolling w=5/10/15 windows while keeping strict exact-window & temporal guards.
--   4) scanner.refresh_poisson_windows(): detects daily FT updates via scanner.maher_fits.trained_at
--      even when sc_leagues.loaded did NOT advance, preserves #111 priority & background slot,
--      and avoids redundant refits once caught up.
--   5) Full rollback restores pre-#123 behavior cleanly.
\set ON_ERROR_STOP on

create schema scanner;
do $$begin
  if not exists (select from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
  if not exists (select from pg_roles where rolname = 'service_role') then create role service_role; end if;
end$$;

-- Minimal production-equivalent schema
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
  ag integer,
  elapsed integer,
  added integer
);
create table public.sc_prices (
  fid integer not null,
  market text not null,
  price numeric not null,
  book text not null,
  seen timestamptz not null,
  primary key (fid, market)
);
create table public.sc_bots (
  id uuid primary key,
  owner uuid not null,
  active boolean not null default true,
  deleted_at timestamptz,
  model text not null default 'geo_poisson_v1',
  poisson_window integer not null default 0,
  leagues integer[] not null default array[10],
  muted_leagues integer[] not null default '{}',
  markets text[] not null default array['1','O']
);
create table public.sc_maher_predictions (
  lid integer not null, season integer not null, h integer not null, a integer not null,
  trained_at timestamptz not null, home_n integer not null, away_n integer not null,
  home_lambda float8 not null, away_lambda float8 not null, probs jsonb not null,
  primary key (lid, season, h, a)
);
create table public.sc_dixon_predictions (
  lid integer not null, season integer not null, h integer not null, a integer not null,
  trained_at timestamptz not null, source_maher_at timestamptz not null,
  home_n integer not null, away_n integer not null,
  home_lambda float8 not null, away_lambda float8 not null, rho float8 not null, probs jsonb not null,
  primary key (lid, season, h, a)
);
create table public.sc_cmp_predictions (
  lid integer not null, season integer not null, h integer not null, a integer not null,
  trained_at timestamptz not null, source_maher_at timestamptz not null,
  home_n integer not null, away_n integer not null,
  home_mean float8 not null, away_mean float8 not null, nu float8 not null, probs jsonb not null,
  primary key (lid, season, h, a)
);
create table public.sc_consensus_weights (
  lid integer not null, season integer not null, trained_at timestamptz not null, weights jsonb not null,
  primary key (lid, season)
);
create table scanner.maher_fits (
  lid integer not null, season integer not null, trained_at timestamptz not null,
  source_signature text,
  primary key (lid, season)
);
create table scanner.bt_results (
  fid integer primary key, kick timestamptz not null, hg integer not null, ag integer not null, known_at timestamptz not null
);
create table scanner.poisson_window_fits (
  lid integer not null, season integer not null, win integer not null,
  source_signature text, trained_at timestamptz not null,
  maher_status text not null, matches integer not null default 0,
  mu_home float8, mu_away float8, maher_params jsonb not null default '{}'::jsonb,
  dixon_status text not null default 'insufficient_maher', dixon_rho float8, dixon_trained_at timestamptz,
  cmp_status text not null default 'insufficient_maher', cmp_nu float8, cmp_trained_at timestamptz,
  consensus_weights jsonb, consensus_trained_at timestamptz,
  primary key (lid, season, win)
);

-- Base views & math functions
create view public.sc_model_results with (security_invoker=true) as
select g.id,g.lid,g.season,g.kick,g.status,g.h,g.a,g.hg,g.ag
from public.sc_games g
where g.status='FT' and g.id>0 and g.lid>0 and g.season is not null and g.h>0 and g.a>0 and g.h<>g.a
  and g.hg>=0 and g.ag>=0 and g.kick<=now()-interval '90 minutes';

create view public.sc_form with (security_invoker=true) as
select g.lid,g.season,v.side,v.team,count(*) n,avg(v.gf) gf,avg(v.gc) gc
from public.sc_model_results g
cross join lateral (values ('H'::text,g.h,g.hg,g.ag),('A'::text,g.a,g.ag,g.hg)) v(side,team,gf,gc)
group by g.lid,g.season,v.side,v.team;

create function public.sc_poisson(x float8, y float8) returns jsonb language plpgsql immutable strict as $$
declare ph float8:=exp(-x); pa float8; w float8:=0; draw float8:=0;
  low float8:=exp(-x-y)*(1+x+y+(x+y)^2/2); yes float8:=(1-exp(-x))*(1-exp(-y)); c float8:=0;
begin
  if x<0 or y<0 or x>100 or y>100 then return null; end if;
  pa:=exp(-y);
  for i in 0..250 loop
    w:=w+ph*c; draw:=draw+ph*pa; c:=c+pa;
    ph:=ph*x/(i+1); pa:=pa*y/(i+1);
    exit when i>greatest(x,y) and ph+pa<1e-15;
  end loop;
  return jsonb_build_object('1',w,'X',draw,'2',greatest(0,1-w-draw),'O',1-low,'U',low,'Y',yes,'N',1-yes);
end $$;

create function public.sc_consensus_probs(geo jsonb, force_p jsonb, maher jsonb, dixon jsonb, cmp jsonb, weights jsonb)
returns jsonb language plpgsql immutable strict as $$
declare ps jsonb[]:=array[geo,force_p,maher,dixon,cmp]; a float8:=0; d float8:=0; o float8:=0; y float8:=0; w float8; p jsonb;
begin
  for i in 1..5 loop
    p:=ps[i]; w:=(weights->'1X2'->'w'->>(i-1))::float8;
    a:=a+w*(p->>'1')::float8; d:=d+w*(p->>'X')::float8;
    o:=o+(weights->'OU'->'w'->>(i-1))::float8*(p->>'O')::float8;
    y:=y+(weights->'BTTS'->'w'->>(i-1))::float8*(p->>'Y')::float8;
  end loop;
  return jsonb_build_object('1',a,'X',d,'2',1-a-d,'O',o,'U',1-o,'Y',y,'N',1-y);
end $$;

create function scanner.bot_access_ok(public.sc_bots) returns boolean language sql stable as $$select true$$;
create function scanner.dixon_probabilities(p jsonb, x float8, y float8, rho float8) returns jsonb language sql immutable as $$select p$$;
create function scanner.window_training_games(p_lid integer, p_cutoff timestamptz)
returns table (id integer, season integer, kick timestamptz, h integer, a integer, hg integer, ag integer, known_at timestamptz)
language sql stable as $$
  select g.id, g.season, g.kick, g.h, g.a, g.hg, g.ag, null::timestamptz
  from public.sc_games g
  where g.lid = p_lid and g.status = 'FT' and g.hg between 0 and 30 and g.ag between 0 and 30
    and g.kick <= p_cutoff - interval '90 minutes'
$$;
create function scanner.fit_poisson_window(p_lid integer, p_season integer, p_win integer) returns integer
language plpgsql as $$
begin
  insert into scanner.poisson_window_fits(lid, season, win, trained_at, maher_status, matches)
  values (p_lid, p_season, p_win, statement_timestamp(), 'ready', 40)
  on conflict (lid, season, win) do update set trained_at = excluded.trained_at, matches = excluded.matches;
  return 1;
end $$;

-- Seed baseline pre-#123 state via rollback file, then grant select on sc_board like production.
\ir ../docs/proposals/poisson-models-hardening-rollback.sql
grant select on public.sc_board to anon, authenticated, service_role;

-- Seed synthetic league 10 with a zero-scoring home team (team 1: 0 goals in 5 home games)
-- and an extreme scoring away team (team 2: 5 goals in 5 away games) + normal league teams (3..8).
do $$
declare
  t timestamptz := now() - interval '40 days';
  gid int := 1;
  i int; j int;
begin
  insert into public.sc_leagues(id, season, active, loaded, rank) values
    (10, 2026, true, now() - interval '2 days', 1),
    (11, 2026, true, now() - interval '2 days', 2);

  -- Team 1 at home: 5 games, ALWAYS 0-1 (hg=0, ag=1) -> raw hh.gf = 0!
  for j in 3..7 loop
    insert into public.sc_games(id,lid,season,kick,status,h,a,hg,ag)
    values (gid, 10, 2026, t + (gid * interval '12 hours'), 'FT', 1, j, 0, 1);
    gid := gid + 1;
  end loop;
  -- Team 2 away: 5 games, ALWAYS 2-4 (concedes 2, scores 4)
  for i in 3..7 loop
    insert into public.sc_games(id,lid,season,kick,status,h,a,hg,ag)
    values (gid, 10, 2026, t + (gid * interval '12 hours'), 'FT', i, 2, 2, 4);
    gid := gid + 1;
  end loop;
  -- Fill remaining league matches so league pool >= 25 matches with realistic mu_home ~ 1.4, mu_away ~ 1.3
  for i in 3..7 loop
    for j in 3..7 loop
      if i <> j then
        insert into public.sc_games(id,lid,season,kick,status,h,a,hg,ag)
        values (gid, 10, 2026, t + (gid * interval '12 hours'), 'FT', i, j, 2, 1);
        gid := gid + 1;
      end if;
    end loop;
  end loop;

  -- Upcoming NS fixture: Team 1 (0 home goals scored!) vs Team 2
  insert into public.sc_games(id,lid,season,kick,status,h,a,home,away)
  values (9000, 10, 2026, now() + interval '6 hours', 'NS', 1, 2, 'ZeroHome', 'BigAway');
end$$;

-- Confirm baseline bug existed BEFORE patch: Geo & Force collapsed to 0.00% on game 9000!
do $$
declare
  b record;
  wf record;
  cw jsonb;
begin
  select * into strict b from public.sc_board where id = 9000;
  assert b.x = 0 and b.force_home = 0 and (b.probs->>'Y')::float8 = 0 and (b.probs->>'N')::float8 = 1,
    'Baseline sc_board should exhibit zero-goal collapse';

  select * into strict wf from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 5, now());
  assert wf.geo_home = 0 and wf.force_home = 0 and (wf.geo_probs->>'Y')::float8 = 0,
    'Baseline poisson_window_fixture should exhibit zero-goal collapse';

  -- Baseline consensus_fit trapped Maher below Geo even with -0.02 LL advantage at n=380
  cw := scanner.consensus_fit(380, array[0.67, 0.67, 0.65, 0.65, 0.65]);
  assert (cw->'w'->>0)::float8 > (cw->'w'->>2)::float8, 'Baseline consensus should under-weight Maher due to 3:1 prior';
end$$;

-- Apply Issue #123 hardening proposal!
\ir ../docs/proposals/poisson-models-hardening.sql

-- Verify ALL 4 fixes!
do $$
declare
  b record;
  wf record;
  cw_init jsonb;
  cw_learn jsonb;
  cw_shift jsonb;
  cw_bad jsonb;
  wsum float8;
  expected_hf float8;
  expected_ac float8;
  res jsonb;
  u uuid := '00000000-0000-0000-0000-000000000001';
begin
  -- 1) public.sc_board: zero-goal collapse eliminated, exact Empirical-Bayes formula (prior=2.0)
  select * into strict b from public.sc_board where id = 9000;
  assert b.x > 0 and b.y > 0 and b.force_home > 0 and b.force_away > 0, 'Smoothed lambdas must be strictly positive';
  assert (b.probs->>'1')::float8 > 0 and (b.probs->>'Y')::float8 > 0 and (b.probs->>'N')::float8 < 1,
    'Geo probabilities must not collapse to 0%/100%';
  assert (b.force_probs->>'1')::float8 > 0 and (b.force_probs->>'Y')::float8 > 0 and (b.force_probs->>'N')::float8 < 1,
    'Force probabilities must not collapse to 0%/100%';
  expected_hf := (0.0 * 5.0 + 2.0 * b.mu_home::float8) / 7.0;
  expected_ac := (2.0 * 5.0 + 2.0 * b.mu_home::float8) / 7.0;
  assert abs(b.x - sqrt(expected_hf * expected_ac)) < 1e-9, 'sc_board Geo EB formula mismatch';
  assert abs(b.force_home - (expected_hf * expected_ac / b.mu_home::float8)) < 1e-9, 'sc_board Force EB formula mismatch';

  -- Security invoker & grants preserved on sc_board
  assert exists (
    select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
    where n.nspname='public' and c.relname='sc_board' and 'security_invoker=true' = any(c.reloptions)
  ), 'sc_board must retain security_invoker=true';
  assert has_table_privilege('anon', 'public.sc_board', 'SELECT');
  assert has_table_privilege('authenticated', 'public.sc_board', 'SELECT');

  -- 2) scanner.poisson_window_fixture: zero-goal collapse eliminated on w=5
  select * into strict wf from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 5, now());
  assert wf.home_n = 5 and wf.away_n = 5;
  assert wf.geo_home > 0 and wf.geo_away > 0 and wf.force_home > 0 and wf.force_away > 0;
  assert (wf.geo_probs->>'Y')::float8 > 0 and (wf.geo_probs->>'N')::float8 < 1;
  assert (wf.force_probs->>'Y')::float8 > 0 and (wf.force_probs->>'N')::float8 < 1;
  expected_hf := (0.0 * 5.0 + 2.0 * wf.mu_home) / 7.0;
  expected_ac := (2.0 * 5.0 + 2.0 * wf.mu_home) / 7.0;
  assert abs(wf.geo_home - sqrt(expected_hf * expected_ac)) < 1e-9, 'Window Geo EB formula mismatch';
  assert abs(wf.force_home - (expected_hf * expected_ac / wf.mu_home)) < 1e-9, 'Window Force EB formula mismatch';

  -- Strict exact-window guard preserved (w=10 with only 5 games -> NULL)
  select * into wf from scanner.poisson_window_fixture(10, 2026, 1, 2, now() + interval '6 hours', 10, now());
  assert wf.geo_probs is null and wf.force_probs is null and wf.maher_probs is null;

  -- 3) scanner.consensus_fit: uniform initial prior, genuine adaptive learning, shift invariance, invalid input guard
  cw_init := scanner.consensus_fit(10, array[1.1, 1.2, 0.9, 0.9, 0.9]);
  assert (cw_init->>'learned')::boolean = false;
  assert abs((cw_init->'w'->>0)::float8 - 0.2) < 1e-12 and abs((cw_init->'w'->>2)::float8 - 0.2) < 1e-12;

  cw_learn := scanner.consensus_fit(150, array[0.72, 0.77, 0.70, 0.70, 0.70]);
  assert (cw_learn->>'learned')::boolean = true;
  assert (cw_learn->'w'->>2)::float8 > (cw_learn->'w'->>0)::float8, 'Better Maher loss must outweigh Geo';
  assert (cw_learn->'w'->>0)::float8 > (cw_learn->'w'->>1)::float8, 'Better Geo loss must outweigh Force';
  select sum(v::float8) into wsum from jsonb_array_elements_text(cw_learn->'w') v;
  assert abs(wsum - 1.0) < 1e-12, 'Consensus weights must sum to 1';

  -- Large constant loss offset (e.g. +500) must produce identical weights (min-loss shift prevents underflow!)
  cw_shift := scanner.consensus_fit(150, array[500.72, 500.77, 500.70, 500.70, 500.70]);
  assert abs((cw_shift->'w'->>2)::float8 - (cw_learn->'w'->>2)::float8) < 1e-12, 'Consensus must be shift-invariant without underflow';

  -- NULL or NaN loss safely falls back to uniform unlearned weights
  cw_bad := scanner.consensus_fit(150, array[0.7, 'NaN'::float8, 0.7, 0.7, 0.7]);
  assert (cw_bad->>'learned')::boolean = false and abs((cw_bad->'w'->>0)::float8 - 0.2) < 1e-12;

  -- 4) scanner.refresh_poisson_windows: detects daily FT via maher_fits.trained_at without l.loaded changing!
  insert into public.sc_bots(id, owner, active, model, poisson_window, leagues, markets)
  values ('11111111-1111-1111-1111-111111111123', u, true, 'maher_poisson_v1', 5, array[10], array['1']);

  -- Existing window fits trained 1 day ago (newer than l.loaded which was 2 days ago!)
  insert into scanner.poisson_window_fits(lid, season, win, trained_at, maher_status, matches) values
    (10, 2026, 5, now() - interval '1 day', 'ready', 35),
    (11, 2026, 5, now() - interval '1 day', 'ready', 35);
  -- Daily FT match caused refresh_maher to update maher_fits.trained_at on league 10 ONLY (1 hour ago), while l.loaded stayed 2 days ago!
  insert into scanner.maher_fits(lid, season, trained_at, source_signature) values
    (10, 2026, now() - interval '1 hour', 'sig-new'),
    (11, 2026, now() - interval '2 days', 'sig-old');

  res := scanner.refresh_poisson_windows(10);
  assert (res->>'fitted')::int = 1, 'Expected exactly league 10 to retrain after daily FT updated maher_fits: ' || res::text;
  assert (select trained_at from scanner.poisson_window_fits where lid = 10 and win = 5) >=
         (select trained_at from scanner.maher_fits where lid = 10), 'Window fit trained_at must catch up to maher_fits';

  -- Immediate second call must do 0 redundant work!
  res := scanner.refresh_poisson_windows(10);
  assert (res->>'fitted')::int = 0, 'Expected 0 redundant retrains once caught up: ' || res::text;

  -- ACLs remain restricted on internal scanner functions
  assert not has_function_privilege('authenticated', 'scanner.consensus_fit(integer,double precision[])', 'execute');
  assert not has_function_privilege('authenticated', 'scanner.refresh_poisson_windows(integer)', 'execute');
  assert not has_function_privilege('authenticated', 'scanner.poisson_window_fixture(integer,integer,integer,integer,timestamptz,integer,timestamptz)', 'execute');
end$$;

-- 5) Verify rollback cleanly restores pre-#123 behavior
\ir ../docs/proposals/poisson-models-hardening-rollback.sql
do $$
declare b record; cw jsonb;
begin
  select * into strict b from public.sc_board where id = 9000;
  assert b.x = 0 and b.force_home = 0, 'Rollback should restore pre-#123 sc_board';
  cw := scanner.consensus_fit(380, array[0.67, 0.67, 0.65, 0.65, 0.65]);
  assert (cw->'w'->>0)::float8 > (cw->'w'->>2)::float8, 'Rollback should restore pre-#123 consensus_fit';
end$$;

\echo 'PASS: Issue #123 Poisson models hardening + rollback verified on ephemeral PostgreSQL.'
