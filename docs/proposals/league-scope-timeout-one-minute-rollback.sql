-- #151: restore the previous function-scoped limit.
-- No function body, privileges, role settings or persisted selections change.
ALTER FUNCTION public.sc_bt_league_scope(uuid,text,date,date,text,text,text,bigint,jsonb,integer,numeric)
  SET statement_timeout TO '30s';
NOTIFY pgrst, 'reload schema';
