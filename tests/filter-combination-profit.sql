-- Synthetic data: first-observation masks vs current filters, verified delivery and safe grouping.
begin;
create schema scanner;
do $$ begin
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
create table public.sc_bots(id uuid primary key,owner uuid,active boolean,deleted_at timestamptz,model text,markets text[],name text);
create table scanner.bot_ev_filter(bot uuid primary key,enabled boolean);
create table scanner.band_config(bot uuid,dim text,enabled boolean,primary key(bot,dim));
create table scanner.band_log(bot uuid,fid int,market text,kick timestamptz,model text,sig text,observed_at timestamptz,mask int,passed int,primary key(bot,fid,market,kick));
create table public.sc_picks(bot uuid,fid int,market text,entry_kick timestamptz,rules jsonb,price numeric,book text,prob numeric,ev numeric,created timestamptz,seen timestamptz,profit numeric,eval_state text,primary key(bot,fid,market,entry_kick));
create table scanner.alerts(bot uuid,fid int,market text,kick timestamptz,model text,price numeric,book text,prob numeric,ev numeric,seen timestamptz,state text,sent_at timestamptz,message_id bigint);
create function scanner.verified_account() returns uuid language sql stable as $$ select nullif(current_setting('test.uid',true),'')::uuid $$;
create function scanner.has_access(who uuid,feature text) returns boolean language sql stable as $$ select who is not null and feature='ev_filter' and coalesce(current_setting('test.ev_access',true),'')<>'denied' $$;
create function scanner.bot_access_ok(b public.sc_bots) returns boolean language sql stable as $$ select b.name<>'no_permission' $$;
create function scanner.ev_rules_signature(r jsonb) returns text language sql immutable as $$ select r->>'signature' $$;
__FILTER_COMBINATION_PROFIT__
insert into public.sc_bots
select ('10000000-0000-0000-0000-00000000000'||i)::uuid,
 ('20000000-0000-0000-0000-00000000000'||case when i=2 then '2' else '1' end)::uuid,
 i<>3,case when i=4 then now() end,case when i=8 then 'frequency_pure_v1' else 'current_model' end,
 case when i=9 then array[]::text[] else array['O','Y'] end,case when i=5 then 'no_permission' else 'Synthetic '||i end
from generate_series(1,9) i;
-- Bot 1 has odds only NOW; its first-observation masks still span all seven combinations.
insert into scanner.band_config select id,'odds',right(id::text,1)<>'6' from public.sc_bots where right(id::text,1)<>'7';
insert into scanner.band_config select id,'prob',true from public.sc_bots where right(id::text,1)='2';
insert into scanner.bot_ev_filter select id,true from public.sc_bots where right(id::text,1)='7';
insert into public.sc_picks
select b.id,i,case when i=19 then 'U' else 'O' end,now()-interval '1h',
 jsonb_build_object('model',case when i=8 then 'cmp_poisson_v1' else 'geo_poisson_v1' end,'signature','rule-v1'),
 1.8,'Test',.6,8,case when i=17 then now()-interval '150min' else now()-interval '4h' end,
 case when i=16 then now()-interval '150min' else now()-interval '5h' end,
 case i when 1 then .8 when 2 then -1 when 3 then null when 4 then 0 when 5 then 9 when 6 then .6 when 7 then -1 when 8 then .5 when 9 then .4 else .8 end,
 case when i=5 then 'rescheduled' else 'eligible' end
from public.sc_bots b cross join generate_series(1,32) i where right(b.id::text,1)='1';
insert into public.sc_picks
select b.id,100,'O',now()-interval '1h',jsonb_build_object('model',case when b.model='frequency_pure_v1' then b.model else 'geo_poisson_v1' end,'signature','rule-v1'),
 1.7,'Test',case when b.model<>'frequency_pure_v1' then .65 end,case when b.model<>'frequency_pure_v1' then 8 end,
 now()-interval '4h',now()-interval '5h',.7,'eligible'
from public.sc_bots b where right(b.id::text,1)<>'1';
insert into scanner.band_log
select bot,fid,market,entry_kick,case when fid=13 then 'wrong' else rules->>'model' end,
 case when fid=14 then 'changed' else 'rule-v1' end,
 case when fid=15 then now()-interval '90min' when fid=18 then now()-interval '30min' else now()-interval '3h' end,
 case when fid between 1 and 7 then fid when fid=12 then 8 when fid=100 and right(bot::text,1)='8' then 4 else 1 end,
 case when fid between 1 and 7 then fid when fid=11 then 0 when fid=12 then 8 when fid=100 and right(bot::text,1)='8' then 4 else 1 end
