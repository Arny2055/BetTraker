-- #148: restore the previous Backtesting function timeout.
ALTER FUNCTION public.sc_backtest_prices(uuid,date,date,text,integer)
  SET statement_timeout TO '25s';
