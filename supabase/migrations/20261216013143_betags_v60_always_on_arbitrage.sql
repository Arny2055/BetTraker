
-- BETAGS V60: independent, always-on, pre-match cross-book arbitrage scanner.
-- No network calls, no prediction generation, no user wagers or Telegram dispatch.
CREATE SCHEMA betags_arbitrage;
REVOKE ALL ON SCHEMA betags_arbitrage FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE betags_arbitrage.cache (
 singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton),
 scanned_at timestamptz NOT NULL,
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object')
);
ALTER TABLE betags_arbitrage.cache ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON betags_arbitrage.cache FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE betags_arbitrage.opportunity_log (
 snapshot_id bigint NOT NULL,
 fixture_id bigint NOT NULL,
 kickoff timestamptz NOT NULL,
 market text NOT NULL CHECK(market IN ('1X2','OU25','BTTS')),
 detected_at timestamptz NOT NULL,
 implied_sum numeric NOT NULL CHECK(implied_sum>0 AND implied_sum<1),
 margin numeric NOT NULL CHECK(margin>0),
 payload jsonb NOT NULL CHECK(jsonb_typeof(payload)='object'),
 PRIMARY KEY(snapshot_id,market)
);
ALTER TABLE betags_arbitrage.opportunity_log ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON betags_arbitrage.opportunity_log FROM PUBLIC,anon,authenticated,service_role;
CREATE INDEX betags_arbitrage_log_detected_idx ON betags_arbitrage.opportunity_log(detected_at DESC);
CREATE FUNCTION betags_arbitrage.solve(p_payload jsonb,p_fixture bigint)
RETURNS TABLE(market text,implied_sum numeric,margin numeric,books_count integer,legs jsonb)
LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
WITH q AS MATERIALIZED (
 SELECT o.market,o.selection,o.bookmaker_id,o.bookmaker_name,o.odds,
 regexp_replace(lower(trim(o.bookmaker_name)),'[^a-z0-9]+','','g') AS book_key
 FROM public.betags_v1_parse_odds(p_payload,p_fixture) o
 WHERE o.odds>1 AND o.odds<=1000 AND o.bookmaker_id>0 AND length(trim(o.bookmaker_name)) BETWEEN 1 AND 120
), distinct_books AS MATERIALIZED (
 SELECT DISTINCT ON(market,selection,book_key) *
 FROM q WHERE book_key<>'' ORDER BY market,selection,book_key,odds DESC,bookmaker_id
), ranked AS MATERIALIZED (
 SELECT o.*,row_number() OVER(PARTITION BY market,selection ORDER BY odds DESC,bookmaker_id,book_key) rn
 FROM distinct_books o
), top2 AS MATERIALIZED (
 SELECT * FROM ranked WHERE rn<=2
), definitions(market,s1,s2,s3) AS (
 VALUES ('1X2','LOCAL','EMPATE','VISITANTE'),('OU25','OVER_25','UNDER_25',NULL),('BTTS','BTTS_SI','BTTS_NO',NULL)
), combos AS MATERIALIZED (
 SELECT m.market, a.bookmaker_id a_id,a.bookmaker_name a_name,a.selection a_sel,a.odds a_q,a.book_key a_key,
 b.bookmaker_id b_id,b.bookmaker_name b_name,b.selection b_sel,b.odds b_q,b.book_key b_key,
 c.bookmaker_id c_id,c.bookmaker_name c_name,c.selection c_sel,c.odds c_q,c.book_key c_key,
 (1/a.odds)+(1/b.odds)+coalesce(1/c.odds,0) AS total
 FROM definitions m JOIN top2 a ON a.market=m.market AND a.selection=m.s1
 JOIN top2 b ON b.market=m.market AND b.selection=m.s2
 LEFT JOIN top2 c ON c.market=m.market AND c.selection=m.s3
 WHERE (m.s3 IS NULL OR c.bookmaker_id IS NOT NULL)
 AND (a.book_key<>b.book_key OR (c.book_key IS NOT NULL AND c.book_key<>a.book_key))
), best AS (
 SELECT DISTINCT ON(market) * FROM combos WHERE total>0 AND total<1
 ORDER BY market,total,a_id,b_id,c_id
)
SELECT b.market,b.total,1/b.total-1,
 (SELECT count(DISTINCT x)::integer FROM unnest(ARRAY[b.a_key,b.b_key,b.c_key]) x),
 jsonb_build_array(
 jsonb_build_object('selection',b.a_sel,'bookmaker_id',b.a_id,'bookmaker_name',b.a_name,'odds',b.a_q,'share',(1/b.a_q)/b.total),
 jsonb_build_object('selection',b.b_sel,'bookmaker_id',b.b_id,'bookmaker_name',b.b_name,'odds',b.b_q,'share',(1/b.b_q)/b.total)
 )||CASE WHEN b.c_id IS NOT NULL THEN jsonb_build_array(jsonb_build_object('selection',b.c_sel,'bookmaker_id',b.c_id,'bookmaker_name',b.c_name,'odds',b.c_q,'share',(1/b.c_q)/b.total)) ELSE '[]'::jsonb END
