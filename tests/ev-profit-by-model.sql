-- Synthetic database only. No production identifiers or data.
begin;
create schema scanner;
do $$ begin
  if not exists(select 1 from pg_roles where rolname='anon') then create role anon; end if;
  if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
create table public.sc_bots(id uuid primary key,owner uuid,active boolean,deleted_at timestamptz,model text,markets text[],name text);
create table scanner.bot_ev_filter(bot uuid primary key,enabled boolean);
create table scanner.bot_ev_decisions(bot uuid,fid int,market text,entry_kick timestamptz,decided_at timestamptz,
  decision text,last_decision text,last_decided_at timestamptz,model text,price numeric,book text,ev numeric,seen timestamptz,
  primary key(bot,fid,market,entry_kick));
create table public.sc_picks(bot uuid,fid int,market text,entry_kick timestamptz,rules jsonb,price numeric,book text,ev numeric,seen timestamptz,
  profit numeric,eval_state text,primary key(bot,fid,market,entry_kick));
create table scanner.alerts(bot uuid,fid int,market text,kick timestamptz,model text,price numeric,book text,ev numeric,seen timestamptz,state text,sent_at timestamptz,message_id bigint);
create function scanner.verified_account() returns uuid language sql stable as $$ select nullif(current_setting('test.uid',true),'')::uuid $$;
create function scanner.has_access(who uuid,feature text) returns boolean language sql stable as $$
  select who is not null and feature='ev_filter' and coalesce(current_setting('test.ev_access',true),'')<>'denied'
$$;
create function scanner.bot_access_ok(b public.sc_bots) returns boolean language sql stable as $$ select b.name<>'no_permission' $$;
__EV_MODEL_PROFIT__
insert into public.sc_bots
select ('10000000-0000-0000-0000-00000000000'||i)::uuid,
  ('20000000-0000-0000-0000-00000000000'||case when i=2 then '2' else '1' end)::uuid,
  i<>4,case when i=5 then now() end,
  case when i=8 then 'frequency_pure_v1' when i=9 then 'cmp_poisson_v1' else 'geo_poisson_v1' end,
  array['O','Y'],case when i=6 then 'no_permission' else 'Bot '||i end
from generate_series(1,9) i;
insert into scanner.bot_ev_filter select id,right(id::text,1)<>'3' from public.sc_bots where right(id::text,1)<>'7';
-- The recorded model can legitimately differ from the bot's current model.
insert into scanner.bot_ev_decisions
select id,i,case i when 7 then 'U' when 11 then 'Y' else 'O' end,
 now()-interval '2h', now()-interval '3h',
 case when i in (6,11) then 'silent' else 'pass' end,
 case when i in (6,12) then 'silent' when i=13 then null else 'pass' end,
 case when i in (13,23) then null else now()-interval '3h' end,
 case when i in (11,17) then 'cmp_poisson_v1' else 'geo_poisson_v1' end,
 1.8,'Test',8,now()-interval '4h'
from public.sc_bots cross join generate_series(1,23) i where right(id::text,1)='1';
insert into scanner.bot_ev_decisions
select id,100,'O',now()-interval '2h',now()-interval '3h','pass','pass',now()-interval '3h',model,1.7,'Test',8,now()-interval '4h'
from public.sc_bots where right(id::text,1)<>'1';
insert into public.sc_picks
select d.bot,d.fid,d.market,d.entry_kick,jsonb_build_object('model',case when fid=19 then 'wrong' else d.model end),
 d.price,d.book,d.ev,case when fid=10 then d.seen+interval '1s' else d.seen end,
 case fid when 1 then .8 when 2 then -1 when 3 then null when 4 then 0 when 5 then 9
 when 11 then 1.2 when 13 then .5 when 16 then null when 17 then -1 when 100 then .7 else .8 end,
 case fid when 5 then 'rescheduled' when 16 then 'postponed' else 'eligible' end
from scanner.bot_ev_decisions d;
insert into scanner.alerts
select bot,fid,market,case when fid=22 then entry_kick+interval '1d' else entry_kick end,model,
 case when fid=9 then price+1 else price end,case when fid=20 then 'Other' else book end,
 case when fid=21 then ev+1 else ev end,seen,
 case when fid=8 then 'failed' else 'sent' end,
 case when fid=14 then decided_at-interval '1s' when fid=18 then null else decided_at+interval '1s' end,1
