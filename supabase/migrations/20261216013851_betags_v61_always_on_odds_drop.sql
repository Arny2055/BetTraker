
-- BETAGS V61 — persistent market-movement radar, no external calls or automatic wagers.
CREATE SCHEMA betags_drops;
REVOKE ALL ON SCHEMA betags_drops FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE betags_drops.cache(
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 scanned_at timestamptz NOT NULL,
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object')
);
ALTER TABLE betags_drops.cache ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON betags_drops.cache FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE betags_drops.alert_log(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 fixture_id bigint NOT NULL,
 kickoff timestamptz NOT NULL,
 market text NOT NULL CHECK(market IN ('1X2','OU25','BTTS')),
 selection text NOT NULL,
 current_snapshot_id bigint NOT NULL,
 baseline_snapshot_id bigint NOT NULL,
 detected_at timestamptz NOT NULL,
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object'),
 UNIQUE(fixture_id,kickoff,market,selection),
 CHECK(current_snapshot_id<>baseline_snapshot_id)
);
ALTER TABLE betags_drops.alert_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON betags_drops.alert_log FROM PUBLIC,anon,authenticated,service_role;
CREATE INDEX betags_drops_alert_detected_idx ON betags_drops.alert_log(detected_at DESC);
CREATE FUNCTION betags_drops.baseline_valid(
 p_fixture bigint,p_kickoff timestamptz,p_old_kickoff timestamptz,p_old_capture timestamptz,p_old_update timestamptz,p_new_capture timestamptz,p_new_update timestamptz,p_payload jsonb
) RETURNS boolean LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
BEGIN
 IF p_fixture IS NULL OR p_kickoff IS NULL OR p_old_kickoff IS DISTINCT FROM p_kickoff OR p_old_capture IS NULL OR p_old_update IS NULL OR p_new_capture IS NULL OR p_new_update IS NULL
 OR p_old_update>p_old_capture OR p_old_capture>=p_new_capture OR p_old_capture-p_old_update>interval '30 minutes'
 OR p_old_update NOT BETWEEN p_new_update-interval '6 hours' AND p_new_update-interval '5 minutes'
 OR p_new_capture>=p_kickoff-interval '5 minutes' THEN RETURN false; END IF;
 IF public.betags_v1_odds_payload_status(p_fixture,p_kickoff,p_old_capture,p_payload) IS DISTINCT FROM 'CAPTURA_VIGENTE' THEN RETURN false; END IF;
 RETURN p_old_update IS NOT DISTINCT FROM (p_payload->'response'->0->>'update')::timestamptz;