FROM best b WHERE 1/b.total-1>0.00000001;
$fn$;
CREATE FUNCTION betags_arbitrage.quote_status(p_fixture bigint,p_kickoff timestamptz,p_calendar timestamptz,p_now timestamptz,p_snapshot bigint,p_snapshot_kickoff timestamptz,p_capture timestamptz,p_provider timestamptz,p_payload jsonb)
RETURNS text LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
BEGIN
 IF p_now IS NULL OR p_kickoff IS NULL OR p_kickoff<=p_now+interval '5 minutes' OR p_kickoff>p_now+interval '24 hours' THEN RETURN 'FUERA_VENTANA'; END IF;
 IF p_calendar IS NULL OR p_calendar NOT BETWEEN p_now-interval '6 hours' AND p_now THEN RETURN 'CALENDARIO_DESACTUALIZADO'; END IF;
 IF p_snapshot IS NULL THEN RETURN 'SIN_CUOTAS'; END IF;
 IF p_snapshot_kickoff IS DISTINCT FROM p_kickoff OR p_capture IS NULL OR p_provider IS NULL OR p_provider>p_capture OR p_capture>p_now THEN RETURN 'CAPTURA_INVALIDA'; END IF;
 IF p_capture<p_now-interval '15 minutes' OR p_provider<p_now-interval '15 minutes' THEN RETURN 'CUOTAS_DESACTUALIZADAS'; END IF;
 IF public.betags_v1_odds_payload_status(p_fixture,p_kickoff,p_now,p_payload) IS DISTINCT FROM 'CAPTURA_VIGENTE' THEN RETURN 'CAPTURA_INVALIDA'; END IF;
 IF p_provider IS DISTINCT FROM (p_payload->'response'->0->>'update')::timestamptz THEN RETURN 'CAPTURA_INVALIDA'; END IF;
 RETURN 'VIGENTE';
