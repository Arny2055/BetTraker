-- Behavioral SQL test for 20261227003500_match_prematch_and_frequency_rpc.sql
-- Designed for isolated disposable PostgreSQL databases (never run against production).
begin;

do $$
declare
  v_kick timestamptz := now() - interval '30 minutes';
  v_future_kick timestamptz := now() + interval '4 hours';
  v_pre_at timestamptz := v_kick - interval '5 minutes';
  v_post_at timestamptz := v_kick + interval '10 minutes';
  v_res jsonb;
  v_res_cons jsonb;
  v_ns_res jsonb;
begin
  -- 1. Privilege boundaries
  assert not has_function_privilege('anon', 'public.sc_match_prematch(integer)', 'EXECUTE'),
    'anon must not execute public.sc_match_prematch';
  assert has_function_privilege('authenticated', 'public.sc_match_prematch(integer)', 'EXECUTE'),
    'authenticated must execute public.sc_match_prematch';
  assert not has_function_privilege('anon', 'scanner.match_prematch_snapshot(integer,boolean)', 'EXECUTE');
  assert not has_function_privilege('authenticated', 'scanner.match_prematch_snapshot(integer,boolean)', 'EXECUTE');
  assert not has_function_privilege('anon', 'scanner.match_frequency_snapshot(integer,timestamptz)', 'EXECUTE');
  assert not has_function_privilege('authenticated', 'scanner.match_frequency_snapshot(integer,timestamptz)', 'EXECUTE');

  -- Ensure market_history has home_n/away_n in seeded replay context (rolled back cleanly)
  alter table scanner.market_history add column if not exists home_n bigint, add column if not exists away_n bigint;

  insert into public.sc_leagues(id, name, country, season, rank, active, loaded)
  values (39, 'Test League', 'Test', 2026, 1, true, now())
  on conflict (id) do update set active = true, season = 2026;

  -- Seed 4 prior FT matches for home (-9801) at home and 4 prior FT matches for away (-9802) away,
  -- plus 1 POST-kickoff FT match that MUST be excluded (no future leakage).
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  select -9810 - i, 39, 2026, v_kick - (i || ' days')::interval, 'FT', -9801, -9890, 'HomeX', 'Opp', 2, 1
  from generate_series(1, 4) i;
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  select -9820 - i, 39, 2026, v_kick - (i || ' days')::interval, 'FT', -9891, -9802, 'Opp', 'AwayY', 1, 2
  from generate_series(1, 4) i;
  -- Post-kickoff match with 0-0 that must NEVER leak into pre-kickoff frequency snapshot
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (-9830, 39, 2026, v_kick + interval '1 minute', 'FT', -9801, -9890, 'HomeX', 'Opp', 0, 0);

  -- Started before the target, but its final score is not evidence known at target kickoff.
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values (-9831, 39, 2026, v_kick - interval '1 minute', 'FT', -9801, -9890, 'HomeX', 'Opp', 0, 0);

  -- Target started (live 2H) match and target upcoming (NS) match
  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values
    (-9800, 39, 2026, v_kick, '2H', -9801, -9802, 'HomeX', 'AwayY', 1, 0),
    (-9805, 39, 2026, v_future_kick, 'NS', -9801, -9802, 'HomeX', 'AwayY', null, null);

  -- Pre-kickoff odds_checks capture (without frequency_snapshot to test computed fallback + quotes)
  insert into scanner.odds_checks(fid, kickoff, minutes_before, target, requested, finished, error, quotes)
  values (-9800, v_kick, 5, v_pre_at, v_pre_at, v_pre_at, null,
    '[{"market":"1","price":2.05,"book":"BookA"},{"market":"O","price":1.85,"book":"BookB"}]'::jsonb);

  -- Pre-kickoff market_history rows for geo_poisson_v1 and consensus_v1
  insert into scanner.market_history(fid, lid, kick, market, price, book, seen, prob, lo, hi, cnt, observed, slot, in_window, model, home_n, away_n)
  values
    (-9800, 39, v_kick, '1', 2.05, 'BookA', v_pre_at, 0.54, 1.80, 3.20, 3, v_pre_at, 5, false, 'geo_poisson_v1', 4, 4),
    (-9800, 39, v_kick, 'O', 1.85, 'BookB', v_pre_at, 0.62, 1.85, 2.00, 2, v_pre_at, 5, false, 'geo_poisson_v1', 4, 4),
    (-9800, 39, v_kick, '1', 2.05, 'BookA', v_pre_at, 0.58, 1.80, 3.20, 3, v_pre_at, 5, false, 'consensus_v1', 4, 4);

  -- 2. Live match without consensus permission
  v_res := scanner.match_prematch_snapshot(-9800, false);
  assert v_res is not null, 'Must return snapshot for existing fixture';
  assert (v_res -> 'models' -> 'geo_poisson_v1' -> 'probs' ->> '1')::numeric = 0.54,
    'Must preserve frozen geo_poisson_v1 probability for started match';
  assert not ((v_res -> 'models') ? 'consensus_v1'),
    'consensus_v1 must be hidden when allow_consensus = false';
  assert (v_res -> 'prices' -> '1' ->> 0)::numeric = 2.05,
    'Must return last pre-kickoff quote';
  assert v_res ->> 'frequency_source' = 'no_evidence',
    'Never reconstruct a historical frequency snapshot without a frozen capture';
  assert v_res -> 'frequency_snapshot' = 'null'::jsonb;
  assert v_res -> 'frequency_bayes' = 'null'::jsonb;
  assert v_res -> 'frequency_at' = 'null'::jsonb;

  -- A genuine frozen capture retains the original counts even if later results appear.
  update scanner.odds_checks set frequency_snapshot =
    jsonb_build_object('version',2,'at',v_pre_at,'scopes',jsonb_build_object(
      'home_venue',jsonb_build_object('n',4,'counts',jsonb_build_object('1',4,'X',0,'2',0,'O',4,'U',0,'Y',4,'N',0)),
      'away_venue',jsonb_build_object('n',4,'counts',jsonb_build_object('1',0,'X',0,'2',4,'O',4,'U',0,'Y',4,'N',0)),
      'league',jsonb_build_object('n',8,'counts',jsonb_build_object('1',4,'X',0,'2',4,'O',8,'U',0,'Y',8,'N',0))
    ))
  where fid = -9800 and kickoff = v_kick;
  v_res := scanner.match_prematch_snapshot(-9800, false);
  assert v_res ->> 'frequency_source' = 'captured';
  assert (v_res -> 'frequency_snapshot' -> 'scopes' -> 'home_venue' ->> 'n')::int = 4;
  assert (v_res -> 'frequency_bayes' ->> 'O')::numeric > 0.5;

  -- 3. Live match WITH consensus permission
  v_res_cons := scanner.match_prematch_snapshot(-9800, true);
  assert (v_res_cons -> 'models' -> 'consensus_v1' -> 'probs' ->> '1')::numeric = 0.58,
    'consensus_v1 must appear when allow_consensus = true';

  -- 4. Upcoming NS match returns computed frequencies without scanning market_history
  v_ns_res := scanner.match_prematch_snapshot(-9805, false);
  assert v_ns_res ->> 'status' = 'NS';
  assert v_ns_res ->> 'frequency_source' = 'computed_current';
  assert v_ns_res -> 'models' = '{}'::jsonb, 'NS match leaves Poisson models to sc_board';
  assert (v_ns_res -> 'frequency_bayes' ->> '1')::numeric between 0 and 1,
    'NS match must return valid Bayesian frequency probability';
end $$;

rollback;