EXCEPTION WHEN OTHERS THEN RETURN false;
END $fn$;
CREATE FUNCTION betags_drops.compare(p_old jsonb,p_new jsonb,p_fixture bigint,p_minutes numeric)
RETURNS TABLE(market text,selection text,comparable_books integer,direction_books integer,strong_books integer,median_drop numeric,median_implied_shift numeric,median_no_vig_shift numeric,confirmed boolean,legs jsonb)
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
WITH oldraw AS MATERIALIZED (
 SELECT o.*,regexp_replace(lower(trim(o.bookmaker_name)),'[^a-z0-9]+','','g') book_key
 FROM public.betags_v1_parse_odds(p_old,p_fixture) o
 WHERE o.bookmaker_id>0 AND o.odds>1 AND o.odds<=1000 AND length(trim(o.bookmaker_name)) BETWEEN 1 AND 120
), newraw AS MATERIALIZED (
 SELECT o.*,regexp_replace(lower(trim(o.bookmaker_name)),'[^a-z0-9]+','','g') book_key
 FROM public.betags_v1_parse_odds(p_new,p_fixture) o
 WHERE o.bookmaker_id>0 AND o.odds>1 AND o.odds<=1000 AND length(trim(o.bookmaker_name)) BETWEEN 1 AND 120
), oldq AS MATERIALIZED (
 SELECT x.*,count(*) OVER(PARTITION BY market,selection,book_key) duplicate_alias FROM oldraw x WHERE book_key<>''
), newq AS MATERIALIZED (
 SELECT x.*,count(*) OVER(PARTITION BY market,selection,book_key) duplicate_alias FROM newraw x WHERE book_key<>''
), paired AS (
 SELECT n.market,n.selection,n.bookmaker_id,n.bookmaker_name,n.book_key,o.odds AS old_odds,n.odds AS new_odds,
 (o.odds-n.odds)/o.odds AS drop_fraction,n.implied_probability-o.implied_probability AS implied_shift,n.no_vig_probability-o.no_vig_probability AS no_vig_shift
 FROM oldq o JOIN newq n ON n.market=o.market AND n.selection=o.selection AND n.bookmaker_id=o.bookmaker_id AND n.book_key=o.book_key
 WHERE o.duplicate_alias=1 AND n.duplicate_alias=1 AND p_minutes BETWEEN 5 AND 360
), scored AS MATERIALIZED (
 SELECT x.*,
 (x.drop_fraction>=0.03 AND x.no_vig_shift>=0.005) direction,
 (x.drop_fraction>=CASE WHEN p_minutes<=120 THEN 0.08 ELSE 0.12 END
 AND x.implied_shift>=CASE WHEN p_minutes<=120 THEN 0.02 ELSE 0.03 END
 AND x.no_vig_shift>=CASE WHEN p_minutes<=120 THEN 0.01 ELSE 0.015 END) strong
 FROM paired x
), grouped AS (
 SELECT x.market,x.selection,count(*)::int AS comparable,count(*) FILTER(WHERE direction)::int AS directions,count(*) FILTER(WHERE strong)::int AS strongs,
 (percentile_cont(0.5) WITHIN GROUP(ORDER BY drop_fraction::double precision) FILTER(WHERE strong))::numeric med_drop,
 (percentile_cont(0.5) WITHIN GROUP(ORDER BY implied_shift::double precision) FILTER(WHERE strong))::numeric med_implied,
 (percentile_cont(0.5) WITHIN GROUP(ORDER BY no_vig_shift::double precision) FILTER(WHERE strong))::numeric med_novig,
 jsonb_agg(jsonb_build_object('bookmaker_id',bookmaker_id,'bookmaker_name',bookmaker_name,'old_odds',old_odds,'new_odds',new_odds,'drop_fraction',drop_fraction,'implied_shift',implied_shift,'no_vig_shift',no_vig_shift) ORDER BY drop_fraction DESC,bookmaker_id) FILTER(WHERE strong) legs
 FROM scored x GROUP BY x.market,x.selection
)
SELECT g.market,g.selection,g.comparable,g.directions,g.strongs,g.med_drop,g.med_implied,g.med_novig,(g.strongs>=2 AND 2*g.directions>g.comparable),g.legs
FROM grouped g WHERE g.strongs>0;
$fn$;
CREATE FUNCTION betags_drops.scan()
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' SET statement_timeout TO '30s' SET jit TO 'off' AS $fn$
DECLARE t timestamptz:=statement_timestamp(); result jsonb; r jsonb; n int; inserted int:=0;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'No autorizado' USING ERRCODE='42501';END IF;
 IF NOT pg_try_advisory_xact_lock(260061,1) THEN RETURN jsonb_build_object('estado','OCUPADO','external_calls',0); END IF;
 WITH scope AS MATERIALIZED (
 SELECT f.fixture_id,f.kickoff,f.updated_at,f.home_team,f.away_team,f.home_logo,f.away_logo,f.league_name
 FROM public.betags_v1_fixtures f JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season AND l.plaza IS NOT NULL
 WHERE f.status='NS' AND f.kickoff>t+interval '5 minutes' AND f.kickoff<=t+interval '24 hours'
 AND (l.estado IN ('OPERATIVA_HEREDADA','OPERATIVA') OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 ), latest AS MATERIALIZED (
 SELECT f.*,s.id snapshot_id,s.kickoff snapshot_kickoff,s.captured_at,s.provider_updated_at,s.payload
 FROM scope f LEFT JOIN LATERAL (
 SELECT x.id,x.kickoff,x.captured_at,x.provider_updated_at,x.payload FROM public.betags_v1_odds_snapshots x
 WHERE x.fixture_id=f.fixture_id AND x.captured_at<=t ORDER BY x.captured_at DESC,x.id DESC LIMIT 1
 ) s ON true
 ), current_quotes AS MATERIALIZED (
 SELECT s.*,betags_arbitrage.quote_status(s.fixture_id,s.kickoff,s.updated_at,t,s.snapshot_id,s.snapshot_kickoff,s.captured_at,s.provider_updated_at,s.payload) quote_state FROM latest s
 ), baselines AS MATERIALIZED (
 SELECT s.*, b.id baseline_snapshot_id,b.captured_at baseline_captured_at,b.provider_updated_at baseline_provider_updated_at,b.payload baseline_payload,
 extract(epoch FROM s.provider_updated_at-b.provider_updated_at)/60 AS window_minutes
 FROM (SELECT * FROM current_quotes WHERE quote_state='VIGENTE') s
 LEFT JOIN LATERAL (
 SELECT b.id,b.captured_at,b.provider_updated_at,b.payload FROM public.betags_v1_odds_snapshots b
 WHERE b.fixture_id=s.fixture_id AND b.kickoff=s.kickoff AND b.id<>s.snapshot_id
 AND b.provider_updated_at BETWEEN s.provider_updated_at-interval '6 hours' AND s.provider_updated_at-interval '5 minutes'
 AND b.captured_at<s.captured_at
 AND betags_drops.baseline_valid(s.fixture_id,s.kickoff,b.kickoff,b.captured_at,b.provider_updated_at,s.captured_at,s.provider_updated_at,b.payload)
 ORDER BY CASE WHEN b.provider_updated_at>=s.provider_updated_at-interval '2 hours' THEN 0 ELSE 1 END,
 CASE WHEN b.provider_updated_at>=s.provider_updated_at-interval '2 hours' THEN b.provider_updated_at END ASC,
 CASE WHEN b.provider_updated_at<s.provider_updated_at-interval '2 hours' THEN b.provider_updated_at END DESC,b.id DESC LIMIT 1
 ) b ON true
 ), movements AS MATERIALIZED (
 SELECT b.fixture_id,b.kickoff,b.home_team,b.away_team,b.home_logo,b.away_logo,b.league_name,b.snapshot_id,b.captured_at,b.provider_updated_at,b.baseline_snapshot_id,b.baseline_captured_at,b.baseline_provider_updated_at,b.window_minutes,
 least(b.captured_at+interval '15 minutes',b.provider_updated_at+interval '15 minutes',b.kickoff-interval '5 minutes') valid_until,
 a.market,a.selection,a.comparable_books,a.direction_books,a.strong_books,a.median_drop,a.median_implied_shift,a.median_no_vig_shift,a.confirmed,a.legs
 FROM (SELECT * FROM baselines WHERE baseline_snapshot_id IS NOT NULL) b
 CROSS JOIN LATERAL betags_drops.compare(b.baseline_payload,b.payload,b.fixture_id,b.window_minutes) a
 )
 SELECT jsonb_build_object('estado','OK_ODDS_DROP','version','BETAGS_V61','scanned_at',t,'external_calls',0,'telegram_integrated',false,'apuestas_automaticas',false,
 'coverage',jsonb_build_object('fixtures',(SELECT count(*) FROM current_quotes),'fresh',(SELECT count(*) FROM current_quotes WHERE quote_state='VIGENTE'),'stale',(SELECT count(*) FROM current_quotes WHERE quote_state='CUOTAS_DESACTUALIZADAS'),'missing',(SELECT count(*) FROM current_quotes WHERE quote_state='SIN_CUOTAS'),'invalid',(SELECT count(*) FROM current_quotes WHERE quote_state NOT IN('VIGENTE','CUOTAS_DESACTUALIZADAS','SIN_CUOTAS')),'with_baseline',(SELECT count(*) FROM baselines WHERE baseline_snapshot_id IS NOT NULL),'without_baseline',(SELECT count(*) FROM baselines WHERE baseline_snapshot_id IS NULL),'latest_capture',(SELECT max(captured_at) FROM current_quotes)),
 'rows',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY confirmed DESC,median_drop DESC,kickoff,fixture_id,market,selection) FROM movements a),'[]'::jsonb)) INTO result;
 FOR r IN SELECT value FROM jsonb_array_elements(result->'rows') WHERE value->>'confirmed'='true' LOOP
  INSERT INTO betags_drops.alert_log(fixture_id,kickoff,market,selection,current_snapshot_id,baseline_snapshot_id,detected_at,payload)
  VALUES((r->>'fixture_id')::bigint,(r->>'kickoff')::timestamptz,r->>'market',r->>'selection',(r->>'snapshot_id')::bigint,(r->>'baseline_snapshot_id')::bigint,t,r)
  ON CONFLICT(fixture_id,kickoff,market,selection) DO NOTHING;
  GET DIAGNOSTICS n=ROW_COUNT;
  inserted:=inserted+n;
 END LOOP;
 INSERT INTO betags_drops.cache(singleton,scanned_at,payload) VALUES(true,t,result)
 ON CONFLICT(singleton) DO UPDATE SET scanned_at=excluded.scanned_at,payload=excluded.payload;
 RETURN jsonb_build_object('estado','OK_ODDS_DROP','coverage',result->'coverage','movements',jsonb_array_length(result->'rows'),'new_alerts',inserted,'external_calls',0);