EXCEPTION WHEN OTHERS THEN RETURN 'CAPTURA_INVALIDA';
END $fn$;
CREATE FUNCTION betags_arbitrage.scan()
RETURNS jsonb LANGUAGE plpgsql SET search_path TO '' SET statement_timeout TO '30s' SET jit TO 'off' AS $fn$
DECLARE t timestamptz:=statement_timestamp(); result jsonb; r jsonb;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'No autorizado' USING ERRCODE='42501';END IF;
 IF NOT pg_try_advisory_xact_lock(260060,1) THEN RETURN jsonb_build_object('estado','OCUPADO','external_calls',0); END IF;
 WITH scope AS MATERIALIZED (
  SELECT f.fixture_id,f.kickoff,f.updated_at,f.home_team,f.away_team,f.home_logo,f.away_logo,f.league_name
  FROM public.betags_v1_fixtures f JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season AND l.plaza IS NOT NULL
  WHERE f.status='NS' AND f.kickoff>t+interval '5 minutes' AND f.kickoff<=t+interval '24 hours'
  AND (l.estado IN ('OPERATIVA_HEREDADA','OPERATIVA') OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 ), snapshots AS MATERIALIZED (
 SELECT f.*,s.id snapshot_id,s.kickoff snapshot_kickoff,s.captured_at,s.provider_updated_at,s.payload
 FROM scope f LEFT JOIN LATERAL (
  SELECT x.id,x.kickoff,x.captured_at,x.provider_updated_at,x.payload FROM public.betags_v1_odds_snapshots x
  WHERE x.fixture_id=f.fixture_id AND x.captured_at<=t ORDER BY x.captured_at DESC,x.id DESC LIMIT 1
 ) s ON true
 ), assessed AS MATERIALIZED (
 SELECT s.*,betags_arbitrage.quote_status(s.fixture_id,s.kickoff,s.updated_at,t,s.snapshot_id,s.snapshot_kickoff,s.captured_at,s.provider_updated_at,s.payload) quote_state
 FROM snapshots s
 ), candidates AS MATERIALIZED (
 SELECT s.fixture_id,s.kickoff,s.home_team,s.away_team,s.home_logo,s.away_logo,s.league_name,s.snapshot_id,s.captured_at,s.provider_updated_at,
 least(s.captured_at+interval '15 minutes',s.provider_updated_at+interval '15 minutes',s.kickoff-interval '5 minutes') AS valid_until,
 a.market,a.implied_sum,a.margin,a.books_count,a.legs
 FROM (SELECT * FROM assessed WHERE quote_state='VIGENTE') s
 CROSS JOIN LATERAL betags_arbitrage.solve(s.payload,s.fixture_id) a
 )
 SELECT jsonb_build_object('estado','OK_ARBITRAJE','version','BETAGS_V60','scanned_at',t,'external_calls',0,'envios_habilitados',false,'apuestas_automaticas',false,'window_hours',24,'min_lead_minutes',5,'max_quote_age_minutes',15,
 'coverage',jsonb_build_object('fixtures',(SELECT count(*) FROM assessed),'fresh',(SELECT count(*) FROM assessed WHERE quote_state='VIGENTE'),'stale',(SELECT count(*) FROM assessed WHERE quote_state='CUOTAS_DESACTUALIZADAS'),'missing',(SELECT count(*) FROM assessed WHERE quote_state='SIN_CUOTAS'),'invalid',(SELECT count(*) FROM assessed WHERE quote_state NOT IN('VIGENTE','CUOTAS_DESACTUALIZADAS','SIN_CUOTAS')),'latest_capture',(SELECT max(captured_at) FROM assessed)),
 'rows',coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY margin DESC,kickoff,fixture_id,market) FROM candidates a),'[]'::jsonb))
 INTO result;
 FOR r IN SELECT value FROM jsonb_array_elements(result->'rows') LOOP
  INSERT INTO betags_arbitrage.opportunity_log(snapshot_id,fixture_id,kickoff,market,detected_at,implied_sum,margin,payload)
  VALUES((r->>'snapshot_id')::bigint,(r->>'fixture_id')::bigint,(r->>'kickoff')::timestamptz,r->>'market',t,(r->>'implied_sum')::numeric,(r->>'margin')::numeric,r)
  ON CONFLICT(snapshot_id,market) DO NOTHING;
 END LOOP;
 INSERT INTO betags_arbitrage.cache(singleton,scanned_at,payload) VALUES(true,t,result)
 ON CONFLICT(singleton) DO UPDATE SET scanned_at=excluded.scanned_at,payload=excluded.payload;
 RETURN jsonb_build_object('estado','OK_ARBITRAJE','coverage',result->'coverage','opportunities',jsonb_array_length(result->'rows'),'external_calls',0);