from public.sc_picks where fid<>10 and right(bot::text,1)<>'7';
insert into scanner.alerts
select bot,fid,market,case when fid=25 then entry_kick+interval '1d' else entry_kick end,
 case when fid=31 then 'wrong' else rules->>'model' end,
 case when fid=22 then price+1 else price end,case when fid=24 then 'Other' else book end,
 case when fid=23 then prob+.1 else prob end,case when fid=29 then ev+1 else ev end,
 case when fid=30 then seen+interval '1s' else seen end,
 case when fid=21 then 'failed' else 'sent' end,
 case when fid=27 then null when fid=28 then created-interval '1s' else now()-interval '2h' end,
 case when fid=20 then 0 when fid=32 then null else 42 end
from public.sc_picks where fid<>26;
-- Multiple deliveries must not multiply a logical pick.
insert into scanner.alerts select * from scanner.alerts where fid=1;
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare r jsonb; x jsonb; row_count bigint; m int;
begin
 r:=public.sc_filter_combination_profit();
 assert (r->>'bot_count')::int=3 and (r->>'verified_sent')::int=20 and (r->>'unclassified')::int=10,r::text;
 select sum((a->>'sent')::int) into row_count from jsonb_array_elements(r->'rows') a;
 assert row_count=10,r::text;
 for m in 1..7 loop assert exists(select 1 from jsonb_array_elements(r->'rows') a where (a->>'mask')::int=m);end loop;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='1' and a->>'model'='geo_poisson_v1';
 assert (x->>'sent')::int=2 and (x->>'wins')::int=2 and (x->>'profit')::numeric=1.2,x::text;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='1' and a->>'model'='cmp_poisson_v1';
 assert (x->>'sent')::int=1 and (x->>'profit')::numeric=.5;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='2';
 assert (x->>'losses')::int=1 and (x->>'profit')::numeric=-1;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='3';
 assert (x->>'pending')::int=1 and (x->>'profit')::numeric=0;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='4' and a->>'model'='geo_poisson_v1';
 assert (x->>'voids')::int=1 and (x->>'profit')::numeric=0;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='5';
 assert (x->>'excluded')::int=1 and (x->>'profit')::numeric=0;
 select a into x from jsonb_array_elements(r->'rows') a where a->>'mask'='4' and a->>'model'='frequency_pure_v1';
 assert (x->>'wins')::int=1 and (x->>'profit')::numeric=.7;
 perform set_config('test.uid','20000000-0000-0000-0000-000000000002',false);
 r:=public.sc_filter_combination_profit();
 assert (r->>'bot_count')::int=1 and (r->>'verified_sent')::int=1 and (r->>'unclassified')::int=0 and (r->'rows'->0->>'profit')::numeric=.7;
 perform set_config('test.ev_access','denied',false);
 begin perform public.sc_filter_combination_profit();raise exception 'Entitlement bypass';exception when insufficient_privilege then null;end;
 perform set_config('test.ev_access','allowed',false);
 perform set_config('test.uid','',false);
 begin perform public.sc_filter_combination_profit();raise exception 'Auth bypass';exception when insufficient_privilege then null;end;
end $$;
reset role;
do $$ begin
 assert not has_function_privilege('anon','public.sc_filter_combination_profit()','execute');
 assert has_function_privilege('authenticated','public.sc_filter_combination_profit()','execute');
 assert not has_table_privilege('authenticated','scanner.band_log','select');
 assert not has_table_privilege('authenticated','scanner.alerts','select');
end $$;
-- Current scope, not current mask, gates eligibility. A disabled bot is not counted.
update scanner.band_config set enabled=false where right(bot::text,1)='1';
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare r jsonb;begin
 r:=public.sc_filter_combination_profit();
 assert (r->>'bot_count')::int=2 and (r->>'verified_sent')::int=2 and (r->>'unclassified')::int=1 and jsonb_array_length(r->'rows')=1;
end $$;
reset role;
update public.sc_bots set active=false where right(id::text,1)='8';
update scanner.bot_ev_filter set enabled=false;
set role authenticated;
do $$ declare r jsonb;begin
 r:=public.sc_filter_combination_profit();
 assert (r->>'bot_count')::int=0 and (r->>'verified_sent')::int=0 and (r->>'unclassified')::int=0 and r->'rows'='[]'::jsonb;
end $$;
reset role;
__FILTER_COMBINATION_PROFIT_ROLLBACK__
do $$ begin
 assert to_regprocedure('public.sc_filter_combination_profit()') is null;
 assert (select count(*) from public.sc_picks)=40;
 assert (select count(*) from scanner.band_log)=38;
end $$;
rollback;
