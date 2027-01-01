\set ON_ERROR_STOP on
-- Run exclusively in a fresh disposable database, no production fixtures or credentials.
create schema scanner;
create schema vault;
do $$begin
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon;end if;
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated;end if;
 if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role;end if;
end$$;
create table vault.decrypted_secrets(name text,decrypted_secret text);
insert into vault.decrypted_secrets values('scanner_token','synthetic-context-ci');
create table public.sc_games(id integer primary key,lid integer,season integer,h integer,a integer,kick timestamptz,status text,hg integer,ag integer);
create table scanner.match_stat_jobs(fid integer,kind text,final boolean,provider_status text,fetched_at timestamptz,payload jsonb);
create table scanner.api_football_usage(singleton boolean,used integer,daily_limit integer,checked_at timestamptz);
create function scanner.match_stat_budget() returns boolean language sql as $$select true$$;
\ir ../docs/proposals/match-context-ingest.sql
insert into public.sc_games values
 (1,10,2026,1,2,clock_timestamp()+interval '3h 25m','NS',null,null),
 (2,10,2026,3,4,clock_timestamp()+interval '3h 40m','NS',null,null),
 (3,10,2026,5,6,clock_timestamp()-interval '4h','FT',2,1),
 (4,20,2026,7,8,clock_timestamp()+interval '3h 10m','NS',null,null);
insert into scanner.match_stat_jobs values(3,'full',true,'FT',clock_timestamp()-interval '1h','{"teams":[{"team":{"id":5}},{"team":{"id":6}}]}'::jsonb);
insert into scanner.api_football_usage values(true,0,10000,clock_timestamp());
insert into scanner.context_ingest_scope(lid,season) values(10,2026);
do $$
declare reply jsonb; v uuid; cfg scanner.context_ingest_config%rowtype;
begin
 select * into cfg from scanner.context_ingest_config;
 if cfg.enabled or cfg.cache_enabled or cfg.daily_cap<>0 then raise exception 'unsafe defaults'; end if;
 if has_function_privilege('authenticated','public.sc_context_ingest_claim(text)','EXECUTE') or
    has_function_privilege('anon','public.sc_context_ingest_finish(text,uuid,text,integer,jsonb)','EXECUTE') or
    has_table_privilege('service_role','scanner.context_ingest_calls','SELECT') then raise exception 'unexpected ACL'; end if;
 begin perform public.sc_context_ingest_claim('wrong');raise exception 'wrong token accepted';
 exception when insufficient_privilege then null; end;
 reply:=public.sc_context_ingest_claim('synthetic-context-ci');
 if reply?'claim' then raise exception 'disabled claim';end if;
 update scanner.context_ingest_config set cache_enabled=true;
 reply:=public.sc_context_ingest_claim('synthetic-context-ci');
 if (reply->>'cached')::integer<>1 or reply?'claim' then raise exception 'cache-only failed';end if;
 reply:=public.sc_context_ingest_claim('synthetic-context-ci');
 if (reply->>'cached')::integer<>0 then raise exception 'cache dedup failed';end if;
 update scanner.context_ingest_config set enabled=true,daily_cap=3;
 update scanner.api_football_usage set checked_at=now()-interval '20min';
 if public.sc_context_ingest_claim('synthetic-context-ci')?'claim' then raise exception 'stale telemetry allowed';end if;
 update scanner.api_football_usage set checked_at=clock_timestamp();
 reply:=public.sc_context_ingest_claim('synthetic-context-ci');
 if reply->'item'->>'kind' is distinct from 'coverage' then raise exception 'scope probe missing';end if;
 v:=(reply->>'claim')::uuid;
 if public.sc_context_ingest_claim('synthetic-context-ci')?'claim' then raise exception 'parallel probe allowed';end if;
 if not public.sc_context_ingest_finish('synthetic-context-ci',v,'ok',9000,
  '{"kind":"coverage","lid":10,"season":2026,"injuries":true,"lineups":true,"statistics":true}'::jsonb)
 then raise exception 'coverage finish failed';end if;
 reply:=public.sc_context_ingest_claim('synthetic-context-ci');
 if (reply->'item'->>'fid')::int<>1 then raise exception 'scope/priority failed: %',reply;end if;
 v:=(reply->>'claim')::uuid;
 if public.sc_context_ingest_claim('synthetic-context-ci')?'claim' then raise exception 'parallel reservation allowed';end if;
 if not public.sc_context_ingest_finish('synthetic-context-ci',v,'ok',9000,
    '{"fixtureId":1,"stage":"early","kind":"injuries","response":[],"coverage":true}'::jsonb)
 then raise exception 'finish failed';end if;
 if public.sc_context_ingest_finish('synthetic-context-ci',v,'ok',9000,'{}') then raise exception 'overwrite allowed';end if;
 reply:=public.sc_context_ingest_claim('synthetic-context-ci');
 if (reply->'item'->>'fid')::int<>2 then raise exception 'dedup failed';end if;
 v:=(reply->>'claim')::uuid;
 update public.sc_games set kick=kick+interval '1h' where id=2;
 if public.sc_context_ingest_finish('synthetic-context-ci',v,'ok',9000,
    '{"fixtureId":2,"stage":"early","kind":"injuries","response":[],"coverage":true}'::jsonb)
 then raise exception 'changed kickoff accepted';end if;
 if not exists(select 1 from scanner.context_ingest_calls where id=v and outcome='expired' and payload is null) then raise exception 'expiry not audited';end if;
 if public.sc_context_ingest_claim('synthetic-context-ci')?'claim' then raise exception 'daily cap breached';end if;
 update scanner.context_ingest_config set daily_cap=4;
 update scanner.api_football_usage set used=9999;
 if public.sc_context_ingest_claim('synthetic-context-ci')?'claim' then raise exception 'reserve breached';end if;
