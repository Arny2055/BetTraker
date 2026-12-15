BEGIN;
DROP FUNCTION IF EXISTS public.betags_v52_read_period_markets(bigint,timestamptz);
DROP FUNCTION IF EXISTS public.betags_v52_read_window_stats(bigint,timestamptz,text,text);
DROP FUNCTION IF EXISTS betags_quant.period_report(bigint,timestamptz);
DROP FUNCTION IF EXISTS betags_quant.period_normal_quote(text,text,text);
DROP FUNCTION IF EXISTS betags_quant.fixture_window_stats(bigint,timestamptz,text,text);
DROP FUNCTION IF EXISTS betags_quant.team_window_stats(bigint,bigint,integer,timestamptz,timestamptz,boolean,text,text);
COMMIT;