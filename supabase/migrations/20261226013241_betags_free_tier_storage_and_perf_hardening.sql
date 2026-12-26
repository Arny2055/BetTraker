-- 1. Primary key and covering composite index for scanner.log (fixes 0004_no_primary_key & 40k seq scans)
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'scanner.log'::regclass and contype = 'p'
  ) then
    alter table scanner.log add constraint log_pkey primary key (id);
  end if;
end $$;

create index if not exists log_path_ts_idx on scanner.log (path, ts desc);

-- 2. Targeted indexes for hot minute/15s polling queries
create index if not exists live_research_feed_claimed_kind_idx
  on scanner.live_research_feed (claimed_at desc, kind);

create index if not exists live_research_feed_open_idx
  on scanner.live_research_feed (claimed_at desc)
  where finished_at is null;

create index if not exists match_stat_calls_finished_idx
  on scanner.match_stat_calls (finished_at desc)
  where finished_at is not null;

create index if not exists sc_games_status_kick_idx
  on public.sc_games (status, kick);

-- 3. Covering B-tree indexes for all 12 unindexed foreign keys (fixes 0001_unindexed_foreign_keys)
create index if not exists sc_bots_bookmaker_idx on public.sc_bots (bookmaker);
create index if not exists league_favorites_league_id_idx on scanner.league_favorites (league_id);
create index if not exists live_intelligence_samples_result_feed_idx on scanner.live_intelligence_samples (result_feed);
create index if not exists live_paper_picks_feed_id_idx on scanner.live_paper_picks (feed_id);
create index if not exists live_paper_picks_fid_idx on scanner.live_paper_picks (fid);
create index if not exists live_paper_picks_period_model_idx on scanner.live_paper_picks (period, model);
create index if not exists live_paper_picks_result_feed_idx on scanner.live_paper_picks (result_feed);
create index if not exists live_paper_push_period_fid_model_idx on scanner.live_paper_push (period, fid, model);
create index if not exists live_paper_push_uid_device_idx on scanner.live_paper_push (uid, device);
create index if not exists match_push_uid_device_idx on scanner.match_push (uid, device);
create index if not exists match_push_uid_fid_idx on scanner.match_push (uid, fid);
create index if not exists owner_recovery_account_id_idx on scanner.owner_recovery (account_id);

-- 4. Sub-millisecond R2 unarchived hour finder (~0.5ms vs ~1,080ms)
create or replace function scanner.r2_next_unarchived_hour()
returns timestamptz
language sql
stable
set search_path to 'pg_catalog'
set "TimeZone" to 'UTC'
as $function$
  with bounds as (
    select date_trunc('hour', min(h.observed)) as min_hr,
           date_trunc('hour', now()) - interval '24 hours' as max_hr
    from scanner.market_history h
    where h.observed < date_trunc('hour', now()) - interval '24 hours'
  )
  select hr
  from bounds b
  cross join lateral generate_series(b.min_hr, b.max_hr - interval '1 hour', interval '1 hour') as hr
  where b.min_hr is not null
    and not exists (select 1 from scanner.r2_registry r where r.hour_utc = hr)
    and exists (
      select 1 from scanner.market_history h
      where h.observed >= hr and h.observed < hr + interval '1 hour'
    )
  order by hr
  limit 1
$function$;

revoke all on function scanner.r2_next_unarchived_hour() from public, anon, authenticated;

-- 5. Safe operational log retention (max reader lookback across entire codebase is 24h)
create or replace function scanner.prune_operational_logs()
returns jsonb
language plpgsql
security definer
set search_path to 'pg_catalog'
as $function$
declare
  n_cron bigint := 0;
  n_log bigint := 0;
  n_stat bigint := 0;
begin
  delete from cron.job_run_details
  where (status = 'succeeded' and start_time < now() - interval '2 days')
     or (status <> 'succeeded' and start_time < now() - interval '30 days');
  get diagnostics n_cron = row_count;

  delete from scanner.log
  where ts < now() - interval '7 days';
  get diagnostics n_log = row_count;

  delete from scanner.match_stat_calls
  where ts < now() - interval '14 days';
  get diagnostics n_stat = row_count;

  return jsonb_build_object(
    'cron_deleted', n_cron,
    'log_deleted', n_log,
    'match_stat_calls_deleted', n_stat
  );
end
$function$;

revoke all on function scanner.prune_operational_logs() from public, anon, authenticated;

-- 6. Point pg_cron jobs to the optimized R2 check and unified operational log pruning
do $$
declare
  j_r2 bigint;
  j_ret bigint;
begin
  select jobid into j_r2 from cron.job where jobname = 'betags-r2-market-copy';
  if j_r2 is not null then
    perform cron.alter_job(
      j_r2,
      command := 'select scanner.r2_dispatch(false) where scanner.r2_next_unarchived_hour() is not null'
    );
  end if;

  select jobid into j_ret from cron.job where jobname = 'betags-cron-log-retention';
  if j_ret is not null then
    perform cron.alter_job(
      j_ret,
      command := 'select scanner.prune_operational_logs()'
    );
  end if;
end $$;

-- 7. Autovacuum tuning on high-churn large and small tables to prevent dead-tuple bloat on Free Tier
alter table public.sc_maher_predictions set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table public.sc_dixon_predictions set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table public.sc_cmp_predictions set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table public.sc_games set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table scanner.odds_checks set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);
alter table scanner.market_history set (autovacuum_vacuum_scale_factor = 0.05, autovacuum_analyze_scale_factor = 0.02);

alter table public.sc_bots set (autovacuum_vacuum_threshold = 10, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 10);
alter table scanner.live_paper_bots set (autovacuum_vacuum_threshold = 5, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 5);
alter table scanner.live_paper_picks set (autovacuum_vacuum_threshold = 5, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 5);
alter table scanner.live_paper_push set (autovacuum_vacuum_threshold = 5, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 5);
alter table scanner.telegram_agenda_topics set (autovacuum_vacuum_threshold = 5, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 5);
alter table scanner.telegram_agendas set (autovacuum_vacuum_threshold = 15, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 15);
alter table scanner.alerts set (autovacuum_vacuum_threshold = 20, autovacuum_vacuum_scale_factor = 0.1, autovacuum_analyze_threshold = 20);

-- 8. Least-privilege grants cleanup (keep public.sc_capacity() granted to anon because index.html calls it pre-registration!)
revoke insert, update, delete, truncate, references, trigger on table public.sc_board, public.sc_form from anon, authenticated;
revoke select on table public.sc_consensus_weights from anon;
