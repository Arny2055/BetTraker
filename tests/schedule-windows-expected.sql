-- Synthetic behavioral test for docs/schedule-windows-expected.sql (Issue #28 phase 2 revised).
drop schema if exists scanner cascade;
drop table if exists public.sc_games cascade;
create schema scanner;
create table public.sc_games (
  id integer primary key,
  lid integer,
  kick timestamptz,
  status text
);
create table scanner.odds_checks (
  fid integer not null,
  kickoff timestamptz not null,
  minutes_before integer not null,
  target timestamptz not null,
  retry_at timestamptz,
  requested timestamptz,
  finished timestamptz,
  error text,
  quotes jsonb,
  provider_checked boolean not null default false,
  provider_updated_at timestamptz
);

-- Cutoff injected by runner: 2026-12-26T18:00:00Z (cohort_start = 2026-12-12T18:00:00Z, retention_cutoff = 2026-12-11T18:00:00Z)
-- Historical pre-cohort fixture (MUST NOT count as expected_missing_after_kick!)
insert into public.sc_games values (90, 39, '2026-10-01T18:00:00Z', 'FT');
-- Suspended fixture (excluded)
insert into public.sc_games values (3, 39, '2026-12-26T19:00:00Z', 'PST');

-- Game 1: kick 2026-12-26T19:00:00Z (due: 2880,1440,720,360,180,60; 5 is future)
insert into public.sc_games values (1, 39, '2026-12-26T19:00:00Z', 'NS');
insert into scanner.odds_checks values
  -- Superseded old kickoff row for window 60 -> MUST NOT mask missing window 60!
  (1, '2026-12-26T17:00:00Z', 60, '2026-12-26T16:00:00Z', null, null, '2026-12-26T16:01:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-26T16:00:00Z'),
  -- 2880: supported market key + numeric >1.0 + verified pre-kick origin
  (1, '2026-12-26T19:00:00Z', 2880, '2026-12-24T19:00:00Z', null, null, '2026-12-24T19:01:00Z', null, '{"O2.5":1.92}'::jsonb, true, '2026-12-24T19:00:30Z'),
  -- 1440: numeric price ONLY on unsupported key -> present_numeric_unsupported_key_only
  (1, '2026-12-26T19:00:00Z', 1440, '2026-12-25T19:00:00Z', null, null, '2026-12-25T19:01:00Z', null, '{"EXOTIC_CORNER":2.4}'::jsonb, true, '2026-12-25T19:00:30Z'),
  -- 720: malformed JSON scalar -> invalid_quotes_payload
  (1, '2026-12-26T19:00:00Z', 720, '2026-12-26T07:00:00Z', null, null, '2026-12-26T07:01:00Z', null, '"bad_scalar"'::jsonb, true, '2026-12-26T07:00:30Z'),
  -- 360: non-empty shape without valid numeric quote -> present_shape_only_no_valid_numeric_quote
  (1, '2026-12-26T19:00:00Z', 360, '2026-12-26T13:00:00Z', null, null, '2026-12-26T13:01:00Z', null, '[{"market":"O2.5","price":"N/A"}]'::jsonb, true, '2026-12-26T13:00:30Z'),
  -- 180: pending retry in future
  (1, '2026-12-26T19:00:00Z', 180, '2026-12-26T16:00:00Z', '2026-12-26T18:30:00Z', null, null, null, null, false, null);
  -- 60: missing row -> expected_missing_no_row

-- Game 2: finished kickoff 2026-12-26T17:00:00Z (in cohort)
insert into public.sc_games values (2, 39, '2026-12-26T17:00:00Z', 'FT');
insert into scanner.odds_checks values
  -- 60: finished AFTER kick even though provider_updated_at < kick -> source_verification_needed_post_kick!
  (2, '2026-12-26T17:00:00Z', 60, '2026-12-26T16:00:00Z', null, null, '2026-12-26T17:05:00Z', null, '{"O2.5":1.92}'::jsonb, true, '2026-12-26T16:50:00Z'),
  -- 5: unfinished past kickoff -> present_overdue_unfinished_after_kick
  (2, '2026-12-26T17:00:00Z', 5, '2026-12-26T16:55:00Z', null, null, null, null, null, false, null);
  -- 2880,1440,720,360,180 missing -> 5 expected_missing_after_kick

do $$
declare
  got jsonb;
  fix jsonb;
begin
  select jsonb_object_agg(coverage_state, windows_n), jsonb_object_agg(coverage_state, fixtures_n)
    into got, fix
  from (
    __EXPECTED_SQL__
  ) res;

  assert (fix->>'excluded_historical_pre_cohort')::int = 1, format('pre_cohort: %s', fix);
  assert (fix->>'excluded_suspended_or_postponed')::int = 1, format('suspended: %s', fix);
  assert (got->>'expected_missing_no_row')::int = 1, format('expected_missing_no_row: %s', got);
  assert (got->>'expected_missing_after_kick')::int = 5, format('expected_missing_after_kick: %s', got);
  assert (got->>'superseded_excluded_from_backlog')::int = 1, format('superseded: %s', got);
  assert (got->>'source_verification_needed_post_kick')::int = 1, format('post_kick: %s', got);
  assert (got->>'present_overdue_unfinished_after_kick')::int = 1, format('overdue_unfinished: %s', got);
  assert (got->>'present_valid_supported_market_verified')::int = 1, format('valid_supported: %s', got);
  assert (got->>'present_numeric_unsupported_key_only')::int = 1, format('unsupported_key: %s', got);
  assert (got->>'invalid_quotes_payload')::int = 1, format('malformed: %s', got);
  assert (got->>'present_shape_only_no_valid_numeric_quote')::int = 1, format('shape_only: %s', got);
  assert (got->>'present_pending_retry')::int = 1, format('pending_retry: %s', got);
end $$;