END $fn$;
CREATE FUNCTION betags_drops.read_current()
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE t timestamptz:=statement_timestamp(); c betags_drops.cache%ROWTYPE; is_active boolean; fresh boolean; rows jsonb:='[]'; history jsonb; telegram_enabled boolean;
BEGIN
 SELECT EXISTS(SELECT 1 FROM cron.job j WHERE j.jobname='betags-v61-odds-drop-minute' AND j.active) INTO is_active;
 SELECT EXISTS(SELECT 1 FROM public.betags_v1_telegram_delivery_control d WHERE d.singleton AND d.enabled AND d.valid_until>t) INTO telegram_enabled;
 SELECT * INTO c FROM betags_drops.cache WHERE singleton;
 fresh:=coalesce(c.scanned_at BETWEEN t-interval '3 minutes' AND t,false);
 IF is_active AND fresh THEN
 SELECT coalesce(jsonb_agg(x ORDER BY (x->>'confirmed')::boolean DESC,(x->>'median_drop')::numeric DESC,(x->>'kickoff')::timestamptz),'[]'::jsonb) INTO rows
 FROM jsonb_array_elements(c.payload->'rows') x
 JOIN public.betags_v1_fixtures f ON f.fixture_id=(x->>'fixture_id')::bigint AND f.kickoff=(x->>'kickoff')::timestamptz AND f.status='NS'
 JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season AND l.plaza IS NOT NULL
 JOIN public.betags_v1_odds_snapshots s ON s.id=(x->>'snapshot_id')::bigint AND s.fixture_id=f.fixture_id
 WHERE (l.estado IN ('OPERATIVA_HEREDADA','OPERATIVA') OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 AND t<(x->>'valid_until')::timestamptz
 AND betags_arbitrage.quote_status(f.fixture_id,f.kickoff,f.updated_at,t,s.id,s.kickoff,s.captured_at,s.provider_updated_at,s.payload)='VIGENTE'
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_odds_snapshots z WHERE z.fixture_id=f.fixture_id AND z.captured_at<=t AND (z.captured_at,z.id)>(s.captured_at,s.id));
 END IF;
 SELECT coalesce(jsonb_agg(z.payload||jsonb_build_object('alert_id',z.id,'detected_at',z.detected_at) ORDER BY z.detected_at DESC,z.id DESC),'[]'::jsonb) INTO history
 FROM (SELECT * FROM betags_drops.alert_log WHERE detected_at BETWEEN t-interval '7 days' AND t ORDER BY detected_at DESC,id DESC LIMIT 30) z;
 RETURN coalesce(c.payload,'{}'::jsonb)||jsonb_build_object('estado',CASE WHEN NOT is_active THEN 'CRON_INACTIVO' WHEN NOT fresh THEN 'RADAR_DESACTUALIZADO' ELSE 'OK_ODDS_DROP' END,'version','BETAGS_V61','enabled',is_active,'cache_fresh',fresh,'read_at',t,'scanned_at',c.scanned_at,'rows',rows,'history',history,'external_calls',0,'telegram_control_enabled',telegram_enabled,'telegram_integrated',false,'apuestas_automaticas',false);
