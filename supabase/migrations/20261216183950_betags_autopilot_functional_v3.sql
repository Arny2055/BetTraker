DO $guard$ BEGIN
 IF md5(pg_get_functiondef('betags_autopilot.observe()'::regprocedure)) IS DISTINCT FROM '3d240782ece8f2e9be4428ebcbe4d1de' THEN RAISE EXCEPTION 'Supervisor changed concurrently'; END IF;
 IF has_schema_privilege('anon','betags_autopilot','USAGE') OR has_schema_privilege('authenticated','betags_autopilot','USAGE') THEN RAISE EXCEPTION 'Private schema access changed'; END IF;
END $guard$;
CREATE TABLE betags_autopilot.functional_health (
 check_name text PRIMARY KEY, checked_at timestamptz NOT NULL, state text NOT NULL, detail jsonb NOT NULL
);
CREATE TABLE betags_autopilot.functional_events (
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, check_name text NOT NULL, observed_at timestamptz NOT NULL, previous_state text, state text NOT NULL, detail jsonb NOT NULL
);
ALTER TABLE betags_autopilot.functional_health ENABLE ROW LEVEL SECURITY;
ALTER TABLE betags_autopilot.functional_events ENABLE ROW LEVEL SECURITY;
CREATE FUNCTION betags_autopilot.collect_functional() RETURNS TABLE(check_name text,state text,detail jsonb)
 LANGUAGE sql STABLE SECURITY INVOKER SET search_path='' AS $collect$
