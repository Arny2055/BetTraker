
CREATE SCHEMA betags_live_goals;
REVOKE ALL ON SCHEMA betags_live_goals FROM PUBLIC, anon, authenticated, service_role;
CREATE TABLE betags_live_goals.control (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 odds_enabled boolean NOT NULL DEFAULT false CHECK (NOT odds_enabled),
 daily_limit integer NOT NULL DEFAULT 0 CHECK (daily_limit=0),
 min_interval_seconds integer NOT NULL DEFAULT 120 CHECK(min_interval_seconds>=60),
 configured_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO betags_live_goals.control DEFAULT VALUES;
CREATE TABLE betags_live_goals.observations (
 fixture_id bigint NOT NULL,
 observed_at timestamptz NOT NULL,
 prediction_id bigint NOT NULL,
 payload jsonb NOT NULL,
 PRIMARY KEY(fixture_id,observed_at,prediction_id)
);
CREATE TABLE betags_live_goals.health (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 scanned_at timestamptz,
 coverage jsonb NOT NULL DEFAULT '{}'::jsonb
);
INSERT INTO betags_live_goals.health DEFAULT VALUES;
ALTER TABLE betags_live_goals.control ENABLE ROW LEVEL SECURITY;
ALTER TABLE betags_live_goals.observations ENABLE ROW LEVEL SECURITY;
ALTER TABLE betags_live_goals.health ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA betags_live_goals FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION betags_live_goals.probabilities(h integer,a integer,m integer,lh double precision,la double precision)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE STRICT SET search_path='' AS $fn$
DECLARE rh double precision; ra double precision; total double precision; n integer; k integer; term double precision; cdf double precision; over_p double precision; yes_p double precision; out_rows jsonb:='[]'::jsonb;
BEGIN
 IF h<0 OR a<0 OR h>30 OR a>30 OR m<1 OR m>89 OR NOT(lh>0 AND lh<=20 AND la>0 AND la<=20) THEN RETURN NULL; END IF;
 rh:=lh*(90-m)/90.0; ra:=la*(90-m)/90.0; total:=rh+ra;
 FOR n IN 0..6 LOOP
   IF h+a>n THEN over_p:=1;
   ELSE
     term:=exp(-total); cdf:=term;
     FOR k IN 1..(n-h-a) LOOP term:=term*total/k; cdf:=cdf+term; END LOOP;
     over_p:=greatest(0.0,least(1.0,1.0-cdf));
   END IF;
   out_rows:=out_rows||jsonb_build_array(jsonb_build_object('market','OU','line',n+0.5,'over',over_p,'under',1-over_p,'score_decided',h+a>n));
 END LOOP;
 yes_p:=(CASE WHEN h>0 THEN 1.0 ELSE 1-exp(-rh) END)*(CASE WHEN a>0 THEN 1.0 ELSE 1-exp(-ra) END);
 RETURN out_rows||jsonb_build_array(jsonb_build_object('market','BTTS','yes',yes_p,'no',1-yes_p,'score_decided',h>0 AND a>0));
END $fn$;

CREATE FUNCTION betags_live_goals.evaluate()
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $fn$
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
 WHEN d.prediction_id IS NULL THEN 'SIN_MODELO_PREVIO'
 ELSE 'MODELO_EXPERIMENTAL' END AS state
 FROM data d
), rows AS (
 SELECT fixture_id,observed_at,prediction_id,jsonb_build_object(
 'fixture_id',fixture_id,'kickoff',kickoff,'league_name',league_name,'home_team',home_team,'away_team',away_team,
 'home_goals',home_goals,'away_goals',away_goals,'phase',status,'minute',CASE WHEN state='MODELO_EXPERIMENTAL' THEN minute ELSE null END,
 'observed_at',observed_at,'state',state,'markets',CASE WHEN state='MODELO_EXPERIMENTAL' THEN betags_live_goals.probabilities(home_goals,away_goals,minute,lambda_home,lambda_away) ELSE null END
 ,'model','GEO_LIVE_REMAINING_V1','calibrated',false,'odds_state','LIVE_ODDS_DISABLED','odds',null,'ev',null
 ) AS payload,state FROM checked
)
SELECT jsonb_build_object('estado','OK_LIVE_GOALS','read_at',now(),'coverage',jsonb_build_object(
 'active',count(*),'modeled',count(*) FILTER(WHERE state='MODELO_EXPERIMENTAL'),'unavailable',count(*) FILTER(WHERE state<>'MODELO_EXPERIMENTAL')),
 'rows',coalesce(jsonb_agg(payload ORDER BY fixture_id),'[]'::jsonb)) FROM rows;
