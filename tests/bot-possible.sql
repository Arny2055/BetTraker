-- Synthetic isolated database only. Stubs assert delegation to existing filter helpers.
begin;
create schema scanner;
do $$ begin
  if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
create table public.sc_bots (
 id uuid primary key, owner uuid, deleted_at timestamptz, active boolean, name text,
 model text, leagues integer[], muted_leagues integer[], markets text[],
 scan_mode text, scan_hours integer[], bookmaker text, pmin numeric, pmax numeric,
 emin numeric, emax numeric, omin numeric, omax numeric, frequency_rules jsonb, mode text, auto_mute boolean
);
create table public.sc_board (
 id int primary key,lid int,home text,away text,kick timestamptz,status text,hn bigint,an bigint,
 probs jsonb,force_probs jsonb,maher_probs jsonb,dixon_probs jsonb,cmp_probs jsonb,consensus_probs jsonb
);
create table public.sc_prices (fid int,market text,price numeric,book text,seen timestamptz);
create table public.sc_picks (bot uuid,fid int,market text,entry_kick timestamptz);
create table scanner.odds_checks (
 fid int,kickoff timestamptz,minutes_before int,finished timestamptz,error text,
 provider_checked boolean,provider_updated_at timestamptz,book_prices jsonb,quotes jsonb,frequency_snapshot jsonb,
 target timestamptz,evaluated_at timestamptz
);
create table scanner.bt_league_scope(bot uuid,selection jsonb);
create function scanner.verified_account() returns uuid language sql stable as $$
 select nullif(current_setting('test.uid',true),'')::uuid
$$;
create function scanner.bot_access_ok(b public.sc_bots) returns boolean language sql stable as $$ select b.name<>'no_permission' $$;
create function scanner.scan_hours_slots(hours integer[]) returns integer[] language sql immutable as $$
 select array(select case when x=0 then 5 else x*60 end from unnest(hours) x)
$$;
create function scanner.odds_source_usable(checked boolean,source timestamptz,captured timestamptz,reference timestamptz)
returns boolean language sql immutable as $$
 select captured<=reference and captured>reference-interval '6 hours'
 and (not checked or (source>reference-interval '6 hours' and source<=captured+interval '1 minute'))
$$;
create function scanner.book_price(b jsonb,q jsonb,book text,market text) returns numeric language sql immutable as $$
 select (b->book->>market)::numeric
$$;
create function scanner.frequency_bayes_v1(s jsonb) returns jsonb language sql immutable as $$ select s->'bayes' $$;
create function scanner.frequency_pass_v2(r jsonb,m text,s jsonb) returns boolean language sql immutable as $$
 select coalesce((s->>'pass')::boolean,false)
$$;
create function scanner.yield_silent(b public.sc_bots,l int,m text) returns boolean language sql stable as $$ select b.auto_mute and l=5 $$;
create function scanner.ev_bucket_key(p numeric) returns text language sql immutable as $$
 select case when p>=20 then 'high' when p is not null then 'low' end
$$;
create function scanner.ev_range_silent(b public.sc_bots,m text,p numeric) returns boolean language sql stable as $$ select coalesce(p>=20,false) $$;
__MIGRATION__
insert into public.sc_bots values
 ('10000000-0000-0000-0000-000000000001','20000000-0000-0000-0000-000000000001',null,true,'test',
 'geo_poisson_v1',array[1,2,3,4,5],array[3],array['O'],'continuous48','{}',null,55,80,-5,50,1.5,3,'{}','min',true),
 ('10000000-0000-0000-0000-000000000002','20000000-0000-0000-0000-000000000002',null,true,'other',
 'geo_poisson_v1',array[1],array[]::int[],array['O'],'continuous48','{}',null,55,80,-5,50,1.5,3,'{}','all',false);
with d as (select (((now() at time zone 'America/Mexico_City')::date+1)::timestamp at time zone 'America/Mexico_City') as next_day)
insert into public.sc_board
select i,case i when 14 then 3 when 15 then 4 when 16 then 5 else 1 end,
 'Home '||i,'Away '||i,
 case i when 1 then now()+(d.next_day-now())/2 when 3 then d.next_day+interval '25h'
   when 4 then now()-interval '1 hour' when 5 then d.next_day+interval '49h'
   else d.next_day+interval '1h' end,
 case i when 6 then 'PST' else 'NS' end,
 case i when 12 then 3 else 5 end,5,
 case i when 10 then '{"O":0.4}'::jsonb when 11 then '{"O":0.55}'::jsonb
   when 17 then '{"O":0.75}'::jsonb else '{"O":0.6,"U":0.4}'::jsonb end,
 '{"O":0.6,"U":0.4}','{"O":0.6,"U":0.4}','{"O":0.6,"U":0.4}','{"O":0.6,"U":0.4}','{"O":0.6,"U":0.4}'
