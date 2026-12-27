\set ON_ERROR_STOP on
-- This fixture must only run against a new disposable CI database.
do $$ begin
 if current_database() <> 'live_board_test' or exists(select 1 from pg_namespace where nspname in ('scanner','auth','betags_live_board')) then
  raise exception 'Expected empty disposable live_board_test';
 end if;
end $$;
create role anon nologin;
create role authenticated nologin;
create schema auth;
create schema scanner;
create function auth.uid() returns uuid language sql stable as
$$ select nullif(current_setting('test.uid',true),'')::uuid $$;
create function scanner.verified_account() returns uuid language sql stable as
$$ select case when current_setting('test.enabled',true)='yes' then auth.uid() end $$;
create table scanner.live_research_feed(id bigint generated always as identity primary key,kind text,claimed_at timestamptz,finished_at timestamptz,error text,payload jsonb);
create table public.sc_games(id int primary key,kick timestamptz,status text,h int,a int);
insert into public.sc_games values(100,now()-interval '1 hour','2H',1,2),(101,now()-interval '1 hour','FT',3,4);
\ir ../docs/proposals/mobile-live-quotes.sql
create function scanner.sample(p_at timestamptz, p_blocked boolean default false, p_suspend boolean default false)
returns jsonb language sql as $$
select jsonb_build_object('paging',jsonb_build_object('current',1,'total',1),'response',jsonb_build_array(
jsonb_build_object('fixture',jsonb_build_object('id',100),'teams',jsonb_build_object('home',jsonb_build_object('id',1),'away',jsonb_build_object('id',2)),'update',to_char(p_at at time zone 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'),
'status',jsonb_build_object('blocked',p_blocked,'stopped',false,'finished',false),'odds',jsonb_build_array(jsonb_build_object('id',59,'name','Fulltime Result','values',jsonb_build_array(
jsonb_build_object('value','Home','odd','1.50','handicap',null,'suspended',p_suspend),
jsonb_build_object('value','Draw','odd','4.80','handicap',null,'suspended',false),
jsonb_build_object('value','Away','odd','6.00','handicap',null,'suspended',false)))))))
$$;
insert into scanner.live_research_feed(kind,claimed_at,finished_at,payload) values('odds',now()-interval '30 seconds',now()-interval '20 seconds',scanner.sample(now()-interval '31 seconds'));
do $$ begin
 if has_function_privilege('anon','public.sc_live_board_quotes()','execute') or has_schema_privilege('anon','betags_live_board','usage') or has_table_privilege('authenticated','scanner.live_research_feed','select') then raise exception 'unexpected access'; end if;
end $$;
set role authenticated;
do $$ begin
 begin perform public.sc_live_board_quotes(); raise exception 'unauthenticated allowed'; exception when insufficient_privilege then null; end;
end $$;
select set_config('test.uid','10000000-0000-0000-0000-000000000001',false);
do $$ begin
 begin perform public.sc_live_board_quotes(); raise exception 'unverified allowed'; exception when insufficient_privilege then null; end;
end $$;
select set_config('test.enabled','yes',false);
do $$ declare q jsonb:=public.sc_live_board_quotes(); begin
 if q->0->>'state' is distinct from 'available' or q->0->'prices' is distinct from '[1.5,4.8,6]'::jsonb or jsonb_array_length(q)<>1 then raise exception 'valid quote missing: %',q; end if;
end $$;
reset role;
-- Check newest suspended, stale, malformed, incomplete and failed attempts without old-price fallback.
do $$ declare i int; p jsonb; q jsonb; begin
 for i in 1..8 loop
  p:=scanner.sample(now()-interval '32 seconds',i=1,i=2);
  if i=3 then p:=scanner.sample(now()-interval '4 minutes'); end if;
  if i=4 then p:=jsonb_set(p,'{response,0,update}','"2026-99-99T00:00:00Z"'); end if;
  if i=5 then p:=jsonb_set(p,'{response,0,odds,0,values}','[]'); end if;
  if i=6 then p:=jsonb_set(p,'{response}','[]'); end if;
  if i=7 then p:=jsonb_set(p,'{paging,total}','2'); end if;
  insert into scanner.live_research_feed(kind,claimed_at,finished_at,payload,error) values('odds',now()-interval '10 seconds',now()-interval '5 seconds',p,case when i=8 then 'synthetic error' end);
  q:=public.sc_live_board_quotes();
  if exists(select 1 from jsonb_array_elements(q) x where x->>'state'='available' or x->'prices' is distinct from 'null'::jsonb) then raise exception 'unsafe fallback case %: %',i,q; end if;
  if i in (1,2) and q->0->>'state' is distinct from 'suspended' then raise exception 'suspension missed: %',q; end if;
 end loop;
end $$;
-- Reprogramming invalidates the old quote.
insert into scanner.live_research_feed(kind,claimed_at,finished_at,payload) values('odds',now()-interval '1 second',now(),scanner.sample(now()-interval '20 seconds'));
update public.sc_games set kick=now()-interval '5 seconds' where id=100;
do $$ begin if public.sc_live_board_quotes() <> '[]'::jsonb then raise exception 'old schedule accepted'; end if; end $$;
