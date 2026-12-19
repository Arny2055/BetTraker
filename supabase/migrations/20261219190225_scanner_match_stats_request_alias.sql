create or replace function public.sc_match_stats(p_requests jsonb) returns jsonb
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
 into result from (select distinct value as x from jsonb_array_elements(p_requests)) r
 join public.sc_games g on g.id=(x->>'fid')::integer
 left join scanner.match_stat_jobs j on j.fid=g.id and j.kind=x->>'kind'
 where g.kick between t-interval '180 days' and t+interval '10 min';
 return result;
end $$;
