create or replace function scanner.r2_history_dispatch(p_mode text default 'maintenance') returns bigint
language plpgsql set search_path='pg_catalog' as $dispatch$
begin
 if p_mode not in ('maintenance','probe') then raise exception 'invalid mode';end if;
 return net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/betags-r2-history',headers:=jsonb_build_object('Content-Type','application/json','x-worker',(select decrypted_secret from vault.decrypted_secrets where name='betags_r2_worker_v1')),body:=jsonb_build_object('mode',p_mode),timeout_milliseconds:=110000);
end $dispatch$;
revoke all on function scanner.r2_history_dispatch(text) from public,anon,authenticated;
select cron.schedule('betags-r2-verified-cache-maintenance','41 * * * *','select scanner.r2_history_dispatch(''maintenance'')');
select cron.schedule('betags-r2-daily-recovery-test','37 6 * * *','select scanner.r2_history_dispatch(''probe'')');
-- Technical job logs only. Do not delete football history, bets, bot signals, or user information.
select cron.schedule('betags-cron-log-retention','53 6 * * *','delete from cron.job_run_details where (status=''succeeded'' and start_time<now()-interval ''14 days'') or (status=''failed'' and start_time<now()-interval ''90 days'')');