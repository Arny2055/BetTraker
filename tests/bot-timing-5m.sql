-- Behavioral SQL verification for 20261226234500_bot_specific_hours_5m.sql
-- Designed for isolated disposable PostgreSQL databases (never run against production).
begin;

do $$
declare
  v_err text;
  v_ok boolean;
  v_kick timestamptz := now() + interval '3 minutes';
  v_target timestamptz := v_kick - interval '5 minutes';
  v_req timestamptz := v_kick - interval '4 minutes 30 seconds';
  v_fin timestamptz := v_kick - interval '4 minutes';
  v_hist_kick timestamptz := now() - interval '2 days';
  v_hist_target timestamptz := v_hist_kick - interval '5 minutes';
  v_hist_req timestamptz := v_hist_kick - interval '4 minutes 30 seconds';
  v_hist_fin timestamptz := v_hist_kick - interval '4 minutes';
  v_hist_obs timestamptz := v_hist_kick - interval '3 minutes';
begin
  -- 1. Helper mapping: scanner.scan_hours_slots
  assert scanner.scan_hours_slots(array[48, 24, 12, 6, 3, 1, 0]) = array[2880, 1440, 720, 360, 180, 60, 5],
    'Expected canonical descending minute slots including 5';
  assert scanner.scan_hours_slots(array[0]) = array[5], '0 must map to 5 minutes';
  assert scanner.scan_hours_slots(array[0, 3, 0]) = array[180, 5], 'Must deduplicate and sort';
  assert scanner.scan_hours_slots('{}'::int[]) = '{}'::int[], 'Empty array must map to empty array';
  assert scanner.scan_hours_slots(null) = '{}'::int[], 'NULL must map to empty array';

  -- 2. Security: internal helpers must not be executable by anon or authenticated
  assert not has_function_privilege('anon', 'scanner.scan_hours_slots(integer[])', 'EXECUTE'),
    'anon must not execute scanner.scan_hours_slots';
  assert not has_function_privilege('authenticated', 'scanner.scan_hours_slots(integer[])', 'EXECUTE'),
    'authenticated must not execute scanner.scan_hours_slots';
  assert not has_function_privilege('anon', 'scanner.history_slot_match(integer[],integer,integer,timestamptz,timestamptz,timestamptz)', 'EXECUTE'),
    'anon must not execute scanner.history_slot_match';
  assert not has_function_privilege('authenticated', 'scanner.history_slot_match(integer[],integer,integer,timestamptz,timestamptz,timestamptz)', 'EXECUTE'),
    'authenticated must not execute scanner.history_slot_match';

  -- 3. Constraint: valid_bot_schedule accepts 0 alone and all 7 slots
  insert into auth.users(id, email)
  values ('00000000-0000-0000-0000-000000000001', 'test-5m@example.invalid')
  on conflict (id) do nothing;

  insert into public.sc_bots(id, owner, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, scan_mode, scan_hours, active)
  values
    ('00000000-0000-0000-0000-000000000501', '00000000-0000-0000-0000-000000000001', 'Bot 5m only', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'hours', array[0], false),
    ('00000000-0000-0000-0000-000000000502', '00000000-0000-0000-0000-000000000001', 'Bot all 7', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'hours', array[48,24,12,6,3,1,0], false),
    ('00000000-0000-0000-0000-000000000503', '00000000-0000-0000-0000-000000000001', 'Bot 1h only', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'hours', array[1], false),
    ('00000000-0000-0000-0000-000000000504', '00000000-0000-0000-0000-000000000001', 'Bot window24', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'window24', '{}'::int[], false);

  update public.sc_bots set active = true
  where id in (
    '00000000-0000-0000-0000-000000000501',
    '00000000-0000-0000-0000-000000000502',
    '00000000-0000-0000-0000-000000000503',
    '00000000-0000-0000-0000-000000000504'
  );

  -- Invalid: literal 5 (not allowed, 5 min is encoded as 0)
  v_ok := false;
  begin
    insert into public.sc_bots(id, owner, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, scan_mode, scan_hours, active)
    values ('00000000-0000-0000-0000-000000000599', '00000000-0000-0000-0000-000000000001', 'Bad 5', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'hours', array[5], false);
  exception when check_violation then
    v_ok := true;
  end;
  assert v_ok, 'scan_hours = {5} must be rejected by valid_bot_schedule';

  -- Invalid: window24 with non-empty scan_hours
  v_ok := false;
  begin
    insert into public.sc_bots(id, owner, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, scan_mode, scan_hours, active)
    values ('00000000-0000-0000-0000-000000000598', '00000000-0000-0000-0000-000000000001', 'Bad mode', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'window24', array[0], false);
  exception when check_violation then
    v_ok := true;
  end;
  assert v_ok, 'window24 with scan_hours = {0} must be rejected';

  -- 4. History slot matcher: post-migration (slot=5) and pre-migration (slot IS NULL)
  insert into public.sc_leagues(id, name, country, season, rank, active, loaded)
  values (39, 'Test League', 'Test', 2026, 1, true, now())
  on conflict (id) do update set active = true, season = 2026;

  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values
    (-9501, 39, 2026, v_hist_kick, 'FT', -901, -902, 'HomeA', 'AwayA', 2, 1),
    (-9502, 39, 2026, v_hist_kick, 'FT', -903, -904, 'HomeB', 'AwayB', 2, 1),
    (-9503, 39, 2026, v_hist_kick, 'FT', -905, -906, 'HomeC', 'AwayC', 2, 1);

  insert into scanner.odds_checks(fid, kickoff, minutes_before, target, requested, finished, evaluated_at, error, quotes)
  values
    -- Pre-migration valid 5m capture (evaluated_at is null)
    (-9501, v_hist_kick, 5, v_hist_target, v_hist_req, v_hist_fin, null, null, '[{"market":"O","price":2.1}]'::jsonb),
    -- Post-migration already-evaluated 5m capture (evaluated_at is not null)
    (-9502, v_hist_kick, 5, v_hist_target, v_hist_req, v_hist_fin, v_hist_obs, null, '[{"market":"O","price":2.1}]'::jsonb),
    -- Errored 5m capture
    (-9503, v_hist_kick, 5, v_hist_target, v_hist_req, v_hist_fin, null, 'Outside closing window', null);

  -- Post-migration explicit slot=5
  assert scanner.history_slot_match(array[0], 5, -9502, v_hist_kick, v_hist_fin, v_hist_obs), 'slot=5 must match [0]';
  assert scanner.history_slot_match(array[3, 0], 5, -9502, v_hist_kick, v_hist_fin, v_hist_obs), 'slot=5 must match [3,0]';
  assert not scanner.history_slot_match(array[1], 5, -9502, v_hist_kick, v_hist_fin, v_hist_obs), 'slot=5 must not match [1]';
  assert not scanner.history_slot_match(array[0], 60, -9502, v_hist_kick, v_hist_fin, v_hist_obs), 'slot=60 must not match [0]';

  -- Pre-migration fallback when slot is null
  assert scanner.history_slot_match(array[0], null, -9501, v_hist_kick, v_hist_fin, v_hist_obs),
    'Pre-migration 5m capture with slot=NULL must match [0]';
  assert not scanner.history_slot_match(array[1], null, -9501, v_hist_kick, v_hist_fin, v_hist_obs),
    'Pre-migration 5m capture must not match [1]';
  assert not scanner.history_slot_match(array[0], null, -9502, v_hist_kick, v_hist_fin, v_hist_obs),
    'Already-evaluated 5m capture must NOT double-match via slot=NULL fallback';
  assert not scanner.history_slot_match(array[0], null, -9503, v_hist_kick, v_hist_fin, v_hist_obs),
    'Errored 5m capture must NOT match';
  assert not scanner.history_slot_match(array[0], null, -9501, v_hist_kick, v_hist_fin, v_hist_target + interval '11 minutes'),
    'Observation outside 10-minute grace window must NOT match';

  -- 5. Verify patched scanner.scan() definition contains 5 in fresh_checks and scan_hours_slots
  assert position('and c.minutes_before in (2880,1440,720,360,180,60,5)' in pg_get_functiondef('scanner.scan()'::regprocedure)) > 0,
    'scanner.scan() must include minutes_before=5 in fresh_checks';
  assert position('c.minutes_before=any(scanner.scan_hours_slots(b.scan_hours))' in pg_get_functiondef('scanner.scan()'::regprocedure)) > 0,
    'scanner.scan() must match via scanner.scan_hours_slots';
  assert position('scanner.history_slot_match(b.scan_hours,h.slot,h.fid,h.kick,h.seen,h.observed)' in pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure)) > 0,
    'public.sc_backtest_prices must use scanner.history_slot_match';

  -- 6. Verify live scanner.scan() execution on a 5-minute capture
  -- Ensure columns from upstream migrations skipped in seeded replay exist inside this rolled-back transaction
  alter table public.sc_bots add column if not exists bookmaker text;
  alter table scanner.odds_checks add column if not exists book_prices jsonb;
  alter table scanner.market_history add column if not exists home_n bigint, add column if not exists away_n bigint;

  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (-9510, 39, 2026, v_kick, 'NS', -911, -912, 'LiveHome', 'LiveAway', null, null);
  -- Give both teams 4 prior FT matches so sc_board computes probs (hn>=4, an>=4)
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  select -9600 - i, 39, 2026, now() - (i || ' days')::interval, 'FT', -911, -999, 'LiveHome', 'Opp', 2, 1
  from generate_series(1, 4) i;
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  select -9700 - i, 39, 2026, now() - (i || ' days')::interval, 'FT', -998, -912, 'Opp', 'LiveAway', 1, 2
  from generate_series(1, 4) i;

  insert into scanner.odds_checks(fid, kickoff, minutes_before, target, requested, finished, evaluated_at, error, quotes)
  values (-9510, v_kick, 5, v_target, v_req, v_fin, null, null, '[{"market":"O","price":2.20,"book":"TestBook"}]'::jsonb);

  insert into public.sc_prices(fid, market, price, book, seen)
  values (-9510, 'O', 2.20, 'TestBook', v_fin);

  perform scanner.scan();

  assert (select evaluated_at is not null from scanner.odds_checks where fid = -9510 and kickoff = v_kick and minutes_before = 5),
    'scanner.scan() must stamp evaluated_at on minutes_before=5 check';
  assert exists (
    select 1 from scanner.market_history where fid = -9510 and market = 'O' and slot = 5
  ), 'scanner.scan() must record slot=5 in scanner.market_history';
  assert exists (
    select 1 from public.sc_picks where bot = '00000000-0000-0000-0000-000000000501' and fid = -9510 and market = 'O'
  ), 'Bot configured with 5 min only (scan_hours={0}) must create a pick';
  assert exists (
    select 1 from public.sc_picks where bot = '00000000-0000-0000-0000-000000000502' and fid = -9510 and market = 'O'
  ), 'Bot configured with all 7 slots must create a pick';
  assert not exists (
    select 1 from public.sc_picks where bot = '00000000-0000-0000-0000-000000000503' and fid = -9510 and market = 'O'
  ), 'Bot configured with 1h only must NOT fire on 5m capture';
  assert not exists (
    select 1 from public.sc_picks where bot = '00000000-0000-0000-0000-000000000504' and fid = -9510 and market = 'O'
  ), 'window24 bot must NOT fire inside 5m before kickoff';

  -- Add a fresh 5m bot AFTER evaluated_at was stamped and verify scan() does NOT re-evaluate the already-consumed 5m check
  insert into public.sc_bots(id, owner, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, scan_mode, scan_hours, active)
  values ('00000000-0000-0000-0000-000000000505', '00000000-0000-0000-0000-000000000001', 'Bot 5m late', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'hours', array[0], false);
  update public.sc_bots set active = true where id = '00000000-0000-0000-0000-000000000505';

  perform scanner.scan();

  assert not exists (
    select 1 from public.sc_picks where bot = '00000000-0000-0000-0000-000000000505' and fid = -9510 and market = 'O'
  ), 'Already-evaluated 5m capture must only be evaluated once';
end $$;

rollback;
