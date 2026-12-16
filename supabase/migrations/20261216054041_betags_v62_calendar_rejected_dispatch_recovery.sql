-- V62 narrowly reconciles calendar dispatches rejected before authorization.
-- No network calls, no changes to existing controls, reserve accounting or cron jobs.
ALTER TABLE public.betags_v1_calendar_auto_dispatch
 DROP CONSTRAINT betags_v1_calendar_auto_dispatch_estado_check,
 ADD CONSTRAINT betags_v1_calendar_auto_dispatch_estado_check CHECK (estado IN ('ENCOLADA','AUTORIZADA','ACTUALIZADA','FALLO','ERROR_ENCOLADO','RECHAZADA_HTTP')),
 ADD CONSTRAINT betags_v62_calendar_rejected_integrity CHECK (estado <> 'RECHAZADA_HTTP' OR (request_id IS NOT NULL AND authorized_at IS NULL AND expected_at IS NULL AND expected_hash IS NULL AND provider_remaining IS NULL AND finished_at IS NOT NULL AND reason = 'CONTROL_NO_DISPONIBLE'));

CREATE TABLE betags_radar_cache.calendar_rejected_dispatches (
 nonce uuid PRIMARY KEY REFERENCES public.betags_v1_calendar_auto_dispatch(nonce),
 request_id bigint NOT NULL UNIQUE,
 calendar_day date NOT NULL,
 queued_at timestamptz NOT NULL,
 response_at timestamptz NOT NULL,
 closed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 http_status integer NOT NULL CHECK (http_status=503),
 evidence jsonb NOT NULL CHECK (evidence = '{"module":"hyper-processor_v1.9","estado":"CONTROL_NO_DISPONIBLE","external_calls":0}'::jsonb)
);
ALTER TABLE betags_radar_cache.calendar_rejected_dispatches ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON betags_radar_cache.calendar_rejected_dispatches FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION betags_radar_cache.calendar_rejection_proven(
 d public.betags_v1_calendar_auto_dispatch, http_status integer, timed_out boolean,
 error_msg text, response_content text, response_at timestamptz, observed_at timestamptz,
 response_count bigint, request_pending boolean
) RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE evidence jsonb;
BEGIN
 IF NOT coalesce(d.estado='ENCOLADA' AND d.request_id IS NOT NULL AND d.queued_at<=observed_at-interval '3 minutes'
   AND d.authorized_at IS NULL AND d.expected_at IS NULL AND d.expected_hash IS NULL
   AND d.finished_at IS NULL AND d.reason IS NULL AND d.provider_remaining IS NULL
   AND http_status=503 AND timed_out IS FALSE AND error_msg IS NULL
   AND response_content IS NOT NULL AND response_at BETWEEN d.queued_at AND d.queued_at+interval '3 minutes'
   AND response_at<=observed_at AND response_count=1 AND request_pending IS FALSE,false) THEN RETURN false; END IF;
 BEGIN evidence:=response_content::jsonb; EXCEPTION WHEN invalid_text_representation THEN RETURN false; END;
 RETURN coalesce(evidence = '{"module":"hyper-processor_v1.9","estado":"CONTROL_NO_DISPONIBLE","external_calls":0}'::jsonb,false);
END $fn$;
REVOKE ALL ON FUNCTION betags_radar_cache.calendar_rejection_proven(public.betags_v1_calendar_auto_dispatch,integer,boolean,text,text,timestamptz,timestamptz,bigint,boolean) FROM PUBLIC,anon,authenticated,service_role;

CREATE FUNCTION betags_radar_cache.close_rejected_calendar() RETURNS integer
 LANGUAGE plpgsql SET search_path TO '' SET lock_timeout TO '2s' AS $fn$
DECLARE d public.betags_v1_calendar_auto_dispatch%ROWTYPE;
 h record; t timestamptz:=clock_timestamp(); n integer:=0; nr bigint; pending boolean;
BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'No autorizado' USING ERRCODE='42501'; END IF;
 IF NOT pg_try_advisory_xact_lock(260032,1) THEN RETURN 0; END IF;
 FOR d IN SELECT x.* FROM public.betags_v1_calendar_auto_dispatch x WHERE x.estado='ENCOLADA'
   AND x.queued_at<=t-interval '3 minutes' AND x.finished_at IS NULL AND x.authorized_at IS NULL
   AND x.request_id IS NOT NULL ORDER BY x.queued_at LIMIT 10 FOR UPDATE OF x SKIP LOCKED
 LOOP
  SELECT count(*) INTO nr FROM net._http_response r WHERE r.id=d.request_id;
  IF nr<>1 THEN CONTINUE; END IF;
  SELECT r.status_code,r.timed_out,r.error_msg,r.content,r.created INTO h FROM net._http_response r WHERE r.id=d.request_id;
  IF NOT FOUND THEN CONTINUE; END IF;
  SELECT EXISTS(SELECT 1 FROM net.http_request_queue q WHERE q.id=d.request_id) INTO pending;
  IF NOT betags_radar_cache.calendar_rejection_proven(d,h.status_code,h.timed_out,h.error_msg,h.content,h.created,t,nr,pending) THEN CONTINUE; END IF;
  INSERT INTO betags_radar_cache.calendar_rejected_dispatches(nonce,request_id,calendar_day,queued_at,response_at,http_status,evidence)
    VALUES(d.nonce,d.request_id,d.calendar_day,d.queued_at,h.created,h.status_code,h.content::jsonb);
  UPDATE public.betags_v1_calendar_auto_dispatch
     SET estado='RECHAZADA_HTTP',reason='CONTROL_NO_DISPONIBLE',finished_at=clock_timestamp()
     WHERE nonce=d.nonce AND estado='ENCOLADA' AND authorized_at IS NULL AND finished_at IS NULL;
  IF NOT FOUND THEN RAISE EXCEPTION 'No se pudo conciliar de forma atomica'; END IF;
  n:=n+1;
 END LOOP;
 RETURN n;
END $fn$;
REVOKE ALL ON FUNCTION betags_radar_cache.close_rejected_calendar() FROM PUBLIC,anon,authenticated,service_role;

DO $test$
DECLARE d public.betags_v1_calendar_auto_dispatch; t timestamptz:='2026-01-01 12:10:00+00'; r timestamptz:='2026-01-01 12:00:01+00';
 j text:='{"module":"hyper-processor_v1.9","estado":"CONTROL_NO_DISPONIBLE","external_calls":0}';
BEGIN
 d:=jsonb_populate_record(NULL::public.betags_v1_calendar_auto_dispatch,'{"estado":"ENCOLADA","queued_at":"2026-01-01T12:00:00Z","request_id":1}');
 IF NOT betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,t,1,false) THEN RAISE EXCEPTION 'valid rejection'; END IF;
 IF betags_radar_cache.calendar_rejection_proven(d,503,true,NULL,j,r,t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,'timeout',j,r,t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,'not json',r,t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,replace(j,'"external_calls":0','"external_calls":1'),r,t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,replace(j,'v1.9','v9.9'),r,t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,200,false,NULL,j,r,t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,t,2,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,t,1,true)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,r+interval '1 minute',1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r-interval '1 minute',t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r+interval '4 minutes',t,1,false)
 OR betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,NULL,r,t,1,false)
 THEN RAISE EXCEPTION 'unsafe rejection admitted'; END IF;
 d.authorized_at:=r;
 IF betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,t,1,false) THEN RAISE EXCEPTION 'authorized attempt'; END IF;
 d.authorized_at:=NULL;d.expected_hash:='test';
 IF betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,t,1,false) THEN RAISE EXCEPTION 'expected hash'; END IF;
 d.expected_hash:=NULL;d.provider_remaining:=1;
 IF betags_radar_cache.calendar_rejection_proven(d,503,false,NULL,j,r,t,1,false) THEN RAISE EXCEPTION 'provider evidence'; END IF;
END $test$;

-- Existing recovery and all other cron schedules are untouched.
SELECT cron.schedule('betags-v62-close-rejected-calendar','1-56/5 * * * *','SELECT betags_radar_cache.close_rejected_calendar();');
SELECT betags_radar_cache.close_rejected_calendar();
