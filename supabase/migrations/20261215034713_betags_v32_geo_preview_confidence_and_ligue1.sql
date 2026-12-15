CREATE OR REPLACE FUNCTION public.betags_v32_geo_preview_confidences(p_fixture bigint,p_kickoff timestamptz)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path='' AS $fn$
DECLARE x public.betags_v1_fixtures%ROWTYPE; g public.betags_v1_prediction_log%ROWTYPE; f public.betags_v23_frozen_auto_models%ROWTYPE; j jsonb; h jsonb; c jsonb; k text; rid bigint; rows jsonb:='[]'; t timestamptz:=statement_timestamp();
BEGIN
 IF p_kickoff<=t+interval '5 minutes' OR p_kickoff>t+interval '48 hours' THEN RETURN rows; END IF;
 SELECT * INTO x FROM public.betags_v1_fixtures WHERE fixture_id=p_fixture AND kickoff=p_kickoff AND status='NS' AND league_id<>2;
 IF NOT FOUND OR NOT (x.league_id IN (39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(x.league_id,x.season)) OR EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts z WHERE z.fixture_id=x.fixture_id) OR EXISTS(SELECT 1 FROM public.betags_v1_prediction_log z WHERE z.fixture_id=x.fixture_id AND z.kickoff=x.kickoff AND z.model_version='GEO_V1_PROSPECTIVO') THEN RETURN rows;END IF;
 j:=public.betags_v23_geo_preview(p_fixture,p_kickoff);
 IF j->>'estado' IS DISTINCT FROM 'PREVIA_NO_REGISTRADA' OR j->>'modelo' IS DISTINCT FROM 'GEO' OR j->>'version' IS DISTINCT FROM 'GEO_V1_PREVIA' THEN RETURN rows; END IF;
 -- Only league, season and as-of time are used by the historical scoring routine; no prediction or freeze is inserted or represented as registered.
 g.league_id:=x.league_id;g.season:=x.season;f.frozen_at:=t;
 FOREACH k IN ARRAY ARRAY['1X2','OU25','BTTS'] LOOP
 SELECT r.id INTO rid FROM public.betags_v22e2_reports r WHERE r.estado='OK' AND r.evaluated_at<=t AND r.retrospective->>'estado'='SELECTOR_RETROSPECTIVO_OK' AND EXISTS(SELECT 1 FROM jsonb_array_elements(r.retrospective->'matriz') m WHERE m->>'league_id'=x.league_id::text AND m->>'mercado'=k AND m->>'muestra_ok'='true') ORDER BY r.evaluated_at DESC,r.id DESC LIMIT 1;
 h:=jsonb_build_object('report_id',rid);
 c:=public.betags_v24_confidence_core(g,f,h,k,'GEO',t);
 rows:=rows||jsonb_build_array(jsonb_build_object('politica','GEO','market',k,'model','GEO','confidence',c,'reconstruida',false,'previa',true,'prediction_id',null));
 END LOOP;
 RETURN rows;
