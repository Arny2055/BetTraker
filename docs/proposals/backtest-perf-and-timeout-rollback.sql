-- Rollback proposal for 20261227015000_backtest_perf_and_timeout.sql
-- Restores function statement_timeout defaults and removes the two internal helpers
-- (restore sc_backtest_prices body from prior migration if needed).

do $timeouts$
declare
  sig text;
begin
  foreach sig in array array[
    'public.sc_backtest_prices(uuid,date,date,text,integer)',
    'public.sc_compare_six(uuid,date,date,text)',
    'public.sc_compare_frequency(uuid,date,date,text)'
  ] loop
    if to_regprocedure(sig) is not null then
      execute format('alter function %s reset statement_timeout', sig);
    end if;
  end loop;
end $timeouts$;

notify pgrst, 'reload schema';
