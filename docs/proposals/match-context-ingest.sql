-- Issue #143 / isolated proposal. No activation, cron, provider request, or bot changes.
begin;
set local lock_timeout='3s';
set local statement_timeout='30s';
create table scanner.context_ingest_config(
 singleton boolean primary key default true check(singleton),
 enabled boolean not null default false,
 cache_enabled boolean not null default false,
 daily_cap integer not null default 0 check(daily_cap between 0 and 500),
 reserve integer not null default 1000 check(reserve>=500),
 check(not enabled or daily_cap>0)
);
insert into scanner.context_ingest_config(singleton) values(true);
-- Only audited competitions and seasons. No assumed provider coverage.
create table scanner.context_ingest_scope(
 lid integer not null check(lid>0), season integer not null check(season>2000),
 injuries boolean not null default false, lineups boolean not null default false,
 statistics boolean not null default false,
 coverage_claim uuid unique, coverage_requested_at timestamptz,
 coverage_observed_at timestamptz, coverage_outcome text check(coverage_outcome in('ok','unavailable','provider_error','rate_limited','invalid','expired')),
 coverage_remaining integer check(coverage_remaining>=0),
 primary key(lid,season)
);
create table scanner.context_ingest_calls(
 id uuid primary key default gen_random_uuid(), fid integer not null,
 lid integer not null, season integer not null, h integer not null, a integer not null,
 kick timestamptz not null, stage text not null check(stage in('early','late','final')),
 kind text not null check(kind in('injuries','fixture')),
 requested_at timestamptz not null default clock_timestamp(),
 observed_at timestamptz, outcome text check(outcome in('ok','unavailable','provider_error','rate_limited','invalid','expired')),
 remaining integer check(remaining>=0), payload jsonb,
 check((stage='early' and kind='injuries') or (stage in('late','final') and kind='fixture')),
 check((observed_at is null and outcome is null and payload is null) or
       (observed_at is not null and outcome is not null and ((outcome='ok')=(payload is not null)))),
 unique(fid,kick,stage,kind)
);
create index context_calls_requested on scanner.context_ingest_calls(requested_at desc);
create table scanner.context_cached_results(
 fid integer not null, lid integer not null, season integer not null,
 h integer not null,a integer not null,kick timestamptz not null,
 hg integer not null,ag integer not null, source_fetched_at timestamptz not null,
 observed_at timestamptz not null default clock_timestamp(), payload jsonb not null,
 primary key(fid,kick,source_fetched_at),
 check(source_fetched_at>=kick+interval '90 minutes' and source_fetched_at<=observed_at)
);
alter table scanner.context_ingest_config enable row level security;
alter table scanner.context_ingest_scope enable row level security;
alter table scanner.context_ingest_calls enable row level security;
alter table scanner.context_cached_results enable row level security;
revoke all on scanner.context_ingest_config,scanner.context_ingest_scope,scanner.context_ingest_calls,scanner.context_cached_results from public,anon,authenticated,service_role;

-- Auth pattern matches the existing server-only scanner RPC; do not expose tables/schema.
create function scanner.context_ingest_auth(p_token text) returns void
language plpgsql security definer set search_path='' as $$
begin
 if p_token is null or p_token is distinct from
   (select decrypted_secret from vault.decrypted_secrets where name='scanner_token')
 then raise exception 'Denied' using errcode='42501'; end if;
end $$;
revoke all on function scanner.context_ingest_auth(text) from public,anon,authenticated,service_role;

