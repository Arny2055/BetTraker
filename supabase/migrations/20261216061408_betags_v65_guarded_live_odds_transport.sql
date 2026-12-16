
ALTER TABLE betags_live_goals.control DROP CONSTRAINT control_daily_limit_check, DROP CONSTRAINT control_odds_enabled_check;
ALTER TABLE betags_live_goals.control ADD COLUMN valid_until timestamptz,
 ADD CONSTRAINT control_daily_limit_check CHECK(daily_limit BETWEEN 0 AND 60),
 ADD CONSTRAINT control_odds_enabled_check CHECK(NOT odds_enabled OR (daily_limit>0 AND valid_until IS NOT NULL));
CREATE TABLE betags_live_goals.dispatch (
 nonce uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 queued_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 request_id bigint,
 authorized_at timestamptz,
 finished_at timestamptz,
 state text NOT NULL DEFAULT 'QUEUED' CHECK(state IN ('QUEUED','CLAIMED','OK','ERROR','DENIED','EXPIRED_UNCLAIMED')),
 reason text,
 provider_remaining integer,
 http_status integer,
 contexts jsonb NOT NULL DEFAULT '[]'::jsonb,
 saved integer NOT NULL DEFAULT 0,
 provider_results integer
);
CREATE INDEX ON betags_live_goals.dispatch(authorized_at);
CREATE TABLE betags_live_goals.odds_observations (
 nonce uuid NOT NULL REFERENCES betags_live_goals.dispatch(nonce),
 fixture_id bigint NOT NULL,
 strategy text NOT NULL,
 provider_updated_at timestamptz NOT NULL,
 captured_at timestamptz NOT NULL,
 payload jsonb NOT NULL,
 PRIMARY KEY(fixture_id,strategy,provider_updated_at)
);
ALTER TABLE betags_live_goals.dispatch ENABLE ROW LEVEL SECURITY;
ALTER TABLE betags_live_goals.odds_observations ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON betags_live_goals.dispatch,betags_live_goals.odds_observations FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION betags_live_goals.odds_context()
RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $fn$
 SELECT coalesce(jsonb_agg(r||jsonb_build_object('home_id',f.home_id,'away_id',f.away_id)),'[]'::jsonb)
 FROM jsonb_array_elements(betags_live_goals.evaluate()->'rows') r
 JOIN public.betags_v1_fixtures f ON f.fixture_id=(r->>'fixture_id')::bigint AND f.kickoff=(r->>'kickoff')::timestamptz
 WHERE r->>'state'='MODELO_EXPERIMENTAL' AND r->>'phase'='2H'
 AND (r->>'minute')::int BETWEEN 70 AND 80
 AND (r->>'observed_at')::timestamptz BETWEEN now()-interval '55 seconds' AND now()
 AND jsonb_array_length(r->'strategies')>0;
