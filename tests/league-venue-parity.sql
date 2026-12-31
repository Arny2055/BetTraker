-- Synthetic data only. canonical_file is extracted from the real #110 SQL by CI.
\set ON_ERROR_STOP on
\ir league-venue-tables.sql
\ir ../docs/proposals/league-venue-tables.sql

create table scanner.bt_results (
  fid integer primary key, kick timestamptz not null,
  hg integer not null, ag integer not null, known_at timestamptz not null
);
\i :canonical_file
revoke all on function scanner.window_training_games(integer,timestamptz) from public, anon, authenticated;

create temp table league_table_before as
select pg_get_functiondef(p.oid) as definition, p.proacl, p.proowner
from pg_proc p where p.oid = 'public.sc_league_tables(integer)'::regprocedure;

-- Baseline fixture: conflicting marker and result known after the cutoff.
insert into scanner.bt_results(fid,kick,hg,ag,known_at)
select id,kick,hg+1,ag,kick+interval '2 hours' from public.sc_games where id=101
union all
select id,kick,hg,ag,now()+interval '1 hour' from public.sc_games where id=102;

insert into public.sc_leagues(id,name,country,season,active) values
  (200,'Synthetic league','Test',2026,true),
  (201,'No results','Test',2026,true),
  (202,'No calendar','Test',2026,true);

-- 16 old A-B fixtures, then five A-C fixtures and one D-B fixture.
-- Local 5: A-C x5 + D-B. Visitor 5: A-B x4 + A-C x5 + D-B.
-- Unique league pool is the union, not average of the two table means.
insert into public.sc_games(id,lid,season,kick,status,h,a,home,away,hg,ag)
select 2000+i,200,2026,now()-interval '60 days'+i*interval '1 day','FT',1,2,'A','B',1,0
from generate_series(1,16) i
union all
select 2100+i,200,2026,now()-interval '15 days'+i*interval '1 day','FT',1,3,'A','C',4,2
from generate_series(1,5) i
union all select 2201,200,2026,now()-interval '2 days','FT',4,2,'D','B',0,3
union all select 2202,200,2026,now()+interval '1 day','NS',5,1,'E','A',null,null
union all select 2301,201,2026,now()+interval '1 day','NS',1,2,'A','B',null,null;

\ir ../docs/proposals/league-venue-parity.sql

do $$
declare
  res jsonb;
  row_a jsonb;
  row_e jsonb;
  pool jsonb;
  s jsonb;
begin
  assert public.sc_league_tables(999) is null;
  assert public.sc_league_tables(null) is null;
  res := public.sc_league_tables(140);
  select x into strict row_a from jsonb_array_elements(res#>'{tables,5,home,rows}') x where (x->>'id')::int=1;
  assert (row_a->>'gp')::int=4 and (row_a->>'gf')::int=8 and (row_a->>'ga')::int=6,
    'Canonical eligibility and previous season mismatch: '||row_a;
  assert (res#>>'{tables,season,home,summary,gp}')::int=6;

  res := public.sc_league_tables(200);
  s := res#>'{tables,5,home,summary}';
  assert (s->>'gp')::int=6 and (s->>'complete_teams')::int=1 and (s->>'teams_with_results')::int=2;
  assert abs((s->>'avg_gf')::numeric-3.333)<0.001;
  pool := res#>'{tables,5,model_pool}';
  assert (pool->>'games')::int=10 and abs((pool->>'mu_home')::float8-2.4)<1e-9
     and abs((pool->>'mu_away')::float8-1.3)<1e-9, 'Incorrect unique pool: '||pool;
  assert (res#>>'{tables,10,model_pool,games}')::int=15;
  assert (res#>>'{tables,15,model_pool,games}')::int=20;
  select x into strict row_a from jsonb_array_elements(res#>'{tables,15,home,rows}') x where (x->>'id')::int=1;
  assert (row_a->>'gp')::int=15;
  select x into strict row_e from jsonb_array_elements(res#>'{tables,15,home,rows}') x where (x->>'id')::int=5;
  assert (row_e->>'gp')::int=0 and row_e->'ppg'='null'::jsonb;
  assert (res#>>'{tables,15,home,summary,complete_teams}')::int=1;
  assert res#>'{tables,season,model_pool}' is null; -- not a claim of season model parity
  res := public.sc_league_tables(201);
  assert (res#>>'{tables,5,home,summary,gp}')::int=0 and (res#>>'{tables,5,model_pool,games}')::int=0
    and res#>'{tables,5,model_pool,mu_home}'='null'::jsonb;
  assert public.sc_league_tables(202)->'tables'='{}'::jsonb;
  assert not has_function_privilege('anon','public.sc_league_tables(integer)','execute');
  assert has_function_privilege('authenticated','public.sc_league_tables(integer)','execute');
  assert not has_function_privilege('authenticated','scanner.window_training_games(integer,timestamptz)','execute');
  assert exists (select 1 from pg_proc p cross join league_table_before b
    where p.oid='public.sc_league_tables(integer)'::regprocedure
      and p.proacl is not distinct from b.proacl and p.proowner=b.proowner and p.prosecdef);
end $$;

-- Exercise the authenticated execution path, not merely the owner role.
set role authenticated;
do $$begin
  assert (public.sc_league_tables(200)#>>'{tables,5,model_pool,games}')::int=10;
end$$;
reset role;

\ir ../docs/proposals/league-venue-parity-rollback.sql
do $$begin
  assert exists (select 1 from pg_proc p cross join league_table_before b
    where p.oid='public.sc_league_tables(integer)'::regprocedure
      and pg_get_functiondef(p.oid)=b.definition and p.proacl is not distinct from b.proacl
      and p.proowner=b.proowner), 'Rollback must restore exact #126 definition + ACL';
  assert (public.sc_league_tables(140)#>>'{tables,5,home,rows,0,gp}')::int=5;
end$$;

\echo 'PASS: league venue parity, real canonical selection, deduplicated pool, coverage, authenticated path and exact rollback'
