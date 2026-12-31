-- #137 standalone behavioural regression in a disposable PG database.
create schema scanner;
do $$ begin
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
create table public.sc_games(id int primary key,lid int,season int,kick timestamptz,status text,h int,a int);
create table scanner.odds_checks(fid int,kickoff timestamptz,quotes jsonb,finished timestamptz,probabilities jsonb,frequency_snapshot jsonb,error text);
create table scanner.market_history(fid int,kick timestamptz,model text,market text,prob numeric,price numeric,book text,seen timestamptz,observed timestamptz,home_n int,away_n int);
create function scanner.match_frequency_snapshot(integer,timestamptz) returns jsonb language sql stable as $$ select null::jsonb $$;
create function scanner.frequency_bayes_v1(jsonb) returns jsonb language sql stable as $$ select null::jsonb $$;
\ir ../supabase/migrations/20261227020000_match_prematch_temporal_integrity.sql
create temp table before_fn as select pg_get_functiondef('scanner.match_prematch_snapshot(integer,boolean)'::regprocedure) as src,proacl from pg_proc where oid='scanner.match_prematch_snapshot(integer,boolean)'::regprocedure;
insert into public.sc_games values (1,9,2026,now()-interval '1 hour','FT',11,22),(2,9,2026,now()+interval '1 hour','NS',11,22);
insert into scanner.market_history
select 1,kick,model,market,prob,price,'fixture',kick+seen,kick+seen,8,9
from public.sc_games cross join (values
 ('geo_poisson_v1','1',0.54,2.01,interval '-20 min'),
 ('consensus_v1','1',0.58,2.02,interval '-18 min'),
 ('table_poisson_v1','1',0.31,9.99,interval '-10 min'),
 ('table_poisson_v1','1',0.99,9.99,interval '1 min'),
 ('table_poisson_v1:w5','1',0.88,9.99,interval '-1 min'),
 ('table_poisson_v1','X',0.32,7.99,interval '-12 min')
) as v(model,market,prob,price,seen) where id=1;
create temp table before_snap as select scanner.match_prematch_snapshot(1,false) as snap;
\ir ../docs/proposals/match-table-poisson.sql
do $$
declare v jsonb := scanner.match_prematch_snapshot(1,false); old jsonb := (select snap from before_snap);
begin
 assert (v->'models'->'table_poisson_v1'->'probs'->>'1')::numeric=0.31;
 assert (v->'models'->'table_poisson_v1'->'probs'->>'X')::numeric=0.32;
 assert not (v->'models' ? 'table_poisson_v1:w5');
 assert not (v->'models' ? 'consensus_v1');
 assert (scanner.match_prematch_snapshot(1,true)->'models') ? 'consensus_v1';
 assert ((v->'models')-'table_poisson_v1'::text)=(old->'models');
 assert v->'prices'=old->'prices', 'do not change existing fallback prices';
 assert scanner.match_prematch_snapshot(2,false)->'models'='{}'::jsonb;
 assert not has_function_privilege('anon','scanner.match_prematch_snapshot(integer,boolean)','EXECUTE');
 assert not has_function_privilege('authenticated','scanner.match_prematch_snapshot(integer,boolean)','EXECUTE');
 assert (select proacl from pg_proc where oid='scanner.match_prematch_snapshot(integer,boolean)'::regprocedure) is not distinct from (select proacl from before_fn);
end $$;
\ir ../docs/proposals/match-table-poisson-rollback.sql
do $$ begin
 assert pg_get_functiondef('scanner.match_prematch_snapshot(integer,boolean)'::regprocedure)=(select src from before_fn);
 assert scanner.match_prematch_snapshot(1,false)=(select snap from before_snap);
end $$;
