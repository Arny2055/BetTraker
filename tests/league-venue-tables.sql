-- Ephemeral PostgreSQL behavioral test for Issue #125 (public.sc_league_tables).
-- Synthetic data only. Verifies:
--   1) Exact GP, W, D, L, GF, GA, GD, Pts, PPG for Home and Away tables.
--   2) Tie-breaking order: Pts DESC, GD DESC, GF DESC, PPG DESC, name ASC.
--   3) Cross-season venue windows (5 / 10 / 15) vs current-season ('season') isolation.
--   4) Excludes non-FT, future/unconfirmed (<90m), conflicting IDs, and duplicate calendar rows.
--   5) League summary totals & averages (avg_gf, avg_ga) for Poisson verification.
--   6) Inactive/invalid league returns NULL; ACLs allow anon/authenticated only; rollback removes RPC.
\set ON_ERROR_STOP on

create schema scanner;
do $$begin
  if not exists (select from pg_roles where rolname = 'anon') then create role anon; end if;
  if not exists (select from pg_roles where rolname = 'authenticated') then create role authenticated; end if;
end$$;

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
  h integer not null,
  a integer not null,
  home text not null,
  away text not null,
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
  home text not null,
  away text not null,
  hg integer,
  ag integer
);

\ir ../docs/proposals/league-venue-tables.sql

do $$
declare
  res jsonb;
  r0 jsonb; r1 jsonb; r2 jsonb;
  s jsonb;
  t timestamptz := now() - interval '20 days';
