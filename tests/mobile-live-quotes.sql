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
-- The independent VAR source uses only a reported, recent outcome, not a guessed review.
alter table public.sc_games add column elapsed integer;
update public.sc_games set kick=now()-interval '1 hour',elapsed=70 where id=100;
\ir ../docs/proposals/mobile-live-var.sql
create function scanner.var_sample(p_detail text,p_minute integer,p_team integer default 1)
returns jsonb language sql as $$
select jsonb_build_object('response',jsonb_build_array(jsonb_build_object(
'fixture',jsonb_build_object('id',100,'timestamp',(select extract(epoch from kick)::bigint from public.sc_games where id=100),'status',jsonb_build_object('short','2H','elapsed',70)),
'teams',jsonb_build_object('home',jsonb_build_object('id',1),'away',jsonb_build_object('id',2)),
'events',jsonb_build_array(jsonb_build_object('type','Var','detail',p_detail,'team',jsonb_build_object('id',p_team),'time',jsonb_build_object('elapsed',p_minute))))))
$$;
insert into scanner.live_research_feed(kind,claimed_at,finished_at,payload) values('stats',now()-interval '20 seconds',now()-interval '10 seconds',scanner.var_sample('Goal cancelled',69));
set role authenticated;
do $$ declare r jsonb:=public.sc_live_board_quotes(); begin
 if not exists(select 1 from jsonb_array_elements(r) x where x->>'fid'='100' and x->'var_event'->>'detail'='Goal cancelled') then raise exception 'VAR decision not exposed: %',r; end if;
end $$;
reset role;
do $$ declare p jsonb; k int; r jsonb; begin
 for k in 1..4 loop
  p:=case k when 1 then scanner.var_sample('Possible goal',70) when 2 then scanner.var_sample('Goal confirmed',50) when 3 then scanner.var_sample('Penalty confirmed',70,99) else scanner.var_sample('Gran ocasión',70) end;
  insert into scanner.live_research_feed(kind,claimed_at,finished_at,payload) values('stats',now()-interval '5 seconds',now()-interval '2 seconds',p);
  r:=public.sc_live_board_quotes();
  if exists(select 1 from jsonb_array_elements(r) x where x ? 'var_event') then raise exception 'unexpected VAR fallback case %',k; end if;
 end loop;
 if has_function_privilege('anon','betags_live_board.var_events()','execute') or has_table_privilege('authenticated','scanner.live_research_feed','select') then raise exception 'access broadened'; end if;
end $$;
\ir ../docs/proposals/mobile-live-var-rollback.sql
do $$ begin
 if to_regprocedure('betags_live_board.var_events()') is not null then raise exception 'VAR rollback failed'; end if;
end $$;
