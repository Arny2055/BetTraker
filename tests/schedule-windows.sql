-- Isolated PostgreSQL behavioral test executing the EXACT SQL from docs/schedule-windows-reconciliation.sql
-- against synthetic tables matching the live column types of scanner.odds_checks and public.sc_games.
-- Runs inside a temporary ephemeral database with fixed cutoff clock '2026-12-26T18:00:00Z'.

create schema if not exists scanner;
create schema if not exists public;

create table if not exists public.sc_games (
  id integer primary key,
  kick timestamptz not null,
  status text not null
);

create table if not exists scanner.odds_checks (
  fid integer not null,
  kickoff timestamptz not null,
  minutes_before integer not null,
  target timestamptz not null,
  retry_at timestamptz,
  requested timestamptz,
  finished timestamptz,
  attempts integer not null default 0,
  error text,
  quotes jsonb,
  evaluated_at timestamptz,
  probabilities jsonb,
  model_snapshot jsonb,
  book_prices jsonb,
  frequency_snapshot jsonb,
  provider_checked boolean not null default false,
  provider_updated_at timestamptz
);

truncate public.sc_games, scanner.odds_checks;

insert into public.sc_games (id, kick, status) values
  (1, '2026-12-26T20:00:00Z', 'NS'),   -- normal upcoming
  (2, '2026-12-27T17:00:00Z', 'NS'),   -- rescheduled +21h
  (3, '2026-12-26T16:00:00Z', 'FT'),   -- rescheduled -4h
  (4, '2026-12-26T19:30:00Z', 'NS'),   -- rescheduled -30m
  (5, '2026-12-26T21:00:00Z', 'PST'),  -- postponed
  (6, '2026-12-26T21:00:00Z', 'SUSP'), -- suspended
  (7, '2026-12-26T20:00:00Z', 'NS'),   -- missing coverage / errors
  (8, '2026-12-26T17:00:00Z', 'FT'),   -- finished >= kick
  (9, '2026-12-26T17:00:00Z', 'FT'),   -- provider_updated_at >= kick
  (10, '2026-12-26T17:30:00Z', 'FT');  -- overdue unrequested after kick
-- fid 999 intentionally absent from sc_games (orphan test)

