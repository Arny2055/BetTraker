-- Free-tier (500 MB) long-term autonomy hardening.
-- Preserves 100% of sports data, users, bots, picks, CLV, price movement sparklines, consensus training, and verified Cloudflare R2 archives.

-- 1. Adaptive local hot-cache retention for Cloudflare R2 blocks:
--    15 days normally (covers copilot_lab 7d + copilot_v2_forward 14d + copilot_v2_optimizer 14d),
--    8 days automatically if database size ever reaches 380 MB (self-regulating storage pressure valve).
create or replace function scanner.r2_hot_retention()
returns interval
language sql
stable
set search_path to 'pg_catalog'
as $function$
  select case
    when pg_database_size(current_database()) >= 380000000 then interval '8 days'
    else interval '15 days'
  end
$function$;

revoke all on function scanner.r2_hot_retention() from public, anon, authenticated;

-- 2. Update verified R2 eviction to use scanner.r2_hot_retention() (preserving byte-for-byte SHA-256 verification and cache_until leases).
create or replace function scanner.r2_evict_verified(p_hour timestamp with time zone, p_payload text)
returns integer
language plpgsql
set search_path to 'pg_catalog'
set "TimeZone" to 'UTC'
as $function$
declare r scanner.r2_registry%rowtype; j text;
begin
 perform pg_advisory_xact_lock(854933212);
 select * into strict r from scanner.r2_registry where hour_utc=p_hour for update;
 if r.packed_at is null or r.evicted_at is not null or r.last_kick>=now()-scanner.r2_hot_retention() or coalesce(r.cache_until,'-infinity'::timestamptz)>=now() then return 0;end if;
 if not exists(select 1 from scanner.r2_registry where recovered_at is not null) then return 0;end if;
 if p_payload is null or octet_length(p_payload)<>r.raw_bytes or encode(sha256(convert_to(p_payload,'UTF8')),'hex')<>r.sha256 then raise exception 'R2 eviction checksum mismatch';end if;
 select json_agg(h order by h.observed,h.fid,h.kick,h.market,h.model)::text into j from scanner.r2_blocks b
 cross join lateral json_populate_recordset(null::scanner.market_history,b.payload::json) h where b.t=p_hour;
 if j is null or encode(sha256(convert_to(j,'UTF8')),'hex')<>r.sha256 then raise exception 'Local cache mismatch, refusing eviction';end if;
 delete from scanner.r2_blocks where t=p_hour;
 update scanner.r2_registry set evicted_at=now() where hour_utc=p_hour;
 return r.row_count;
end $function$;

revoke all on function scanner.r2_evict_verified(timestamp with time zone, text) from public, anon, authenticated;

-- 3. Raise on-demand R2 restore capacity guard from 350 MB (333.8 MiB) to 450 MB (429.15 MiB) so weekend spikes never block user restores, while keeping a 50 MB buffer below 500 MB.
create or replace function scanner.r2_restore_market(p_hour timestamp with time zone, p_payload text, p_probe boolean default false)
returns integer
language plpgsql
set search_path to 'pg_catalog'
set "TimeZone" to 'UTC'
as $function$
declare r scanner.r2_registry%rowtype; j text; n integer; f timestamptz; k timestamptz;
begin
 perform pg_advisory_xact_lock(854933212);
 select * into strict r from scanner.r2_registry where hour_utc=p_hour for update;
 if r.packed_at is null then raise exception 'Archive hour not packed';end if;
 if p_payload is null or octet_length(p_payload)<>r.raw_bytes or encode(sha256(convert_to(p_payload,'UTF8')),'hex')<>r.sha256 then raise exception 'Archive recovery checksum mismatch';end if;
 if not p_probe and r.evicted_at is null and exists(select 1 from scanner.r2_blocks where t=p_hour) then
   update scanner.r2_registry set cache_until=greatest(cache_until,now()+interval '30 minutes') where hour_utc=p_hour;
   return 0;
 end if;
 if pg_database_size(current_database())>=450000000 and not p_probe then raise exception 'Archive cache capacity guard';end if;
 select count(*)::integer,min(h.kick),max(h.kick) into n,f,k from json_populate_recordset(null::scanner.market_history,p_payload::json) h
 where h.observed>=p_hour and h.observed<p_hour+interval '1 hour';
 if n<>r.row_count or f is distinct from r.first_kick or k is distinct from r.last_kick or json_array_length(p_payload::json)<>n then raise exception 'Archive manifest mismatch';end if;
 delete from scanner.r2_blocks where t=p_hour;
 insert into scanner.r2_blocks(t,model,kick,payload)
 select p_hour,h.model,h.kick,json_agg(h order by h.observed,h.fid,h.market)::text
 from json_populate_recordset(null::scanner.market_history,p_payload::json) h group by h.model,h.kick;
 select json_agg(h order by h.observed,h.fid,h.kick,h.market,h.model)::text into j from scanner.r2_blocks b
 cross join lateral json_populate_recordset(null::scanner.market_history,b.payload::json) h where b.t=p_hour;
 if j is null or encode(sha256(convert_to(j,'UTF8')),'hex')<>r.sha256 then raise exception 'Reconstructed cache checksum mismatch';end if;
 update scanner.r2_registry set recovered_at=now(),evicted_at=null,cache_until=greatest(cache_until,now()+interval '30 minutes') where hour_utc=p_hour;
 return n;