create function public.sc_context_ingest_claim(p_token text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare cfg scanner.context_ingest_config%rowtype; at_time timestamptz; chosen record; claim_id uuid; cached integer:=0;
begin
 perform scanner.context_ingest_auth(p_token);
 -- Serialize claims, including with existing match-stat reservations.
 perform pg_advisory_xact_lock(712193);
 at_time:=clock_timestamp();
 select * into cfg from scanner.context_ingest_config where singleton;
 if not found then return null; end if;
 if cfg.cache_enabled then
  insert into scanner.context_cached_results(fid,lid,season,h,a,kick,hg,ag,source_fetched_at,observed_at,payload)
  select g.id,g.lid,g.season,g.h,g.a,g.kick,g.hg,g.ag,j.fetched_at,at_time,j.payload
  from scanner.match_stat_jobs j join public.sc_games g on g.id=j.fid
  where j.kind='full' and j.final and j.provider_status='FT' and g.status='FT'
    and g.hg>=0 and g.ag>=0 and j.fetched_at between g.kick+interval '90 min' and at_time
    and jsonb_typeof(j.payload->'teams')='array'
    and not exists(select 1 from scanner.context_cached_results c where c.fid=g.id and c.kick=g.kick and c.source_fetched_at=j.fetched_at)
  order by j.fetched_at,g.id limit 100 on conflict do nothing;
  get diagnostics cached=row_count;
 end if;
 if not cfg.enabled or not scanner.match_stat_budget() then return jsonb_build_object('cached',cached); end if;
 -- Count reservations (not only completed requests), rolling 24h. Fail closed on stale quota telemetry.
 if (select count(*) from scanner.context_ingest_calls where requested_at>at_time-interval '24h')+
   (select count(*) from scanner.context_ingest_scope where coverage_requested_at>at_time-interval '24h')>=cfg.daily_cap or
   not exists(select 1 from scanner.api_football_usage u where u.singleton and u.checked_at between at_time-interval '10 minutes' and at_time
    and u.daily_limit-u.used > cfg.reserve+cfg.daily_cap) or
   exists(select 1 from scanner.context_ingest_calls where
     (requested_at>at_time-interval '2 minutes' and outcome is null) or
     (observed_at>at_time-interval '60 minutes' and (outcome='rate_limited' or remaining is null or remaining<cfg.reserve)))
 or exists(select 1 from scanner.context_ingest_scope where
     (coverage_requested_at>at_time-interval '2 minutes' and coverage_observed_at is null) or
     (coverage_observed_at>at_time-interval '60 minutes' and (coverage_outcome='rate_limited' or coverage_remaining is null or coverage_remaining<cfg.reserve)))
 then return jsonb_build_object('cached',cached); end if;
 -- Probe each privately approved candidate season once using the same shared reservation budget.
 select lid,season into chosen from scanner.context_ingest_scope where coverage_requested_at is null order by lid,season limit 1;
 if found then
  claim_id:=gen_random_uuid();
  update scanner.context_ingest_scope set coverage_requested_at=at_time,coverage_claim=claim_id
   where lid=chosen.lid and season=chosen.season;
  return jsonb_build_object('cached',cached,'claim',claim_id,'item',jsonb_build_object('lid',chosen.lid,'season',chosen.season,'kind','coverage','stage','coverage'),'reserve',cfg.reserve);
 end if;
 select q.* into chosen
 from (
  select g.id fid,g.lid,g.season,g.h,g.a,g.kick,s.stage,s.kind
  from public.sc_games g join scanner.context_ingest_scope l on (l.lid,l.season)=(g.lid,g.season) and l.coverage_outcome='ok'
  cross join lateral (
   select 'early'::text stage,'injuries'::text kind where l.injuries and g.status='NS'
      and g.kick between at_time+interval '2h 45min' and at_time+interval '4h'
   union all select 'late','fixture' where l.lineups and g.status='NS'
      and g.kick between at_time+interval '10min' and at_time+interval '40min'
   union all select 'final','fixture' where (l.statistics or l.lineups) and g.status='FT'
      and g.kick between at_time-interval '72h' and at_time-interval '110min'
  ) s
  where not exists(select 1 from scanner.context_ingest_calls c
    where (c.fid,c.kick,c.stage,c.kind)=(g.id,g.kick,s.stage,s.kind))
 ) q order by case q.stage when 'early' then 0 when 'late' then 0 else 1 end,
    q.kick asc,q.fid limit 1;
 if not found then return jsonb_build_object('cached',cached); end if;
 insert into scanner.context_ingest_calls(fid,lid,season,h,a,kick,stage,kind)
 values(chosen.fid,chosen.lid,chosen.season,chosen.h,chosen.a,chosen.kick,chosen.stage,chosen.kind)
 returning id into claim_id;
 return jsonb_build_object('cached',cached,'claim',claim_id,'item',to_jsonb(chosen),'reserve',cfg.reserve);
end $$;
revoke all on function public.sc_context_ingest_claim(text) from public,anon,authenticated;
grant execute on function public.sc_context_ingest_claim(text) to service_role;

create function public.sc_context_ingest_finish(p_token text,p_claim uuid,p_outcome text,p_remaining integer,p_payload jsonb)
returns boolean language plpgsql security definer set search_path='' as $$
declare c scanner.context_ingest_calls%rowtype; sc scanner.context_ingest_scope%rowtype; at_time timestamptz; state text; status_now text; kick_now timestamptz;
begin
 perform scanner.context_ingest_auth(p_token);
 select * into c from scanner.context_ingest_calls where id=p_claim for update;
 if not found then
  select * into sc from scanner.context_ingest_scope where coverage_claim=p_claim for update;
  if not found or sc.coverage_observed_at is not null then return false;end if;
  at_time:=clock_timestamp();
  state:=case when p_outcome in('ok','unavailable','provider_error','rate_limited','invalid') then p_outcome else 'invalid' end;
  if at_time>sc.coverage_requested_at+interval '2 min' then state:='expired';end if;
  if state='ok' and (p_payload is null or p_payload->>'kind' is distinct from 'coverage' or
   p_payload->>'lid' is distinct from sc.lid::text or p_payload->>'season' is distinct from sc.season::text or
   jsonb_typeof(p_payload->'injuries') is distinct from 'boolean' or
   jsonb_typeof(p_payload->'lineups') is distinct from 'boolean' or
   jsonb_typeof(p_payload->'statistics') is distinct from 'boolean') then state:='invalid';end if;
  update scanner.context_ingest_scope set coverage_observed_at=at_time,coverage_outcome=state,
    coverage_remaining=case when p_remaining>=0 then p_remaining else null end,
    injuries=case when state='ok' then (p_payload->>'injuries')::boolean else false end,
    lineups=case when state='ok' then (p_payload->>'lineups')::boolean else false end,
    statistics=case when state='ok' then (p_payload->>'statistics')::boolean else false end
    where lid=sc.lid and season=sc.season;
  return state='ok';
 end if;
 if c.observed_at is not null then return false;end if;
 at_time:=clock_timestamp();
 select g.status,g.kick into status_now,kick_now from public.sc_games g
 where g.id=c.fid and g.h=c.h and g.a=c.a and g.lid=c.lid and g.season=c.season;
 state:=case when p_outcome in('ok','unavailable','provider_error','rate_limited','invalid') then p_outcome else 'invalid' end;
 if kick_now is distinct from c.kick or at_time>c.requested_at+interval '2 min' or
    (c.stage<>'final' and (at_time>=c.kick or status_now is distinct from 'NS')) or
    (c.stage='final' and status_now is distinct from 'FT')
 then state:='expired'; end if;
 if state='ok' and (p_payload is null or jsonb_typeof(p_payload)<>'object' or
   octet_length(p_payload::text)>65536 or p_payload->>'fixtureId' is distinct from c.fid::text or
   p_payload->>'kind' is distinct from c.kind or p_payload->>'stage' is distinct from c.stage)
 then state:='invalid'; end if;
 update scanner.context_ingest_calls set observed_at=at_time,outcome=state,
  remaining=case when p_remaining>=0 then p_remaining else null end,
  payload=case when state='ok' then p_payload else null end where id=c.id;
 return state='ok';
end $$;
revoke all on function public.sc_context_ingest_finish(text,uuid,text,integer,jsonb) from public,anon,authenticated;
grant execute on function public.sc_context_ingest_finish(text,uuid,text,integer,jsonb) to service_role;
commit;
