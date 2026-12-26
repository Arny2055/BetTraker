-- Read-only capacity, index/TOAST breakdown, and archive backlog/age audit (Issue #31 / T7).
-- Safe for isolated or owner-approved read-only inspection. Never mutates data or reads secrets.
-- Do NOT commit query outputs from live environments into the public repository.

-- 1. Database total footprint against nominal 500 MB decimal / 476.84 MiB binary budget.
select
  current_database() as db_name,
  pg_database_size(current_database()) as db_bytes,
  round(pg_database_size(current_database()) / 1048576.0, 2) as db_mib,
  round(pg_database_size(current_database()) / 500000000.0 * 100.0, 2) as pct_of_500mb,
  case
    when pg_database_size(current_database()) >= 450000000 then 'guard_block_restore'
    when pg_database_size(current_database()) >= 430000000 then 'emergency_compaction'
    when pg_database_size(current_database()) >= 380000000 then 'pressure_hot_8d'
    when pg_database_size(current_database()) >= 320000000 then 'warn_monitor'
    else 'healthy'
  end as capacity_band;

-- 2. Discriminate growth by heap data, TOAST, and indexes across public/scanner tables.
select
  n.nspname as schema_name,
  c.relname as table_name,
  c.reltuples::bigint as est_rows,
  pg_relation_size(c.oid, 'main') as heap_bytes,
  coalesce(pg_relation_size(c.reltoastrelid, 'main'), 0) as toast_bytes,
  pg_indexes_size(c.oid) as index_bytes,
  pg_total_relation_size(c.oid) as total_bytes,
  round(pg_indexes_size(c.oid)::numeric / nullif(pg_total_relation_size(c.oid), 0) * 100.0, 1) as index_share_pct
from pg_class c
join pg_namespace n on n.oid = c.relnamespace
where c.relkind = 'r'
  and n.nspname in ('public', 'scanner')
order by pg_total_relation_size(c.oid) desc
limit 20;

-- 3. Archive pipeline backlog, age, and maintenance health (no object keys or credentials).
select
  (select count(*) from scanner.r2_registry where packed_at is null) as registry_unpacked_n,
  (select count(*) from scanner.r2_registry where packed_at is not null and evicted_at is null) as packed_hot_n,
  (select count(*) from scanner.r2_registry
    where packed_at is not null
      and evicted_at is null
      and last_kick < now() - scanner.r2_hot_retention()
      and coalesce(cache_until, '-infinity'::timestamptz) < now()) as eligible_to_evict_n,
  (select round(extract(epoch from (now() - min(hour_utc))) / 3600.0, 1)
    from scanner.r2_registry
    where packed_at is not null
      and evicted_at is null
      and last_kick < now() - scanner.r2_hot_retention()
      and coalesce(cache_until, '-infinity'::timestamptz) < now()) as oldest_eligible_evict_age_h,
  (select count(*) from scanner.r2_registry where evicted_at is not null) as evicted_blocks_n,
  (select round(extract(epoch from (now() - h.last_success)) / 3600.0, 1)
    from scanner.r2_maintenance_health h where h.singleton) as hours_since_last_maint_ok,
  (select h.last_error is not null
    from scanner.r2_maintenance_health h where h.singleton) as maint_error_present,
  (select scanner.r2_hot_retention()::text) as active_hot_retention;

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
