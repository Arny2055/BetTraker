-- Only after disabling/unscheduling the isolated collector and exporting its private archive.
-- This removes context research data; never execute it automatically.
begin;
drop function if exists scanner.context_ingest_wake(text);
drop function if exists public.sc_context_ingest_finish(text,uuid,text,integer,jsonb);
drop function if exists public.sc_context_ingest_claim(text);
drop function if exists scanner.context_ingest_auth(text);
drop table if exists scanner.context_cached_results;
drop table if exists scanner.context_ingest_calls;
drop table if exists scanner.context_ingest_scope;
drop table if exists scanner.context_ingest_config;
commit;
