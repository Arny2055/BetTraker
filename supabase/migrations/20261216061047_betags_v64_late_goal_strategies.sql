
CREATE FUNCTION betags_live_goals.late_candidates(h integer,a integer,m integer,lh double precision,la double precision)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE ps jsonb; v jsonb; out_rows jsonb:='[]'::jsonb; p double precision;
BEGIN
 IF m NOT BETWEEN 70 AND 80 THEN RETURN '[]'::jsonb; END IF;
 ps:=betags_live_goals.probabilities(h,a,m,lh,la);
 IF ps IS NULL THEN RETURN '[]'::jsonb; END IF;
 IF h+a<=6 THEN
  v:=ps->(h+a); p:=(v->>'over')::double precision;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('strategy','ONE_MORE_GOAL','market','OU','line',h+a+0.5,'selection','OVER','probability',p,'fair_odds',CASE WHEN p>0 THEN 1/p ELSE null END,'odds',null,'ev',null,'value_status','SIN_CUOTA_LIVE'));
 END IF;
 IF (h>0 AND a=0) OR (a>0 AND h=0) THEN
  p:=(ps->7->>'yes')::double precision;
  out_rows:=out_rows||jsonb_build_array(jsonb_build_object('strategy','BTTS_YES','market','BTTS','line',null,'selection','YES','probability',p,'fair_odds',CASE WHEN p>0 THEN 1/p ELSE null END,'odds',null,'ev',null,'value_status','SIN_CUOTA_LIVE'));
 END IF;
 RETURN out_rows;
