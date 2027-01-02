-- #148: scoped Backtesting query timeout; no global or role setting changes.
ALTER FUNCTION public.sc_backtest_prices(uuid,date,date,text,integer)
  SET statement_timeout TO '60s';
