-- #151: align the outer league-selection RPC with the Backtesting budget.
-- No function body, privileges, role settings or persisted selections change.
ALTER FUNCTION public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)
  SET statement_timeout TO '60s';
NOTIFY pgrst, 'reload schema';
