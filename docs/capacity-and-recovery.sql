-- Read-only capacity, main-fork/TOAST/index/residual breakdown, and archive backlog/delay audit (Issue #31 / T7).
-- Safe for isolated or owner-approved read-only inspection. Never mutates data or reads secrets.
-- Do NOT commit query outputs from live environments into the public repository.

-- 1. Database total footprint against nominal 500 MB decimal / 476.84 MiB binary budget.
-- Note: 320 MB is a proposed warning threshold; 380/430/450 MB match implemented guards in 20261226150911.
select
  current_database() as db_name,
  pg_database_size(current_database()) as db_bytes,
  round(pg_database_size(current_database()) / 1048576.0, 2) as db_mib,
  round(pg_database_size(current_database()) / 500000000.0 * 100.0, 2) as pct_of_500mb,
  case
    when pg_database_size(current_database()) >= 450000000 then 'guard_block_restore'
    when pg_database_size(current_database()) >= 430000000 then 'emergency_trim_book_prices'
    when pg_database_size(current_database()) >= 380000000 then 'pressure_hot_8d'
    when pg_database_size(current_database()) >= 320000000 then 'warn_monitor_proposed'
    else 'healthy'
  end as capacity_band;

-- 2. Discriminate growth by main-fork heap, main-fork TOAST, indexes, and residual (FSM/VM/init/TOAST indexes).
select
  n.nspname as schema_name,
  c.relname as table_name,
  c.reltuples::bigint as est_rows,
  pg_relation_size(c.oid, 'main') as heap_main_fork_bytes,
  coalesce(pg_relation_size(c.reltoastrelid, 'main'), 0) as toast_main_fork_bytes,
  pg_indexes_size(c.oid) as index_bytes,
  greatest(
    pg_total_relation_size(c.oid)
      - pg_relation_size(c.oid, 'main')
      - coalesce(pg_relation_size(c.reltoastrelid, 'main'), 0)
      - pg_indexes_size(c.oid),
    0
  ) as other_fork_residual_bytes,
  pg_total_relation_size(c.oid) as total_bytes,
  round(pg_indexes_size(c.oid)::numeric / nullif(pg_total_relation_size(c.oid), 0) * 100.0, 1) as index_share_pct
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r'
  and n.nspname in ('public', 'scanner')
order by pg_total_relation_size(c.oid) desc
limit 20;

-- 3. Archive pipeline backlog, eligibility delay (NOT raw hour_utc age), and explicit maintenance status.
-- __ARCHIVE_SQL_START__
with params as (
  select now() as as_of, scanner.r2_hot_retention() as hot_retention
),
eligible as (
  select
    r.hour_utc,
    greatest(
      r.last_kick + p.hot_retention,
      coalesce(r.cache_until, '-infinity'::timestamptz)
    ) as eligible_since,
    p.as_of
  from scanner.r2_registry r
  cross join params p
  where r.packed_at is not null
    and r.evicted_at is null
    and r.last_kick is not null
    and r.last_kick < p.as_of - p.hot_retention
    and coalesce(r.cache_until, '-infinity'::timestamptz) < p.as_of
),
maint as (
  select
    h.singleton as row_present,
    h.last_attempt,
    h.last_success,
    h.last_failure,
    h.last_error,
    p.as_of
  from (values (true)) s(singleton)
  cross join params p
  left join scanner.r2_maintenance_health h on h.singleton = s.singleton
)
select
  (select count(*) from scanner.r2_registry where packed_at is null) as registry_unpacked_n,
  (select count(*) from scanner.r2_registry where packed_at is not null and evicted_at is null) as packed_hot_n,
  (select count(*) from eligible) as eligible_to_evict_n,
  (select round(extract(epoch from (max(as_of) - min(eligible_since))) / 3600.0, 2) from eligible) as oldest_eligible_evict_delay_h,
  (select round(extract(epoch from (max(as_of) - min(hour_utc))) / 3600.0, 2) from eligible) as oldest_eligible_abs_age_h,
  (select count(*) from scanner.r2_registry where evicted_at is not null) as evicted_blocks_n,
  (select case
    when m.row_present is null then 'missing_row'
    when m.last_error is not null then 'error'
    when m.last_success is null then 'never_run'
    else 'ok'
  end from maint m) as maint_status,
  (select round(extract(epoch from (m.as_of - m.last_success)) / 3600.0, 2) from maint m where m.last_success is not null) as hours_since_last_maint_ok,
  (select m.last_error is not null from maint m) as maint_error_present,
  (select p.hot_retention::text from params p) as active_hot_retention
-- __ARCHIVE_SQL_END__
;

-- 4. Operational log / intermediate payload table footprint (retention candidates).
select
  relname,
  n_live_tup as est_live_rows,
  n_dead_tup as est_dead_rows,
  last_autovacuum,
  pg_size_pretty(pg_total_relation_size(relid)) as total_pretty
from pg_stat_user_tables
where schemaname in ('scanner', 'cron')
  and relname in ('job_run_details', 'log', 'match_stat_calls', 'live_research_feed', 'odds_checks', 'market_history')
order by pg_total_relation_size(relid) desc;