from scanner.bot_ev_decisions where fid<>15;
-- EXISTS must never multiply a pick if a redundant delivery is present in a fixture.
insert into scanner.alerts select * from scanner.alerts where fid=1;
__EV_MODEL_PROFIT_ACK__
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare result jsonb; geo jsonb; cmp jsonb;
begin
 result:=public.sc_ev_profit_by_model();
 assert (result->>'bot_count')::int=2 and jsonb_array_length(result->'rows')=2;
 select r into geo from jsonb_array_elements(result->'rows') r where r->>'model'='geo_poisson_v1';
 select r into cmp from jsonb_array_elements(result->'rows') r where r->>'model'='cmp_poisson_v1';
 assert (geo->>'sent')::int=7 and (geo->>'wins')::int=2 and (geo->>'losses')::int=1 and
        (geo->>'voids')::int=1 and (geo->>'pending')::int=1 and (geo->>'excluded')::int=2 and (geo->>'profit')::numeric=.3,geo::text;
 assert (cmp->>'sent')::int=3 and (cmp->>'wins')::int=2 and (cmp->>'losses')::int=1 and (cmp->>'profit')::numeric=.9,cmp::text;
 perform set_config('test.uid','20000000-0000-0000-0000-000000000002',false);
 result:=public.sc_ev_profit_by_model();
 assert (result->>'bot_count')::int=1 and jsonb_array_length(result->'rows')=1 and
        (result->'rows'->0->>'sent')::int=1 and (result->'rows'->0->>'profit')::numeric=.7;
 perform set_config('test.ev_access','denied',false);
 begin perform public.sc_ev_profit_by_model();raise exception 'permission failure';
 exception when insufficient_privilege then null;end;
 perform set_config('test.ev_access','allowed',false);
 perform set_config('test.uid','',false);
 begin perform public.sc_ev_profit_by_model();raise exception 'auth failure';
 exception when insufficient_privilege then null;end;
end $$;
reset role;
do $$ begin
 assert not has_function_privilege('anon','public.sc_ev_profit_by_model()','execute');
 assert has_function_privilege('authenticated','public.sc_ev_profit_by_model()','execute');
 assert not has_table_privilege('authenticated','scanner.alerts','select');
 assert not has_table_privilege('authenticated','scanner.bot_ev_decisions','select');
end $$;
-- Both redundant alert records for fid=1 are missing a valid acknowledgement.
update scanner.alerts set message_id=null where fid=1;
update scanner.alerts set message_id=0 where ctid=(select ctid from scanner.alerts where fid=1 order by ctid limit 1);
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare geo jsonb;
begin
 select r into geo from jsonb_array_elements(public.sc_ev_profit_by_model()->'rows') r where r->>'model'='geo_poisson_v1';
 assert (geo->>'sent')::int=6 and (geo->>'wins')::int=1 and (geo->>'profit')::numeric=-.5,geo::text;
end $$;
reset role;
-- Roll back only the acknowledgement change: original count and ACL are retained.
__EV_MODEL_PROFIT_ACK_ROLLBACK__
set role authenticated;
do $$ declare geo jsonb;
begin
 select r into geo from jsonb_array_elements(public.sc_ev_profit_by_model()->'rows') r where r->>'model'='geo_poisson_v1';
 assert (geo->>'sent')::int=7 and (geo->>'wins')::int=2 and (geo->>'profit')::numeric=.3,geo::text;
end $$;
reset role;
-- One valid duplicate is sufficient, not two deliveries.
update scanner.alerts set message_id=42 where ctid=(select ctid from scanner.alerts where fid=1 order by ctid limit 1);
__EV_MODEL_PROFIT_ACK__
set role authenticated;
do $$ declare geo jsonb;
begin
 select r into geo from jsonb_array_elements(public.sc_ev_profit_by_model()->'rows') r where r->>'model'='geo_poisson_v1';
 assert (geo->>'sent')::int=7 and (geo->>'profit')::numeric=.3,geo::text;
end $$;
reset role;
do $$ begin
 assert not has_function_privilege('anon','public.sc_ev_profit_by_model()','execute');
 assert has_function_privilege('authenticated','public.sc_ev_profit_by_model()','execute');
end $$;
update public.sc_bots set markets=array['Y'] where right(id::text,1)='1';
update public.sc_bots set active=false where right(id::text,1)='9';
set role authenticated;
select set_config('test.uid','20000000-0000-0000-0000-000000000001',false);
do $$ declare r jsonb;
begin
 r:=public.sc_ev_profit_by_model();
 assert (r->>'bot_count')::int=1 and jsonb_array_length(r->'rows')=1 and
        r->'rows'->0->>'model'='cmp_poisson_v1' and (r->'rows'->0->>'sent')::int=1 and (r->'rows'->0->>'profit')::numeric=1.2;
end $$;
reset role;
update scanner.bot_ev_filter set enabled=false where right(bot::text,1)='1';
set role authenticated;
do $$ declare r jsonb;
begin
 r:=public.sc_ev_profit_by_model();
 assert (r->>'bot_count')::int=0 and r->'rows'='[]'::jsonb;
end $$;
reset role;
__EV_MODEL_PROFIT_ROLLBACK__
do $$ begin
 assert to_regprocedure('public.sc_ev_profit_by_model()') is null;
 assert (select count(*) from public.sc_picks)=31;
 assert (select count(*) from scanner.bot_ev_decisions)=31;
end $$;
rollback;