WITH t AS (SELECT statement_timestamp() AS ts),
scope AS MATERIALIZED (
 SELECT l.league_id,l.temporada_actual AS season,(l.estado='OPERATIVA_HEREDADA' OR public.betags_v22h4_dynamic_allowed(l.league_id,l.temporada_actual)) AS active,c.fetched_at
 FROM public.betags_v22a_leagues l LEFT JOIN public.betags_v1_season_cache c ON c.league_id=l.league_id AND c.season=l.temporada_actual WHERE l.plaza IS NOT NULL
),
upcoming AS MATERIALIZED (
 SELECT f.fixture_id,f.kickoff,f.league_id,f.season,f.home_id,f.away_id,
 EXISTS(SELECT 1 FROM public.betags_v1_prediction_log g WHERE g.fixture_id=f.fixture_id AND g.kickoff=f.kickoff AND g.league_id=f.league_id AND g.season=f.season AND g.home_id=f.home_id AND g.away_id=f.away_id AND g.model_version='GEO_V1_PROSPECTIVO') AS registered,
 o.id AS snapshot_id,o.provider_updated_at,o.captured_at
 FROM public.betags_v1_fixtures f JOIN scope s USING(league_id,season) CROSS JOIN t
 LEFT JOIN LATERAL (SELECT x.id,x.provider_updated_at,x.captured_at FROM public.betags_v1_odds_snapshots x WHERE x.fixture_id=f.fixture_id AND x.kickoff=f.kickoff AND x.provider_updated_at<=x.captured_at AND x.captured_at<=t.ts AND x.captured_at<f.kickoff-interval '5 minutes' ORDER BY x.captured_at DESC,x.id DESC LIMIT 1) o ON true
 WHERE s.active AND f.status='NS' AND f.kickoff>t.ts AND f.kickoff<=t.ts+interval '48 hours'
),
leagues AS (SELECT count(*) total,count(*) FILTER(WHERE active) active,count(*) FILTER(WHERE fetched_at IS NULL) missing,count(*) FILTER(WHERE fetched_at < t.ts-interval '72 hours') stale,count(*) FILTER(WHERE fetched_at>t.ts) future FROM scope CROSS JOIN t),
coverage AS (SELECT count(*) total,count(*) FILTER(WHERE NOT registered) missing_registered,count(*) FILTER(WHERE NOT registered AND kickoff<=t.ts+interval '6 hours') missing_6h,count(*) FILTER(WHERE snapshot_id IS NULL) missing_snapshot,count(*) FILTER(WHERE provider_updated_at<t.ts-interval '60 minutes') stale_quote,count(*) FILTER(WHERE kickoff<=t.ts+interval '6 hours' AND (snapshot_id IS NULL OR provider_updated_at<t.ts-interval '60 minutes')) quote_6h FROM upcoming CROSS JOIN t),
telegram AS (SELECT coalesce((SELECT enabled AND valid_until>t.ts FROM public.betags_v1_telegram_delivery_control WHERE singleton),false) enabled,(SELECT count(*) FROM public.betags_v1_telegram_dispatch d WHERE (d.estado='ENCOLADA' AND d.queued_at<t.ts-interval '120 seconds') OR (d.estado IN('AUTORIZADA','BLOQUEADA') AND d.queued_at<t.ts-interval '180 seconds')) stalled,(SELECT count(*) FROM public.betags_v1_telegram_deliveries WHERE estado IN ('FALLO','ENVIO_NO_CONFIRMADO') OR (estado='AUTORIZADO' AND claimed_at<t.ts-interval '180 seconds')) unresolved FROM t),
budget AS (SELECT c.daily_limit,(SELECT count(*) FROM public.betags_v1_refresh_auto_dispatch d WHERE (d.queued_at AT TIME ZONE 'UTC')::date=(t.ts AT TIME ZONE 'UTC')::date) dispatched, c.enabled AND c.valid_until>t.ts AS enabled,s.last_remaining FROM public.betags_v1_refresh_auto_control c CROSS JOIN public.betags_v1_season_auto_control s CROSS JOIN t WHERE c.singleton AND s.singleton),
bot AS (SELECT enabled AND valid_until>t.ts AS enabled,last_tick,last_state FROM public.betags_v23_bot_auto_control CROSS JOIN t WHERE singleton),
control AS (SELECT coalesce((SELECT enabled AND valid_until>t.ts AND last_error IS NULL FROM public.betags_v1_prediction_auto_control WHERE singleton),false) prediction,coalesce((SELECT enabled AND valid_until>t.ts FROM public.betags_v1_calendar_auto_control WHERE singleton),false) calendar FROM t)
SELECT 'league_scope' AS check_name, CASE WHEN active=total AND total>0 THEN 'OK' ELSE 'DEGRADED' END state,to_jsonb(leagues) detail FROM leagues UNION ALL
SELECT 'season_freshness',CASE WHEN missing+stale+future=0 AND total>0 THEN 'OK' ELSE 'DEGRADED' END,to_jsonb(leagues) FROM leagues UNION ALL
SELECT 'registered_models',CASE WHEN total=0 THEN 'IDLE' WHEN missing_6h>0 THEN 'DEGRADED' WHEN missing_registered>0 THEN 'PENDING' ELSE 'OK' END,to_jsonb(coverage) FROM coverage UNION ALL
SELECT 'quote_snapshot_freshness',CASE WHEN total=0 THEN 'IDLE' WHEN quote_6h>0 THEN 'DEGRADED' WHEN missing_snapshot+stale_quote>0 THEN 'PENDING' ELSE 'OK' END,to_jsonb(coverage) FROM coverage UNION ALL
SELECT 'telegram_delivery',CASE WHEN enabled AND stalled+unresolved=0 THEN 'OK' ELSE 'DEGRADED' END,to_jsonb(telegram) FROM telegram UNION ALL
SELECT 'season_refresh_budget',CASE WHEN NOT enabled OR last_remaining IS NULL OR last_remaining<=1000 THEN 'BLOCKED' WHEN dispatched>=daily_limit THEN 'LIMIT_REACHED' ELSE 'OK' END,to_jsonb(budget) FROM budget UNION ALL
SELECT 'bot_engine',CASE WHEN enabled AND last_tick>=t.ts-interval '5 minutes' AND last_state='OK' THEN 'OK' ELSE 'DEGRADED' END,to_jsonb(bot) FROM bot CROSS JOIN t UNION ALL
SELECT 'calendar_prediction_controls',CASE WHEN prediction AND calendar THEN 'OK' ELSE 'DEGRADED' END,to_jsonb(control) FROM control
$collect$;
REVOKE ALL ON FUNCTION betags_autopilot.collect_functional() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION betags_autopilot.observe_functional() RETURNS void LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $func$
DECLARE n integer; stamp timestamptz:=clock_timestamp();
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'No autorizado'; END IF;
 IF NOT pg_try_advisory_xact_lock(260032,902) THEN RETURN; END IF;
 WITH checks AS MATERIALIZED (SELECT * FROM betags_autopilot.collect_functional()),
 changes AS (INSERT INTO betags_autopilot.functional_events(check_name,observed_at,previous_state,state,detail)
 SELECT c.check_name,stamp,h.state,c.state,c.detail FROM checks c LEFT JOIN betags_autopilot.functional_health h USING(check_name)
 WHERE h.state IS DISTINCT FROM c.state RETURNING id)
 INSERT INTO betags_autopilot.functional_health(check_name,checked_at,state,detail)
 SELECT c.check_name,stamp,c.state,c.detail FROM checks c
 ON CONFLICT(check_name) DO UPDATE SET checked_at=excluded.checked_at,state=excluded.state,detail=excluded.detail;
 GET DIAGNOSTICS n=ROW_COUNT;
 IF n<>8 THEN RAISE EXCEPTION 'Controles funcionales incompletos: %',n; END IF;
 INSERT INTO betags_autopilot.functional_events(check_name,observed_at,previous_state,state,detail)
 SELECT 'functional_monitor',stamp,h.state,'OK',jsonb_build_object('checks',n)
 FROM (SELECT 1) z LEFT JOIN betags_autopilot.functional_health h ON h.check_name='functional_monitor' WHERE h.state IS DISTINCT FROM 'OK';
 INSERT INTO betags_autopilot.functional_health(check_name,checked_at,state,detail) VALUES('functional_monitor',stamp,'OK',jsonb_build_object('checks',n))
 ON CONFLICT(check_name) DO UPDATE SET checked_at=excluded.checked_at,state=excluded.state,detail=excluded.detail;