END $fn$;
-- Private reader enforces current snapshot and fixture status, even between scans.
CREATE FUNCTION betags_arbitrage.read_current()
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
DECLARE t timestamptz:=statement_timestamp(); c betags_arbitrage.cache%ROWTYPE; active boolean; fresh boolean; rows jsonb:='[]'; history jsonb;
BEGIN
 SELECT EXISTS(SELECT 1 FROM cron.job j WHERE j.jobname='betags-v60-arbitrage-minute' AND j.active) INTO active;
 SELECT * INTO c FROM betags_arbitrage.cache WHERE singleton;
 fresh:=coalesce(c.scanned_at BETWEEN t-interval '3 minutes' AND t,false);
 IF active AND fresh THEN
 SELECT coalesce(jsonb_agg(x ORDER BY (x->>'margin')::numeric DESC,(x->>'kickoff')::timestamptz),'[]'::jsonb) INTO rows
 FROM jsonb_array_elements(c.payload->'rows') x
 JOIN public.betags_v1_fixtures f ON f.fixture_id=(x->>'fixture_id')::bigint AND f.kickoff=(x->>'kickoff')::timestamptz AND f.status='NS'
 JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season AND l.plaza IS NOT NULL
 JOIN public.betags_v1_odds_snapshots s ON s.id=(x->>'snapshot_id')::bigint AND s.fixture_id=f.fixture_id
 WHERE (l.estado IN ('OPERATIVA_HEREDADA','OPERATIVA') OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 AND t<(x->>'valid_until')::timestamptz
 AND betags_arbitrage.quote_status(f.fixture_id,f.kickoff,f.updated_at,t,s.id,s.kickoff,s.captured_at,s.provider_updated_at,s.payload)='VIGENTE'
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_odds_snapshots z WHERE z.fixture_id=f.fixture_id AND z.captured_at<=t AND (z.captured_at,z.id)>(s.captured_at,s.id));
 END IF;
 SELECT coalesce(jsonb_agg(z.payload||jsonb_build_object('detected_at',z.detected_at) ORDER BY z.detected_at DESC,z.snapshot_id DESC),'[]'::jsonb) INTO history
 FROM (SELECT * FROM betags_arbitrage.opportunity_log WHERE detected_at BETWEEN t-interval '7 days' AND t ORDER BY detected_at DESC,snapshot_id DESC LIMIT 20) z;
 RETURN coalesce(c.payload,'{}'::jsonb)||jsonb_build_object('estado',CASE WHEN NOT active THEN 'CRON_INACTIVO' WHEN NOT fresh THEN 'RADAR_DESACTUALIZADO' ELSE 'OK_ARBITRAJE' END,'version','BETAGS_V60','enabled',active,'cache_fresh',fresh,'read_at',t,'scanned_at',c.scanned_at,'rows',rows,'history',history,'external_calls',0,'envios_habilitados',false,'apuestas_automaticas',false,'window_hours',24,'min_lead_minutes',5,'max_quote_age_minutes',15);
END $fn$;
-- RPC facade follows the existing explicit reader allowlist and suspension gate.
CREATE FUNCTION public.betags_v60_read_arbitrage()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '10s' AS $fn$
DECLARE u uuid:=auth.uid();
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u)
 OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN
  RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';
 END IF;
 RETURN betags_arbitrage.read_current();
END $fn$;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA betags_arbitrage FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.betags_v60_read_arbitrage() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.betags_v60_read_arbitrage() TO authenticated;