end $function$;

revoke all on function scanner.r2_restore_market(timestamp with time zone, text, boolean) from public, anon, authenticated;

-- 4. Align Copilot V2 optimizer default un-restored window to 14 days (matching copilot_v2_forward and fitting inside 15-day hot retention, with existing 7-day fallback).
create or replace function scanner.run_copilot_v2_optimizer()
returns void
language plpgsql
set search_path to ''
as $function$
declare b public.sc_bots%rowtype; config public.sc_bots%rowtype; selected record; v_last date:=date_trunc('week',now() at time zone 'America/Mexico_City')::date-1;
 v_first date; output jsonb; v_status text:='ready';
begin
 if not pg_try_advisory_xact_lock(714198) then return;end if;
 select min(first_day) into v_first from scanner.copilot_v2_trials where last_day=v_last;
 if v_first is null then
  select greatest(v_last-13,(min(kickoff) at time zone 'America/Mexico_City')::date) into v_first from scanner.odds_checks where error is null and finished is not null and finished<kickoff;
  if v_first is null or v_first>v_last then return;end if;
  begin perform scanner.r2_require_market(v_first::timestamp at time zone 'America/Mexico_City',(v_last+1)::timestamp at time zone 'America/Mexico_City');
  exception when others then v_first:=greatest(v_first,v_last-6);end;
 end if;
 select b0.id,v.variant,v.config,scanner.copilot_strategy_signature(to_jsonb(b0)) sig into selected
 from public.sc_bots b0 cross join lateral scanner.copilot_v2_variants(b0) v
 left join scanner.copilot_v2_trials t on t.bot=b0.id and t.base_signature=scanner.copilot_strategy_signature(to_jsonb(b0))
  and t.variant=v.variant and t.first_day=v_first and t.last_day=v_last
 where b0.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and b0.deleted_at is null
 and (t.bot is null or (t.status<>'ready' and t.checked_at<now()-case when t.status='archive_required' then interval '24 hours' else interval '6 hours' end))
 order by (v.variant='baseline') desc,t.checked_at nulls first,b0.name,v.variant limit 1;
 if not found then return;end if;
 select * into b from public.sc_bots where id=selected.id and deleted_at is null;
 if not found or scanner.copilot_strategy_signature(to_jsonb(b))<>selected.sig then return;end if;
 config:=jsonb_populate_record(null::public.sc_bots,selected.config);
 begin output:=scanner.copilot_v2_simulate(config,v_first,v_last);
 exception when others then
  v_status:=case when sqlerrm like 'Histórico en Cloudflare pendiente%' then 'archive_required' else 'failed' end;
  output:='[]'::jsonb;if v_status='failed' then raise warning 'Copilot V2 trial skipped: %',sqlstate;end if;
 end;
 insert into scanner.copilot_v2_trials values(b.id,selected.sig,selected.variant,scanner.copilot_strategy_signature(selected.config),selected.config,v_first,v_last,clock_timestamp(),v_status,output)
 on conflict(bot,base_signature,variant,first_day,last_day) do update set checked_at=excluded.checked_at,status=excluded.status,groups=excluded.groups
 where scanner.copilot_v2_trials.status<>'ready';
 if v_status='ready' then perform scanner.copilot_v2_register(b,v_first,v_last);end if;
