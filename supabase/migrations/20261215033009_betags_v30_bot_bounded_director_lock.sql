CREATE OR REPLACE FUNCTION public.betags_v23_bot_auto_tick()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
 SET lock_timeout TO '2s'
AS $function$
 DECLARE c public.betags_v23_bot_auto_control%ROWTYPE; r record; e jsonb; j jsonb; g record; t timestamptz; slot_id bigint; n integer; nnew integer; nold integer; skip_n integer; eligible integer; processed integer:=0; failures integer:=0; all_new integer:=0; st text;
 BEGIN
 IF current_user<>'postgres' THEN RAISE EXCEPTION 'No autorizado' USING ERRCODE='42501'; END IF;
 BEGIN
 PERFORM set_config('lock_timeout','12s',true);
 PERFORM pg_advisory_xact_lock(260032,1);
 EXCEPTION WHEN lock_not_available THEN
 PERFORM set_config('lock_timeout','2s',true);
 RAISE LOG 'BETAGS bot auto: DIRECTOR_OCUPADO after bounded wait';
 RETURN jsonb_build_object('estado','DIRECTOR_OCUPADO','external_calls',0);
 END;
 PERFORM set_config('lock_timeout','2s',true);
 SELECT * INTO STRICT c FROM public.betags_v23_bot_auto_control WHERE singleton FOR UPDATE;
 t:=clock_timestamp(); slot_id:=floor(extract(epoch FROM t)/1800)::bigint;
 IF NOT c.enabled OR t>=c.valid_until OR NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_auto_control p WHERE p.singleton AND p.enabled AND p.valid_until>t AND p.last_error IS NULL) OR NOT EXISTS(SELECT 1 FROM public.betags_v1_automation_control a WHERE a.singleton AND a.enabled) THEN
 UPDATE public.betags_v23_bot_auto_control SET last_tick=t,last_state='PAUSADO_O_VENCIDO' WHERE singleton;
 RETURN jsonb_build_object('estado','PAUSADO_O_VENCIDO','external_calls',0); END IF;
 FOR r IN SELECT b.* FROM (SELECT DISTINCT ON(user_id,bot_id) * FROM public.betags_v16_bot_revisions ORDER BY user_id,bot_id,revision DESC)b JOIN public.betags_v1_readers a USING(user_id) WHERE NOT b.paused AND NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id) ORDER BY (SELECT max(z.slot) FROM public.betags_v23_bot_auto_runs z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id AND z.revision=b.revision) ASC NULLS FIRST,b.user_id,b.bot_id LIMIT 30 LOOP
 IF EXISTS(SELECT 1 FROM public.betags_v23_bot_auto_runs z WHERE z.slot=slot_id AND z.user_id=r.user_id AND z.bot_id=r.bot_id AND z.revision=r.revision) THEN CONTINUE; END IF;
 IF clock_timestamp()>=c.valid_until OR NOT pg_try_advisory_xact_lock(260016,hashtext(r.user_id::text)) THEN CONTINUE; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.betags_v16_bot_revisions b WHERE b.user_id=r.user_id AND b.bot_id=r.bot_id AND b.revision=r.revision AND NOT b.paused AND NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id) AND NOT EXISTS(SELECT 1 FROM public.betags_v16_bot_revisions x WHERE x.user_id=b.user_id AND x.bot_id=b.bot_id AND x.revision>b.revision)) THEN CONTINUE; END IF;
 nnew:=0;nold:=0;skip_n:=0;eligible:=0;
 BEGIN
 IF NOT public.betags_v16_rule_valid(r.config) OR (r.config->>'league_id' IS NOT NULL AND (r.config->>'league_id')::bigint NOT IN (39,78,140,61,135) AND NOT EXISTS(SELECT 1 FROM public.betags_v22a_leagues l WHERE l.league_id=(r.config->>'league_id')::bigint AND public.betags_v22h4_dynamic_allowed(l.league_id,l.temporada_actual))) THEN
 INSERT INTO public.betags_v23_bot_auto_runs(slot,user_id,bot_id,revision,evaluated_at,estado) VALUES(slot_id,r.user_id,r.bot_id,r.revision,clock_timestamp(),'REGLA_FUERA_ALCANCE');
 processed:=processed+1; CONTINUE; END IF;
 j:=public.betags_v17d_preview_internal(r.user_id,r.bot_id,r.revision);
 IF j->>'estado' IS DISTINCT FROM 'OK_PREVIEW_INTERNO' OR j->>'config_md5' IS DISTINCT FROM md5(r.config::text) OR j->>'revision' IS DISTINCT FROM r.revision::text OR j->>'pausada' IS DISTINCT FROM 'false' OR j->>'external_calls' IS DISTINCT FROM '0' OR j->>'observaciones_guardadas' IS DISTINCT FROM '0' OR j->>'solo_lectura' IS DISTINCT FROM 'true' OR j->>'envios_habilitados' IS DISTINCT FROM 'false' OR jsonb_typeof(j->'detalle') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Preview inconsistente'; END IF;
 IF (j->>'limite_200_alcanzado')::boolean IS TRUE THEN RAISE EXCEPTION 'Limite de candidatos alcanzado'; END IF;
 FOR e IN SELECT value FROM jsonb_array_elements(j->'detalle') WHERE value->>'estado' IN ('COINCIDENCIA_PROBABILIDAD','COINCIDENCIA_CON_CUOTA') LOOP
 t:=clock_timestamp();
 SELECT x.* INTO g FROM public.betags_v1_prediction_log x WHERE x.id=(e->>'prediction_id')::bigint AND x.fixture_id=(e->>'fixture_id')::bigint AND (x.league_id IN (39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(x.league_id,x.season)) AND x.kickoff=(e->>'kickoff')::timestamptz AND x.kickoff>=t+interval '3 hours' AND x.kickoff<=t+interval '48 hours' AND (r.config->>'model'='AUTO' OR x.generated_at>=r.created_at) AND x.generated_at<=t AND x.model_version='GEO_V1_PROSPECTIVO' AND x.source_kind='API_FOOTBALL' AND x.cutoff<=x.generated_at-interval '24 hours' AND x.latest_input_kickoff<x.cutoff AND x.season_fetched_at BETWEEN t-interval '72 hours' AND x.generated_at AND EXISTS(SELECT 1 FROM public.betags_v1_fixtures f WHERE f.fixture_id=x.fixture_id AND f.league_id=x.league_id AND f.season=x.season AND f.home_id=x.home_id AND f.away_id=x.away_id AND f.kickoff=x.kickoff AND f.status='NS' AND f.updated_at BETWEEN t-interval '6 hours' AND t) AND NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=x.id);
 IF NOT FOUND OR t>=c.valid_until OR clock_timestamp()>g.kickoff-interval '3 hours' THEN skip_n:=skip_n+1;CONTINUE; END IF;
 IF e->>'estado'='COINCIDENCIA_CON_CUOTA' AND NOT EXISTS(SELECT 1 FROM public.betags_v1_odds_snapshots s WHERE s.id=(e->>'snapshot_id')::bigint AND s.fixture_id=g.fixture_id AND s.kickoff=g.kickoff AND md5(s.payload::text)=e->>'snapshot_md5' AND s.provider_updated_at BETWEEN (CASE WHEN r.config->>'model'='AUTO' THEN '-infinity'::timestamptz ELSE t-interval '60 minutes' END) AND s.captured_at AND s.captured_at<=t AND s.captured_at<g.kickoff-interval '15 minutes' AND NOT EXISTS(SELECT 1 FROM public.betags_v1_odds_snapshots q WHERE q.fixture_id=g.fixture_id AND q.captured_at<=t AND (q.captured_at,q.id)>(s.captured_at,s.id))) THEN skip_n:=skip_n+1;CONTINUE; END IF;
 IF (j->>'requiere_cuota')::boolean AND e->>'estado'<>'COINCIDENCIA_CON_CUOTA' THEN skip_n:=skip_n+1;CONTINUE; END IF;
 eligible:=eligible+1;
 INSERT INTO public.betags_v17c_observations(user_id,bot_id,revision,fixture_id,prediction_id,observed_at,kickoff,config_md5,input_md5,evidence)
 VALUES(r.user_id,r.bot_id,r.revision,g.fixture_id,g.id,t,g.kickoff,md5(r.config::text),md5(g.inputs::text),(e-'observacion_guardada'-'observacion_existente')||jsonb_build_object('origen','AUTOMATICO_V23','observacion_guardada',true,'modo','SIMULACION'))
 ON CONFLICT(user_id,bot_id,revision,fixture_id) DO NOTHING;
 GET DIAGNOSTICS n=ROW_COUNT; nnew:=nnew+n; nold:=nold+1-n;
 END LOOP;
 INSERT INTO public.betags_v23_bot_auto_runs(slot,user_id,bot_id,revision,evaluated_at,estado,candidatos,revisados,coincidencias,nuevas,existentes,no_admitidas)
 VALUES(slot_id,r.user_id,r.bot_id,r.revision,clock_timestamp(),CASE WHEN (j->>'candidatos_totales')::integer=0 THEN 'SIN_CANDIDATOS' ELSE 'OK_EVALUACION_AUTOMATICA' END,(j->>'candidatos_totales')::integer,(j->>'revisados')::integer,eligible,nnew,nold,skip_n);
 processed:=processed+1;all_new:=all_new+nnew;
 EXCEPTION WHEN OTHERS THEN
 GET STACKED DIAGNOSTICS st=RETURNED_SQLSTATE;
 INSERT INTO public.betags_v23_bot_auto_runs(slot,user_id,bot_id,revision,evaluated_at,estado,sqlstate_code) VALUES(slot_id,r.user_id,r.bot_id,r.revision,clock_timestamp(),'ERROR_REVERTIDO',st);
 failures:=failures+1;
 END;
 END LOOP;
 UPDATE public.betags_v23_bot_auto_control SET last_tick=clock_timestamp(),last_state=CASE WHEN failures>0 THEN 'REVISAR_ERRORES' WHEN processed=0 THEN 'SIN_NUEVA_EVALUACION' ELSE 'OK' END WHERE singleton;
 RETURN jsonb_build_object('estado',CASE WHEN failures>0 THEN 'REVISAR_ERRORES' ELSE 'OK_AUTOMATICO' END,'procesados',processed,'errores',failures,'observaciones_nuevas',all_new,'external_calls',0,'mensajes_enviados',0);
 END $function$
