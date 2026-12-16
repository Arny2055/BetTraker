create or replace function betags_autopilot.observe() returns void language plpgsql security invoker set search_path='' as $$
begin
if not pg_try_advisory_xact_lock(260032,901) then return; end if;
with expected(name,max_minutes) as (values
('betags-v23-telegram-minute',5),('betags-v23-telegram-settlement',5),('betags-radar-bot-cache',5),('betags-v1-director',65),('betags-v23-live-score-minute',5),('betags-v22-smart-odds',15),('betags-v23-expansion-activation',15),('betags-v23-expansion-repair',15),('betags-v23-independent-season-import',15),('betags-v23-results-five-minute',15),
('betags_v17d2_piloto',5),('betags_v22e1_observacion',65),('betags_v22e2_semanal',10140),('betags-calendar-live-guarded',15),('betags-radar-preview-cache',15),('betags-v23-auto-freeze',5),('betags-v24-close-rejected-refresh',15),('betags-v47-recover-historical-odds',15),('betags-v49-feature-history',65),('betags-v49-fixture-statistics',35),('betags-v58-shadow-candidates',35),('betags-v60-arbitrage-minute',5),('betags-v61-odds-drop-minute',5),('betags-v62-close-rejected-calendar',15),('betags-v63-live-goals-readonly',5),('betags-v65-live-odds',5),('betags-autopilot-observe',5)),
checks as (
select coalesce(v.name,j.jobname) jobname,s.last_success,case when j.jobid is null then 'MISSING' when not j.active then 'DISABLED' when v.name is null then 'UNCLASSIFIED' when s.last_success is null or s.last_success < now()-make_interval(mins=>v.max_minutes) then 'STALE' else 'OK' end state
from expected v full join cron.job j on j.jobname=v.name
left join lateral (select max(r.end_time) last_success from cron.job_run_details r where r.jobid=j.jobid and r.status='succeeded' and r.end_time>=now()-interval '8 days') s on true
where v.name is not null or j.jobname like 'betags%'
), changes as (insert into betags_autopilot.events(job_name,state) select c.jobname,c.state from checks c left join betags_autopilot.health h on h.job_name=c.jobname where h.state is distinct from c.state returning id)
insert into betags_autopilot.health(job_name,checked_at,last_success,state) select jobname,now(),last_success,state from checks on conflict(job_name) do update set checked_at=excluded.checked_at,last_success=excluded.last_success,state=excluded.state;
end; $$;
select betags_autopilot.observe();