end $function$;

revoke all on function scanner.run_copilot_v2_optimizer() from public, anon, authenticated;

-- 5. Comprehensive hourly operational & derived-cache lifecycle maintenance (never deletes sports data, picks, bots, or valid odds_checks).
create or replace function scanner.prune_operational_logs()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  n_cron bigint := 0;
  n_log bigint := 0;
  n_stat bigint := 0;
  n_lrf_compacted bigint := 0;
  n_oc_unrun bigint := 0;
  n_oc_slimmed bigint := 0;
  n_oc_emergency bigint := 0;
  n_pred_orphans bigint := 0;
  n_tmp bigint := 0;
begin
  -- A. Cron run log: keep 3h of succeeded 15s/1m runs + 14d of any non-succeeded diagnostics.
  delete from cron.job_run_details
  where (status = 'succeeded' and start_time < now() - interval '3 hours')
     or (status <> 'succeeded' and start_time < now() - interval '14 days');
  get diagnostics n_cron = row_count;

  -- B. Operational API call logs (max reader lookback across entire DB is 24h).
  delete from scanner.log
  where ts < now() - interval '3 days';
  get diagnostics n_log = row_count;

  delete from scanner.match_stat_calls
  where ts < now() - interval '7 days';
  get diagnostics n_stat = row_count;

  -- C. Live research feed: keep all rows/IDs/FKs/counters and catalog, null out raw HTTP payloads after 3 days once ingested & BTTS-evaluated.
  update scanner.live_research_feed r
  set payload = null,
      context = null
  where r.kind in ('odds', 'stats', 'results')
    and (r.payload is not null or r.context is not null)
    and r.finished_at is not null
    and r.claimed_at < now() - interval '3 days'
    and (
      r.error is not null
      or (
        exists (select 1 from scanner.live_intelligence_ingestions i where i.feed_id = r.id and i.error is null)
        and not exists (
          select 1 from scanner.live_intelligence_samples s
          where s.feed_id = r.id
            and s.kind = 'odds' and s.period = 'FT' and s.minute between 70 and 80
            and s.hg >= 0 and s.ag >= 0 and not (s.hg > 0 and s.ag > 0)
            and s.model = 'dixon_robinson_minute_v1'
            and not exists (select 1 from scanner.live_btts_observations b where b.feed_id = s.feed_id and b.fid = s.fid)
        )
      )
    );
  get diagnostics n_lrf_compacted = row_count;

  -- D. Odds checks: remove only unexecuted dead schedule rows from matches finished >2 days ago.
  delete from scanner.odds_checks o
  where o.kickoff < now() - interval '2 days'
    and o.finished is null
    and o.quotes is null
    and not exists (select 1 from public.sc_picks p where p.fid = o.fid and p.entry_kick = o.kickoff);
  get diagnostics n_oc_unrun = row_count;

  -- E. Odds checks post-match snapshot slimming (>3 days after kickoff):
  --    Keep quotes, book_prices, provider_checked, provider_updated_at, finished, requested 100% untouched on ALL rows;
  --    keep the exact refresh_consensus() winner row per (fid, kickoff) 100% untouched;
  --    on the other ~10 intermediate rows per finished match, retain only {home_n, away_n} in model_snapshot and null probabilities/frequency_snapshot.
  with consensus_winners as materialized (
    select distinct on (c.fid, c.kickoff) c.fid, c.kickoff, c.minutes_before
    from scanner.odds_checks c
    where c.kickoff < now() - interval '3 days'
      and c.finished < c.kickoff and c.error is null
      and c.probabilities is not null and c.model_snapshot is not null
      and scanner.valid_market_probabilities(c.probabilities)
      and scanner.valid_market_probabilities(c.model_snapshot#>'{cmp_poisson_v1,probabilities}')
      and scanner.valid_market_probabilities(c.model_snapshot#>'{dixon_coles_poisson_v1,probabilities}')
      and scanner.valid_market_probabilities(c.model_snapshot#>'{maher_poisson_v1,probabilities}')
      and scanner.valid_market_probabilities(c.model_snapshot#>'{force_poisson_v1,probabilities}')
    order by c.fid, c.kickoff, c.finished desc, c.minutes_before
  ), targets as (
    select o.fid, o.kickoff, o.minutes_before
    from scanner.odds_checks o
    where o.kickoff < now() - interval '3 days'
      and (
        o.frequency_snapshot is not null
        or o.probabilities is not null
        or (
          o.model_snapshot is not null
          and exists (select 1 from jsonb_object_keys(o.model_snapshot) k where k not in ('home_n', 'away_n'))
        )
      )
      and not exists (
        select 1 from consensus_winners w
        where w.fid = o.fid and w.kickoff = o.kickoff and w.minutes_before = o.minutes_before
      )
    limit 5000
  )
  update scanner.odds_checks o
  set model_snapshot = case
        when o.model_snapshot is not null and (o.model_snapshot ? 'home_n' or o.model_snapshot ? 'away_n')
        then jsonb_build_object('home_n', o.model_snapshot->'home_n', 'away_n', o.model_snapshot->'away_n')
        else null
      end,
      frequency_snapshot = null,
      probabilities = null
  from targets t
  where o.fid = t.fid and o.kickoff = t.kickoff and o.minutes_before = t.minutes_before;
  get diagnostics n_oc_slimmed = row_count;

  -- F. Emergency storage valve (ONLY if DB >= 430 MB): trim book_prices on >120d intermediate non-pick, non-60m/5m rows.
  if pg_database_size(current_database()) >= 430000000 then
    with old_inter as (
      select o.fid, o.kickoff, o.minutes_before
      from scanner.odds_checks o
      where o.kickoff < now() - interval '120 days'
        and o.minutes_before not in (60, 5)
        and o.book_prices is not null
        and not exists (
          select 1 from public.sc_picks p
          where p.fid = o.fid and p.entry_kick = o.kickoff and p.seen = o.finished
        )
      limit 3000
    )
    update scanner.odds_checks o
    set book_prices = null
    from old_inter t
    where o.fid = t.fid and o.kickoff = t.kickoff and o.minutes_before = t.minutes_before;
    get diagnostics n_oc_emergency = row_count;
  end if;

  -- G. Derived prediction caches: remove orphan rows for deactivated leagues or superseded seasons so season rollovers never double storage.
  delete from public.sc_maher_predictions p
  where not exists (select 1 from public.sc_leagues l where l.id = p.lid and l.active and l.season = p.season);
  get diagnostics n_tmp = row_count;
  n_pred_orphans := n_pred_orphans + n_tmp;

  delete from public.sc_dixon_predictions p
  where not exists (select 1 from public.sc_leagues l where l.id = p.lid and l.active and l.season = p.season);
  get diagnostics n_tmp = row_count;
  n_pred_orphans := n_pred_orphans + n_tmp;

  delete from public.sc_cmp_predictions p
  where not exists (select 1 from public.sc_leagues l where l.id = p.lid and l.active and l.season = p.season);
  get diagnostics n_tmp = row_count;
  n_pred_orphans := n_pred_orphans + n_tmp;

  return jsonb_build_object(
    'cron_deleted', n_cron,
    'log_deleted', n_log,
    'match_stat_calls_deleted', n_stat,
    'live_feed_compacted', n_lrf_compacted,
    'odds_checks_unrun_deleted', n_oc_unrun,
    'odds_checks_slimmed', n_oc_slimmed,
    'odds_checks_emergency_trimmed', n_oc_emergency,
    'prediction_orphans_deleted', n_pred_orphans
  );
end
$function$;

revoke all on function scanner.prune_operational_logs() from public, anon, authenticated;

-- 6. Upgrade pg_cron schedules: hourly operational pruning + 15-minute R2 packing (40 hours/hour capacity vs 3/hour).
do $$
declare
  j_ret bigint;
  j_pack bigint;
begin
  select jobid into j_ret from cron.job where jobname = 'betags-cron-log-retention';
  if j_ret is not null then
    perform cron.alter_job(j_ret, schedule := '53 * * * *', command := 'select scanner.prune_operational_logs()');
  end if;

  select jobid into j_pack from cron.job where jobname = 'betags-r2-pack';
  if j_pack is not null then
    perform cron.alter_job(j_pack, schedule := '8,23,38,53 * * * *', command := 'select scanner.r2_pack(10)');
  end if;
end $$;

-- 7. Aggressive autovacuum on newly compacted tables so freed space is reused immediately.
alter table scanner.live_research_feed set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table scanner.r2_blocks set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table scanner.log set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
