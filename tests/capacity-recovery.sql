-- Isolated PostgreSQL test executing the EXACT archive backlog/delay query (#3) from docs/capacity-and-recovery.sql
-- against synthetic scanner.r2_registry and scanner.r2_maintenance_health tables with fixed clock '2026-12-26T18:00:00Z'.

create schema if not exists scanner;

create or replace function scanner.r2_hot_retention() returns interval
language sql immutable as $$ select interval '15 days' $$;

create table if not exists scanner.r2_registry (
  hour_utc timestamptz primary key,
  object_path text not null,
  row_count integer not null,
  raw_bytes integer not null,
  gzip_bytes integer not null,
  sha256 text not null,
  verified_at timestamptz not null default '2026-12-26T18:00:00Z',
  first_kick timestamptz,
  last_kick timestamptz,
  packed_at timestamptz,
  cache_until timestamptz,
  recovered_at timestamptz,
  evicted_at timestamptz
);

create table if not exists scanner.r2_maintenance_health (
  singleton boolean primary key,
  last_attempt timestamptz,
  last_success timestamptz,
  last_failure timestamptz,
  last_error text,
  evicted_rows bigint not null default 0,
  successful_runs bigint not null default 0
);

truncate scanner.r2_registry, scanner.r2_maintenance_health;

-- Fixed cutoff clock: 2026-12-26T18:00:00Z; retention: 15 days (cutoff for last_kick: 2026-12-11T18:00:00Z).
insert into scanner.r2_registry (hour_utc, object_path, row_count, raw_bytes, gzip_bytes, sha256, last_kick, packed_at, cache_until, evicted_at) values
  -- Newly eligible (last_kick 15d + 1h ago => delay = 1.00h, NOT 384h from hour_utc!)
  ('2026-12-10T18:00:00Z', 'p1', 10, 100, 50, 'h1', '2026-12-11T17:00:00Z', '2026-12-12T00:00:00Z', null, null),
  -- Past retention, BUT cache_until expired 2.5h ago => eligible_since = cache_until => delay = 2.50h (oldest!)
  ('2026-12-09T18:00:00Z', 'p2', 10, 100, 50, 'h2', '2026-12-10T00:00:00Z', '2026-12-11T00:00:00Z', '2026-12-26T15:30:00Z', null),
  -- Past retention, BUT active cache_until lease (+1h in future) => NOT eligible!
  ('2026-12-08T18:00:00Z', 'p3', 10, 100, 50, 'h3', '2026-12-09T00:00:00Z', '2026-12-10T00:00:00Z', '2026-12-26T19:00:00Z', null),
  -- Already evicted => counted in evicted_blocks_n only.
  ('2026-12-07T18:00:00Z', 'p4', 10, 100, 50, 'h4', '2026-12-08T00:00:00Z', '2026-12-09T00:00:00Z', null, '2026-12-25T00:00:00Z'),
  -- Packed_at NULL => registry_unpacked_n.
  ('2026-12-25T18:00:00Z', 'p5', 10, 100, 50, 'h5', '2026-12-25T20:00:00Z', null, null, null);

-- Case A: missing singleton row -> maint_status MUST be 'missing_row' (no silent NULL).
do $$
declare res record;
begin
  select * into res from (__ARCHIVE_SQL__) t;
  if res.maint_status is distinct from 'missing_row' then
    raise exception 'Expected missing_row, got %', res.maint_status;
  end if;
  if res.eligible_to_evict_n is distinct from 2
     or res.registry_unpacked_n is distinct from 1
     or res.packed_hot_n is distinct from 3
     or res.evicted_blocks_n is distinct from 1 then
    raise exception 'Unexpected counts: %', row_to_json(res);
  end if;
  if res.oldest_eligible_evict_delay_h is distinct from 2.50 then
    raise exception 'Expected delay 2.50h (from expired cache_until), got %', res.oldest_eligible_evict_delay_h;
  end if;
  if res.oldest_eligible_abs_age_h is distinct from 408.00 then
    raise exception 'Expected abs age 408.00h (17d from 2026-12-09T18:00), got %', res.oldest_eligible_abs_age_h;
  end if;
end $$;

-- Case B: singleton exists but never succeeded -> maint_status = 'never_run'.
insert into scanner.r2_maintenance_health (singleton) values (true);
do $$
declare res record;
begin
  select * into res from (__ARCHIVE_SQL__) t;
  if res.maint_status is distinct from 'never_run' or res.hours_since_last_maint_ok is not null then
    raise exception 'Expected never_run, got %', row_to_json(res);
  end if;
end $$;

-- Case C: error present -> maint_status = 'error'.
update scanner.r2_maintenance_health set last_error = 'maintenance', last_failure = '2026-12-26T17:30:00Z';
do $$
declare res record;
begin
  select * into res from (__ARCHIVE_SQL__) t;
  if res.maint_status is distinct from 'error' or res.maint_error_present is not true then
    raise exception 'Expected error, got %', row_to_json(res);
  end if;
end $$;

-- Case D: healthy run 2.0h ago -> maint_status = 'ok', hours_since_last_maint_ok = 2.00.
update scanner.r2_maintenance_health set last_error = null, last_success = '2026-12-26T16:00:00Z';
do $$
declare res record;
begin
  select * into res from (__ARCHIVE_SQL__) t;
  if res.maint_status is distinct from 'ok' or res.hours_since_last_maint_ok is distinct from 2.00 then
    raise exception 'Expected ok/2.00h, got %', row_to_json(res);
  end if;
end $$;

select 'capacity-recovery SQL verified (delay vs abs age, lease hold, missing_row/never_run/error/ok)' result;
