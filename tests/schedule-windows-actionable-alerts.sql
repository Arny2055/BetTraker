-- Synthetic behavioral test for docs/schedule-windows-actionable-alerts.sql (Issue #28 phase 3 revised).
-- Executed ONLY inside a freshly created disposable empty database (NO DROP ... CASCADE).
create schema scanner;
create table public.sc_leagues (
  id integer primary key,
  active boolean not null default true
);
create table public.sc_games (
  id integer primary key,
  lid integer references public.sc_leagues(id),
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
insert into public.sc_leagues values
  (39, true),   -- active league with observed evidence on windows 5, 60, 180
  (78, true),   -- active league with ZERO observed captures -> MUST appear as unknown_enablement (NOT hidden!)
  (999, false); -- inactive league -> excluded_inactive_league

insert into public.sc_games values
  (10, 39, '2026-12-20T04:00:00Z', 'FT'),   -- anchor establishing (39, 180/60/5) activation at 2026-12-20
  (11, 39, '2026-12-18T12:00:00Z', 'FT'),   -- before observed league x window activation -> excluded_pre_activation
  (12, 999, '2026-12-26T19:00:00Z', 'NS'),  -- inactive league -> excluded_inactive_league
  (16, 78, '2026-12-26T19:00:00Z', 'NS'),   -- active league 78 with 0 captures -> unknown_enablement_no_league_window_evidence!
  (17, 39, '2026-12-26T18:02:00Z', 'NS'),   -- 5m window target=17:57 + 2m grace=17:59 <= 18:00 (2m BEFORE kick!) -> actionable_upcoming_missing!
  (18, 39, '2026-12-26T18:30:00Z', '1H'),   -- status ALREADY 1H even though kick looks future! -> already_started_stale_kickoff_no_recapture!
  (14, 39, '2026-12-26T20:00:00Z', 'NS'),   -- 180m due 17:00 (+8m grace=17:08 <= 18:00), unfinished -> actionable_upcoming_overdue!
  (15, 39, '2026-12-26T17:00:00Z', 'FT');   -- kicked off: 180m/5m missing -> historical_unrecoverable_missing_after_kick, 60m post_kick

insert into scanner.odds_checks values
  -- Anchor rows establishing league 39 x windows (180, 60, 5) activation at 2026-12-20
  (10, '2026-12-20T04:00:00Z', 180, '2026-12-20T01:00:00Z', null, null, '2026-12-20T01:01:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-20T01:00:30Z'),
  (10, '2026-12-20T04:00:00Z', 60,  '2026-12-20T03:00:00Z', null, null, '2026-12-20T03:01:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-20T03:00:30Z'),
  (10, '2026-12-20T04:00:00Z', 5,   '2026-12-20T03:55:00Z', null, null, '2026-12-20T03:56:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-20T03:55:30Z'),
  -- Game 17: 180m & 60m already validly captured; 5m MISSING -> proves 5m closing window is actionable pre-kick!
  (17, '2026-12-26T18:02:00Z', 180, '2026-12-26T15:02:00Z', null, null, '2026-12-26T15:03:00Z', null, '{"O2.5":1.95}'::jsonb, true, '2026-12-26T15:02:30Z'),
  (17, '2026-12-26T18:02:00Z', 60,  '2026-12-26T17:02:00Z', null, null, '2026-12-26T17:03:00Z', null, '{"O2.5":1.95}'::jsonb, true, '2026-12-26T17:02:30Z'),
  -- Superseded row for game 17 old kickoff must NOT mask missing 5m window!
  (17, '2026-12-26T17:30:00Z', 5,   '2026-12-26T17:25:00Z', null, null, '2026-12-26T17:26:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-26T17:25:30Z'),
  -- Game 14 window 180 unfinished past 8m grace -> actionable_upcoming_overdue
  (14, '2026-12-26T20:00:00Z', 180, '2026-12-26T17:00:00Z', null, null, null, null, null, false, null),
  -- Game 15 window 60 finished AFTER kick -> source_verification_needed_post_kick
  (15, '2026-12-26T17:00:00Z', 60, '2026-12-26T16:00:00Z', null, null, '2026-12-26T17:05:00Z', null, '{"O2.5":1.9}'::jsonb, true, '2026-12-26T16:50:00Z');

do $$
declare
  got jsonb;
  recap jsonb;
  modes jsonb;
begin
  select jsonb_object_agg(alert_state, windows_n),
         jsonb_object_agg(alert_state, recapture_allowed),
         jsonb_object_agg(alert_state, recapture_mode)
    into got, recap, modes
  from (
    __ACTIONABLE_SQL__
  ) res;

  -- 5-minute closing window on game 17 MUST be actionable BEFORE kickoff!
  assert (got->>'actionable_upcoming_missing')::int = 1, format('actionable_upcoming_missing (5m window): %s', got);
  assert (recap->>'actionable_upcoming_missing')::boolean is true;
  assert (modes->>'actionable_upcoming_missing') = 'late_prospective_repair_only';
  -- 180m overdue on game 14
  assert (got->>'actionable_upcoming_overdue')::int = 1, format('actionable_upcoming_overdue: %s', got);
  assert (recap->>'actionable_upcoming_overdue')::boolean is true;
  -- Valid numeric verified captures on game 17 (180m & 60m)
  assert (got->>'upcoming_captured_valid_numeric_verified')::int = 2, format('valid_numeric_verified: %s', got);
  -- Already-started 1H game 18 with stale future kick MUST NOT be actionable!
  assert (got->>'already_started_stale_kickoff_no_recapture')::int = 2, format('stale_kick_started: %s', got);
  assert (recap->>'already_started_stale_kickoff_no_recapture')::boolean is false;
  -- Active league 78 with 0 captures MUST be visible as unknown_enablement (never hidden!)
  assert (got->>'unknown_enablement_no_league_window_evidence')::int >= 6, format('unknown_enablement: %s', got);
  -- Historical post-kick missing MUST NEVER allow recapture
  assert (got->>'historical_unrecoverable_missing_after_kick')::int = 2, format('hist_unrec: %s', got);
  assert (recap->>'historical_unrecoverable_missing_after_kick')::boolean is false;
  assert (modes->>'historical_unrecoverable_missing_after_kick') = 'forbidden_retrospective';
  -- Post-kick #36 guard preserved
  assert (got->>'source_verification_needed_post_kick')::int = 1, format('post_kick: %s', got);
  assert (recap->>'source_verification_needed_post_kick')::boolean is false;
  -- Superseded + pre_activation + inactive league accounted for
  assert (got->>'superseded_excluded_from_backlog')::int = 1, format('superseded: %s', got);
  assert (got->>'excluded_pre_activation')::int = 3, format('pre_activation: %s', got);
  assert got ? 'excluded_inactive_league', format('inactive_league missing: %s', got);
end $$;