from generate_series(1,19) i cross join d;
insert into public.sc_prices
select g.id,m,case when m='U' then 2.1 when g.id=11 then 1.6 else 1.8 end,'Best',
 case when g.id=7 then now()-interval '7 hours' else now()-interval '1 minute' end
from public.sc_board g cross join unnest(array['O','U']) m where not (g.id=19 and m='U');
insert into scanner.odds_checks
select g.id, case when g.id=8 then g.kick-interval '2 hours' else g.kick end,
 180,case when g.id=7 then now()-interval '7 hours' else now()-interval '1 minute' end,null,
 g.id=18,case when g.id=18 then now()-interval '7 hours' end,
 jsonb_build_object('Best',jsonb_build_object('O',case when g.id=11 then 1.6 else 1.8 end,'U',2.1))
 || case when g.id=3 then '{}'::jsonb else '{"Fixed":{"O":1.85,"U":2.3}}'::jsonb end,
 null,jsonb_build_object('pass',g.id<>13,'bayes',jsonb_build_object('O',.6,'U',.4)),g.kick-interval '3 hours',now()
from public.sc_board g;
insert into public.sc_picks select '10000000-0000-0000-0000-000000000001',id,'O',kick from public.sc_board where id=9;
-- Another owner's signal and a superseded kickoff must NOT eliminate valid candidates.
insert into public.sc_picks select '10000000-0000-0000-0000-000000000002',id,'O',kick from public.sc_board where id=2;
insert into public.sc_picks select '10000000-0000-0000-0000-000000000001',id,'O',kick-interval '1 day' from public.sc_board where id=3;
insert into scanner.bt_league_scope values ('10000000-0000-0000-0000-000000000001','{"O":[1,2,3,5]}');


-- #82: batch today-only API reuses original RPC for each permitted bot.
create table scanner.bot_ev_filter(bot uuid primary key,enabled boolean not null);
create function scanner.has_access(who uuid,feature text) returns boolean language sql stable as $$
 select who is not null and feature='ev_filter' and coalesce(current_setting('test.ev_access',true),'')<>'denied'
$$;
__EV_TODAY__
insert into public.sc_bots
select ('10000000-0000-0000-0000-0000000000'||suffix)::uuid,owner,
 case when suffix='05' then now() end,suffix<>'04',
 case when suffix='06' then 'no_permission' else 'Extra '||suffix end,
 case when suffix='08' then 'frequency_pure_v1' else model end,
 leagues,muted_leagues,markets,scan_mode,scan_hours,bookmaker,pmin,pmax,emin,emax,omin,omax,frequency_rules,mode,auto_mute
from public.sc_bots cross join unnest(array['03','04','05','06','07','08','09']) suffix
where id='10000000-0000-0000-0000-000000000001';
-- 03 disabled; 04 paused; 05 deleted; 06 no access; 07 no config; 08 pure; 09 eligible.
insert into scanner.bot_ev_filter
select id, right(id::text,2)<>'03' from public.sc_bots where right(id::text,2)<>'07';
insert into scanner.bt_league_scope values ('10000000-0000-0000-0000-000000000009','{"O":[1,2,3,5]}');
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare first_page jsonb; second_page jsonb; empty_page jsonb;
begin
 first_page:=public.sc_ev_possibles_today();
 assert first_page->'bot'->>'id'='10000000-0000-0000-0000-000000000001';
 assert first_page->>'next'='10000000-0000-0000-0000-000000000001';
 assert jsonb_array_length(first_page->'rows')=1;
 assert first_page->'rows'->0->>'fid'='1';
 assert first_page->'rows'->0->>'day'='0';
 assert first_page->'rows'->0->>'bucket'='low';
 second_page:=public.sc_ev_possibles_today((first_page->>'next')::uuid);
 assert second_page->'bot'->>'id'='10000000-0000-0000-0000-000000000009';
 assert second_page->>'next' is null;
 assert second_page->'rows'->0->>'fid'='1';
 -- An arbitrary cursor cannot select another account's bot.
 empty_page:=public.sc_ev_possibles_today('10000000-0000-0000-0000-000000000099');
 assert empty_page->>'bot' is null and empty_page->'rows'='[]'::jsonb;
 perform set_config('test.ev_access','denied',false);
 begin
   perform public.sc_ev_possibles_today(); raise exception 'Permission denial failed';
 exception when insufficient_privilege then null; end;
 perform set_config('test.ev_access','allowed',false);
 perform set_config('test.uid','',false);
 begin
   perform public.sc_ev_possibles_today(); raise exception 'Unauthenticated call succeeded';
 exception when insufficient_privilege then null; end;
 perform set_config('test.uid','20000000-0000-0000-0000-000000000002',false);
 assert public.sc_ev_possibles_today()->'bot'->>'id'='10000000-0000-0000-0000-000000000002';
 perform set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
