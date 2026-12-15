-- Rollback: primero restaurar index.html a la referencia V50; luego retirar exclusivamente V51.
BEGIN;
DROP FUNCTION IF EXISTS public.betags_v51_validate_market(text,text,numeric,date,date,bigint,integer,integer);
DROP FUNCTION IF EXISTS public.betags_v51_read_goal_markets(bigint,timestamptz);
DROP FUNCTION IF EXISTS betags_quant.validate_market(text,text,numeric,date,date,bigint,integer,integer);
DROP FUNCTION IF EXISTS betags_quant.market_report(bigint,timestamptz);
DROP FUNCTION IF EXISTS betags_quant.baseline_keys();
DROP FUNCTION IF EXISTS betags_quant.raw_quotes(jsonb,bigint);
DROP FUNCTION IF EXISTS betags_quant.normal_quote(text,text,text);
DROP FUNCTION IF EXISTS betags_quant.score_grid(double precision,double precision);
DROP FUNCTION IF EXISTS betags_quant.settle(text,text,numeric,integer,integer);
DROP SCHEMA betags_quant;
COMMIT;
