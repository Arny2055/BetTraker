-- Separate activation artifact; not executed by CI or by the schema proposal.
-- No project URL or credentials in git. Install after schema/worker and separate approval.
begin;
create function scanner.context_ingest_wake(p_endpoint text) returns bigint
language plpgsql security definer set search_path='' as $$
declare cfg scanner.context_ingest_config%rowtype;
begin
 -- Only exact Supabase-hosted dedicated worker endpoint; no arbitrary URL injection.
 if p_endpoint is null or p_endpoint !~ '^https://[a-z0-9]{20}\.supabase\.co/functions/v1/scanner-match-context$'
 then raise exception 'Invalid context endpoint' using errcode='22023';end if;
 select * into cfg from scanner.context_ingest_config where singleton;
 if not found or not (cfg.cache_enabled or cfg.enabled) then return null;end if;
 if not exists(select 1 from vault.decrypted_secrets where name='scanner_token') then return null;end if;
 return net.http_post(url:=p_endpoint,headers:=jsonb_build_object('Content-Type','application/json',
  'x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),
  body:='{}'::jsonb,timeout_milliseconds:=45000);
end $$;
revoke all on function scanner.context_ingest_wake(text) from public,anon,authenticated,service_role;
commit;
-- After verified deployment, schedule scanner.context_ingest_wake(<private verified endpoint>)
-- at a bounded interval. Do not embed secrets in the cron expression; use existing Vault token.
-- Disable config before unscheduling, wait for in-flight request, preserve the private archive.