$fn$;
CREATE FUNCTION betags_live_goals.scan()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET statement_timeout='15s' AS $fn$
DECLARE d jsonb; n integer;
BEGIN
 IF NOT pg_try_advisory_xact_lock(260063,1) THEN RETURN jsonb_build_object('estado','SCAN_BUSY'); END IF;
 d:=betags_live_goals.evaluate();
 INSERT INTO betags_live_goals.observations(fixture_id,observed_at,prediction_id,payload)
 SELECT (r->>'fixture_id')::bigint,(r->>'observed_at')::timestamptz,p.id,r
 FROM jsonb_array_elements(d->'rows') r
 JOIN LATERAL (
 SELECT pp.id FROM public.betags_v1_prediction_log pp
 JOIN public.betags_v1_fixtures f ON f.fixture_id=pp.fixture_id AND f.kickoff=pp.kickoff
 WHERE pp.fixture_id=(r->>'fixture_id')::bigint AND pp.kickoff=(r->>'kickoff')::timestamptz
 AND pp.league_id=f.league_id AND pp.season=f.season AND pp.home_id=f.home_id AND pp.away_id=f.away_id
 AND pp.generated_at<pp.kickoff AND pp.generated_at<=(r->>'observed_at')::timestamptz
 AND pp.cutoff<=pp.generated_at AND pp.latest_input_kickoff<pp.kickoff
 AND pp.source_kind='API_FOOTBALL' AND pp.model_version='GEO_V1_PROSPECTIVO'
 AND pp.lambda_home>0 AND pp.lambda_home<=20 AND pp.lambda_away>0 AND pp.lambda_away<=20
 ORDER BY pp.generated_at DESC,pp.id DESC LIMIT 1
 ) p ON r->>'state'='MODELO_EXPERIMENTAL'
 ON CONFLICT DO NOTHING;
 GET DIAGNOSTICS n=ROW_COUNT;
 UPDATE betags_live_goals.health SET scanned_at=now(),coverage=d->'coverage' WHERE singleton;
 RETURN jsonb_build_object('estado','OK_LIVE_GOALS','logged',n,'coverage',d->'coverage');
END $fn$;

CREATE FUNCTION public.betags_v63_read_live_goals()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' SET statement_timeout='10s' AS $fn$
DECLARE u uuid:=auth.uid(); d jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u)
 OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED')
 THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 d:=betags_live_goals.evaluate();
 RETURN d||jsonb_build_object('scanned_at',(SELECT scanned_at FROM betags_live_goals.health WHERE singleton),
 'odds_enabled',false,'daily_limit',0,'odds_status','PREPARACION_SIN_CONSULTAS',
 'history_count',(SELECT count(*) FROM betags_live_goals.observations),
 'cron_active',EXISTS(SELECT 1 FROM cron.job WHERE jobname='betags-v63-live-goals-readonly' AND active));
END $fn$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA betags_live_goals FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.betags_v63_read_live_goals() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.betags_v63_read_live_goals() TO authenticated;

DO $test$
DECLARE j jsonb; expected double precision;
BEGIN
 j:=betags_live_goals.probabilities(0,0,45,2,1);
 expected:=1-exp(-1.5)*(1+1.5+1.5^2/2);
 IF abs((j->2->>'over')::double precision-expected)>1e-12 THEN RAISE EXCEPTION 'Poisson test'; END IF;
 IF abs((j->7->>'yes')::double precision-(1-exp(-1.0))*(1-exp(-0.5)))>1e-12 THEN RAISE EXCEPTION 'BTTS test'; END IF;
 j:=betags_live_goals.probabilities(1,0,60,2,1.5);
 IF abs((j->7->>'yes')::double precision-(1-exp(-0.5)))>1e-12 OR NOT (j->0->>'score_decided')::boolean THEN RAISE EXCEPTION 'Conditional test'; END IF;
 j:=betags_live_goals.probabilities(2,1,60,2,1.5);
 IF (j->7->>'yes')::double precision<>1 OR (j->2->>'over')::double precision<>1 THEN RAISE EXCEPTION 'Settled score test'; END IF;
 IF betags_live_goals.probabilities(0,0,90,1,1) IS NOT NULL THEN RAISE EXCEPTION 'Phase test'; END IF;
 PERFORM betags_live_goals.scan();
END $test$;
SELECT cron.schedule('betags-v63-live-goals-readonly','* * * * *','select betags_live_goals.scan()');
