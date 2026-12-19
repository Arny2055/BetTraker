-- Live match statistics: private cache and durable, shared demand queue.
create table scanner.match_stat_jobs (
 fid integer not null references public.sc_games(id) on delete cascade,
 kind text not null check(kind in ('full','half')),
 requested_at timestamptz not null default now(),
 next_at timestamptz not null default now(),
 attempt_at timestamptz,
 lease_until timestamptz,
 lease uuid,
 fetched_at timestamptz,
 provider_status text,
 elapsed integer,
 payload jsonb,
 final boolean not null default false,
 failures integer not null default 0,
 state text not null default 'waiting' check(state in ('waiting','ready','unavailable','retry')),
 primary key(fid,kind)
);
create index match_stat_jobs_due on scanner.match_stat_jobs(next_at,requested_at) where not final;
create table scanner.match_stat_calls (
 id uuid primary key,
 ts timestamptz not null default now(),
 kind text not null,
 ids integer[] not null,
 finished_at timestamptz,
 remaining integer,
 outcome text
);
create index match_stat_calls_ts on scanner.match_stat_calls(ts);
create table scanner.match_stat_viewers (
 uid uuid primary key references auth.users(id) on delete cascade,
 seen_at timestamptz not null default now()
);
alter table scanner.match_stat_jobs enable row level security;
alter table scanner.match_stat_calls enable row level security;
alter table scanner.match_stat_viewers enable row level security;
revoke all on scanner.match_stat_jobs,scanner.match_stat_calls,scanner.match_stat_viewers from public,anon,authenticated;
-- Only an authenticated, confirmed account can request a refresh;
-- requests are bounded, validated and share the same fixture+kind key.
create function public.sc_match_stats(p_requests jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare who uuid; t timestamptz:=clock_timestamp(); admitted boolean:=false; result jsonb;
begin
 who:=scanner.verified_account();
 if who is null then raise exception 'Entra a tu cuenta para consultar estadísticas' using errcode='42501'; end if;
 if jsonb_typeof(p_requests) is distinct from 'array' or jsonb_array_length(p_requests)>8 then raise exception 'Invalid requests'; end if;
 if exists(select 1 from jsonb_array_elements(p_requests) x where jsonb_typeof(x) is distinct from 'object' or coalesce(x->>'fid','') !~ '^[1-9][0-9]{0,9}$' or (case when coalesce(x->>'fid','') ~ '^[1-9][0-9]{0,9}$' then (x->>'fid')::bigint else 0 end)>2147483647 or coalesce(x->>'kind','') not in ('full','half')) then raise exception 'Invalid request'; end if;
 insert into scanner.match_stat_viewers(uid,seen_at) values(who,t)
 on conflict(uid) do update set seen_at=excluded.seen_at where scanner.match_stat_viewers.seen_at<=t-interval '8 seconds'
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
 into result from (select distinct x from jsonb_array_elements(p_requests) x) r
 cross join lateral (select r.x) xval(x)
 join public.sc_games g on g.id=(x->>'fid')::integer
 left join scanner.match_stat_jobs j on j.fid=g.id and j.kind=x->>'kind'
 where g.kick between t-interval '180 days' and t+interval '10 min';
 return result;
end $$;
revoke all on function public.sc_match_stats(jsonb) from public,anon;
grant execute on function public.sc_match_stats(jsonb) to authenticated;
-- Only live views or a recently tracked match that has now finished are eligible.
create function scanner.match_stat_due() returns table(fid integer,kind text,due_at timestamptz,status text,elapsed integer,h integer,a integer)
language sql stable security definer set search_path='' as $$
 select j.fid,j.kind,j.next_at,g.status,g.elapsed,g.h,g.a
 from scanner.match_stat_jobs j join public.sc_games g on g.id=j.fid
 where not j.final and j.next_at<=now() and coalesce(j.lease_until,'-infinity')<=now()
 and g.kick between now()-interval '180 days' and now()+interval '10 min'
 and ((g.status in ('1H','HT','2H','ET','BT','P','LIVE') and j.requested_at>=now()-interval '50 seconds')
 or (g.status in ('FT','AET','PEN') and (j.requested_at>=now()-interval '50 seconds'
 or (j.attempt_at is not null and g.kick>=now()-interval '4 hours' and j.failures<3))))
 order by j.next_at,j.requested_at desc,j.fid,j.kind
$$;
revoke all on function scanner.match_stat_due() from public,anon,authenticated;
-- A rolling 24h budget counts every reserved attempt (including timeouts).
-- Protect the existing scanner budget and leave a buffer below the provider cap.
create function scanner.match_stat_budget() returns boolean
language sql stable security definer set search_path='' as $$
 select (select count(*) from scanner.match_stat_calls where ts>now()-interval '24 hours')<1200
 and (select count(*) from scanner.log where ts>now()-interval '24 hours')<5200
 and (select count(*) from scanner.match_stat_calls where ts>now()-interval '1 minute')<15
 and not exists(select 1 from scanner.match_stat_calls where finished_at>now()-interval '60 minutes' and (remaining<800 or outcome='rate_limited'))
$$;
revoke all on function scanner.match_stat_budget() from public,anon,authenticated;
-- Worker RPCs are service-role only; require the existing server token too.
create function public.sc_match_stats_claim(p_token text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare mode text; claim uuid; selected integer[]; items jsonb;
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(712193);
 if not scanner.match_stat_budget() then return null; end if;
 select d.kind into mode from scanner.match_stat_due() d limit 1;
 if mode is null then return null; end if;
 with chosen as (select d.* from scanner.match_stat_due() d where d.kind=mode limit (case when mode='full' then 20 else 1 end))
 select array_agg(fid),jsonb_agg(jsonb_build_object('fid',fid,'h',h,'a',a,'status',status,'elapsed',elapsed)) into selected,items from chosen;
 if selected is null then return null; end if;
 claim:=gen_random_uuid();
 insert into scanner.match_stat_calls(id,kind,ids) values(claim,mode,selected);
 update scanner.match_stat_jobs j set lease=claim,lease_until=now()+interval '90 seconds',attempt_at=now()
 where j.kind=mode and j.fid=any(selected);
 return jsonb_build_object('claim',claim,'kind',mode,'items',items);
end $$;
revoke all on function public.sc_match_stats_claim(text) from public,anon,authenticated;
grant execute on function public.sc_match_stats_claim(text) to service_role;
create function public.sc_match_stats_finish(p_token text,p_claim uuid,p_items jsonb,p_error text,p_remaining integer) returns integer
language plpgsql security definer set search_path='' as $$
declare c scanner.match_stat_calls%rowtype; saved integer:=0; job scanner.match_stat_jobs%rowtype; item jsonb; has_data boolean; is_final boolean; current_status text; t timestamptz:=clock_timestamp();
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(712193);
 select * into c from scanner.match_stat_calls where id=p_claim and finished_at is null for update;
 if not found then return 0; end if;
 if jsonb_typeof(p_items) is distinct from 'array' then p_items:='[]'::jsonb; end if;
 for job in select * from scanner.match_stat_jobs where lease=p_claim and kind=c.kind for update loop
 select x into item from jsonb_array_elements(p_items) x where x->>'fid'=job.fid::text limit 1;
 select g.status into current_status from public.sc_games g where g.id=job.fid;
 has_data:=p_error is null and coalesce(jsonb_typeof(item->'payload')='object' and item->'payload'<>'{}'::jsonb,false);
 -- Full payload must be confirmed terminal by the provider. The half endpoint
 -- has no status; only a request that began after the scoreboard's final can freeze.
 is_final:=has_data and coalesce(item->>'status' in ('FT','AET','PEN'),false) and current_status in ('FT','AET','PEN');
 update scanner.match_stat_jobs set
 lease=null,lease_until=null,
 payload=case when has_data then item->'payload' else payload end,
 fetched_at=case when has_data then t else fetched_at end,
 provider_status=case when has_data then item->>'status' else provider_status end,
 elapsed=case when has_data and (item->>'elapsed') ~ '^[0-9]{1,3}$' then (item->>'elapsed')::integer when has_data then null else elapsed end,
 final=is_final,
 state=case when has_data then 'ready' when p_error is not null then 'retry' when payload is not null then 'retry' else 'unavailable' end,
 failures=case when has_data then 0 else failures+1 end,
 next_at=case when is_final then 'infinity'::timestamptz
 when p_error is not null then t+interval '3 minutes'
 when not has_data then t+case when current_status in ('FT','AET','PEN') then interval '10 minutes' else interval '3 minutes' end
 else greatest(attempt_at+interval '60 seconds',t) end
 where fid=job.fid and kind=job.kind;
 if has_data then saved:=saved+1; end if;
 end loop;
 update scanner.match_stat_calls set finished_at=t,remaining=case when p_remaining between 0 and 1000000 then p_remaining end,outcome=coalesce(p_error,case when saved>0 then 'ok' else 'no_data' end) where id=p_claim;
 return saved;
end $$;
revoke all on function public.sc_match_stats_finish(text,uuid,jsonb,text,integer) from public,anon,authenticated;
grant execute on function public.sc_match_stats_finish(text,uuid,jsonb,text,integer) to service_role;
-- The scheduler only wakes the worker when legitimate demand exists.
create function scanner.match_stat_wake() returns bigint
language plpgsql security definer set search_path='' as $$
begin
 if not scanner.match_stat_budget() or not exists(select 1 from scanner.match_stat_due()) then return null; end if;
 return net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-match-stats',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:='{}',timeout_milliseconds:=75000);
end $$;
revoke all on function scanner.match_stat_wake() from public,anon,authenticated;