END $fn$;
REVOKE ALL ON FUNCTION betags_live_goals.late_candidates(integer,integer,integer,double precision,double precision) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION betags_live_goals.evaluate()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
WITH active AS MATERIALIZED (
 SELECT f.fixture_id,f.kickoff,f.league_id,f.league_name,f.season,f.home_id,f.away_id,f.home_team,f.away_team,f.home_goals,f.away_goals,f.status
 FROM public.betags_v1_fixtures f
 JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season
 WHERE f.kickoff BETWEEN now()-interval '3 hours' AND now()
 AND f.status IN ('1H','2H','HT','LIVE','ET','BT','P','SUSP','INT')
 AND l.plaza IS NOT NULL
 AND (l.estado IN ('OPERATIVA_HEREDADA','OPERATIVA') OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts v WHERE v.fixture_id=f.fixture_id)
), data AS MATERIALIZED (
 SELECT f.*, c.fetched_at observed_at,c.x,
 p.id prediction_id,p.lambda_home,p.lambda_away,
 CASE WHEN c.x#>>'{fixture,status,elapsed}' ~ '^[0-9]{1,2}$' THEN (c.x#>>'{fixture,status,elapsed}')::integer END AS minute
 FROM active f
 LEFT JOIN LATERAL (
 SELECT cc.fetched_at, (array_agg(x))[1] x
 FROM public.betags_v1_calendar_cache cc
 CROSS JOIN LATERAL jsonb_array_elements(CASE WHEN jsonb_typeof(cc.payload->'response')='array' THEN cc.payload->'response' ELSE '[]'::jsonb END) x
 WHERE cc.day BETWEEN (f.kickoff AT TIME ZONE 'UTC')::date-1 AND (f.kickoff AT TIME ZONE 'UTC')::date+1
 AND cc.fetched_at BETWEEN greatest(f.kickoff,now()-interval '12 minutes') AND now()
 AND x#>>'{fixture,id}'=f.fixture_id::text
 GROUP BY cc.fetched_at,cc.day
 HAVING count(*)=1
 ORDER BY cc.fetched_at DESC,cc.day DESC LIMIT 1
 ) c ON true
 LEFT JOIN LATERAL (
 SELECT pp.id,pp.lambda_home,pp.lambda_away
 FROM public.betags_v1_prediction_log pp
 WHERE pp.fixture_id=f.fixture_id AND pp.kickoff=f.kickoff AND pp.league_id=f.league_id AND pp.season=f.season
 AND pp.home_id=f.home_id AND pp.away_id=f.away_id AND pp.generated_at<=c.fetched_at AND pp.generated_at<f.kickoff
 AND pp.cutoff<=pp.generated_at AND pp.latest_input_kickoff<f.kickoff
 AND pp.source_kind='API_FOOTBALL' AND pp.model_version='GEO_V1_PROSPECTIVO'
 AND pp.lambda_home>0 AND pp.lambda_home<=20 AND pp.lambda_away>0 AND pp.lambda_away<=20
 ORDER BY pp.generated_at DESC,pp.id DESC LIMIT 1
 ) p ON true
), checked AS MATERIALIZED (
 SELECT d.*,CASE
 WHEN d.observed_at IS NULL THEN 'SIN_MARCADOR_RECIENTE'
 WHEN d.x#>>'{fixture,timestamp}' IS DISTINCT FROM extract(epoch FROM d.kickoff)::bigint::text
 OR d.x#>>'{teams,home,id}' IS DISTINCT FROM d.home_id::text
 OR d.x#>>'{teams,away,id}' IS DISTINCT FROM d.away_id::text
 OR d.x#>>'{league,id}' IS DISTINCT FROM d.league_id::text
 OR d.x#>>'{league,season}' IS DISTINCT FROM d.season::text
 OR d.x#>>'{fixture,status,short}' IS DISTINCT FROM d.status
 OR d.home_goals IS NULL OR d.away_goals IS NULL
 OR d.home_goals NOT BETWEEN 0 AND 30 OR d.away_goals NOT BETWEEN 0 AND 30
 OR d.x#>>'{goals,home}' IS DISTINCT FROM d.home_goals::text
 OR d.x#>>'{goals,away}' IS DISTINCT FROM d.away_goals::text THEN 'DATOS_NO_CONCILIADOS'
 WHEN d.minute IS NULL OR NOT ((d.status='1H' AND d.minute BETWEEN 1 AND 45) OR (d.status='2H' AND d.minute BETWEEN 46 AND 89))
 OR coalesce(d.x#>>'{fixture,status,extra}','0') NOT IN ('0','') THEN 'FASE_NO_ADMITIDA'
 WHEN d.status<>'2H' OR d.minute NOT BETWEEN 70 AND 80 THEN 'FUERA_VENTANA_70_80'
 WHEN d.observed_at<now()-interval '60 seconds' THEN 'MARCADOR_NO_APTO_LIVE'
 WHEN d.prediction_id IS NULL THEN 'SIN_MODELO_PREVIO'
 WHEN jsonb_array_length(betags_live_goals.late_candidates(d.home_goals,d.away_goals,d.minute,d.lambda_home,d.lambda_away))=0 THEN 'SIN_MERCADO_OBJETIVO'
 ELSE 'MODELO_EXPERIMENTAL' END AS state
 FROM data d
), rows AS (
 SELECT fixture_id,observed_at,prediction_id,jsonb_build_object(
 'fixture_id',fixture_id,'kickoff',kickoff,'league_name',league_name,'home_team',home_team,'away_team',away_team,
 'home_goals',home_goals,'away_goals',away_goals,'phase',status,'minute',CASE WHEN state='MODELO_EXPERIMENTAL' THEN minute ELSE null END,
 'observed_at',observed_at,'state',state,'markets',CASE WHEN state='MODELO_EXPERIMENTAL' THEN (SELECT coalesce(jsonb_agg(q),'[]'::jsonb) FROM jsonb_array_elements(betags_live_goals.probabilities(home_goals,away_goals,minute,lambda_home,lambda_away)) q WHERE (q->>'market'='OU' AND (q->>'line')::numeric=home_goals+away_goals+0.5) OR (q->>'market'='BTTS' AND ((home_goals>0 AND away_goals=0) OR (away_goals>0 AND home_goals=0)))) ELSE null END,
 'strategies',CASE WHEN state='MODELO_EXPERIMENTAL' THEN betags_live_goals.late_candidates(home_goals,away_goals,minute,lambda_home,lambda_away) ELSE '[]'::jsonb END,'strategy_version','LATE_GOALS_70_80_V1'
 ,'model','GEO_LIVE_REMAINING_V1','calibrated',false,'odds_state','LIVE_ODDS_DISABLED','odds',null,'ev',null
 ) AS payload,state FROM checked
)
SELECT jsonb_build_object('estado','OK_LIVE_GOALS','read_at',now(),'window_minute_from',70,'window_minute_to',80,'strategy_version','LATE_GOALS_70_80_V1','coverage',jsonb_build_object(
 'active',count(*),'modeled',count(*) FILTER(WHERE state='MODELO_EXPERIMENTAL'),'outside_window',count(*) FILTER(WHERE state='FUERA_VENTANA_70_80'),'unavailable',count(*) FILTER(WHERE state NOT IN ('MODELO_EXPERIMENTAL','FUERA_VENTANA_70_80'))),
 'rows',coalesce(jsonb_agg(payload ORDER BY fixture_id),'[]'::jsonb)) FROM rows;
$function$
;

DO $test$
DECLARE j jsonb; ph double precision;
BEGIN
 IF betags_live_goals.late_candidates(2,0,69,1.8,1.2)<>'[]'::jsonb OR betags_live_goals.late_candidates(2,0,81,1.8,1.2)<>'[]'::jsonb THEN RAISE EXCEPTION 'window exclusions'; END IF;
 FOR m IN 70..80 LOOP
  j:=betags_live_goals.late_candidates(2,0,m,1.8,1.2);
  IF jsonb_array_length(j)<>2 OR (j->0->>'line')::numeric<>2.5 OR j->0->>'selection'<>'OVER' OR j->1->>'selection'<>'YES' THEN RAISE EXCEPTION 'target line/BTTS'; END IF;
  ph:=1-exp(-(1.8+1.2)*(90-m)/90.0);
  IF abs((j->0->>'probability')::double precision-ph)>1e-12 THEN RAISE EXCEPTION 'one goal probability'; END IF;
  IF abs((j->1->>'probability')::double precision-(1-exp(-1.2*(90-m)/90.0)))>1e-12 THEN RAISE EXCEPTION 'missing team probability'; END IF;
 END LOOP;
 IF jsonb_array_length(betags_live_goals.late_candidates(0,0,75,1.8,1.2))<>1 OR jsonb_array_length(betags_live_goals.late_candidates(1,1,75,1.8,1.2))<>1 THEN RAISE EXCEPTION 'BTTS exclusions'; END IF;
 IF jsonb_array_length(betags_live_goals.late_candidates(4,3,75,1.8,1.2))<>0 THEN RAISE EXCEPTION 'unsupported line'; END IF;
 IF jsonb_array_length(betags_live_goals.late_candidates(0,7,75,1.8,1.2))<>1 THEN RAISE EXCEPTION 'BTTS independent'; END IF;
 IF (SELECT odds_enabled OR daily_limit<>0 FROM betags_live_goals.control WHERE singleton) THEN RAISE EXCEPTION 'Odds must stay disabled'; END IF;
 PERFORM betags_live_goals.scan();
END $test$;
