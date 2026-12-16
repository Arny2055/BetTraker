create schema betags_autopilot;
revoke all on schema betags_autopilot from public, anon, authenticated;
create table betags_autopilot.health (job_name text primary key, checked_at timestamptz not null, last_success timestamptz, state text not null);
create table betags_autopilot.events (id bigint generated always as identity primary key, job_name text not null, observed_at timestamptz not null default now(), state text not null);
alter table betags_autopilot.health enable row level security;
alter table betags_autopilot.events enable row level security;
create function betags_autopilot.observe() returns void language plpgsql security invoker set search_path='' as $$
begin
if not pg_try_advisory_xact_lock(260032,901) then return; end if;
with checks as (
select j.jobname, s.last_success, case when not j.active then 'DISABLED' when s.last_success is null or s.last_success < now()-make_interval(mins=>v.max_minutes) then 'STALE' else 'OK' end as state
from (values ('betags-v23-telegram-minute',5),('betags-v23-telegram-settlement',5),('betags-radar-bot-cache',5),('betags-v1-director',65),('betags-v23-live-score-minute',5),('betags-v22-smart-odds',15),('betags-v23-expansion-activation',15),('betags-v23-expansion-repair',15),('betags-v23-independent-season-import',15),('betags-v23-results-five-minute',15)) v(name,max_minutes)
left join cron.job j on j.jobname=v.name
left join lateral (select max(r.end_time) last_success from cron.job_run_details r where r.jobid=j.jobid and r.status='succeeded') s on true
where j.jobname is not null
), changes as (insert into betags_autopilot.events(job_name,state) select c.jobname,c.state from checks c left join betags_autopilot.health h on h.job_name=c.jobname where h.state is distinct from c.state returning id)
insert into betags_autopilot.health(job_name,checked_at,last_success,state) select jobname,now(),last_success,state from checks on conflict(job_name) do update set checked_at=excluded.checked_at,last_success=excluded.last_success,state=excluded.state;
end; $$;
revoke all on function betags_autopilot.observe() from public,anon,authenticated;
select betags_autopilot.observe();
select cron.schedule('betags-autopilot-observe','* * * * *','select betags_autopilot.observe()');