-- TRANSACTIONAL ROLLBACK for docs/proposals/match-stats-stage2.sql (Issue #34 Etapa 2 proposal).
-- Fully restores pre-Stage-2 scanner.match_stat_due(), 5-arg public.sc_match_stats_finish(),
-- table schema/constraints, and exact ACLs (service_role execute only; revoked from public/anon/authenticated).
begin;

drop function if exists public.sc_match_stats_finish(text, uuid, jsonb, text, integer, integer[], integer[]);

update scanner.match_stat_jobs
set state = case when payload is not null then 'ready' else 'unavailable' end,
    next_at = case
      when final then 'infinity'::timestamptz
      when payload is not null then now()
      else now() + interval '10 minutes'
    end
where state in ('terminal_no_coverage', 'terminal_missing', 'terminal_unclassified')
   or (fetch_frozen and not final);

alter table scanner.match_stat_jobs
  drop constraint if exists match_stat_jobs_state_check;
alter table scanner.match_stat_jobs
  add constraint match_stat_jobs_state_check
  check (state in ('waiting', 'ready', 'unavailable', 'retry'));

alter table scanner.match_stat_jobs
  drop column if exists no_coverage_attempts,
  drop column if exists missing_attempts,
  drop column if exists unclassified_attempts,
  drop column if exists no_data_total_attempts,
  drop column if exists fetch_frozen,
  drop column if exists terminal_status_at_freeze,
  drop column if exists reactivation_count,
  drop column if exists last_error_category;

alter table scanner.match_stat_calls
  drop column if exists missing_count,
  drop column if exists no_coverage_count,
  drop column if exists unclassified_count,
  drop column if exists error_category;

create or replace function scanner.match_stat_due()
returns table(fid integer, kind text, due_at timestamptz, status text, elapsed integer, h integer, a integer)
language sql stable security definer set search_path='' as $$
  select j.fid, j.kind, j.next_at, g.status, g.elapsed, g.h, g.a
  from scanner.match_stat_jobs j join public.sc_games g on g.id = j.fid
  where not j.final and j.next_at <= now() and coalesce(j.lease_until, '-infinity') <= now()
    and g.kick between now() - interval '180 days' and now() + interval '10 min'
    and ((g.status in ('1H','HT','2H','ET','BT','P','LIVE') and j.requested_at >= now() - interval '50 seconds')
    or (g.status in ('FT','AET','PEN') and (j.requested_at >= now() - interval '50 seconds'
    or (j.attempt_at is not null and g.kick >= now() - interval '4 hours' and j.failures < 3))))
  order by j.next_at, j.requested_at desc, j.fid, j.kind
$$;
revoke all on function scanner.match_stat_due() from public, anon, authenticated;

create or replace function public.sc_match_stats_finish(p_token text, p_claim uuid, p_items jsonb, p_error text, p_remaining integer)
returns integer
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
revoke all on function public.sc_match_stats_finish(text, uuid, jsonb, text, integer) from public, anon, authenticated;
grant execute on function public.sc_match_stats_finish(text, uuid, jsonb, text, integer) to service_role;

notify pgrst, 'reload schema';

commit;