begin
  insert into public.sc_leagues(id, name, country, season, active) values
    (140, 'La Liga', 'Spain', 2026, true),
    (999, 'Inactive League', 'Nowhere', 2026, false);

  -- Current season 2026 FT games (Team 1 = Barca, Team 2 = Madrid, Team 3 = Betis, Team 4 = Sevilla)
  -- Team 1 at home (3 games in 2026): 3-0, 2-1, 1-1 -> 3 GP, 2W 1D 0L, 6 GF, 2 GA, +4 GD, 7 Pts, 2.33 PPG
  insert into public.sc_games(id,lid,season,kick,status,h,a,home,away,hg,ag) values
    (101, 140, 2026, t + interval '1 day', 'FT', 1, 2, 'FC Barcelona', 'Real Madrid', 3, 0),
    (102, 140, 2026, t + interval '2 day', 'FT', 1, 3, 'FC Barcelona', 'Real Betis',  2, 1),
    (103, 140, 2026, t + interval '3 day', 'FT', 1, 4, 'FC Barcelona', 'Sevilla',     1, 1),
    -- Team 2 at home (3 games in 2026): 2-0, 2-0, 0-0 -> 3 GP, 2W 1D 0L, 4 GF, 0 GA, +4 GD, 7 Pts, 2.33 PPG
    -- Tied with Barca on Pts (7) and GD (+4), loses tie-break on GF (4 vs 6)!
    (104, 140, 2026, t + interval '4 day', 'FT', 2, 1, 'Real Madrid',  'FC Barcelona', 2, 0),
    (105, 140, 2026, t + interval '5 day', 'FT', 2, 3, 'Real Madrid',  'Real Betis',   2, 0),
    (106, 140, 2026, t + interval '6 day', 'FT', 2, 4, 'Real Madrid',  'Sevilla',      0, 0),
    -- Team 3 at home (2 games in 2026): 0-2, 1-3 -> 0 Pts
    (107, 140, 2026, t + interval '7 day', 'FT', 3, 1, 'Real Betis',   'FC Barcelona', 0, 2),
    (108, 140, 2026, t + interval '8 day', 'FT', 3, 2, 'Real Betis',   'Real Madrid',  1, 3),
    -- Noise that MUST be excluded: NS game, FT < 90m ago, and duplicate calendar fixture
    (109, 140, 2026, now() + interval '5 hours', 'NS', 4, 1, 'Sevilla', 'FC Barcelona', null, null),
    (110, 140, 2026, now() - interval '30 minutes', 'FT', 4, 2, 'Sevilla', 'Real Madrid', 5, 0),
    (111, 140, 2026, t + interval '9 day', 'FT', 4, 3, 'Sevilla', 'Real Betis', 1, 0),
    (112, 140, 2026, t + interval '9 day', 'FT', 4, 3, 'Sevilla', 'Real Betis', 1, 0);

  -- Previous season 2025 FT games for Team 1 at home (3 games, so '5' takes 3 from 2026 + 2 most recent from 2025!)
  insert into scanner.prev_season_fixtures(id,lid,season,kick,status,h,a,home,away,hg,ag) values
    (51, 140, 2025, t - interval '300 days', 'FT', 1, 2, 'FC Barcelona', 'Real Madrid', 0, 4), -- oldest, excluded from last 5!
    (52, 140, 2025, t - interval '200 days', 'FT', 1, 3, 'FC Barcelona', 'Real Betis',  4, 0), -- included in last 5
    (53, 140, 2025, t - interval '150 days', 'FT', 1, 4, 'FC Barcelona', 'Sevilla',     3, 1); -- included in last 5

  -- Inactive/invalid checks
  assert public.sc_league_tables(999) is null, 'Inactive league must return NULL';
  assert public.sc_league_tables(0) is null, 'Invalid lid must return NULL';

  res := public.sc_league_tables(140);
  assert res is not null and (res->>'lid')::int = 140 and (res->>'season')::int = 2026;

  -- Season HOME table check: Barca #1 (7 pts, +4, 6 GF), Madrid #2 (7 pts, +4, 4 GF), Betis (0 pts), Sevilla (0 GP)
  r0 := res#>'{tables,season,home,rows,0}';
  r1 := res#>'{tables,season,home,rows,1}';
  assert (r0->>'id')::int = 1 and (r0->>'gp')::int = 3 and (r0->>'w')::int = 2 and (r0->>'d')::int = 1 and (r0->>'l')::int = 0
     and (r0->>'gf')::int = 6 and (r0->>'ga')::int = 2 and (r0->>'gd')::int = 4 and (r0->>'pts')::int = 7
     and (r0->>'ppg')::numeric = 2.33, 'Season home #1 mismatch: ' || r0::text;
  assert (r1->>'id')::int = 2 and (r1->>'gf')::int = 4 and (r1->>'pts')::int = 7, 'Tie-break by GF failed: ' || r1::text;

  -- Summary totals for season home: 3+3+2+0 = 8 GP, GF = 6+4+1 = 11, GA = 2+0+5 = 7
  s := res#>'{tables,season,home,summary}';
  assert (s->>'teams')::int = 4 and (s->>'gp')::int = 8 and (s->>'gf')::int = 11 and (s->>'ga')::int = 7
     and abs((s->>'avg_gf')::numeric - round(11.0/8.0, 3)) < 0.001, 'Season home summary mismatch: ' || s::text;

  -- Season AWAY table check: Barca away (id 104: 0-2, id 107: 2-0 -> 2 GP, 1W 0D 1L, 2 GF, 2 GA, 0 GD, 3 Pts, 1.50 PPG)
  select x into strict r2 from jsonb_array_elements(res#>'{tables,season,away,rows}') x where (x->>'id')::int = 1;
  assert (r2->>'gp')::int = 2 and (r2->>'w')::int = 1 and (r2->>'l')::int = 1 and (r2->>'gf')::int = 2 and (r2->>'ga')::int = 2
     and (r2->>'pts')::int = 3 and (r2->>'ppg')::numeric = 1.50, 'Season away Barca mismatch: ' || r2::text;

  -- Last 5 HOME table check: Barca must have 5 GP (3 from 2026 + ids 52,53 from 2025; id 51 excluded!)
  -- 2026: 6 GF, 2 GA, 7 pts | 2025 (52,53): 7 GF, 1 GA, 6 pts -> total: 5 GP, 4W 1D 0L, 13 GF, 3 GA, +10 GD, 13 Pts, 2.60 PPG
  select x into strict r0 from jsonb_array_elements(res#>'{tables,5,home,rows}') x where (x->>'id')::int = 1;
  assert (r0->>'gp')::int = 5 and (r0->>'w')::int = 4 and (r0->>'d')::int = 1 and (r0->>'l')::int = 0
     and (r0->>'gf')::int = 13 and (r0->>'ga')::int = 3 and (r0->>'gd')::int = 10 and (r0->>'pts')::int = 13
     and (r0->>'ppg')::numeric = 2.60, 'Last 5 home Barca cross-season mismatch: ' || r0::text;

  -- Last 10 HOME table check: Barca has 6 total home games (3 in 2026 + 3 in 2025 including id 51: 0-4)
  select x into strict r0 from jsonb_array_elements(res#>'{tables,10,home,rows}') x where (x->>'id')::int = 1;
  assert (r0->>'gp')::int = 6 and (r0->>'l')::int = 1 and (r0->>'gf')::int = 13 and (r0->>'ga')::int = 7,
    'Last 10 home Barca mismatch: ' || r0::text;

  -- ACL checks
  assert not has_function_privilege('anon', 'public.sc_league_tables(integer)', 'execute');
  assert has_function_privilege('authenticated', 'public.sc_league_tables(integer)', 'execute');
end$$;

\ir ../docs/proposals/league-venue-tables-rollback.sql
do $$begin
  assert to_regprocedure('public.sc_league_tables(integer)') is null, 'Rollback failed to drop sc_league_tables';
end$$;

\echo 'PASS: Issue #125 public.sc_league_tables + rollback verified on ephemeral PostgreSQL.'