END $fn$;
REVOKE ALL ON FUNCTION public.betags_v32_geo_preview_confidences(bigint,timestamptz) FROM public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION public.betags_v1_read_day(p_day date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE result jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS (SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=auth.uid()) THEN
  RAISE EXCEPTION 'Usuario no autorizado para BETAGS' USING ERRCODE='42501';
 END IF;
 IF p_day IS NULL THEN RAISE EXCEPTION 'Fecha requerida'; END IF;
 SELECT jsonb_build_object('day',p_day,'updated_at',c.fetched_at,'fixtures',
  COALESCE((SELECT jsonb_agg(to_jsonb(f)||jsonb_build_object('confianzas',CASE WHEN EXISTS(SELECT 1 FROM public.betags_v23_frozen_auto_models z WHERE z.fixture_id=f.fixture_id AND z.kickoff=f.kickoff) THEN (SELECT coalesce(jsonb_agg(x),'[]'::jsonb) FROM jsonb_array_elements(public.betags_v24_fixture_confidences(f.fixture_id,f.kickoff)) x WHERE x->>'politica'='AUTO') ELSE public.betags_v32_geo_preview_confidences(f.fixture_id,f.kickoff) END) ORDER BY f.kickoff,f.fixture_id) FROM public.betags_v1_fixtures f
   WHERE f.kickoff >= p_day::timestamp AT TIME ZONE 'America/Mexico_City'
     AND f.kickoff < (p_day+1)::timestamp AT TIME ZONE 'America/Mexico_City'), '[]'::jsonb))
 INTO result FROM public.betags_v1_calendar_cache c WHERE c.day=p_day;
 RETURN COALESCE(result,jsonb_build_object('day',p_day,'updated_at',NULL,'fixtures','[]'::jsonb));
END; $function$;
CREATE OR REPLACE FUNCTION public.betags_v18c_read_fixture_card(p_fixture_id bigint, p_kickoff timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE j jsonb; ap jsonb; detail jsonb; pid bigint; score jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=auth.uid()) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 j:=public.betags_v18c_fixture_card_core(p_fixture_id,p_kickoff);
 pid:=(j->'prediction'->>'prediction_id')::bigint;
 IF j->>'estado'='OK_TARJETA' AND pid IS NOT NULL THEN
  detail:=public.betags_v17d_model_detail_internal(pid);
  IF detail->>'estado'='OK' AND (detail->>'fixture_id')::bigint=p_fixture_id AND (detail->>'kickoff')::timestamptz=p_kickoff THEN
   j:=jsonb_set(j,'{prediction}',(j->'prediction')||jsonb_build_object('conflicto_archivo',detail->'conflicto_archivo','duplicidad',detail->'duplicidad'),false);
  END IF;
 END IF;
 -- Results are independent of the original probabilities; only confirmed, reconciled 90-minute scores.
 SELECT jsonb_build_object('status','FT','hg',r.hg,'ag',r.ag,'settled_at',r.settled_at) INTO score
 FROM public.betags_v1_prediction_results r
 JOIN public.betags_v1_prediction_log g ON g.id=r.prediction_id
 JOIN public.betags_v1_fixtures f ON f.fixture_id=g.fixture_id AND f.kickoff=g.kickoff AND f.home_id=g.home_id AND f.away_id=g.away_id AND f.league_id=g.league_id AND f.season=g.season
 WHERE g.id=pid AND g.fixture_id=p_fixture_id AND g.kickoff=p_kickoff AND f.status='FT' AND r.hg=f.home_goals_90 AND r.ag=f.away_goals_90 AND r.hg>=0 AND r.ag>=0 AND r.result_fetched_at>g.kickoff AND r.result_fetched_at<=r.settled_at AND r.settled_at<=statement_timestamp()
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts a WHERE a.fixture_id=g.fixture_id);
 j:=j||jsonb_build_object('verified_final_result',score);
 IF j->'geo_preview'->>'estado'='LAMBDAS_INVALIDAS' THEN ap:=public.betags_v23_adaptive_zero_preview(p_fixture_id,p_kickoff); END IF;
 RETURN j||jsonb_build_object('confianzas',CASE WHEN j->>'estado'='OK_TARJETA' THEN CASE WHEN j->'geo_preview'->>'estado'='PREVIA_NO_REGISTRADA' AND pid IS NULL THEN public.betags_v32_geo_preview_confidences(p_fixture_id,p_kickoff) ELSE public.betags_v24_fixture_confidences(p_fixture_id,p_kickoff) END ELSE '[]'::jsonb END,'market_models',public.betags_v23_market_model_detail(p_fixture_id,p_kickoff,j),'historical_market_models',public.betags_v23_historical_market_models(p_fixture_id,p_kickoff,j),'adaptive_preview',ap,'auto_freeze_state',CASE WHEN EXISTS(SELECT 1 FROM public.betags_v23_frozen_auto_models z WHERE z.prediction_id=(j->'prediction'->>'prediction_id')::bigint AND z.fixture_id=p_fixture_id AND z.kickoff=p_kickoff) THEN 'CONGELADO' WHEN j->'prediction'->>'prediction_id' IS NOT NULL AND p_kickoff<=statement_timestamp()+interval '5 minutes' THEN 'HISTORICO_SIN_CONGELACION' WHEN j->'prediction'->>'prediction_id' IS NOT NULL THEN 'PENDIENTE_CONGELACION' ELSE 'PREVIA' END,'auto_sent_evidence',public.betags_v23_auto_sent_evidence((j->'prediction'->>'prediction_id')::bigint));
END; $function$;
WITH r AS MATERIALIZED(SELECT public.betags_v23_expansion_backtest(61) report)
INSERT INTO public.betags_v23_confidence_reports(league_id,evaluated_at,report)
SELECT 61,clock_timestamp(),report FROM r WHERE report->>'estado'='SELECTOR_RETROSPECTIVO_OK' AND report->'controles'='{"dc_ok":true,"base_ok":true,"pares_ok":true,"invalidos":0,"cardinalidad_ok":true,"corte_ajuste_ok":true}'::jsonb AND jsonb_array_length(report->'matriz')=3 AND NOT EXISTS(SELECT 1 FROM public.betags_v23_confidence_reports WHERE league_id=61);