insert into scanner.odds_checks (fid, kickoff, minutes_before, target, retry_at, requested, finished, attempts, error, quotes, provider_checked, provider_updated_at) values
  -- 1. captured_with_verified_origin (1)
  (1, '2026-12-26T20:00:00Z', 360, '2026-12-26T14:00:00Z', null, '2026-12-26T14:00:10Z', '2026-12-26T14:02:00Z', 1, null, '[{"m":"1","p":2.1}]'::jsonb, true, '2026-12-26T14:01:00Z'),
  -- 2. captured_unverified_origin (2: unchecked, AND checked=true with NULL timestamp)
  (1, '2026-12-26T20:00:00Z', 180, '2026-12-26T17:00:00Z', null, '2026-12-26T17:00:10Z', '2026-12-26T17:02:00Z', 1, null, '{"1":2.1}'::jsonb, false, null),
  (1, '2026-12-26T20:00:00Z', 120, '2026-12-26T17:30:00Z', null, '2026-12-26T17:30:10Z', '2026-12-26T17:32:00Z', 1, null, '[{"m":"O","p":1.9}]'::jsonb, true, null),
  -- 3. capture_pending (1)
  (1, '2026-12-26T20:00:00Z', 60,  '2026-12-26T17:59:00Z', null, '2026-12-26T17:59:10Z', null, 1, null, null, false, null),
  -- 4. future_not_due (1)
  (1, '2026-12-26T20:00:00Z', 5,   '2026-12-26T19:55:00Z', null, null, null, 0, null, null, false, null),
  -- 5. superseded_rescheduled (3)
  (2, '2026-12-26T20:00:00Z', 360, '2026-12-26T14:00:00Z', null, '2026-12-26T14:00:10Z', '2026-12-26T14:05:00Z', 1, null, '[{"m":"1","p":1.9}]'::jsonb, true, '2026-12-26T14:04:00Z'),
  (3, '2026-12-26T20:00:00Z', 360, '2026-12-26T14:00:00Z', null, '2026-12-26T14:00:10Z', '2026-12-26T14:05:00Z', 1, null, '[{"m":"O","p":2.0}]'::jsonb, true, '2026-12-26T14:04:00Z'),
  (4, '2026-12-26T20:00:00Z', 60,  '2026-12-26T19:00:00Z', null, null, null, 0, null, null, false, null),
  -- 6. suspended_or_postponed (2)
  (5, '2026-12-26T21:00:00Z', 360, '2026-12-26T15:00:00Z', null, '2026-12-26T15:00:10Z', '2026-12-26T15:03:00Z', 3, 'empty', '[]'::jsonb, false, null),
  (6, '2026-12-26T21:00:00Z', 180, '2026-12-26T18:00:00Z', null, null, null, 0, null, null, false, null),
  -- 7. operational_error_or_unrun (1)
  (7, '2026-12-26T20:00:00Z', 180, '2026-12-26T17:00:00Z', null, '2026-12-26T17:00:10Z', '2026-12-26T17:10:00Z', 3, 'Provider timeout', null, false, null),
  -- 8. provider_no_coverage (4: NULL, JSON null, [], unexpected string)
  (7, '2026-12-26T20:00:00Z', 360, '2026-12-26T14:00:00Z', null, '2026-12-26T14:00:10Z', '2026-12-26T14:15:00Z', 1, null, null, true, null),
  (7, '2026-12-26T20:00:00Z', 300, '2026-12-26T15:00:00Z', null, '2026-12-26T15:00:10Z', '2026-12-26T15:15:00Z', 1, null, 'null'::jsonb, true, null),
  (7, '2026-12-26T20:00:00Z', 240, '2026-12-26T16:00:00Z', null, '2026-12-26T16:00:10Z', '2026-12-26T16:15:00Z', 1, null, '{}'::jsonb, true, null),
  (7, '2026-12-26T20:00:00Z', 200, '2026-12-26T16:40:00Z', null, '2026-12-26T16:40:10Z', '2026-12-26T16:50:00Z', 1, null, '"unexpected"'::jsonb, false, null),
  -- 9. source_verification_needed (2: finished >= kick, provider_updated_at >= kick)
  (8, '2026-12-26T17:00:00Z', 5,   '2026-12-26T16:55:00Z', null, '2026-12-26T16:55:10Z', '2026-12-26T17:00:00Z', 1, null, '[{"m":"1","p":1.8}]'::jsonb, true, '2026-12-26T16:59:00Z'),
  (9, '2026-12-26T17:00:00Z', 5,   '2026-12-26T16:55:00Z', null, '2026-12-26T16:55:10Z', '2026-12-26T16:58:00Z', 1, null, '[{"m":"1","p":1.8}]'::jsonb, true, '2026-12-26T17:01:00Z'),
  -- 10. overdue_unrequested_after_kick (1)
  (10, '2026-12-26T17:30:00Z', 60, '2026-12-26T16:30:00Z', null, null, null, 0, null, null, false, null),
  -- 11. orphan_no_catalog_game (1)
  (999, '2026-12-26T20:00:00Z', 60, '2026-12-26T19:00:00Z', null, null, null, 0, null, null, false, null);

-- Verify counts by executing the exact production SQL (injected at marker __RECON_SQL__).
do $$
declare
  got jsonb;
  expected jsonb := '{
    "captured_unverified_origin": 2,
    "captured_with_verified_origin": 1,
    "capture_pending": 1,
    "future_not_due": 1,
    "operational_error_or_unrun": 1,
    "orphan_no_catalog_game": 1,
    "overdue_unrequested_after_kick": 1,
    "provider_no_coverage": 4,
    "source_verification_needed": 2,
    "superseded_rescheduled": 3,
    "suspended_or_postponed": 2
  }'::jsonb;
  total_got int;
  total_src int;
begin
  select jsonb_object_agg(r.window_state, r.windows_n), coalesce(sum(r.windows_n), 0)
    into got, total_got
  from (__RECON_SQL__) r;

  select count(*) into total_src from scanner.odds_checks;
  if total_got is distinct from total_src then
    raise exception 'Row conservation failed: classified=%, source=%', total_got, total_src;
  end if;
  if got is distinct from expected then
    raise exception 'State mismatch! expected=%, got=%', expected, got;
  end if;
end $$;
select 'schedule-windows SQL verified (all 11 states, real columns, LEFT JOIN, row conservation)' result;
