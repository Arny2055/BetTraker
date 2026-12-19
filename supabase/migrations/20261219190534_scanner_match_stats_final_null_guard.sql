create or replace function public.sc_match_stats_finish(p_token text,p_claim uuid,p_items jsonb,p_error text,p_remaining integer) returns integer
language plpgsql security definer set search_path='' as $$
declare c scanner.match_stat_calls%rowtype; saved integer:=0; job scanner.match_stat_jobs%rowtype; item jsonb; has_data boolean; is_final boolean; current_status text; current_kick timestamptz; t timestamptz:=clock_timestamp();
begin
 if p_token is null or p_token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(712193);
 select * into c from scanner.match_stat_calls where id=p_claim and finished_at is null for update;
 if not found then return 0; end if;
 if jsonb_typeof(p_items) is distinct from 'array' then p_items:='[]'::jsonb; end if;
 for job in select * from scanner.match_stat_jobs where lease=p_claim and kind=c.kind for update loop
 select x into item from jsonb_array_elements(p_items) x where x->>'fid'=job.fid::text limit 1;
 select g.status,g.kick into current_status,current_kick from public.sc_games g where g.id=job.fid;
 has_data:=p_error is null and coalesce(jsonb_typeof(item->'payload')='object' and item->'payload'<>'{}'::jsonb,false);
 -- Full payload must be confirmed terminal by the provider. The half endpoint
 -- has no status; only a request that began after the scoreboard's final can freeze.
 is_final:=has_data and coalesce(item->>'status' in ('FT','AET','PEN'),false) and current_status in ('FT','AET','PEN') and (current_kick<t-interval '150 minutes' or coalesce(job.provider_status in ('FT','AET','PEN') and job.fetched_at<=t-interval '50 seconds',false));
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