END $fn$;
CREATE FUNCTION public.betags_v61_read_odds_drop()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '10s' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 RETURN betags_drops.read_current();
END $fn$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA betags_drops FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.betags_v61_read_odds_drop() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.betags_v61_read_odds_drop() TO authenticated;

DO $test$ DECLARE a jsonb; b jsonb; r record; t timestamptz:='2026-01-01 12:00+00'; ko timestamptz:='2026-01-01 15:00+00'; prev timestamptz:='2026-01-01 11:00+00'; BEGIN
-- strong_confirmed
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_drops.compare(a,b,990002,60) WHERE market='BTTS' AND selection='BTTS_SI'; IF NOT FOUND OR NOT r.confirmed OR r.strong_books<>2 OR r.comparable_books<>2 OR r.median_drop<0.10 OR r.median_drop>0.11 OR jsonb_array_length(r.legs)<>2 THEN RAISE EXCEPTION 'confirmed drop';END IF;
-- slow_not_confirmed
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_drops.compare(a,b,990002,180)) THEN RAISE EXCEPTION 'slow threshold too lenient';END IF;
-- slow_confirmed
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.7"},{"value":"No","odd":"2.4"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.72"},{"value":"No","odd":"2.35"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_drops.compare(a,b,990002,180) WHERE selection='BTTS_SI'; IF NOT FOUND OR NOT r.confirmed OR r.strong_books<>2 THEN RAISE EXCEPTION 'slow confirmation';END IF;
-- isolated
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_drops.compare(a,b,990002,60) WHERE selection='BTTS_SI'; IF NOT FOUND OR r.confirmed OR r.strong_books<>1 THEN RAISE EXCEPTION 'isolated move falsely confirmed';END IF;
-- only_margin
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"1.8"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"1.8"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_drops.compare(a,b,990002,60)) THEN RAISE EXCEPTION 'overround-only move';END IF;
-- aliases
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test-Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test-Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_drops.compare(a,b,990002,60)) THEN RAISE EXCEPTION 'alias double count';END IF;
-- consensus
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]},{"id":3,"name":"Test Casa 3","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]},{"id":4,"name":"Test Casa 4","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]},{"id":5,"name":"Test Casa 5","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]},{"id":3,"name":"Test Casa 3","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]},{"id":4,"name":"Test Casa 4","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]},{"id":5,"name":"Test Casa 5","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"2"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_drops.compare(a,b,990002,60) WHERE selection='BTTS_SI'; IF NOT FOUND OR r.confirmed OR r.strong_books<>2 OR r.comparable_books<>5 THEN RAISE EXCEPTION 'majority guard';END IF;
-- short_outside
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_drops.compare(a,b,990002,4)) THEN RAISE EXCEPTION 'minimum baseline interval';END IF;
-- long_outside
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2.18"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_drops.compare(a,b,990002,361)) THEN RAISE EXCEPTION 'maximum baseline interval';END IF;
-- threshold
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]}]}]}$json$::jsonb;
b:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T12:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.84"},{"value":"No","odd":"2.14"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_drops.compare(a,b,990002,120) WHERE selection='BTTS_SI'; IF NOT FOUND OR NOT r.confirmed OR abs(r.median_drop-0.08)>0.00000001 THEN RAISE EXCEPTION 'rapid exact boundary';END IF;
a:=$json${"parameters":{"fixture":"990002"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990002,"date":"2026-01-01T15:00:00+00:00"},"update":"2026-01-01T11:00:00+00:00","bookmakers":[{"id":1,"name":"Test Casa 1","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.95"}]}]},{"id":2,"name":"Test Casa 2","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.05"},{"value":"No","odd":"1.9"}]}]}]}]}$json$::jsonb;
IF NOT betags_drops.baseline_valid(990002,ko,ko,prev,prev,t,t,a) OR betags_drops.baseline_valid(990002,ko,ko+interval '1 minute',prev,prev,t,t,a) OR betags_drops.baseline_valid(990002,ko,ko,prev+interval '31 minutes',prev,t,t,a) OR betags_drops.baseline_valid(990002,ko,ko,t,t,t,t,a) OR betags_drops.baseline_valid(990002,ko,ko,prev,prev,t+interval '6 hours',t+interval '6 hours',a) THEN RAISE EXCEPTION 'baseline validity regression'; END IF;
END $test$;

SELECT cron.schedule('betags-v61-odds-drop-minute','* * * * *','SELECT betags_drops.scan()');