DO $test$ DECLARE p jsonb; r record; t timestamptz:='2026-01-01 12:00+00'; ko timestamptz:='2026-01-01 13:00+00'; provider timestamptz:='2026-01-01 11:55+00'; BEGIN
-- cross_btts
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.2"},{"value":"No","odd":"1.7"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.7"},{"value":"No","odd":"2.2"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_arbitrage.solve(p,990001); IF NOT FOUND OR r.market<>'BTTS' OR r.books_count<>2 OR abs(r.margin-0.1)>0.00000001 OR jsonb_array_length(r.legs)<>2 THEN RAISE EXCEPTION 'cross BTTS test';END IF;
-- break_even
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2"},{"value":"No","odd":"1.8"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.8"},{"value":"No","odd":"2"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_arbitrage.solve(p,990001)) THEN RAISE EXCEPTION 'break-even false positive';END IF;
-- single_book
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.2"},{"value":"No","odd":"2.2"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_arbitrage.solve(p,990001)) THEN RAISE EXCEPTION 'single book false positive';END IF;
-- second_best
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.3"},{"value":"No","odd":"2.3"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.1"},{"value":"No","odd":"2.05"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_arbitrage.solve(p,990001); IF NOT FOUND OR r.books_count<>2 OR abs(r.implied_sum-(1/2.1::numeric+1/2.3::numeric))>0.00000001 THEN RAISE EXCEPTION 'second best cross-book optimization';END IF;
-- same_brand
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.2"},{"value":"No","odd":"1.7"}]}]},{"id":2,"name":"Test-Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.7"},{"value":"No","odd":"2.2"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_arbitrage.solve(p,990001)) THEN RAISE EXCEPTION 'duplicate brand false positive';END IF;
-- one_x_two
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Match Winner","values":[{"value":"Home","odd":"3.3"},{"value":"Draw","odd":"2.7"},{"value":"Away","odd":"2.7"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Match Winner","values":[{"value":"Home","odd":"2.7"},{"value":"Draw","odd":"3.3"},{"value":"Away","odd":"3.3"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_arbitrage.solve(p,990001); IF NOT FOUND OR r.market<>'1X2' OR r.books_count<>2 OR jsonb_array_length(r.legs)<>3 OR abs(r.margin-0.1)>0.00000001 THEN RAISE EXCEPTION '1X2 exhaustive test';END IF;
-- ou
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Goals Over/Under","values":[{"value":"Over 2.5","odd":"2.2"},{"value":"Under 2.5","odd":"1.7"},{"value":"Over 3.5","odd":"10"},{"value":"Under 3.5","odd":"1.01"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Goals Over/Under","values":[{"value":"Over 2.5","odd":"1.7"},{"value":"Under 2.5","odd":"2.2"},{"value":"Over 3.5","odd":"1.01"},{"value":"Under 3.5","odd":"10"}]}]}]}]}$json$::jsonb;
SELECT * INTO r FROM betags_arbitrage.solve(p,990001); IF NOT FOUND OR r.market<>'OU25' OR abs(r.margin-0.1)>0.00000001 THEN RAISE EXCEPTION 'same line test';END IF;
-- incomplete
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.5"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Both Teams Score","values":[{"value":"No","odd":"2.5"}]}]}]}]}$json$::jsonb;
IF EXISTS(SELECT 1 FROM betags_arbitrage.solve(p,990001)) THEN RAISE EXCEPTION 'incomplete book false positive';END IF;
p:=$json${"parameters":{"fixture":"990001"},"paging":{"current":1,"total":1},"errors":[],"results":1,"response":[{"fixture":{"id":990001,"date":"2026-01-01T13:00:00+00:00"},"update":"2026-01-01T11:55:00+00:00","bookmakers":[{"id":1,"name":"Test Alpha","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"2.2"},{"value":"No","odd":"1.7"}]}]},{"id":2,"name":"Test Beta","bets":[{"name":"Both Teams Score","values":[{"value":"Yes","odd":"1.7"},{"value":"No","odd":"2.2"}]}]}]}]}$json$::jsonb;
IF betags_arbitrage.quote_status(990001,ko,t,t,1,ko,t,provider,p)<>'VIGENTE' OR betags_arbitrage.quote_status(990001,ko,t,t,1,ko,t,provider-interval '11 minutes',p)<>'CUOTAS_DESACTUALIZADAS' OR betags_arbitrage.quote_status(990001,ko,t,t,1,ko+interval '1 minute',t,provider,p)<>'CAPTURA_INVALIDA' OR betags_arbitrage.quote_status(990001,t+interval '5 minutes',t,t,1,ko,t,provider,p)<>'FUERA_VENTANA' OR betags_arbitrage.quote_status(990001,ko,t,t,1,ko,t+interval '1 second',provider,p)<>'CAPTURA_INVALIDA' THEN RAISE EXCEPTION 'quote freshness/identity test';END IF;
END $test$;

SELECT cron.schedule('betags-v60-arbitrage-minute','* * * * *','SELECT betags_arbitrage.scan()');
