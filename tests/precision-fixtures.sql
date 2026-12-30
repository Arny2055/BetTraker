\set ON_ERROR_STOP on
begin;
create schema scanner;
do $$begin
 if not exists(select from pg_roles where rolname='anon') then create role anon;end if;
 if not exists(select from pg_roles where rolname='authenticated') then create role authenticated;end if;
end$$;
create table public.sc_games(id integer primary key,lid integer,season integer,kick timestamptz,status text,h integer,a integer,hg integer,ag integer);
create table scanner.prev_season_fixtures(like public.sc_games including all);
create table scanner.bt_results(fid integer primary key,kick timestamptz,hg integer,ag integer,known_at timestamptz);
create function scanner.verified_account() returns uuid language sql stable as $$select case when current_setting('test.precision_authenticated',true)='yes' then '00000000-0000-0000-0000-000000000001'::uuid end$$;
create function public.sc_capacity() returns jsonb language sql stable as $$select jsonb_build_object('manage_accounts',current_setting('test.precision_admin',true)='yes')$$;
\ir ../docs/proposals/precision-fixtures.sql
create table scanner.odds_checks(fid integer,kickoff timestamptz,requested timestamptz,finished timestamptz,error text,minutes_before integer,model_snapshot jsonb,probabilities jsonb,book_prices jsonb);
\ir ../docs/proposals/precision-recorded.sql
insert into public.sc_games values
 (1,10,2020,'2020-01-01 00:00Z','FT',1,2,1,0),
 (2,10,2020,'2020-01-04 00:00Z','FT',1,2,2,0),
 (3,10,2021,'2021-01-01 00:00Z','AET',1,2,3,0),
 (4,11,2020,'2020-01-01 00:00Z','FT',1,2,1,0),
 (5,10,2017,'2017-01-01 00:00Z','FT',1,2,1,0),
 (6,10,2021,'2021-01-05 00:00Z','FT',1,2,1,0);
insert into scanner.prev_season_fixtures select * from public.sc_games where id in (1,2);
update scanner.prev_season_fixtures set hg=9 where id=2;
insert into scanner.bt_results values (1,'2020-01-01 00:00Z',1,0,'2020-01-01 03:00Z'),(6,'2021-01-05 00:00Z',9,0,'2021-01-05 03:00Z');
do $$begin
 if has_function_privilege('anon','public.sc_precision_fixtures(integer,integer)','execute') then raise exception 'anon ACL';end if;
 if not has_function_privilege('authenticated','public.sc_precision_fixtures(integer,integer)','execute') then raise exception 'authenticated ACL';end if;
end$$;
do $$begin if has_function_privilege('anon','public.sc_precision_recorded(integer,integer,text)','execute') then raise exception 'recorded anon ACL';end if;end$$;
set local role authenticated;
do $$begin
 begin perform public.sc_precision_fixtures(10,2023);raise exception 'missing account allowed';exception when insufficient_privilege then null;end;
end$$;
select set_config('test.precision_authenticated','yes',true);
do $$begin
 begin perform public.sc_precision_fixtures(10,2023);raise exception 'nonadmin allowed';exception when insufficient_privilege then null;end;
 begin perform public.sc_precision_recorded(10,2023,'Synthetic');raise exception 'recorded nonadmin allowed';exception when insufficient_privilege then null;end;
end$$;
select set_config('test.precision_admin','yes',true);
do $$declare j jsonb;begin
 j:=public.sc_precision_fixtures(10,2023);
 if jsonb_array_length(j->'rows')<>1 or (j->>'conflicts')::int<>1 or (j->'rows'->0->>'id')::int<>1 or j->'rows'->0->>'known_at' is null then raise exception 'fixture contract';end if;
 begin perform public.sc_precision_fixtures(10,1900);raise exception 'invalid season allowed';exception when invalid_parameter_value then null;end;
end$$;
reset role;
insert into public.sc_games values (8,10,2022,'2022-01-01 12:00Z','FT',1,2,1,0),(9,10,2022,'2022-01-02 12:00Z','FT',1,2,0,1);
insert into scanner.odds_checks values
 (8,'2022-01-01 12:00Z','2022-01-01 08:55Z','2022-01-01 09:00Z',null,180,'{"engine":"geo_poisson_v1","at":"2022-01-01T09:00:00Z","home":1,"away":2,"season":2022,"lid":10,"data_policy":"ft90-v1","home_n":4,"away_n":4}'::jsonb,'{"O":0.6,"U":0.4}'::jsonb,'{"Synthetic":{"O":2,"U":1.8},"Other":{"O":99,"U":1.01}}'::jsonb),
 (8,'2022-01-01 12:00Z','2022-01-01 11:00Z','2022-01-01 11:05Z',null,60,'{}','{}','{"Synthetic":{"O":99}}'),
 (9,'2022-01-02 12:00Z','2022-01-02 08:55Z','2022-01-02 09:00Z','error',180,'{}','{}','{}');
set local role authenticated;
do $$declare j jsonb;begin
 j:=public.sc_precision_recorded(10,2023,'Synthetic');
 if jsonb_array_length(j->'rows')<>2 or (j->'rows'->0->>'id')::int<>8 or (j->'rows'->0->'prices'->>'O')::numeric<>2 or j->'rows'->1->>'finished' is not null then raise exception 'recorded snapshot contract';end if;
 j:=public.sc_precision_recorded(10,2023,null);
 if j->'rows'->0->'prices' is distinct from 'null'::jsonb then raise exception 'prices should be absent';end if;
end$$;
reset role;
\ir ../docs/proposals/precision-recorded-rollback.sql
\ir ../docs/proposals/precision-fixtures-rollback.sql
do $$begin if to_regprocedure('public.sc_precision_fixtures(integer,integer)') is not null then raise exception 'rollback failed';end if;end$$;
rollback;