END $func$;
REVOKE ALL ON FUNCTION betags_autopilot.observe_functional() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION betags_autopilot.observe()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
if not pg_try_advisory_xact_lock(260032,901) then return; end if;
with expected(name,max_minutes) as (values
('betags-v23-telegram-minute',5),('betags-v23-telegram-settlement',5),('betags-radar-bot-cache',5),('betags-v1-director',65),('betags-v23-live-score-minute',5),('betags-v22-smart-odds',15),('betags-v23-expansion-activation',15),('betags-v23-expansion-repair',15),('betags-v23-independent-season-import',15),('betags-v23-results-five-minute',15),
('betags_v17d2_piloto',5),('betags_v22e1_observacion',65),('betags_v22e2_semanal',10140),('betags-calendar-live-guarded',15),('betags-radar-preview-cache',15),('betags-v23-auto-freeze',5),('betags-v24-close-rejected-refresh',15),('betags-v47-recover-historical-odds',15),('betags-v49-feature-history',65),('betags-v49-fixture-statistics',35),('betags-v58-shadow-candidates',35),('betags-v60-arbitrage-minute',5),('betags-v61-odds-drop-minute',5),('betags-v62-close-rejected-calendar',15),('betags-v63-live-goals-readonly',5),('betags-v65-live-odds',5),('betags-autopilot-observe',5)),
checks as (
select coalesce(v.name,j.jobname) jobname,s.last_success,case when j.jobid is null then 'MISSING' when not j.active then 'DISABLED' when v.name is null then 'UNCLASSIFIED' when s.last_success is null or s.last_success < now()-make_interval(mins=>v.max_minutes) then 'STALE' else 'OK' end state
from expected v full join cron.job j on j.jobname=v.name
left join lateral (select max(r.end_time) last_success from cron.job_run_details r where r.jobid=j.jobid and r.status='succeeded' and r.end_time>=now()-interval '8 days') s on true
where v.name is not null or j.jobname like 'betags%'
), changes as (insert into betags_autopilot.events(job_name,state) select c.jobname,c.state from checks c left join betags_autopilot.health h on h.job_name=c.jobname where h.state is distinct from c.state returning id)
insert into betags_autopilot.health(job_name,checked_at,last_success,state) select jobname,now(),last_success,state from checks on conflict(job_name) do update set checked_at=excluded.checked_at,last_success=excluded.last_success,state=excluded.state;
IF NOT EXISTS(SELECT 1 FROM betags_autopilot.functional_health WHERE check_name='functional_monitor' AND checked_at>clock_timestamp()-interval '5 minutes') THEN
 BEGIN
  PERFORM betags_autopilot.observe_functional();
 EXCEPTION WHEN OTHERS THEN
  INSERT INTO betags_autopilot.functional_events(check_name,observed_at,previous_state,state,detail)
  SELECT 'functional_monitor',clock_timestamp(),h.state,'ERROR',jsonb_build_object('sqlstate',SQLSTATE)
  FROM (SELECT 1) z LEFT JOIN betags_autopilot.functional_health h ON h.check_name='functional_monitor' WHERE h.state IS DISTINCT FROM 'ERROR';
  INSERT INTO betags_autopilot.functional_health(check_name,checked_at,state,detail) VALUES('functional_monitor',clock_timestamp(),'ERROR',jsonb_build_object('sqlstate',SQLSTATE))
  ON CONFLICT(check_name) DO UPDATE SET checked_at=excluded.checked_at,state=excluded.state,detail=excluded.detail;
 END;
END IF;
end; $function$;
SELECT betags_autopilot.observe_functional();
