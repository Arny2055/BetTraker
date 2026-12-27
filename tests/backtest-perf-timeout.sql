-- Behavioral SQL test for 20261227015000_backtest_perf_and_timeout.sql
-- Designed for isolated disposable PostgreSQL databases (never run against production).
begin;

do $$
declare
  v_cfg text[];
  v_min timestamptz;
  v_t1 timestamptz := now() - interval '4 days';
  v_t2 timestamptz := now() - interval '2 days';
  v_kick timestamptz := now() - interval '1 day';
begin
  -- 1. Privilege boundaries on internal helpers
  assert not has_function_privilege('anon', 'scanner.archive_start_for(text,text)', 'EXECUTE');
  assert not has_function_privilege('authenticated', 'scanner.archive_start_for(text,text)', 'EXECUTE');
  assert not has_function_privilege('anon', 'scanner.r2_history_for_kicks(text,text[],timestamptz[],boolean)', 'EXECUTE');
  assert not has_function_privilege('authenticated', 'scanner.r2_history_for_kicks(text,text[],timestamptz[],boolean)', 'EXECUTE');

  -- 2. Function-level statement_timeout = 25s applied on sc_backtest_prices
  select proconfig into v_cfg
  from pg_proc
  where oid = 'public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure;
  assert 'statement_timeout=25s' = any(v_cfg), 'sc_backtest_prices must set statement_timeout=25s';

  -- 3. Patched sc_backtest_prices uses scanner.archive_start_for
  assert position('scanner.archive_start_for(b.model,house)' in pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure)) > 0,
    'sc_backtest_prices must use scanner.archive_start_for';

  -- 4. Functional check of archive_start_for with market_history rows
  insert into scanner.market_history(fid, lid, kick, market, price, book, seen, prob, lo, hi, cnt, observed, slot, in_window, model)
  values
    (-9910, 39, v_kick, 'O', 2.0, 'BookA', v_t1, 0.6, 1.8, 2.0, 2, v_t1, 60, true, 'geo_poisson_v1'),
    (-9910, 39, v_kick, 'O', 2.0, 'BookA', v_t2, 0.6, 1.8, 2.0, 2, v_t2, 60, true, 'geo_poisson_v1');

  v_min := scanner.archive_start_for('geo_poisson_v1', null);
  assert v_min <= v_t1, 'archive_start_for must return earliest observed timestamp';

  -- 5. Empty kicks returns 0 rows safely
  assert not exists (
    select 1 from scanner.r2_history_for_kicks('geo_poisson_v1', array['O'], '{}'::timestamptz[], false)
  ), 'Empty kicks array must return 0 rows';
end $$;

rollback;
