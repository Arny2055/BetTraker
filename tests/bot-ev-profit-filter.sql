-- Behavioral SQL test for 20261227050000_bot_ev_range_profit_filter.sql
-- Designed for isolated disposable PostgreSQL databases (never run against production).
begin;

do $$
declare
  v_bot public.sc_bots%rowtype;
  v_sig text;
  v_cutoff timestamptz := now() - interval '1 day';
begin
  -- 1. Privilege boundaries
  assert not has_table_privilege('anon', 'scanner.bot_ev_filter', 'SELECT');
  assert not has_table_privilege('authenticated', 'scanner.bot_ev_filter', 'SELECT');
  assert not has_function_privilege('anon', 'public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint)', 'EXECUTE');
  assert has_function_privilege('authenticated', 'public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint)', 'EXECUTE');
  assert not has_function_privilege('authenticated', 'scanner.ev_range_silent(public.sc_bots,text,numeric)', 'EXECUTE');

  -- 2. Canonical EV bucket boundary parity with btIntervalGroups
  assert scanner.ev_bucket_key(null) is null;
  assert scanner.ev_bucket_key(-30.001) = 'lt_-30';
  assert scanner.ev_bucket_key(-30) = '-30_-20';
  assert scanner.ev_bucket_key(-0.001) = '-3_0';
  assert scanner.ev_bucket_key(0) = '0_3';
  assert scanner.ev_bucket_key(2.999) = '0_3';
  assert scanner.ev_bucket_key(3) = '3_5';
  assert scanner.ev_bucket_key(5) = '5_10';
  assert scanner.ev_bucket_key(10) = '10_15';
  assert scanner.ev_bucket_key(15) = '15_20';
  assert scanner.ev_bucket_key(20) = '20_30';
  assert scanner.ev_bucket_key(30) = 'gte_30';

  -- Ensure entry_kick/eval_state exist in seeded replay context (rolled back cleanly)
  alter table public.sc_picks add column if not exists entry_kick timestamptz default now(),
    add column if not exists eval_state text not null default 'eligible';

  insert into auth.users(id, email) values ('00000000-0000-0000-0000-000000000077', 'ev@example.invalid') on conflict do nothing;
  insert into public.sc_bots(id, owner, name, leagues, markets, pmin, pmax, omin, omax, emin, emax, mode, scan_mode, scan_hours, active)
  values ('00000000-0000-0000-0000-000000000771', '00000000-0000-0000-0000-000000000077', 'EV Bot', array[39], array['O'], 50, 90, 1.5, 4, 0, 200, 'all', 'window24', '{}'::int[], false);

  select * into v_bot from public.sc_bots where id = '00000000-0000-0000-0000-000000000771';
  v_sig := md5(to_jsonb(v_bot)::text);

  -- 3. Disabled by default -> never silences
  assert not scanner.ev_range_silent(v_bot, v_bot.model, 7.5), 'Disabled filter must not silence';

  -- 4. Enabled with Backtesting seed:
  --    5_10 has 29 seed signals (+5.0 net) -> still silent (<30) until 1 live pick after cutoff arrives!
  --    10_15 has 30 seed signals (+2.0 net) -> active immediately!
  --    0_3 has 35 seed signals (-1.0 net) -> silent (non-positive profit)!
  insert into scanner.bot_ev_filter(bot, enabled, min_sample, seed_model, seed_signature, seed_cutoff, seed_buckets)
  values (
    v_bot.id, true, 30, v_bot.model, v_sig, v_cutoff,
    '{"5_10":{"n":29,"net":5.0},"10_15":{"n":30,"net":2.0},"0_3":{"n":35,"net":-1.0}}'::jsonb
  );

  assert scanner.ev_range_silent(v_bot, v_bot.model, 7.5), '5_10 with 29 signals must be silent (<30)';
  assert not scanner.ev_range_silent(v_bot, v_bot.model, 12.0), '10_15 with 30 signals & +2.0 net must pass';
  assert scanner.ev_range_silent(v_bot, v_bot.model, 1.5), '0_3 with negative profit must be silent';
  assert scanner.ev_range_silent(v_bot, v_bot.model, null), 'NULL EV must be silent when filter is enabled';

  -- 5. Add 1 pre-cutoff pick (must NOT double-count) and 1 post-cutoff pick (brings 5_10 to 30!)
  insert into public.sc_leagues(id, name, country, season, rank, active, loaded)
  values (39, 'Test League', 'Test', 2026, 1, true, now())
  on conflict (id) do update set active = true, season = 2026;

  insert into public.sc_games(id, lid, season, kick, status, h, a, home, away, hg, ag)
  values
    (-9951, 39, 2026, v_cutoff - interval '2 hours', 'FT', -951, -952, 'A', 'B', 2, 1),
    (-9952, 39, 2026, v_cutoff + interval '2 hours', 'FT', -953, -954, 'C', 'D', 2, 1);

  insert into public.sc_picks(bot, fid, market, price, book, prob, ev, seen, rules, profit, entry_kick, eval_state)
  values (v_bot.id, -9951, 'O', 2.0, 'BookA', 0.54, 8.0, v_cutoff - interval '3 hours', jsonb_build_object('model', v_bot.model), 1.0, v_cutoff - interval '2 hours', 'eligible');

  assert scanner.ev_range_silent(v_bot, v_bot.model, 7.5), 'Pre-cutoff pick must NOT double-count on top of seed';

  insert into public.sc_picks(bot, fid, market, price, book, prob, ev, seen, rules, profit, entry_kick, eval_state)
  values (v_bot.id, -9952, 'O', 2.0, 'BookA', 0.54, 8.0, v_cutoff + interval '1 hour', jsonb_build_object('model', v_bot.model), 1.0, v_cutoff + interval '2 hours', 'eligible');

  assert not scanner.ev_range_silent(v_bot, v_bot.model, 7.5), 'Post-cutoff pick brings 5_10 to 30 signals & +6.0 net -> must pass!';
end $$;

rollback;