$fn$;
CREATE FUNCTION betags_live_goals.odds_gate(t timestamptz)
RETURNS text LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE c betags_live_goals.control%ROWTYPE; b record;
BEGIN
 SELECT * INTO STRICT c FROM betags_live_goals.control WHERE singleton;
 IF NOT c.odds_enabled OR c.valid_until IS NULL OR c.valid_until<=t THEN RETURN 'DISABLED_OR_EXPIRED'; END IF;
 IF (SELECT count(*) FROM betags_live_goals.dispatch WHERE authorized_at >= (date_trunc('day',t AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'))>=c.daily_limit THEN RETURN 'DAILY_LIMIT'; END IF;
 IF EXISTS(SELECT 1 FROM betags_live_goals.dispatch WHERE authorized_at>t-make_interval(secs=>c.min_interval_seconds)) THEN RETURN 'INTERVAL'; END IF;
 IF EXISTS(SELECT 1 FROM betags_live_goals.dispatch WHERE authorized_at>t-interval '6 hours' AND state='ERROR' AND (http_status=429 OR reason='PROVIDER_LIMIT')) THEN RETURN 'PROVIDER_COOLDOWN'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.betags_v1_season_auto_control WHERE singleton AND last_remaining>1000)
 OR EXISTS(SELECT 1 FROM betags_live_goals.dispatch WHERE provider_remaining<=1000 AND authorized_at>t-interval '12 hours') THEN RETURN 'PROVIDER_RESERVE'; END IF;
 IF public.betags_v1_season_auto_result_priority() THEN RETURN 'RESULTS_PRIORITY'; END IF;
 SELECT * INTO STRICT b FROM public.betags_v1_budget_state(t);
 IF b.manual_remaining<=0 OR b.cooldown THEN RETURN 'GLOBAL_BUDGET_OR_COOLDOWN'; END IF;
 RETURN 'READY';
END $fn$;
CREATE FUNCTION betags_live_goals.queue_odds()
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET statement_timeout='15s' AS $fn$
DECLARE t timestamptz:=clock_timestamp(); verdict text; ctx jsonb; cfg public.betags_v1_results_endpoint%ROWTYPE; n uuid; req bigint;
BEGIN
 IF NOT pg_try_advisory_xact_lock(260065,1) THEN RETURN jsonb_build_object('status','BUSY'); END IF;
 -- Expiry before authorization is unambiguous: claim locks this row and refuses old/nonqueued nonce.
 UPDATE betags_live_goals.dispatch SET state='EXPIRED_UNCLAIMED',reason='NONCE_EXPIRED_NO_AUTHORIZATION',finished_at=t
 WHERE state='QUEUED' AND authorized_at IS NULL AND queued_at<t-interval '90 seconds';
 IF EXISTS(SELECT 1 FROM betags_live_goals.dispatch WHERE state IN ('QUEUED','CLAIMED')) THEN RETURN jsonb_build_object('status','OUTSTANDING'); END IF;
 verdict:=betags_live_goals.odds_gate(t);
 IF verdict<>'READY' THEN RETURN jsonb_build_object('status',verdict); END IF;
 ctx:=betags_live_goals.odds_context();
 IF jsonb_array_length(ctx)=0 THEN RETURN jsonb_build_object('status','NO_ELIGIBLE'); END IF;
 SELECT * INTO STRICT cfg FROM public.betags_v1_results_endpoint WHERE singleton;
 IF cfg.endpoint !~ '^https://[a-z0-9]+[.]supabase[.]co/functions/v1/hyper-processor$' OR nullif(cfg.anon_jwt,'') IS NULL THEN RETURN jsonb_build_object('status','INVALID_ENDPOINT'); END IF;
 INSERT INTO betags_live_goals.dispatch(contexts) VALUES(ctx) RETURNING nonce INTO n;
 SELECT net.http_post(url:=replace(cfg.endpoint,'/hyper-processor','/betags-v65-live-odds'),headers:=jsonb_build_object('Content-Type','application/json','Authorization','Bearer '||cfg.anon_jwt,'apikey',cfg.anon_jwt),body:=jsonb_build_object('nonce',n),timeout_milliseconds:=30000) INTO req;
 UPDATE betags_live_goals.dispatch SET request_id=req WHERE nonce=n;
 RETURN jsonb_build_object('status','QUEUED','eligible',jsonb_array_length(ctx));
END $fn$;
CREATE FUNCTION public.betags_v65_live_odds_claim(p_nonce uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='2s' SET statement_timeout='10s' AS $fn$
DECLARE d betags_live_goals.dispatch%ROWTYPE; t timestamptz; ctx jsonb; verdict text;
BEGIN
 PERFORM pg_advisory_xact_lock(260065,1); t:=clock_timestamp();
 SELECT * INTO d FROM betags_live_goals.dispatch WHERE nonce=p_nonce FOR UPDATE;
 IF NOT FOUND OR d.state<>'QUEUED' OR d.authorized_at IS NOT NULL OR d.request_id IS NULL OR d.queued_at<t-interval '90 seconds' THEN RETURN jsonb_build_object('status','DENIED'); END IF;
 verdict:=betags_live_goals.odds_gate(t);
 ctx:=betags_live_goals.odds_context();
 IF verdict<>'READY' OR jsonb_array_length(ctx)=0 THEN
  UPDATE betags_live_goals.dispatch SET state='DENIED',reason=CASE WHEN verdict<>'READY' THEN verdict ELSE 'NO_ELIGIBLE' END,finished_at=clock_timestamp() WHERE nonce=p_nonce;
  RETURN jsonb_build_object('status','DENIED');
 END IF;
 IF NOT public.betags_v1_reserve_internal(false) THEN
  UPDATE betags_live_goals.dispatch SET state='DENIED',reason='GLOBAL_RESERVE_DENIED',finished_at=clock_timestamp() WHERE nonce=p_nonce;
  RETURN jsonb_build_object('status','DENIED');
 END IF;
 UPDATE betags_live_goals.dispatch SET state='CLAIMED',authorized_at=clock_timestamp(),contexts=ctx WHERE nonce=p_nonce;
 RETURN jsonb_build_object('status','CLAIMED','contexts',ctx);
END $fn$;
CREATE FUNCTION public.betags_v65_live_odds_finish(p_nonce uuid,p_rows jsonb,p_remaining integer,p_http integer,p_reason text,p_results integer)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' SET lock_timeout='2s' SET statement_timeout='15s' AS $fn$
DECLARE d betags_live_goals.dispatch%ROWTYPE; x jsonb; c jsonb; m jsonb; t timestamptz:=clock_timestamp(); upd timestamptz; cap timestamptz; prob double precision; odd numeric; payload jsonb; n int:=0; z int;
BEGIN
 PERFORM pg_advisory_xact_lock(260065,1);
 SELECT * INTO d FROM betags_live_goals.dispatch WHERE nonce=p_nonce FOR UPDATE;
 IF NOT FOUND OR d.state<>'CLAIMED' OR d.authorized_at IS NULL THEN RETURN jsonb_build_object('status','DENIED'); END IF;
 IF p_remaining IS NOT NULL AND p_remaining>=0 THEN
  -- Update only the existing telemetry, not any budget or policy; use the more conservative same-day observation.
  UPDATE public.betags_v1_season_auto_control SET last_remaining=least(last_remaining,p_remaining),updated_at=t WHERE singleton;
 END IF;
 IF p_reason IS NOT NULL OR p_http IS DISTINCT FROM 200 OR p_remaining IS NULL OR p_remaining<0 OR p_results IS NULL OR p_results<0
 OR jsonb_typeof(p_rows) IS DISTINCT FROM 'array' OR coalesce(jsonb_array_length(p_rows),0)>2*jsonb_array_length(d.contexts) THEN
  UPDATE betags_live_goals.dispatch SET state='ERROR',reason=CASE WHEN p_reason IN ('PROVIDER_LIMIT','PROVIDER_HTTP','PROVIDER_CONTRACT','TRANSPORT','PRECALL_EXPIRED','PROVIDER_RESERVE') THEN p_reason ELSE 'PROVIDER_OR_VALIDATION' END,finished_at=t,provider_remaining=p_remaining,http_status=p_http,provider_results=p_results WHERE nonce=p_nonce;
  RETURN jsonb_build_object('status','ERROR');
 END IF;
 FOR x IN SELECT value FROM jsonb_array_elements(p_rows) LOOP
  BEGIN
   SELECT value INTO STRICT c FROM jsonb_array_elements(d.contexts) WHERE value->>'fixture_id'=x->>'fixture_id';
   SELECT value INTO STRICT m FROM jsonb_array_elements(c->'strategies') WHERE value->>'strategy'=x->>'strategy';
   IF x->>'source' IS DISTINCT FROM 'API_FOOTBALL_LIVE' OR x->>'phase' IS DISTINCT FROM '2H'
    OR x->>'minute' IS DISTINCT FROM c->>'minute' OR x->>'home_goals' IS DISTINCT FROM c->>'home_goals' OR x->>'away_goals' IS DISTINCT FROM c->>'away_goals'
    OR x->>'market' IS DISTINCT FROM m->>'market' OR x->>'selection' IS DISTINCT FROM m->>'selection' OR x->'line' IS DISTINCT FROM m->'line' OR x->'bookmaker' IS DISTINCT FROM 'null'::jsonb
    OR (c->>'minute')::int NOT BETWEEN 70 AND 80 OR (x->>'recommendation') IS DISTINCT FROM 'false' THEN CONTINUE; END IF;
   upd:=(x->>'provider_updated_at')::timestamptz; cap:=(x->>'captured_at')::timestamptz; prob:=(m->>'probability')::double precision; odd:=(x->>'decimal_odds')::numeric;
   IF upd IS NULL OR cap IS NULL OR odd IS NULL OR NOT(odd>1 AND odd<=1000) OR NOT(prob>0 AND prob<1)
    OR cap NOT BETWEEN d.authorized_at-interval '2 seconds' AND t+interval '2 seconds' OR cap-upd NOT BETWEEN interval '0 seconds' AND interval '30 seconds'
    OR abs(extract(epoch FROM upd-(c->>'observed_at')::timestamptz))>30 OR cap-(c->>'observed_at')::timestamptz NOT BETWEEN interval '0 seconds' AND interval '60 seconds' THEN CONTINUE; END IF;
   payload:=jsonb_build_object('fixture_id',(c->>'fixture_id')::bigint,'strategy',m->>'strategy','market',m->>'market','line',m->'line','selection',m->>'selection','probability',prob,'fair_odds',1/prob,'decimal_odds',odd,'ev',prob*odd-1,'provider_updated_at',upd,'captured_at',cap,'minute',(c->>'minute')::int,'home_goals',(c->>'home_goals')::int,'away_goals',(c->>'away_goals')::int,'model_observed_at',c->>'observed_at','source','API_FOOTBALL_LIVE','bookmaker',null,'calibrated',false,'value_status',CASE WHEN prob*odd>1 THEN 'EV_POSITIVO_EXPERIMENTAL' ELSE 'EV_NO_POSITIVO' END);
   INSERT INTO betags_live_goals.odds_observations(nonce,fixture_id,strategy,provider_updated_at,captured_at,payload) VALUES(p_nonce,(c->>'fixture_id')::bigint,m->>'strategy',upd,cap,payload) ON CONFLICT DO NOTHING;
   GET DIAGNOSTICS z=ROW_COUNT; n:=n+z;
  EXCEPTION WHEN OTHERS THEN CONTINUE; END;
 END LOOP;
 UPDATE betags_live_goals.dispatch SET state='OK',reason=CASE WHEN n=0 THEN 'NO_VALID_NEW_QUOTES' ELSE 'SAVED' END,finished_at=t,provider_remaining=p_remaining,http_status=p_http,provider_results=p_results,saved=n WHERE nonce=p_nonce;
 RETURN jsonb_build_object('status','OK','saved',n);
END $fn$;

REVOKE ALL ON FUNCTION betags_live_goals.odds_context(),betags_live_goals.odds_gate(timestamptz),betags_live_goals.queue_odds() FROM PUBLIC,anon,authenticated,service_role;
REVOKE ALL ON FUNCTION public.betags_v65_live_odds_claim(uuid),public.betags_v65_live_odds_finish(uuid,jsonb,integer,integer,text,integer) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.betags_v65_live_odds_claim(uuid),public.betags_v65_live_odds_finish(uuid,jsonb,integer,integer,text,integer) TO service_role;

CREATE OR REPLACE FUNCTION public.betags_v63_read_live_goals()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' SET statement_timeout='10s' AS $fn$
DECLARE u uuid:=auth.uid(); d jsonb; c betags_live_goals.control%ROWTYPE; rs jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 d:=betags_live_goals.evaluate(); SELECT * INTO STRICT c FROM betags_live_goals.control WHERE singleton;
 SELECT coalesce(jsonb_agg(r||jsonb_build_object('strategies',coalesce(ss.strategies,'[]'::jsonb)) ORDER BY r->>'fixture_id'),'[]'::jsonb) INTO rs
 FROM jsonb_array_elements(d->'rows') r
 LEFT JOIN LATERAL (
 SELECT jsonb_agg(s||coalesce(o.payload,'{}'::jsonb) ORDER BY s->>'strategy') strategies
 FROM jsonb_array_elements(r->'strategies') s
 LEFT JOIN LATERAL (
 SELECT v.payload FROM betags_live_goals.odds_observations v
 WHERE c.odds_enabled AND c.valid_until>now() AND v.fixture_id=(r->>'fixture_id')::bigint AND v.strategy=s->>'strategy'
 AND v.provider_updated_at BETWEEN now()-interval '30 seconds' AND now()
 AND v.payload->>'minute'=r->>'minute' AND v.payload->>'home_goals'=r->>'home_goals' AND v.payload->>'away_goals'=r->>'away_goals'
 AND (v.payload->>'model_observed_at')::timestamptz=(r->>'observed_at')::timestamptz AND v.payload->'line'=s->'line'
 AND (v.payload->>'probability')::double precision=(s->>'probability')::double precision
 ORDER BY v.provider_updated_at DESC LIMIT 1
 ) o ON true
 ) ss ON true;
 RETURN d||jsonb_build_object('rows',rs,'scanned_at',(SELECT scanned_at FROM betags_live_goals.health WHERE singleton),
 'odds_enabled',c.odds_enabled AND c.valid_until>now(),'daily_limit',c.daily_limit,'valid_until',c.valid_until,
 'odds_status',betags_live_goals.odds_gate(now()),'attempts_today',(SELECT count(*) FROM betags_live_goals.dispatch WHERE authorized_at>=(date_trunc('day',now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC')),
 'last_dispatch',(SELECT jsonb_build_object('state',state,'reason',reason,'time',queued_at,'saved',saved,'http',http_status,'provider_results',provider_results) FROM betags_live_goals.dispatch ORDER BY queued_at DESC LIMIT 1),
 'odds_history_count',(SELECT count(*) FROM betags_live_goals.odds_observations),'history_count',(SELECT count(*) FROM betags_live_goals.observations),
 'cron_active',EXISTS(SELECT 1 FROM cron.job WHERE jobname='betags-v63-live-goals-readonly' AND active),
 'odds_cron_active',EXISTS(SELECT 1 FROM cron.job WHERE jobname='betags-v65-live-odds' AND active));
END $fn$;
DO $test$
BEGIN
 IF betags_live_goals.odds_gate(now()) <> 'DISABLED_OR_EXPIRED' THEN RAISE EXCEPTION 'disabled guard'; END IF;
 IF public.betags_v65_live_odds_claim(gen_random_uuid())->>'status'<>'DENIED' THEN RAISE EXCEPTION 'unknown nonce'; END IF;
 IF betags_live_goals.queue_odds()->>'status'<>'DISABLED_OR_EXPIRED' THEN RAISE EXCEPTION 'queue guard'; END IF;
END $test$;
