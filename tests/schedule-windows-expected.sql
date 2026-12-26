-- Synthetic behavioral test for docs/schedule-windows-expected.sql (Issue #28 phase 2).
drop schema if exists scanner cascade;
drop table if exists public.sc_games cascade;
create schema scanner;
create table public.sc_games (
  id integer primary key,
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

-- Cutoff injected by runner: 2026-12-26T18:00:00Z
-- Game 1: kick 2026-12-26T19:00:00Z (expected windows due: 2880,1440,720,360,180,60; 5 is future)
insert into public.sc_games values (1, '2026-12-26T19:00:00Z', 'NS');
-- Superseded old kickoff row for game 1 window 60 -> must NOT mask missing window 60 for new kickoff!
insert into scanner.odds_checks values
  (1, '2026-12-26T17:00:00Z', 60, '2026-12-26T16:00:00Z', null, null, '2026-12-26T16:01:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-26T16:00:00Z'),
  -- 2880: valid numeric quote + verified origin
  (1, '2026-12-26T19:00:00Z', 2880, '2026-12-24T19:00:00Z', null, null, '2026-12-24T19:01:00Z', null, '{"O2.5":1.92}'::jsonb, true, '2026-12-24T19:00:30Z'),
  -- 1440: non-empty JSON shape with invalid/string non-numeric quote -> shape_only!
  (1, '2026-12-26T19:00:00Z', 1440, '2026-12-25T19:00:00Z', null, null, '2026-12-25T19:01:00Z', null, '[{"price":"N/A"}]'::jsonb, true, '2026-12-25T19:00:30Z'),
  -- 720: pending retry in future
  (1, '2026-12-26T19:00:00Z', 720, '2026-12-26T07:00:00Z', '2026-12-26T18:30:00Z', null, null, null, null, false, null),
  -- 360: stale due unfinished
  (1, '2026-12-26T19:00:00Z', 360, '2026-12-26T13:00:00Z', null, null, null, null, null, false, null),
  -- 180: verified empty
  (1, '2026-12-26T19:00:00Z', 180, '2026-12-26T16:00:00Z', null, null, '2026-12-26T16:01:00Z', null, '[]'::jsonb, true, null);
  -- 60: NO ROW for current kickoff -> expected_missing_no_row (even though superseded row exists!)

-- Game 2: kick already passed (2026-12-26T17:00:00Z), all 7 expected windows missing -> expected_missing_after_kick
insert into public.sc_games values (2, '2026-12-26T17:00:00Z', 'FT');
-- Game 3: PST -> excluded from expected completely
insert into public.sc_games values (3, '2026-12-26T19:00:00Z', 'PST');

do $$
declare
  got jsonb;
begin
  select jsonb_object_agg(coverage_state, windows_n) into got
  from (
    __EXPECTED_SQL__
  ) res;

  assert (got->>'expected_missing_no_row')::int = 1, format('expected_missing_no_row: %s', got);
  assert (got->>'expected_missing_after_kick')::int = 7, format('expected_missing_after_kick: %s', got);
  assert (got->>'superseded_excluded_from_backlog')::int = 1, format('superseded_excluded_from_backlog: %s', got);
  assert (got->>'present_valid_numeric_quote_verified')::int = 1, format('valid_numeric: %s', got);
  assert (got->>'present_shape_only_no_valid_numeric_quote')::int = 1, format('shape_only: %s', got);
  assert (got->>'present_pending_retry')::int = 1, format('pending_retry: %s', got);
  assert (got->>'present_stale_due')::int = 1, format('stale_due: %s', got);
  assert (got->>'present_empty_verified')::int = 1, format('empty_verified: %s', got);
  raise notice 'EXPECTED WINDOWS SQL TEST OK: %', got;
end $$;
