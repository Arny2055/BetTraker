-- Raise function-scoped statement_timeout on sc_bot_ev_filter (and sc_bt_league_scope)
-- because seed_and_enable/apply invoke sc_backtest_prices over multi-week ranges,
-- exceeding authenticated's default 8s timeout.

do $timeouts$
declare
  sig text;
begin
  foreach sig in array array[
    'public.sc_bot_ev_filter(uuid,text,boolean,integer,date,date,text,bigint)',
    'public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)'
  ] loop
    if to_regprocedure(sig) is not null then
      execute format('alter function %s set statement_timeout = %L', sig, '30s');
    end if;
  end loop;
end $timeouts$;

notify pgrst, 'reload schema';
