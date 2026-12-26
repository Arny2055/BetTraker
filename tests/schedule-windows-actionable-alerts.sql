-- Synthetic behavioral test for docs/schedule-windows-actionable-alerts.sql (Issue #28 phase 3).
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

-- Cutoff injected by runner: 2026-12-26T18:00:00Z
-- League 39 has real capture evidence starting 2026-12-20T00:00:00Z on windows 60 and 180.
-- League 999 has ZERO capture evidence -> excluded_ineligible_league!
insert into public.sc_games values
  (10, 39, '2026-12-20T04:00:00Z', 'FT'), -- anchor for activation evidence at 2026-12-20T01:00/03:00
  (11, 39, '2026-12-18T12:00:00Z', 'FT'), -- before observed activation (2026-12-20) -> excluded_pre_activation!
  (12, 999, '2026-12-26T19:00:00Z', 'NS'), -- ineligible league -> excluded_ineligible_league!
  (13, 39, '2026-12-26T19:00:00Z', 'NS'), -- upcoming in 1h: 180m due 16:00 (past grace -> actionable_upcoming_missing!), 60m due 18:00 (within grace -> upcoming_within_grace!)
  (14, 39, '2026-12-26T20:00:00Z', 'NS'), -- upcoming in 2h: 180m due 17:00 -> unfinished overdue -> actionable_upcoming_overdue!
  (15, 39, '2026-12-26T17:00:00Z', 'FT'); -- already kicked off: 180m missing -> historical_unrecoverable_missing_after_kick (recapture_allowed=false!), 60m finished after kick -> post_kick!

insert into scanner.odds_checks values
  -- Anchor rows establishing activation on windows 180 and 60 at 2026-12-20
  (10, '2026-12-20T04:00:00Z', 180, '2026-12-20T01:00:00Z', null, null, '2026-12-20T01:01:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-20T01:00:30Z'),
  (10, '2026-12-20T04:00:00Z', 60,  '2026-12-20T03:00:00Z', null, null, '2026-12-20T03:01:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-20T03:00:30Z'),
  -- Superseded row for game 13 (old kickoff) must NOT mask actionable_upcoming_missing!
  (13, '2026-12-26T17:30:00Z', 180, '2026-12-26T14:30:00Z', null, null, '2026-12-26T14:31:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-26T14:30:30Z'),
  -- Game 14 window 180 unfinished past 10m grace -> actionable_upcoming_overdue
  (14, '2026-12-26T20:00:00Z', 180, '2026-12-26T17:00:00Z', null, null, null, null, null, false, null),
  -- Game 15 window 60 finished AFTER kick -> source_verification_needed_post_kick
  (15, '2026-12-26T17:00:00Z', 60, '2026-12-26T16:00:00Z', null, null, '2026-12-26T17:05:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-26T16:50:00Z');

do $$
declare
  got jsonb;
  recap jsonb;
begin
  select jsonb_object_agg(alert_state, windows_n), jsonb_object_agg(alert_state, recapture_allowed)
    into got, recap
  from (
    __ACTIONABLE_SQL__
  ) res;

  assert (got->>'actionable_upcoming_missing')::int = 1, format('actionable_upcoming_missing: %s', got);
  assert (recap->>'actionable_upcoming_missing')::boolean is true;
  assert (got->>'actionable_upcoming_overdue')::int = 1, format('actionable_upcoming_overdue: %s', got);
  assert (recap->>'actionable_upcoming_overdue')::boolean is true;
  assert (got->>'upcoming_within_grace')::int = 1, format('upcoming_within_grace: %s', got);
  assert (recap->>'upcoming_within_grace')::boolean is false;
  assert (got->>'historical_unrecoverable_missing_after_kick')::int = 1, format('hist_unrec: %s', got);
  assert (recap->>'historical_unrecoverable_missing_after_kick')::boolean is false, 'historical missing MUST NEVER allow recapture';
  assert (got->>'source_verification_needed_post_kick')::int = 1, format('post_kick: %s', got);
  assert (recap->>'source_verification_needed_post_kick')::boolean is false;
  assert (got->>'superseded_excluded_from_backlog')::int = 1, format('superseded: %s', got);
  assert (got->>'excluded_pre_activation')::int >= 2, format('pre_activation: %s', got);
  assert got ? 'excluded_ineligible_league', format('ineligible_league missing: %s', got);
end $$;