end $$;
-- Scheduling wrapper is tested in isolation using a local stub, never HTTP.
create schema net;
create table net.synthetic_requests(url text,headers jsonb,body jsonb,timeout_milliseconds integer);
create function net.http_post(url text,headers jsonb,body jsonb,timeout_milliseconds integer)
returns bigint language plpgsql as $$begin
 insert into net.synthetic_requests values(url,headers,body,timeout_milliseconds);return 1;end$$;
\ir ../docs/proposals/match-context-ingest-scheduling.sql
do $$begin
 update scanner.context_ingest_config set enabled=false,cache_enabled=false;
 if scanner.context_ingest_wake('https://abcdefghijklmnopqrst.supabase.co/functions/v1/scanner-match-context') is not null then raise exception 'disabled wake';end if;
 begin perform scanner.context_ingest_wake('https://example.com/');raise exception 'arbitrary endpoint accepted';
 exception when invalid_parameter_value then null;end;
 update scanner.context_ingest_config set cache_enabled=true;
 if scanner.context_ingest_wake('https://abcdefghijklmnopqrst.supabase.co/functions/v1/scanner-match-context')<>1 then raise exception 'wake not issued';end if;
 if (select count(*) from net.synthetic_requests)<>1 then raise exception 'unexpected wake count';end if;
 if has_function_privilege('anon','scanner.context_ingest_wake(text)','EXECUTE') then raise exception 'unexpected wake ACL';end if;
end$$;
\ir ../docs/proposals/match-context-ingest-rollback.sql
do $$begin
 if to_regclass('scanner.context_ingest_calls') is not null or to_regprocedure('public.sc_context_ingest_claim(text)') is not null then raise exception 'rollback incomplete';end if;
 if (select count(*) from public.sc_games)<>4 or (select count(*) from scanner.match_stat_jobs)<>1 then raise exception 'existing inputs modified';end if;
end$$;