end $$;
reset role;
do $$ begin
 assert not has_function_privilege('anon','public.sc_ev_possibles_today(uuid)','execute');
 assert has_function_privilege('authenticated','public.sc_ev_possibles_today(uuid)','execute');
 assert not has_table_privilege('authenticated','scanner.bot_ev_filter','select');
end $$;
insert into public.sc_picks select '10000000-0000-0000-0000-000000000001',id,'O',kick from public.sc_board where id=1;
set role authenticated;
do $$ begin
 assert public.sc_ev_possibles_today()->'rows'='[]'::jsonb,'Already registered signal must be excluded';
end $$;
reset role;
delete from public.sc_picks where bot='10000000-0000-0000-0000-000000000001' and fid=1;
update scanner.bot_ev_filter set enabled=false where bot='10000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ begin
 assert public.sc_ev_possibles_today()->'bot'->>'id'='10000000-0000-0000-0000-000000000009','Disabled bot skipped after change';
end $$;
reset role;
__EV_TODAY_ROLLBACK__
do $$ begin
 assert to_regprocedure('public.sc_ev_possibles_today(uuid)') is null;
 assert to_regprocedure('public.sc_bot_possibles(uuid)') is not null;
 assert (select count(*) from public.sc_picks)=3;
end $$;

-- Actual RPC executed as authenticated, with no direct access to private fixture tables.
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare result jsonb; ids int[]; days int[];
begin
 result:=public.sc_bot_possibles('10000000-0000-0000-0000-000000000001');
 select array_agg((x->>'fid')::int order by (x->>'fid')::int),array_agg((x->>'day')::int order by (x->>'day')::int)
 into ids,days from jsonb_array_elements(result->'rows') x;
 assert ids is not distinct from array[1,2,3],format('incorrect eligibility: %s',ids);
 assert days is not distinct from array[0,1,2],format('incorrect local day buckets: %s',days);
 begin
   perform public.sc_bot_possibles('10000000-0000-0000-0000-000000000002');
   raise exception 'Cross-account RPC unexpectedly succeeded';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
do $$ begin
 assert not has_function_privilege('anon','public.sc_bot_possibles(uuid)','execute');
 assert has_function_privilege('authenticated','public.sc_bot_possibles(uuid)','execute');
 assert (select count(*) from public.sc_picks)=3;
end $$;
update public.sc_bots set bookmaker='Fixed' where id='10000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ declare r jsonb;
begin
 r:=public.sc_bot_possibles('10000000-0000-0000-0000-000000000001');
 assert not exists(select 1 from jsonb_array_elements(r->'rows') x where x->>'book'<>'Fixed' or (x->>'fid')::int=3);
 assert exists(select 1 from jsonb_array_elements(r->'rows') x where (x->>'fid')::int=1 and (x->>'price')::numeric=1.85);
end $$;
reset role;
update public.sc_bots set bookmaker=null,scan_mode='hours',scan_hours=array[48] where id='10000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ declare r jsonb;
begin
 r:=public.sc_bot_possibles('10000000-0000-0000-0000-000000000001');
 assert not exists(select 1 from jsonb_array_elements(r->'rows') x where (x->>'fid')::int=1);
end $$;
reset role;
update public.sc_bots set active=false where id='10000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ begin
 assert public.sc_bot_possibles('10000000-0000-0000-0000-000000000001')->>'state'='paused';
end $$;
reset role;
update public.sc_bots set active=true,name='no_permission' where id='10000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ begin
 assert public.sc_bot_possibles('10000000-0000-0000-0000-000000000001')->>'state'='paused';
 perform set_config('test.uid','',false);
 begin
   perform public.sc_bot_possibles('10000000-0000-0000-0000-000000000001');
   raise exception 'Unauthenticated RPC unexpectedly succeeded';
 exception when insufficient_privilege then null; end;
end $$;
reset role;
rollback;
