alter table scanner.match_stat_viewers add column request_keys text[] not null default '{}';
create table scanner.match_stat_priority_gate (
 singleton boolean primary key default true check(singleton),
 last_wake timestamptz not null default '-infinity'
);
alter table scanner.match_stat_priority_gate enable row level security;
revoke all on scanner.match_stat_priority_gate from public,anon,authenticated;
insert into scanner.match_stat_priority_gate(singleton) values(true);

-- Coalesce simultaneous wakeups globally; there is never a direct provider
-- call in a viewer RPC. The worker's existing batch, provider and quota
-- protections are unchanged.
create function scanner.match_stat_priority_wake() returns bigint
language plpgsql security definer set search_path='' as $$
declare dispatched bigint; t timestamptz:=clock_timestamp();
begin
 if not pg_try_advisory_xact_lock(712194) then return null; end if;
 if exists(select 1 from scanner.match_stat_priority_gate where last_wake>t-interval '2 seconds') then return null; end if;
 -- A just-started worker can collect further matches in its next batch.
 if exists(select 1 from scanner.match_stat_jobs where lease_until>t and attempt_at>t-interval '5 seconds') then return null; end if;
 dispatched:=scanner.match_stat_wake();
 if dispatched is not null then update scanner.match_stat_priority_gate set last_wake=t where singleton; end if;
 return dispatched;
end $$;
revoke all on function scanner.match_stat_priority_wake() from public,anon,authenticated;
CREATE OR REPLACE FUNCTION public.sc_match_stats(p_requests jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare who uuid; t timestamptz:=clock_timestamp(); admitted boolean:=false; result jsonb; wanted text[];
begin
 who:=scanner.verified_account();
 if who is null then raise exception 'Entra a tu cuenta para consultar estadísticas' using errcode='42501'; end if;
 if jsonb_typeof(p_requests) is distinct from 'array' or jsonb_array_length(p_requests)>8 then raise exception 'Invalid requests'; end if;
 if exists(select 1 from jsonb_array_elements(p_requests) x where jsonb_typeof(x) is distinct from 'object' or coalesce(x->>'fid','') !~ '^[1-9][0-9]{0,9}$' or (case when coalesce(x->>'fid','') ~ '^[1-9][0-9]{0,9}$' then (x->>'fid')::bigint else 0 end)>2147483647 or coalesce(x->>'kind','') not in ('full','half')) then raise exception 'Invalid request'; end if;
 select coalesce(array_agg(k order by k),array[]::text[]) into wanted
 from (select distinct (x->>'fid')||':'||(x->>'kind') as k from jsonb_array_elements(p_requests) x) keys;
 insert into scanner.match_stat_viewers(uid,seen_at,request_keys) values(who,t,wanted)
 on conflict(uid) do update set seen_at=excluded.seen_at,request_keys=excluded.request_keys
 where scanner.match_stat_viewers.seen_at<=t-interval '8 seconds'
 or (scanner.match_stat_viewers.seen_at<=t-interval '2 seconds' and scanner.match_stat_viewers.request_keys is distinct from excluded.request_keys)
 returning true into admitted;
 if coalesce(admitted,false) then
 insert into scanner.match_stat_jobs(fid,kind,requested_at)
 select distinct g.id,x->>'kind',t from jsonb_array_elements(p_requests) x
 join public.sc_games g on g.id=(x->>'fid')::integer
 where g.kick between t-interval '180 days' and t+interval '10 min'
 and g.status in ('1H','HT','2H','ET','BT','P','LIVE','FT','AET','PEN')
 on conflict(fid,kind) do update set requested_at=excluded.requested_at
 where not scanner.match_stat_jobs.final and scanner.match_stat_jobs.requested_at<excluded.requested_at-interval '5 seconds';
 end if;
 select coalesce(jsonb_agg(jsonb_build_object('fid',g.id,'kind',x->>'kind','state',coalesce(j.state,'waiting'),'fetched_at',j.fetched_at,'elapsed',j.elapsed,'provider_status',j.provider_status,'final',coalesce(j.final,false),'payload',j.payload,'next_at',j.next_at)), '[]'::jsonb)
 into result from (select distinct value as x from jsonb_array_elements(p_requests)) r
 join public.sc_games g on g.id=(x->>'fid')::integer
 left join scanner.match_stat_jobs j on j.fid=g.id and j.kind=x->>'kind'
 where g.kick between t-interval '180 days' and t+interval '10 min';
 -- A cold, eligible request wakes the existing shared worker immediately.
 -- This is a notification, not an API call; the worker still claims its
 -- batch under the existing budget lock and leases. The regular cron is fallback.
 if exists (
  select 1 from scanner.match_stat_due() d
  join scanner.match_stat_jobs j on j.fid=d.fid and j.kind=d.kind
  where j.payload is null and d.fid::text||':'||d.kind=any(wanted)
 ) then
  begin perform scanner.match_stat_priority_wake(); exception when others then null; end;
 end if;
 return result;
end $function$
;
