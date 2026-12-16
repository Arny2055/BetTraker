-- Window policy: legacy configs remain unchanged; explicit modes use one shared time policy.
CREATE OR REPLACE FUNCTION betags_radar_cache.window_open(c jsonb)
RETURNS interval LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT CASE coalesce(c->>'window_mode','LEGACY') WHEN 'CONTINUOUS' THEN interval '24 hours' WHEN 'H1' THEN interval '1 hour' WHEN 'H3' THEN interval '3 hours' WHEN 'H6' THEN interval '6 hours' WHEN 'H12' THEN interval '12 hours' WHEN 'H24' THEN interval '24 hours' WHEN 'LEGACY' THEN interval '48 hours' END
$$;
CREATE OR REPLACE FUNCTION betags_radar_cache.window_close(c jsonb)
RETURNS interval LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT CASE coalesce(c->>'window_mode','LEGACY') WHEN 'LEGACY' THEN interval '3 hours' WHEN 'CONTINUOUS' THEN interval '5 minutes' ELSE betags_radar_cache.window_open(c)-interval '5 minutes' END
$$;
CREATE OR REPLACE FUNCTION betags_radar_cache.window_due(c jsonb, ko timestamptz, t timestamptz)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT coalesce(ko>t+betags_radar_cache.window_close(c) AND ko<=t+betags_radar_cache.window_open(c),false)
$$;
CREATE OR REPLACE FUNCTION betags_radar_cache.alert_due(c jsonb, ko timestamptz, t timestamptz, buffer interval)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT coalesce(ko>t+betags_radar_cache.window_close(c)+buffer AND ko<=t+CASE WHEN coalesce(c->>'window_mode','LEGACY')='LEGACY' THEN interval '3 hours 5 minutes' ELSE betags_radar_cache.window_open(c) END,false)
$$;
CREATE OR REPLACE FUNCTION betags_radar_cache.quote_cut(c jsonb)
RETURNS interval LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT CASE WHEN coalesce(c->>'window_mode','LEGACY')='LEGACY' THEN interval '15 minutes' ELSE interval '5 minutes' END
$$;
CREATE OR REPLACE FUNCTION betags_radar_cache.feature_cut(c jsonb, ko timestamptz, t timestamptz)
RETURNS timestamptz LANGUAGE sql IMMUTABLE SET search_path TO '' AS $$
 SELECT least(t,ko-CASE WHEN coalesce(c->>'window_mode','LEGACY')='LEGACY' THEN interval '3 hours 40 seconds' ELSE interval '5 minutes' END)
$$;
REVOKE ALL ON FUNCTION betags_radar_cache.window_open(jsonb),betags_radar_cache.window_close(jsonb),betags_radar_cache.window_due(jsonb,timestamptz,timestamptz),betags_radar_cache.alert_due(jsonb,timestamptz,timestamptz,interval),betags_radar_cache.quote_cut(jsonb),betags_radar_cache.feature_cut(jsonb,timestamptz,timestamptz) FROM PUBLIC,anon,authenticated,service_role;

CREATE OR REPLACE FUNCTION public.betags_v16_rule_valid(p jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
DECLARE m text; s text; ix integer; lo numeric; hi numeric; qlo numeric; qhi numeric; ev numeric;
BEGIN
 IF p ? 'window_mode' THEN
  IF jsonb_typeof(p->'window_mode') IS DISTINCT FROM 'string' OR p->>'window_mode' NOT IN ('LEGACY','CONTINUOUS','H1','H3','H6','H12','H24') THEN RETURN false; END IF;
  p:=p-'window_mode';
 END IF;
 IF p ? 'advanced_filters' THEN
  IF p->>'model' IS DISTINCT FROM 'AUTO' OR NOT betags_features.valid_filters(p->'advanced_filters') THEN RETURN false; END IF;
  p:=p-'advanced_filters';
 END IF;
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR NOT (p ?& ARRAY['name','model','market','selection','prob_min','prob_max','league_id','odds_min','odds_max','ev_min']) OR (SELECT count(*) FROM jsonb_object_keys(p))<>(CASE WHEN p->>'model'='AUTO' THEN 11+CASE WHEN p ? 'confidence_min' THEN 1 ELSE 0 END+CASE WHEN p ? 'favorite_mode' THEN 1 ELSE 0 END ELSE 10 END) THEN RETURN false; END IF;
 IF jsonb_typeof(p->'name') IS DISTINCT FROM 'string' OR length(trim(p->>'name')) NOT BETWEEN 1 AND 80 THEN RETURN false; END IF;
 IF NOT coalesce(p->>'model' IN ('GEO','ADAPTIVE','ISOTONIC','LEAGUE','AUTO'),false) THEN RETURN false; END IF;
 IF p->>'model'='AUTO' AND (NOT (p ? 'bookmaker_id') OR jsonb_typeof(p->'bookmaker_id') IS DISTINCT FROM 'number' OR p->>'bookmaker_id' !~ '^(0|[1-9][0-9]{0,8})$' OR jsonb_typeof(p->'ev_min') IS DISTINCT FROM 'number' OR (p->>'ev_min')::numeric<0) THEN RETURN false; END IF;
 IF p ? 'confidence_min' AND NOT coalesce(p->>'model'='AUTO' AND jsonb_typeof(p->'confidence_min')='number' AND p->>'confidence_min' ~ '^(0|[1-9][0-9]?|100)$',false) THEN RETURN false; END IF;
 IF p ? 'favorite_mode' AND NOT coalesce(p->>'model'='AUTO' AND jsonb_typeof(p->'favorite_mode')='string' AND p->>'favorite_mode' IN ('ANY','FAVORITE','NON_FAVORITE'),false) THEN RETURN false; END IF;
 m:=p->>'market'; s:=p->>'selection';
 IF NOT coalesce((m='1X2' AND s IN ('LOCAL','EMPATE','VISITANTE')) OR (m='OU25' AND s IN ('OVER_25','UNDER_25')) OR (m='BTTS' AND s IN ('BTTS_SI','BTTS_NO')),false) OR (p->>'model'='ISOTONIC' AND m='1X2') THEN RETURN false; END IF;
 IF jsonb_typeof(p->'prob_min') IS DISTINCT FROM 'number' OR jsonb_typeof(p->'prob_max') IS DISTINCT FROM 'number' THEN RETURN false; END IF;
 lo:=(p->>'prob_min')::numeric; hi:=(p->>'prob_max')::numeric;
 IF NOT (lo BETWEEN 0 AND 1 AND hi BETWEEN lo AND 1) THEN RETURN false; END IF;
 IF p->'league_id'<>'null'::jsonb AND (jsonb_typeof(p->'league_id')<>'number' OR p->>'league_id' !~ '^[1-9][0-9]{0,8}$') THEN RETURN false; END IF;
 IF p->'odds_min'<>'null'::jsonb THEN IF jsonb_typeof(p->'odds_min')<>'number' THEN RETURN false; END IF; qlo:=(p->>'odds_min')::numeric; IF NOT(qlo>1 AND qlo<=1000) THEN RETURN false; END IF; END IF;
 IF p->'odds_max'<>'null'::jsonb THEN IF jsonb_typeof(p->'odds_max')<>'number' THEN RETURN false; END IF; qhi:=(p->>'odds_max')::numeric; IF NOT(qhi>1 AND qhi<=1000) THEN RETURN false; END IF; END IF;
 IF qlo>qhi THEN RETURN false; END IF;
 IF p->'ev_min'<>'null'::jsonb THEN IF jsonb_typeof(p->'ev_min')<>'number' THEN RETURN false; END IF; ev:=(p->>'ev_min')::numeric; IF NOT(ev BETWEEN -1 AND 10) THEN RETURN false; END IF; END IF;
 RETURN true;
EXCEPTION WHEN OTHERS THEN RETURN false;
END;$function$;

CREATE OR REPLACE FUNCTION public.betags_v16_save_bot(p_bot_id uuid, p_expected integer, p_config jsonb, p_paused boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET lock_timeout TO '3s'
AS $function$
DECLARE u uuid:=auth.uid(); r public.betags_v16_bot_revisions%ROWTYPE; v_limit integer;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers x WHERE x.user_id=u) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 IF p_bot_id IS NULL OR p_expected IS NULL OR p_expected NOT BETWEEN 0 AND 999 OR p_paused IS NULL OR NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida' USING ERRCODE='22023'; END IF;
 PERFORM pg_advisory_xact_lock(260025,hashtext(u::text));
 PERFORM pg_advisory_xact_lock(260016,hashtext(u::text));
 IF EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Cuenta suspendida' USING ERRCODE='42501'; END IF;
 v_limit:=CASE WHEN EXISTS(SELECT 1 FROM public.betags_v25_admins a WHERE a.user_id=u) THEN 30 ELSE coalesce((SELECT m.bot_limit FROM public.betags_v25_members m WHERE m.user_id=u),7) END;
 IF EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=u AND z.bot_id=p_bot_id) THEN RAISE EXCEPTION 'Bot eliminado' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM public.betags_v16_bot_revisions b WHERE b.user_id=u AND b.bot_id=p_bot_id ORDER BY b.revision DESC LIMIT 1;
 IF r.revision IS NOT NULL AND r.config ? 'window_mode' AND NOT p_config ? 'window_mode' THEN
  p_config:=p_config||jsonb_build_object('window_mode',r.config->'window_mode');
  IF NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida; actualiza el cliente' USING ERRCODE='22023'; END IF;
 END IF;
 -- Old clients omit this field: preserve the last explicit setting, never silently disable it.
 IF r.revision IS NOT NULL AND r.config ? 'confidence_min' AND NOT p_config ? 'confidence_min' THEN
  p_config:=p_config||jsonb_build_object('confidence_min',r.config->'confidence_min');
  IF NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida; actualiza el cliente' USING ERRCODE='22023'; END IF;
 END IF;
 IF r.revision IS NOT NULL AND r.config ? 'favorite_mode' AND NOT p_config ? 'favorite_mode' THEN
  p_config:=p_config||jsonb_build_object('favorite_mode',r.config->'favorite_mode');
  IF NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida; actualiza el cliente' USING ERRCODE='22023'; END IF;
 END IF;
 IF r.revision IS NOT NULL AND r.config ? 'advanced_filters' AND NOT p_config ? 'advanced_filters' THEN
  p_config:=p_config||jsonb_build_object('advanced_filters',r.config->'advanced_filters');
  IF NOT public.betags_v16_rule_valid(p_config) THEN RAISE EXCEPTION 'Regla invalida; actualiza el cliente' USING ERRCODE='22023'; END IF;
 END IF;
 IF r.revision=p_expected+1 AND r.config=p_config AND r.paused=p_paused THEN RETURN jsonb_build_object('estado','GUARDADO','bot_id',p_bot_id,'revision',r.revision,'repeticion',true,'external_calls',0); END IF;
 IF coalesce(r.revision,0)<>p_expected THEN RAISE EXCEPTION 'Version cambio; actualiza la lista' USING ERRCODE='40001'; END IF;
 IF p_expected=0 AND (SELECT count(DISTINCT b.bot_id) FROM public.betags_v16_bot_revisions b WHERE b.user_id=u AND NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id))>=v_limit THEN RAISE EXCEPTION 'Limite de % reglas',v_limit USING ERRCODE='22023'; END IF;
 INSERT INTO public.betags_v16_bot_revisions(user_id,bot_id,revision,config,paused) VALUES(u,p_bot_id,p_expected+1,p_config,p_paused);
 RETURN jsonb_build_object('estado','GUARDADO','bot_id',p_bot_id,'revision',p_expected+1,'external_calls',0);
END;$function$;

CREATE OR REPLACE FUNCTION public.betags_v17d_preview_internal(p_user_id uuid, p_bot_id uuid, p_revision integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
AS $function$
DECLARE u uuid:=p_user_id; r public.betags_v16_bot_revisions%ROWTYPE;
 t timestamptz:=statement_timestamp(); g record; s public.betags_v1_odds_snapshots%ROWTYPE; c jsonb; d jsonb; m jsonb; e jsonb; cf jsonb; rows jsonb:='[]';
 ix int; p numeric; quote numeric; selected_book bigint; selected_name text; state text; feature_state text; need_quote boolean; books bigint; matched_books bigint; seen int:=0; hits int:=0; existing_count int:=0; already_seen boolean; total int; truncated boolean;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers x WHERE x.user_id=u) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 IF p_bot_id IS NULL OR p_revision IS NULL OR p_revision<1 THEN RAISE EXCEPTION 'Solicitud invalida' USING ERRCODE='22023'; END IF;
 IF EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=u AND z.bot_id=p_bot_id) THEN RAISE EXCEPTION 'Bot eliminado' USING ERRCODE='22023'; END IF;
 SELECT * INTO r FROM public.betags_v16_bot_revisions x WHERE x.user_id=u AND x.bot_id=p_bot_id ORDER BY x.revision DESC LIMIT 1;
 IF NOT FOUND OR r.revision<>p_revision OR NOT public.betags_v16_rule_valid(r.config) THEN RAISE EXCEPTION 'Revision no vigente o invalida; actualiza'; END IF;
 c:=r.config; need_quote:=c->>'odds_min' IS NOT NULL OR c->>'odds_max' IS NOT NULL OR c->>'ev_min' IS NOT NULL;
 ix:=CASE c->>'selection' WHEN 'LOCAL' THEN 0 WHEN 'EMPATE' THEN 1 WHEN 'VISITANTE' THEN 2 WHEN 'OVER_25' THEN 3 WHEN 'UNDER_25' THEN 4 WHEN 'BTTS_SI' THEN 5 WHEN 'BTTS_NO' THEN 6 END;
 -- Rules must precede the prediction, not merely the evaluation. No backfill of old forecasts.
 SELECT count(*) INTO total FROM public.betags_v1_prediction_log x WHERE x.model_version='GEO_V1_PROSPECTIVO' AND (x.league_id IN (39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(x.league_id,x.season)) AND (c->>'model'='AUTO' OR x.generated_at>=r.created_at) AND x.generated_at<=t AND x.kickoff>t+betags_radar_cache.window_close(c) AND x.kickoff<=t+betags_radar_cache.window_open(c) AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint);
 truncated:=total>200;
 FOR g IN SELECT x.id,x.fixture_id,x.kickoff,x.generated_at,x.inputs,x.league_id,x.season,x.home_id,x.away_id,x.season_fetched_at,x.source_kind,x.cutoff,x.latest_input_kickoff,x.calendar_fetched_at FROM public.betags_v1_prediction_log x WHERE x.model_version='GEO_V1_PROSPECTIVO' AND (x.league_id IN (39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(x.league_id,x.season)) AND (c->>'model'='AUTO' OR x.generated_at>=r.created_at) AND x.generated_at<=t AND x.kickoff>t+betags_radar_cache.window_close(c) AND x.kickoff<=t+betags_radar_cache.window_open(c) AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint) ORDER BY x.kickoff,x.id LIMIT 200 LOOP
  seen:=seen+1; state:='IDENTIDAD_O_VIGENCIA'; p:=NULL; m:=NULL; books:=0; matched_books:=0; s:=NULL; quote:=NULL; selected_book:=NULL; selected_name:=NULL;
  IF g.source_kind='API_FOOTBALL' AND g.cutoff<=g.generated_at-interval '24 hours' AND g.latest_input_kickoff<g.cutoff AND g.season_fetched_at BETWEEN g.generated_at-interval '72 hours' AND g.generated_at AND g.season_fetched_at>=t-interval '72 hours' AND g.calendar_fetched_at BETWEEN g.generated_at-interval '6 hours' AND g.generated_at AND jsonb_typeof(g.inputs->'input_fixture_ids')='array' AND length(g.inputs->>'source_md5')=32 AND EXISTS(SELECT 1 FROM public.betags_v1_fixtures f WHERE f.fixture_id=g.fixture_id AND f.kickoff=g.kickoff AND f.league_id=g.league_id AND f.season=g.season AND f.home_id=g.home_id AND f.away_id=g.away_id AND f.status='NS' AND f.updated_at BETWEEN t-interval '6 hours' AND t) AND NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=g.id) THEN
   d:=public.betags_v17d_model_detail_internal(g.id);
   IF c->>'model'='AUTO' THEN m:=public.betags_v23_bot_operational_model(g.fixture_id,g.kickoff,d,c->>'market'); ELSE SELECT v INTO m FROM jsonb_array_elements(d->'modelos') v WHERE v->>'modelo'=c->>'model'; END IF;
   state:='MODELO_NO_CONCILIADO';
   IF d->>'estado'='OK' AND d->>'conflicto_archivo'='false' AND d->>'duplicidad'='false' AND m->>'estado'='REGISTRADO' AND (m->>'registrado_en')::timestamptz BETWEEN (CASE WHEN c->>'model'='AUTO' THEN '-infinity'::timestamptz ELSE r.created_at END) AND t THEN
    p:=(m->'probabilidades'->>ix)::numeric;
    state:=public.betags_v17c_filter(c,p,NULL);
    IF state='SIN_CUOTA_ADMITIDA' THEN
     -- Check only the most recent known snapshot. No fallback to an older quote.
     SELECT * INTO s FROM public.betags_v1_odds_snapshots x WHERE x.fixture_id=g.fixture_id AND x.captured_at<=t ORDER BY x.captured_at DESC,x.id DESC LIMIT 1;
     IF s.id IS NOT NULL AND s.kickoff=g.kickoff AND s.provider_updated_at BETWEEN (CASE WHEN c->>'model'='AUTO' THEN '-infinity'::timestamptz ELSE t-interval '60 minutes' END) AND s.captured_at AND (c->>'model'='AUTO' OR s.captured_at>=(m->>'registrado_en')::timestamptz) AND s.captured_at<g.kickoff-betags_radar_cache.quote_cut(c) AND (CASE WHEN (public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,t,s.payload)='CAPTURA_VIGENTE' OR (c->>'model'='AUTO' AND public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,t,s.payload)='CAPTURA_ANTIGUA')) THEN s.provider_updated_at=(s.payload->'response'->0->>'update')::timestamptz ELSE false END) THEN
      SELECT count(*),count(*) FILTER(WHERE public.betags_v17c_filter(c,p,o.odds)='COINCIDENCIA_CON_CUOTA' AND public.betags_v24_favorite_matches(c,s.payload,g.fixture_id,o.bookmaker_id))  ,min(o.odds),min(o.bookmaker_id),min(o.bookmaker_name) INTO books,matched_books,quote,selected_book,selected_name FROM public.betags_v45_rule_quotes(s.payload,g.fixture_id,c) o;
      state:=CASE WHEN c->>'model'='AUTO' AND books>1 THEN 'CUOTA_AMBIGUA' WHEN matched_books>0 THEN 'COINCIDENCIA_CON_CUOTA' WHEN books>0 THEN 'FUERA_CUOTA_EV' ELSE 'SIN_MERCADO_COMPLETO' END;
     END IF;
    END IF;
   END IF;
  END IF;
  e:=jsonb_build_object('fixture_id',g.fixture_id,'prediction_id',g.id,'kickoff',g.kickoff,'estado',state,'modelo',m->>'modelo','politica',CASE WHEN c->>'model'='AUTO' THEN 'AUTO_HISTORICO' END,'report_id',m->'report_id','bookmaker_id',CASE WHEN c->>'model'='AUTO' AND books=1 THEN selected_book END,'bookmaker_name',CASE WHEN c->>'model'='AUTO' AND books=1 THEN selected_name END,'cuota',CASE WHEN c->>'model'='AUTO' AND books=1 THEN quote END,'ev',CASE WHEN c->>'model'='AUTO' AND books=1 THEN p*quote-1 END,'version_modelo',m->>'version','modelo_registrado_en',m->>'registrado_en','probabilidad',p,'snapshot_id',CASE WHEN books>0 THEN s.id END,'snapshot_md5',CASE WHEN books>0 THEN md5(s.payload::text) END,'captured_at',CASE WHEN books>0 THEN s.captured_at END,'provider_updated_at',CASE WHEN books>0 THEN s.provider_updated_at END,'casas_admitidas',books,'casas_coincidentes',matched_books);
  IF state='COINCIDENCIA_CON_CUOTA' AND c->>'model'='AUTO' THEN
   cf:=public.betags_v23_confidence(g.id,s.id,c->>'market',c->>'selection',m->>'modelo',p,selected_book,quote);
   state:=public.betags_v24_confidence_filter(c,cf);
   e:=e||jsonb_build_object('estado',state,'confianza',cf);
   IF state<>'COINCIDENCIA_CON_CUOTA' THEN e:=e||jsonb_build_object('casas_coincidentes',0); END IF;
  END IF;
  IF state IN ('COINCIDENCIA_PROBABILIDAD','COINCIDENCIA_CON_CUOTA') THEN
   feature_state:=betags_features.check_filters(c,g.fixture_id,g.kickoff,betags_radar_cache.feature_cut(c,g.kickoff,t),false);
   IF feature_state<>'OK' THEN state:=feature_state;e:=e||jsonb_build_object('estado',state,'casas_coincidentes',0);END IF;
  END IF;
  IF state IN ('COINCIDENCIA_PROBABILIDAD','COINCIDENCIA_CON_CUOTA') THEN
   -- Only an observation, not a draft or delivery claim. Keep first match per revision/fixture.
   IF NOT betags_radar_cache.window_due(c,g.kickoff,clock_timestamp()) OR (need_quote AND c->>'model'<>'AUTO' AND s.provider_updated_at<clock_timestamp()-interval '60 minutes') THEN
    e:=e||jsonb_build_object('estado','VIGENCIA_AGOTADA_DURANTE_REVISION');
   ELSE
    hits:=hits+1;
    SELECT EXISTS(SELECT 1 FROM public.betags_v17c_observations x WHERE x.user_id=u AND x.bot_id=r.bot_id AND x.revision=r.revision AND x.fixture_id=g.fixture_id) INTO already_seen;
    IF already_seen THEN existing_count:=existing_count+1; END IF;
    e:=e||jsonb_build_object('observacion_existente',already_seen,'observacion_guardada',false);
   END IF;
  END IF;
  rows:=rows||jsonb_build_array(e);
 END LOOP;
 RETURN jsonb_build_object('estado','OK_PREVIEW_INTERNO','version','BETAGS_V17D1','bot_id',r.bot_id,'revision',r.revision,'pausada',r.paused,'config_md5',md5(c::text),'evaluado_en',t,'candidatos_totales',total,'revisados',seen,'coincidencias',hits,'coincidencias_sin_observacion',hits-existing_count,'observaciones_existentes',existing_count,'observaciones_guardadas',0,'limite_200_alcanzado',truncated,'requiere_cuota',need_quote,'detalle',rows,'solo_lectura',true,'automatico',false,'envios_habilitados',false,'external_calls',0,'mensajes_enviados',0);
END;$function$;

CREATE OR REPLACE FUNCTION public.betags_v17c_run(p_request_id uuid, p_bot_id uuid, p_revision integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
 SET lock_timeout TO '3s'
 SET statement_timeout TO '40s'
AS $function$
DECLARE u uuid:=auth.uid(); r public.betags_v16_bot_revisions%ROWTYPE; old_run public.betags_v17c_runs%ROWTYPE;
 t timestamptz:=statement_timestamp(); g record; s public.betags_v1_odds_snapshots%ROWTYPE; c jsonb; d jsonb; m jsonb; e jsonb; cf jsonb; j jsonb; rows jsonb:='[]';
 ix int; p numeric; quote numeric; selected_book bigint; selected_name text; state text; feature_state text; need_quote boolean; books bigint; matched_books bigint; seen int:=0; hits int:=0; inserted int:=0; n int; total int; truncated boolean;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers x WHERE x.user_id=u) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 IF p_request_id IS NULL OR p_bot_id IS NULL OR p_revision IS NULL OR p_revision<1 THEN RAISE EXCEPTION 'Solicitud invalida' USING ERRCODE='22023'; END IF;
 -- Serialize with V16 rule edits for the same user.
 PERFORM pg_advisory_xact_lock(260016,hashtext(u::text));
 IF EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=u AND z.bot_id=p_bot_id) THEN RAISE EXCEPTION 'Bot eliminado' USING ERRCODE='22023'; END IF;
 SELECT * INTO old_run FROM public.betags_v17c_runs x WHERE x.user_id=u AND x.request_id=p_request_id;
 IF FOUND THEN
  IF old_run.bot_id<>p_bot_id OR old_run.revision<>p_revision THEN RAISE EXCEPTION 'Solicitud en conflicto'; END IF;
  RETURN old_run.result||jsonb_build_object('repeticion',true);
 END IF;
 SELECT * INTO r FROM public.betags_v16_bot_revisions x WHERE x.user_id=u AND x.bot_id=p_bot_id ORDER BY x.revision DESC LIMIT 1;
 IF NOT FOUND OR r.revision<>p_revision OR NOT public.betags_v16_rule_valid(r.config) THEN RAISE EXCEPTION 'Revision no vigente o invalida; actualiza'; END IF;
 IF (SELECT count(*) FROM public.betags_v17c_runs x WHERE x.user_id=u)>=1000 THEN RAISE EXCEPTION 'Limite de 1000 consultas documentadas'; END IF;
 c:=r.config; need_quote:=c->>'odds_min' IS NOT NULL OR c->>'odds_max' IS NOT NULL OR c->>'ev_min' IS NOT NULL;
 ix:=CASE c->>'selection' WHEN 'LOCAL' THEN 0 WHEN 'EMPATE' THEN 1 WHEN 'VISITANTE' THEN 2 WHEN 'OVER_25' THEN 3 WHEN 'UNDER_25' THEN 4 WHEN 'BTTS_SI' THEN 5 WHEN 'BTTS_NO' THEN 6 END;
 -- Rules must precede the prediction, not merely the evaluation. No backfill of old forecasts.
 SELECT count(*) INTO total FROM public.betags_v1_prediction_log x WHERE x.model_version='GEO_V1_PROSPECTIVO' AND (c->>'model'='AUTO' OR x.generated_at>=r.created_at) AND x.generated_at<=t AND x.kickoff>t+betags_radar_cache.window_close(c) AND x.kickoff<=t+betags_radar_cache.window_open(c) AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint);
 truncated:=total>200;
 FOR g IN SELECT x.id,x.fixture_id,x.kickoff,x.generated_at,x.inputs,x.league_id,x.season,x.home_id,x.away_id,x.season_fetched_at,x.source_kind,x.cutoff,x.latest_input_kickoff,x.calendar_fetched_at FROM public.betags_v1_prediction_log x WHERE x.model_version='GEO_V1_PROSPECTIVO' AND (c->>'model'='AUTO' OR x.generated_at>=r.created_at) AND x.generated_at<=t AND x.kickoff>t+betags_radar_cache.window_close(c) AND x.kickoff<=t+betags_radar_cache.window_open(c) AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint) ORDER BY x.kickoff,x.id LIMIT 200 LOOP
  seen:=seen+1; state:='IDENTIDAD_O_VIGENCIA'; p:=NULL; m:=NULL; books:=0; matched_books:=0; s:=NULL; quote:=NULL; selected_book:=NULL; selected_name:=NULL;
  IF g.source_kind='API_FOOTBALL' AND g.cutoff<=g.generated_at-interval '24 hours' AND g.latest_input_kickoff<g.cutoff AND g.season_fetched_at BETWEEN g.generated_at-interval '72 hours' AND g.generated_at AND g.season_fetched_at>=t-interval '72 hours' AND g.calendar_fetched_at BETWEEN g.generated_at-interval '6 hours' AND g.generated_at AND jsonb_typeof(g.inputs->'input_fixture_ids')='array' AND length(g.inputs->>'source_md5')=32 AND EXISTS(SELECT 1 FROM public.betags_v1_fixtures f WHERE f.fixture_id=g.fixture_id AND f.kickoff=g.kickoff AND f.league_id=g.league_id AND f.season=g.season AND f.home_id=g.home_id AND f.away_id=g.away_id AND f.status='NS' AND f.updated_at BETWEEN t-interval '6 hours' AND t) AND NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=g.id) THEN
   d:=public.betags_v1_read_model_detail(g.id);
   IF c->>'model'='AUTO' THEN m:=public.betags_v23_bot_operational_model(g.fixture_id,g.kickoff,d,c->>'market'); ELSE SELECT v INTO m FROM jsonb_array_elements(d->'modelos') v WHERE v->>'modelo'=c->>'model'; END IF;
   state:='MODELO_NO_CONCILIADO';
   IF d->>'estado'='OK' AND d->>'conflicto_archivo'='false' AND d->>'duplicidad'='false' AND m->>'estado'='REGISTRADO' AND (m->>'registrado_en')::timestamptz BETWEEN (CASE WHEN c->>'model'='AUTO' THEN '-infinity'::timestamptz ELSE r.created_at END) AND t THEN
    p:=(m->'probabilidades'->>ix)::numeric;
    state:=public.betags_v17c_filter(c,p,NULL);
    IF state='SIN_CUOTA_ADMITIDA' THEN
     -- Check only the most recent known snapshot. No fallback to an older quote.
     SELECT * INTO s FROM public.betags_v1_odds_snapshots x WHERE x.fixture_id=g.fixture_id AND x.captured_at<=t ORDER BY x.captured_at DESC,x.id DESC LIMIT 1;
     IF s.id IS NOT NULL AND s.kickoff=g.kickoff AND s.provider_updated_at BETWEEN (CASE WHEN c->>'model'='AUTO' THEN '-infinity'::timestamptz ELSE t-interval '60 minutes' END) AND s.captured_at AND (c->>'model'='AUTO' OR s.captured_at>=(m->>'registrado_en')::timestamptz) AND s.captured_at<g.kickoff-betags_radar_cache.quote_cut(c) AND (CASE WHEN (public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,t,s.payload)='CAPTURA_VIGENTE' OR (c->>'model'='AUTO' AND public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,t,s.payload)='CAPTURA_ANTIGUA')) THEN s.provider_updated_at=(s.payload->'response'->0->>'update')::timestamptz ELSE false END) THEN
      SELECT count(*),count(*) FILTER(WHERE public.betags_v17c_filter(c,p,o.odds)='COINCIDENCIA_CON_CUOTA' AND public.betags_v24_favorite_matches(c,s.payload,g.fixture_id,o.bookmaker_id))  ,min(o.odds),min(o.bookmaker_id),min(o.bookmaker_name) INTO books,matched_books,quote,selected_book,selected_name FROM public.betags_v45_rule_quotes(s.payload,g.fixture_id,c) o;
      state:=CASE WHEN c->>'model'='AUTO' AND books>1 THEN 'CUOTA_AMBIGUA' WHEN matched_books>0 THEN 'COINCIDENCIA_CON_CUOTA' WHEN books>0 THEN 'FUERA_CUOTA_EV' ELSE 'SIN_MERCADO_COMPLETO' END;
     END IF;
    END IF;
   END IF;
  END IF;
  e:=jsonb_build_object('fixture_id',g.fixture_id,'prediction_id',g.id,'kickoff',g.kickoff,'estado',state,'modelo',m->>'modelo','politica',CASE WHEN c->>'model'='AUTO' THEN 'AUTO_HISTORICO' END,'report_id',m->'report_id','bookmaker_id',CASE WHEN c->>'model'='AUTO' AND books=1 THEN selected_book END,'bookmaker_name',CASE WHEN c->>'model'='AUTO' AND books=1 THEN selected_name END,'cuota',CASE WHEN c->>'model'='AUTO' AND books=1 THEN quote END,'ev',CASE WHEN c->>'model'='AUTO' AND books=1 THEN p*quote-1 END,'version_modelo',m->>'version','modelo_registrado_en',m->>'registrado_en','probabilidad',p,'snapshot_id',CASE WHEN books>0 THEN s.id END,'snapshot_md5',CASE WHEN books>0 THEN md5(s.payload::text) END,'captured_at',CASE WHEN books>0 THEN s.captured_at END,'provider_updated_at',CASE WHEN books>0 THEN s.provider_updated_at END,'casas_admitidas',books,'casas_coincidentes',matched_books);
  IF state='COINCIDENCIA_CON_CUOTA' AND c->>'model'='AUTO' THEN
   cf:=public.betags_v23_confidence(g.id,s.id,c->>'market',c->>'selection',m->>'modelo',p,selected_book,quote);
   state:=public.betags_v24_confidence_filter(c,cf);
   e:=e||jsonb_build_object('estado',state,'confianza',cf);
   IF state<>'COINCIDENCIA_CON_CUOTA' THEN e:=e||jsonb_build_object('casas_coincidentes',0); END IF;
  END IF;
  IF state IN ('COINCIDENCIA_PROBABILIDAD','COINCIDENCIA_CON_CUOTA') THEN
   feature_state:=betags_features.check_filters(c,g.fixture_id,g.kickoff,betags_radar_cache.feature_cut(c,g.kickoff,t),false);
   IF feature_state<>'OK' THEN state:=feature_state;e:=e||jsonb_build_object('estado',state,'casas_coincidentes',0);END IF;
  END IF;
  IF state IN ('COINCIDENCIA_PROBABILIDAD','COINCIDENCIA_CON_CUOTA') THEN
   -- Only an observation, not a draft or delivery claim. Keep first match per revision/fixture.
   IF NOT betags_radar_cache.window_due(c,g.kickoff,clock_timestamp()) OR (need_quote AND c->>'model'<>'AUTO' AND s.provider_updated_at<clock_timestamp()-interval '60 minutes') THEN
    e:=e||jsonb_build_object('estado','VIGENCIA_AGOTADA_DURANTE_REVISION');
   ELSE
    hits:=hits+1;
    INSERT INTO public.betags_v17c_observations(user_id,bot_id,revision,fixture_id,prediction_id,observed_at,kickoff,config_md5,input_md5,evidence) VALUES(u,r.bot_id,r.revision,g.fixture_id,g.id,t,g.kickoff,md5(c::text),md5(g.inputs::text),e) ON CONFLICT(user_id,bot_id,revision,fixture_id) DO NOTHING;
    GET DIAGNOSTICS n=ROW_COUNT; inserted:=inserted+n;
    e:=e||jsonb_build_object('observacion_nueva',n=1);
   END IF;
  END IF;
  rows:=rows||jsonb_build_array(e);
 END LOOP;
 j:=jsonb_build_object('estado','OK_SIMULACION_PROSPECTIVA','version','BETAGS_BOT_PROSPECTIVE_V17C','request_id',p_request_id,'bot_id',r.bot_id,'revision',r.revision,'pausada',r.paused,'config_md5',md5(c::text),'evaluado_en',t,'candidatos_totales',total,'revisados',seen,'coincidencias',hits,'observaciones_nuevas',inserted,'observaciones_existentes',hits-inserted,'limite_200_alcanzado',truncated,'requiere_cuota',need_quote,'detalle',rows,'repeticion',false,'automatico',false,'envios_habilitados',false,'external_calls',0,'mensajes_enviados',0);
 INSERT INTO public.betags_v17c_runs VALUES(u,p_request_id,r.bot_id,r.revision,md5(c::text),t,j);
 RETURN j;
END;$function$;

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
 t:=clock_timestamp();
 IF NOT c.enabled OR t>=c.valid_until OR NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_auto_control p WHERE p.singleton AND p.enabled AND p.valid_until>t AND p.last_error IS NULL) OR NOT EXISTS(SELECT 1 FROM public.betags_v1_automation_control a WHERE a.singleton AND a.enabled) THEN
 UPDATE public.betags_v23_bot_auto_control SET last_tick=t,last_state='PAUSADO_O_VENCIDO' WHERE singleton;
 RETURN jsonb_build_object('estado','PAUSADO_O_VENCIDO','external_calls',0); END IF;
 FOR r IN SELECT b.* FROM (SELECT DISTINCT ON(user_id,bot_id) * FROM public.betags_v16_bot_revisions ORDER BY user_id,bot_id,revision DESC)b JOIN public.betags_v1_readers a USING(user_id) WHERE NOT b.paused AND NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id) ORDER BY (SELECT max(z.evaluated_at) FROM public.betags_v23_bot_auto_runs z WHERE z.user_id=b.user_id AND z.bot_id=b.bot_id AND z.revision=b.revision) ASC NULLS FIRST,b.user_id,b.bot_id LIMIT 30 LOOP
 IF coalesce(r.config->>'window_mode','LEGACY')='LEGACY' AND mod(extract(minute from clock_timestamp())::integer,30)<7 THEN CONTINUE; END IF;
 slot_id:=floor(extract(epoch FROM clock_timestamp())/CASE WHEN coalesce(r.config->>'window_mode','LEGACY')='LEGACY' THEN 1800 ELSE 60 END)::bigint;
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
 SELECT x.* INTO g FROM public.betags_v1_prediction_log x WHERE x.id=(e->>'prediction_id')::bigint AND x.fixture_id=(e->>'fixture_id')::bigint AND (x.league_id IN (39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(x.league_id,x.season)) AND x.kickoff=(e->>'kickoff')::timestamptz AND x.kickoff>t+betags_radar_cache.window_close(r.config) AND x.kickoff<=t+betags_radar_cache.window_open(r.config) AND (r.config->>'model'='AUTO' OR x.generated_at>=r.created_at) AND x.generated_at<=t AND x.model_version='GEO_V1_PROSPECTIVO' AND x.source_kind='API_FOOTBALL' AND x.cutoff<=x.generated_at-interval '24 hours' AND x.latest_input_kickoff<x.cutoff AND x.season_fetched_at BETWEEN t-interval '72 hours' AND x.generated_at AND EXISTS(SELECT 1 FROM public.betags_v1_fixtures f WHERE f.fixture_id=x.fixture_id AND f.league_id=x.league_id AND f.season=x.season AND f.home_id=x.home_id AND f.away_id=x.away_id AND f.kickoff=x.kickoff AND f.status='NS' AND f.updated_at BETWEEN t-interval '6 hours' AND t) AND NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=x.id);
 IF NOT FOUND OR t>=c.valid_until OR NOT betags_radar_cache.window_due(r.config,g.kickoff,clock_timestamp()) THEN skip_n:=skip_n+1;CONTINUE; END IF;
 IF e->>'estado'='COINCIDENCIA_CON_CUOTA' AND NOT EXISTS(SELECT 1 FROM public.betags_v1_odds_snapshots s WHERE s.id=(e->>'snapshot_id')::bigint AND s.fixture_id=g.fixture_id AND s.kickoff=g.kickoff AND md5(s.payload::text)=e->>'snapshot_md5' AND s.provider_updated_at BETWEEN (CASE WHEN r.config->>'model'='AUTO' THEN '-infinity'::timestamptz ELSE t-interval '60 minutes' END) AND s.captured_at AND s.captured_at<=t AND s.captured_at<g.kickoff-betags_radar_cache.quote_cut(r.config) AND NOT EXISTS(SELECT 1 FROM public.betags_v1_odds_snapshots q WHERE q.fixture_id=g.fixture_id AND q.captured_at<=t AND (q.captured_at,q.id)>(s.captured_at,s.id))) THEN skip_n:=skip_n+1;CONTINUE; END IF;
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
 END $function$;

CREATE OR REPLACE FUNCTION public.betags_v24_bot_radar_internal(p_user_id uuid, p_bot_id uuid, p_revision integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
 SET jit TO 'off'
AS $function$
DECLARE b public.betags_v16_bot_revisions%ROWTYPE;c jsonb;cache jsonb;cache_at timestamptz;t timestamptz:=statement_timestamp();r record;k jsonb;rowj jsonb;reason text;cat text;fresh boolean;outrows jsonb:='[]'::jsonb;n_c integer:=0;n_s integer:=0;n_d integer:=0;n_pending integer:=0;
BEGIN
 IF p_user_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers WHERE user_id=p_user_id) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 SELECT * INTO b FROM public.betags_v16_bot_revisions WHERE user_id=p_user_id AND bot_id=p_bot_id ORDER BY revision DESC LIMIT 1;
 IF NOT FOUND OR b.revision IS DISTINCT FROM p_revision OR NOT public.betags_v16_rule_valid(b.config) OR EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots WHERE user_id=p_user_id AND bot_id=p_bot_id) THEN RAISE EXCEPTION 'Bot o revision no vigente' USING ERRCODE='22023'; END IF;
 c:=b.config;
 SELECT v.payload,v.computed_at INTO cache,cache_at FROM betags_radar_cache.bot_visual v WHERE v.user_id=p_user_id AND v.bot_id=p_bot_id AND v.revision=p_revision AND v.computed_at BETWEEN t-interval '10 minutes' AND t AND v.payload->>'estado'='OK_RADAR';
 FOR r IN SELECT f.* FROM public.betags_v1_fixtures f JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season AND l.plaza IS NOT NULL
 WHERE f.status='NS' AND f.kickoff>t AND f.kickoff<=t+interval '72 hours' AND (f.league_id IN(39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 AND (c->>'league_id' IS NULL OR f.league_id=(c->>'league_id')::bigint) ORDER BY f.kickoff,f.fixture_id
 LOOP
  k:=NULL;
  SELECT x INTO k FROM jsonb_array_elements(cache->'rows') x WHERE (x->>'fixture_id')::bigint=r.fixture_id AND (x->>'kickoff')::timestamptz=r.kickoff AND (x->>'calendar_updated_at')::timestamptz=r.updated_at AND (x->>'league_id')::bigint=r.league_id AND x->>'home_team'=r.home_team AND x->>'away_team'=r.away_team LIMIT 1;
  reason:=CASE WHEN r.updated_at IS NULL OR r.updated_at NOT BETWEEN t-interval '6 hours' AND t THEN 'CALENDARIO_DESACTUALIZADO' WHEN k IS NULL THEN 'RADAR_PREPARANDO' WHEN r.kickoff<=t+betags_radar_cache.window_close(c) THEN 'FUERA_VENTANA_OPERATIVA' WHEN r.kickoff>t+betags_radar_cache.window_open(c) THEN 'PENDIENTE_VENTANA_OPERATIVA' ELSE k->>'motivo' END;
  fresh:=k IS NOT NULL AND k->>'datos_vigentes'='true' AND reason NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA','RADAR_PREPARANDO');
  cat:=CASE WHEN fresh AND reason IN ('COINCIDENCIA_CON_CUOTA','COINCIDENCIA_PROBABILIDAD') THEN 'CONFIRMADO' WHEN fresh AND reason IN ('FUERA_PROBABILIDAD','FUERA_CUOTA_EV','FUERA_CONFIANZA','FUERA_ESTADISTICA') THEN 'DESCARTADO' ELSE 'SEGUIMIENTO' END;
  IF k IS NULL THEN n_pending:=n_pending+1;END IF;
  rowj:=(CASE WHEN fresh THEN k ELSE '{}'::jsonb END)||jsonb_build_object('fixture_id',r.fixture_id,'kickoff',r.kickoff,'home_team',r.home_team,'away_team',r.away_team,'home_logo',r.home_logo,'away_logo',r.away_logo,'league',r.league_name,'league_id',r.league_id,'season_visual',r.season,'categoria',cat,'motivo',reason,'calendar_updated_at',r.updated_at,'bookmaker_id',CASE WHEN k->>'bookmaker_id' IS NOT NULL THEN k->'bookmaker_id' ELSE k->'cuota_archivada_visual'->'bookmaker_id' END,'bookmaker_name',coalesce(k->>'bookmaker_name',k->'cuota_archivada_visual'->>'bookmaker_name'),'datos_vigentes',fresh,'pausado',b.paused,'evaluacion_at',cache_at);
  outrows:=outrows||jsonb_build_array(rowj);
  CASE cat WHEN 'CONFIRMADO' THEN n_c:=n_c+1; WHEN 'DESCARTADO' THEN n_d:=n_d+1; ELSE n_s:=n_s+1; END CASE;
 END LOOP;
 RETURN jsonb_build_object('estado','OK_RADAR','bot_id',p_bot_id,'revision',p_revision,'now',coalesce(cache_at,t),'read_at',t,'horizonte_horas',72,'window_mode',coalesce(c->>'window_mode','LEGACY'),'window_start_minutes',extract(epoch from betags_radar_cache.window_open(c))/60,'window_end_minutes',extract(epoch from betags_radar_cache.window_close(c))/60,'external_calls',0,'solo_lectura',true,'rows',outrows,'confirmados',n_c,'seguimiento',n_s,'descartados',n_d,'visual_cache_at',cache_at,'cache_pending',cache_at IS NULL OR n_pending>0,'cache_pending_rows',n_pending,'lectura_cache',true);
END $function$;

CREATE OR REPLACE FUNCTION betags_radar_cache.build_bot_radar(p_user_id uuid, p_bot_id uuid, p_revision integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
 SET work_mem TO '32MB'
 SET jit TO 'off'
AS $function$
DECLARE b public.betags_v16_bot_revisions%ROWTYPE; c jsonb; pv jsonb; outrows jsonb; t timestamptz:=statement_timestamp();
BEGIN
 IF p_user_id IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers WHERE user_id=p_user_id) THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501'; END IF;
 SELECT * INTO b FROM public.betags_v16_bot_revisions WHERE user_id=p_user_id AND bot_id=p_bot_id ORDER BY revision DESC LIMIT 1;
 IF NOT FOUND OR b.revision IS DISTINCT FROM p_revision OR NOT public.betags_v16_rule_valid(b.config) OR EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots WHERE user_id=p_user_id AND bot_id=p_bot_id) THEN RAISE EXCEPTION 'Bot o revision no vigente' USING ERRCODE='22023'; END IF;
 c:=b.config; pv:=public.betags_v17d_preview_internal(p_user_id,p_bot_id,p_revision);
 WITH candidates AS MATERIALIZED (
 SELECT f.* FROM public.betags_v1_fixtures f JOIN public.betags_v22a_leagues l ON l.league_id=f.league_id AND l.temporada_actual=f.season AND l.plaza IS NOT NULL
 WHERE f.status='NS' AND f.kickoff>t AND f.kickoff<=t+interval '72 hours'
 AND (f.league_id IN(39,78,140,61,135) OR public.betags_v22h4_dynamic_allowed(f.league_id,f.season))
 AND (c->>'league_id' IS NULL OR f.league_id=(c->>'league_id')::bigint)
 ), evaluated AS MATERIALIZED (
 SELECT DISTINCT ON ((e->>'fixture_id')::bigint) e FROM jsonb_array_elements(pv->'detalle') e
 ORDER BY (e->>'fixture_id')::bigint,(e->>'prediction_id')::bigint DESC
 ), combined AS (
 SELECT f.*,e.e,CASE
 WHEN f.updated_at NOT BETWEEN t-interval '6 hours' AND t OR f.updated_at IS NULL THEN 'CALENDARIO_DESACTUALIZADO'
 WHEN pv->>'limite_200_alcanzado'='true' THEN 'EVALUACION_INCOMPLETA'
 WHEN f.kickoff<=t+betags_radar_cache.window_close(c) THEN 'FUERA_VENTANA_OPERATIVA'
 WHEN f.kickoff>t+betags_radar_cache.window_open(c) THEN 'PENDIENTE_VENTANA_OPERATIVA'
 WHEN e.e IS NULL THEN 'PENDIENTE_PRONOSTICO'
 ELSE e.e->>'estado' END motivo
 FROM candidates f LEFT JOIN evaluated e ON (e.e->>'fixture_id')::bigint=f.fixture_id AND (e.e->>'kickoff')::timestamptz=f.kickoff
 ), classified AS (
 SELECT f.*,CASE WHEN motivo IN ('COINCIDENCIA_CON_CUOTA','COINCIDENCIA_PROBABILIDAD') THEN 'CONFIRMADO'
 WHEN motivo IN ('FUERA_PROBABILIDAD','FUERA_CUOTA_EV','FUERA_CONFIANZA','FUERA_ESTADISTICA') THEN 'DESCARTADO' ELSE 'SEGUIMIENTO' END categoria FROM combined f
 ), visual_registered AS MATERIALIZED (
 SELECT r.fixture_id,r.kickoff,g.id AS prediction_id,CASE WHEN c->>'model'='AUTO' THEN public.betags_v23_bot_operational_model(r.fixture_id,r.kickoff,d.detail,c->>'market') ELSE (SELECT m FROM jsonb_array_elements(d.detail->'modelos') m WHERE m->>'modelo'=c->>'model' AND m->>'estado'='REGISTRADO' LIMIT 1) END AS model
 FROM classified r
 JOIN public.betags_v1_prediction_log g ON g.fixture_id=r.fixture_id AND g.kickoff=r.kickoff AND g.league_id=r.league_id AND g.season=r.season AND g.home_id=r.home_id AND g.away_id=r.away_id AND g.model_version='GEO_V1_PROSPECTIVO'
 CROSS JOIN LATERAL (SELECT public.betags_v17d_model_detail_internal(g.id) AS detail) d
 WHERE r.e->>'probabilidad' IS NULL AND r.motivo NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA')
 AND d.detail->>'estado'='OK' AND d.detail->>'conflicto_archivo'='false' AND d.detail->>'duplicidad'='false'
 ), preview_candidates AS MATERIALIZED (
 SELECT r.fixture_id,r.kickoff,r.league_id,r.season,r.home_id,r.away_id
 FROM classified r
 WHERE r.e->>'probabilidad' IS NULL AND r.motivo NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA')
 AND c->>'model' IN ('AUTO','GEO') AND r.kickoff>t+interval '5 minutes'
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts a WHERE a.fixture_id=r.fixture_id)
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_prediction_log g WHERE g.fixture_id=r.fixture_id AND g.model_version='GEO_V1_PROSPECTIVO')
 ), visual_preview AS MATERIALIZED (
 SELECT r.fixture_id,r.kickoff,cached.model
 FROM preview_candidates r
 JOIN betags_radar_cache.geo_preview cached ON cached.fixture_id=r.fixture_id AND cached.kickoff=r.kickoff AND cached.league_id=r.league_id AND cached.season=r.season AND cached.home_id=r.home_id AND cached.away_id=r.away_id
 JOIN classified f ON f.fixture_id=r.fixture_id AND f.kickoff=r.kickoff AND f.updated_at=cached.calendar_at
 JOIN public.betags_v1_season_cache s ON s.league_id=r.league_id AND s.season=r.season AND s.fetched_at=cached.source_at
 JOIN public.betags_v22b_manifest m ON m.league_id=r.league_id AND m.season=r.season AND m.uso='ACTUAL' AND m.source_fetched_at=cached.source_at AND m.source_hash=cached.source_hash AND m.structure_ok AND m.apta_backtest
 WHERE cached.computed_at BETWEEN t-interval '20 minutes' AND t AND cached.source_at BETWEEN t-interval '72 hours' AND t
 ), visual_models AS MATERIALIZED (
 SELECT fixture_id,kickoff,model FROM visual_registered WHERE model->>'estado'='REGISTRADO'
 UNION ALL SELECT fixture_id,kickoff,model FROM visual_preview
 ), registered_confidence_candidates AS MATERIALIZED (
 SELECT r.fixture_id,r.kickoff,r.e,g AS g,f AS f,h.value AS h,
 CASE WHEN c->>'model'='AUTO' THEN h.value->>'winner' ELSE c->>'model' END AS mode,
 least(t,r.kickoff-interval '5 minutes') AS cutoff
 FROM classified r
 JOIN public.betags_v1_prediction_log g ON g.fixture_id=r.fixture_id AND g.kickoff=r.kickoff AND g.home_id=r.home_id AND g.away_id=r.away_id AND g.league_id=r.league_id AND g.season=r.season AND g.model_version='GEO_V1_PROSPECTIVO'
 JOIN public.betags_v23_frozen_auto_models f ON f.prediction_id=g.id AND f.fixture_id=g.fixture_id AND f.kickoff=g.kickoff AND f.input_md5=md5(g.inputs::text) AND f.frozen_at BETWEEN g.generated_at AND least(t,r.kickoff-interval '5 minutes')
 CROSS JOIN LATERAL jsonb_array_elements(f.historical) h
 WHERE r.motivo NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA')
 AND (r.e->'confianza' IS NULL OR r.e->'confianza'='null'::jsonb)
 AND c->>'model' IN ('AUTO','GEO','ADAPTIVE') AND h.value->>'market'=c->>'market'
 AND h.value->>'winner' IN ('GEO','ADAPTIVE','DC','CAL_GEO','REFERENCIA')
 AND (r.e->>'modelo' IS NULL OR r.e->>'modelo'=CASE WHEN c->>'model'='AUTO' THEN h.value->>'winner' ELSE c->>'model' END)
 AND (r.e->>'prediction_id' IS NULL OR (r.e->>'prediction_id')::bigint=g.id)
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts x WHERE x.fixture_id=g.fixture_id)
 AND (SELECT count(*) FROM public.betags_v1_prediction_log x WHERE x.fixture_id=g.fixture_id AND x.kickoff=g.kickoff AND x.model_version='GEO_V1_PROSPECTIVO')=1
 AND (c->>'model'<>'ADAPTIVE' OR EXISTS(SELECT 1 FROM public.betags_v1_adaptive_pairs a WHERE a.prediction_id=g.id AND a.input_md5=f.input_md5 AND a.paired_at<=f.frozen_at))
 ), registered_confidence AS MATERIALIZED (
 SELECT r.fixture_id,r.kickoff,public.betags_v24_confidence_core(r.g,r.f,r.h,c->>'market',r.mode,r.cutoff) AS cf
 FROM registered_confidence_candidates r
 )
 SELECT coalesce(jsonb_agg(coalesce(e,'{}'::jsonb)||jsonb_build_object(
 'fixture_id',fixture_id,'kickoff',kickoff,'home_team',home_team,'away_team',away_team,'home_logo',home_logo,'away_logo',away_logo,'league',league_name,'league_id',league_id,'season_visual',season,'categoria',categoria,'motivo',motivo,'calendar_updated_at',updated_at,'bookmaker_id',e->'bookmaker_id','bookmaker_name',e->'bookmaker_name',
 'datos_vigentes',motivo NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA'),'pausado',b.paused,
 'probabilidad_visual',CASE WHEN e->>'probabilidad' IS NULL THEN (
 SELECT jsonb_build_object('probabilidad',v.model->'probabilidades'->(CASE c->>'selection' WHEN 'LOCAL' THEN 0 WHEN 'EMPATE' THEN 1 WHEN 'VISITANTE' THEN 2 WHEN 'OVER_25' THEN 3 WHEN 'UNDER_25' THEN 4 WHEN 'BTTS_SI' THEN 5 WHEN 'BTTS_NO' THEN 6 END),'modelo',v.model->>'modelo','estado',v.model->>'estado','version',v.model->>'version','fecha',v.model->'registrado_en','solo_informativa',true)
 FROM visual_models v WHERE v.fixture_id=r.fixture_id AND v.kickoff=r.kickoff LIMIT 1) END,
 'confianza_visual',CASE WHEN motivo NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA') AND (e->'confianza' IS NULL OR e->'confianza'='null'::jsonb) THEN (
 SELECT z.cf FROM registered_confidence z WHERE z.fixture_id=r.fixture_id AND z.kickoff=r.kickoff AND z.cf->>'estado'='EXPERIMENTAL' LIMIT 1) END,
 'cuota_archivada_visual',CASE WHEN e->>'cuota' IS NULL AND motivo NOT IN ('CALENDARIO_DESACTUALIZADO','IDENTIDAD_O_VIGENCIA','EVALUACION_INCOMPLETA') THEN (
 SELECT CASE WHEN count(*)=1 THEN jsonb_build_object('cuota',min(q.odds),'captured_at',max(s.captured_at),'provider_updated_at',max(s.provider_updated_at),'bookmaker_id',min(q.bookmaker_id),'bookmaker_name',min(q.bookmaker_name),'solo_informativa',true) END
 FROM (SELECT z.* FROM public.betags_v1_odds_snapshots z WHERE z.fixture_id=r.fixture_id AND z.kickoff=r.kickoff AND z.captured_at<=t AND z.captured_at<r.kickoff AND z.provider_updated_at<=z.captured_at ORDER BY z.captured_at DESC,z.id DESC LIMIT 1) s
 CROSS JOIN LATERAL public.betags_v45_rule_quotes(s.payload,r.fixture_id,c) q
 ) END
 ) ORDER BY kickoff,fixture_id),'[]'::jsonb) INTO outrows FROM classified r;

 -- Informational data is never copied into the operational EV, probabilities or classification.
 WITH rows AS MATERIALIZED (
 SELECT x.value AS row,x.ordinality AS pos,
 CASE WHEN x.value->>'datos_vigentes'='true' THEN coalesce((x.value->>'probabilidad')::numeric,(x.value->'probabilidad_visual'->>'probabilidad')::numeric) END AS prob,
 CASE WHEN x.value->>'datos_vigentes'='true' THEN coalesce((x.value->>'cuota')::numeric,(x.value->'cuota_archivada_visual'->>'cuota')::numeric) END AS quote
 FROM jsonb_array_elements(outrows) WITH ORDINALITY x(value,ordinality)
 ), preview_confidence_candidates AS MATERIALIZED (
 SELECT a.pos,(a.row->>'league_id')::bigint AS league_id,(a.row->>'season_visual')::int AS season
 FROM rows a
 WHERE a.row->>'datos_vigentes'='true' AND a.row->'probabilidad_visual'->>'estado'='PREVIA_NO_REGISTRADA' AND a.row->'probabilidad_visual'->>'modelo'='GEO'
 AND a.row->'confianza'->>'score' IS NULL AND a.row->'confianza_visual'->>'score' IS NULL AND a.row->>'league_id'<>'2'
 ), preview_leagues AS MATERIALIZED (
 SELECT DISTINCT league_id,season FROM preview_confidence_candidates
 ), preview_league_confidence AS MATERIALIZED (
 SELECT f.league_id,f.season,public.betags_v24_confidence_core(
 jsonb_populate_record(NULL::public.betags_v1_prediction_log,jsonb_build_object('league_id',f.league_id,'season',f.season)),
 jsonb_populate_record(NULL::public.betags_v23_frozen_auto_models,jsonb_build_object('frozen_at',t)),
 jsonb_build_object('report_id',rep.id),c->>'market','GEO',t) AS cf
 FROM preview_leagues f
 LEFT JOIN LATERAL (
 SELECT v.id FROM public.betags_v22e2_reports v WHERE v.estado='OK' AND v.evaluated_at<=t
 AND v.retrospective->>'estado'='SELECTOR_RETROSPECTIVO_OK'
 AND EXISTS(SELECT 1 FROM jsonb_array_elements(v.retrospective->'matriz') m WHERE m->>'league_id'=f.league_id::text AND m->>'mercado'=c->>'market' AND m->>'muestra_ok'='true')
 ORDER BY v.evaluated_at DESC,v.id DESC LIMIT 1
 ) rep ON true
 ), preview_confidence AS MATERIALIZED (
 SELECT a.pos,f.cf FROM preview_confidence_candidates a JOIN preview_league_confidence f USING(league_id,season)

 )
 SELECT coalesce(jsonb_agg(a.row
 || CASE WHEN a.row->>'ev' IS NULL AND a.prob BETWEEN 0 AND 1 AND a.quote>1 AND a.quote<=1000 THEN
 jsonb_build_object('ev_visual',jsonb_build_object('ev',a.prob*a.quote-1,'probabilidad',a.prob,'cuota',a.quote,'solo_informativa',true,'cuota_archivada',a.row->>'cuota' IS NULL,'previa',coalesce(a.row->'probabilidad_visual'->>'estado'='PREVIA_NO_REGISTRADA',false))) ELSE '{}'::jsonb END
 || CASE WHEN pc.cf->>'estado'='EXPERIMENTAL' AND pc.cf->>'score' IS NOT NULL THEN jsonb_build_object('confianza_visual',pc.cf||jsonb_build_object('previa',true,'solo_informativa',true)) ELSE '{}'::jsonb END
 ORDER BY a.pos),'[]'::jsonb) INTO outrows
 FROM rows a LEFT JOIN preview_confidence pc USING(pos);
 RETURN jsonb_build_object('estado','OK_RADAR','bot_id',p_bot_id,'revision',p_revision,'now',t,'horizonte_horas',72,'window_mode',coalesce(c->>'window_mode','LEGACY'),'window_start_minutes',extract(epoch from betags_radar_cache.window_open(c))/60,'window_end_minutes',extract(epoch from betags_radar_cache.window_close(c))/60,'external_calls',0,'solo_lectura',true,'rows',outrows,'confirmados',(SELECT count(*) FROM jsonb_array_elements(outrows) x WHERE x->>'categoria'='CONFIRMADO'),'seguimiento',(SELECT count(*) FROM jsonb_array_elements(outrows) x WHERE x->>'categoria'='SEGUIMIENTO'),'descartados',(SELECT count(*) FROM jsonb_array_elements(outrows) x WHERE x->>'categoria'='DESCARTADO'));
END $function$;

CREATE OR REPLACE FUNCTION public.betags_v23_bot_telegram_candidates()
 RETURNS TABLE(prediction_id bigint, fixture_id bigint, snapshot_id bigint, kickoff timestamp with time zone, expires_at timestamp with time zone, model_key text, payload jsonb)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
WITH rules AS MATERIALIZED (
 SELECT b.* FROM (SELECT DISTINCT ON(b.user_id,b.bot_id) b.* FROM public.betags_v16_bot_revisions b JOIN public.betags_v23_telegram_ledger_config c ON c.user_id=b.user_id ORDER BY b.user_id,b.bot_id,b.revision DESC) b
 WHERE NOT b.paused AND b.config->>'model'='AUTO' AND public.betags_v16_rule_valid(b.config) AND NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots d WHERE d.user_id=b.user_id AND d.bot_id=b.bot_id)
), previews AS MATERIALIZED (
 SELECT b.*,public.betags_v17d_preview_internal(b.user_id,b.bot_id,b.revision) j FROM rules b
), matches AS MATERIALIZED (
 SELECT b.bot_id,b.revision,b.config->>'name' bot_name,b.config->>'market' mk,b.config->>'selection' sk,b.config cfg,(e-'observacion_existente'-'observacion_guardada') e,
 (e->>'prediction_id')::bigint pid,(e->>'fixture_id')::bigint fid,(e->>'snapshot_id')::bigint sid,(e->>'kickoff')::timestamptz ko,(e->>'bookmaker_id')::bigint bk,
 (e->>'probabilidad')::numeric pr,(e->>'cuota')::numeric q,(e->>'ev')::numeric ev
 FROM previews b CROSS JOIN LATERAL jsonb_array_elements(b.j->'detalle') e
 WHERE b.j->>'estado'='OK_PREVIEW_INTERNO' AND b.j->>'limite_200_alcanzado'='false' AND e->>'estado'='COINCIDENCIA_CON_CUOTA'
), valid AS MATERIALIZED (
 SELECT m.*,g.home_team,g.away_team,o.bookmaker_name,s.captured_at,s.provider_updated_at
 FROM matches m JOIN public.betags_v1_prediction_log g ON g.id=m.pid AND g.fixture_id=m.fid AND g.kickoff=m.ko
 JOIN public.betags_v1_odds_snapshots s ON s.id=m.sid AND s.fixture_id=m.fid AND s.kickoff=m.ko AND md5(s.payload::text)=m.e->>'snapshot_md5'
 CROSS JOIN LATERAL public.betags_v1_parse_odds(s.payload,m.fid) o
 WHERE o.market=m.mk AND o.selection=m.sk AND o.bookmaker_id=m.bk AND o.odds=m.q
 AND betags_radar_cache.alert_due(m.cfg,m.ko,statement_timestamp(),interval '40 seconds')
 AND m.pr>0 AND m.pr<1 AND m.q>1 AND m.ev>=0 AND abs(m.ev-(m.pr*m.q-1))<1e-7 AND s.provider_updated_at<=s.captured_at AND s.captured_at<=statement_timestamp()
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_telegram_drafts d JOIN public.betags_v1_telegram_deliveries dl ON dl.draft_id=d.id CROSS JOIN LATERAL jsonb_array_elements(d.payload->'selecciones') x WHERE d.fixture_id=m.fid AND d.kickoff=m.ko AND x->>'market'=m.mk AND x->>'selection'=m.sk)
), picks AS (
 SELECT pid,fid,sid,ko,mk,sk,bk,pr,q,ev,home_team,away_team,bookmaker_name,captured_at,provider_updated_at,e,
 min(ko-betags_radar_cache.window_close(cfg)) expires_at,jsonb_agg(bot_name ORDER BY bot_id) bot_names,jsonb_agg(jsonb_build_object('bot_id',bot_id,'revision',revision,'name',bot_name) ORDER BY bot_id) bot_rules
 FROM valid GROUP BY pid,fid,sid,ko,mk,sk,bk,pr,q,ev,home_team,away_team,bookmaker_name,captured_at,provider_updated_at,e
), grouped AS (
 SELECT pid,fid,sid,ko,min(expires_at) expires_at,md5(string_agg(mk||':'||sk||':'||bk::text,',' ORDER BY mk,sk,bk)) key,
 jsonb_agg(jsonb_build_object('prediction_id',pid,'fixture_id',fid,'snapshot_cuota',sid,'kickoff',ko,'home_team',home_team,'away_team',away_team,'market',mk,'selection',sk,'bookmaker_id',bk,'bookmaker_name',bookmaker_name,'probabilidad',pr,'odds',q,'ev_estimado',ev,'captured_at',captured_at,'provider_updated_at',provider_updated_at,'modelo_operativo',e->>'modelo','version_modelo',e->>'version_modelo','modelo_registrado_en',e->>'modelo_registrado_en','report_id',e->'report_id','snapshot_md5',e->>'snapshot_md5','bot_names',bot_names,'bot_rules',bot_rules,'confianza',e->'confianza') ORDER BY mk,sk,bk) selections
 FROM picks GROUP BY pid,fid,sid,ko
)
SELECT pid,fid,sid,ko,grouped.expires_at,'BOT_AUTO:'||key,jsonb_build_object('tipo','INFORME_ESTADISTICO_EXPERIMENTAL','es_recomendacion',false,'modelo','BOT_AUTO','prediction_id',pid,'fixture_id',fid,'snapshot_id',sid,'kickoff',ko,'league_name',(SELECT f.league_name FROM public.betags_v1_fixtures f WHERE f.fixture_id=fid AND f.kickoff=ko),'selecciones',selections)
FROM grouped WHERE jsonb_array_length(selections) BETWEEN 1 AND 20;
$function$;

CREATE OR REPLACE FUNCTION public.betags_v23_validate_bot_telegram_draft(p_draft bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
DECLARE d public.betags_v1_telegram_drafts%ROWTYPE; g public.betags_v1_prediction_log%ROWTYPE; sn public.betags_v1_odds_snapshots%ROWTYPE; owner_id uuid; x jsonb; rule jsonb; br public.betags_v16_bot_revisions%ROWTYPE; detail jsonb; models jsonb:='{}'; m jsonb; mk text; sk text; ix int; pr numeric; q numeric; ev numeric; book bigint; n int; names text; cf jsonb; now_at timestamptz:=statement_timestamp(); expected_expiry timestamptz:='infinity';
BEGIN
 SELECT * INTO d FROM public.betags_v1_telegram_drafts WHERE id=p_draft AND model LIKE 'BOT_AUTO:%';
 IF NOT FOUND OR d.expires_at<=now_at+interval '40 seconds' OR d.kickoff>now_at+interval '24 hours' OR d.payload->>'modelo'<>'BOT_AUTO' OR jsonb_typeof(d.payload->'selecciones')<>'array' OR jsonb_array_length(d.payload->'selecciones') NOT BETWEEN 1 AND 20 THEN RETURN false; END IF;
 SELECT user_id INTO STRICT owner_id FROM public.betags_v23_telegram_ledger_config WHERE singleton;
 IF NOT EXISTS(SELECT 1 FROM public.betags_v1_readers WHERE user_id=owner_id) OR EXISTS(SELECT 1 FROM public.betags_v1_telegram_deliveries WHERE draft_id=d.id) THEN RETURN false; END IF;
 SELECT * INTO g FROM public.betags_v1_prediction_log WHERE id=d.prediction_id AND fixture_id=d.fixture_id AND kickoff=d.kickoff AND model_version='GEO_V1_PROSPECTIVO' AND source_kind='API_FOOTBALL' AND generated_at<=now_at AND cutoff<=generated_at-interval '24 hours' AND latest_input_kickoff<cutoff AND season_fetched_at BETWEEN generated_at-interval '72 hours' AND generated_at AND season_fetched_at>=now_at-interval '72 hours' AND calendar_fetched_at BETWEEN generated_at-interval '6 hours' AND generated_at AND jsonb_typeof(inputs->'input_fixture_ids')='array' AND length(inputs->>'source_md5')=32;
 IF NOT FOUND OR NOT EXISTS(SELECT 1 FROM public.betags_v1_fixtures f WHERE f.fixture_id=g.fixture_id AND f.kickoff=g.kickoff AND f.league_id=g.league_id AND f.season=g.season AND f.home_id=g.home_id AND f.away_id=g.away_id AND f.status='NS' AND f.updated_at BETWEEN now_at-interval '6 hours' AND now_at) OR EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=g.id) THEN RETURN false; END IF;
 SELECT * INTO sn FROM public.betags_v1_odds_snapshots WHERE fixture_id=g.fixture_id AND captured_at<=now_at ORDER BY captured_at DESC,id DESC LIMIT 1;
 IF NOT FOUND OR sn.id<>d.snapshot_id OR sn.kickoff<>g.kickoff OR sn.provider_updated_at>sn.captured_at OR public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,now_at,sn.payload) NOT IN ('CAPTURA_VIGENTE','CAPTURA_ANTIGUA') OR sn.provider_updated_at IS DISTINCT FROM (sn.payload->'response'->0->>'update')::timestamptz THEN RETURN false; END IF;
 detail:=public.betags_v17d_model_detail_internal(g.id);
 FOR x IN SELECT value FROM jsonb_array_elements(d.payload->'selecciones') LOOP
  mk:=x->>'market';sk:=x->>'selection';book:=(x->>'bookmaker_id')::bigint;pr:=(x->>'probabilidad')::numeric;q:=(x->>'odds')::numeric;ev:=(x->>'ev_estimado')::numeric;
  ix:=CASE WHEN mk='1X2' AND sk='LOCAL' THEN 0 WHEN mk='1X2' AND sk='EMPATE' THEN 1 WHEN mk='1X2' AND sk='VISITANTE' THEN 2 WHEN mk='OU25' AND sk='OVER_25' THEN 3 WHEN mk='OU25' AND sk='UNDER_25' THEN 4 WHEN mk='BTTS' AND sk='BTTS_SI' THEN 5 WHEN mk='BTTS' AND sk='BTTS_NO' THEN 6 END;
  IF ix IS NULL OR NOT coalesce(pr>0 AND pr<1 AND q>1 AND ev>=0 AND abs(ev-(pr*q-1))<1e-7 AND (x->>'prediction_id')::bigint=g.id AND (x->>'fixture_id')::bigint=g.fixture_id AND (x->>'snapshot_cuota')::bigint=sn.id AND (x->>'kickoff')::timestamptz=g.kickoff AND x->>'home_team'=g.home_team AND x->>'away_team'=g.away_team AND x->>'snapshot_md5'=md5(sn.payload::text) AND (x->>'captured_at')::timestamptz=sn.captured_at AND (x->>'provider_updated_at')::timestamptz=sn.provider_updated_at,false) THEN RETURN false; END IF;
  IF NOT models ? mk THEN models:=models||jsonb_build_object(mk,public.betags_v23_bot_operational_model(g.fixture_id,g.kickoff,detail,mk)); END IF;
  m:=models->mk;
  IF m->>'estado' IS DISTINCT FROM 'REGISTRADO' OR m->>'modelo' IS DISTINCT FROM x->>'modelo_operativo' OR m->>'version' IS DISTINCT FROM x->>'version_modelo' OR m->'report_id' IS DISTINCT FROM x->'report_id' OR NOT coalesce(abs((m->'probabilidades'->>ix)::numeric-pr)<1e-12,false) THEN RETURN false; END IF;
  SELECT count(*) INTO n FROM public.betags_v1_parse_odds(sn.payload,g.fixture_id) o WHERE o.market=mk AND o.selection=sk AND o.bookmaker_id=book AND o.odds=q AND o.bookmaker_name=x->>'bookmaker_name';
  IF n<>1 OR jsonb_typeof(x->'bot_rules')<>'array' OR jsonb_array_length(x->'bot_rules')<1 THEN RETURN false; END IF;
  cf:=NULL;
  FOR rule IN SELECT value FROM jsonb_array_elements(x->'bot_rules') LOOP
   SELECT * INTO br FROM public.betags_v16_bot_revisions WHERE user_id=owner_id AND bot_id=(rule->>'bot_id')::uuid ORDER BY revision DESC LIMIT 1;
   IF NOT FOUND OR br.paused OR br.revision<>(rule->>'revision')::int OR br.config->>'model'<>'AUTO' OR NOT betags_radar_cache.alert_due(br.config,g.kickoff,now_at,interval '40 seconds') OR br.config->>'market'<>mk OR br.config->>'selection'<>sk OR NOT EXISTS(SELECT 1 FROM public.betags_v45_rule_quotes(sn.payload,g.fixture_id,br.config) o WHERE o.bookmaker_id=book AND o.odds=q) OR (br.config->>'league_id' IS NOT NULL AND (br.config->>'league_id')::bigint<>g.league_id) OR NOT public.betags_v24_favorite_matches(br.config,sn.payload,g.fixture_id,book) OR betags_features.check_filters(br.config,g.fixture_id,g.kickoff,betags_radar_cache.feature_cut(br.config,g.kickoff,now_at),false)<>'OK' OR public.betags_v17c_filter(br.config,pr,q)<>'COINCIDENCIA_CON_CUOTA' OR EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots z WHERE z.user_id=owner_id AND z.bot_id=br.bot_id) THEN RETURN false; END IF;
   expected_expiry:=least(expected_expiry,g.kickoff-betags_radar_cache.window_close(br.config));
   IF coalesce((br.config->>'confidence_min')::integer,0)>0 THEN
    IF cf IS NULL THEN cf:=public.betags_v23_confidence(g.id,sn.id,mk,sk,m->>'modelo',pr,book,q); END IF;
    IF public.betags_v24_confidence_filter(br.config,x->'confianza')<>'COINCIDENCIA_CON_CUOTA'
     OR public.betags_v24_confidence_filter(br.config,cf)<>'COINCIDENCIA_CON_CUOTA'
     OR ((x->'confianza')-'evaluado_en') IS DISTINCT FROM (cf-'evaluado_en')
     OR NOT coalesce((x#>>'{confianza,evaluado_en}')::timestamptz<=now_at AND (x#>>'{confianza,report_at}')::timestamptz<=(x#>>'{confianza,evaluado_en}')::timestamptz,false)
    THEN RETURN false; END IF;
   END IF;
  END LOOP;
  IF EXISTS(SELECT 1 FROM public.betags_v1_telegram_drafts old JOIN public.betags_v1_telegram_deliveries dl ON dl.draft_id=old.id CROSS JOIN LATERAL jsonb_array_elements(old.payload->'selecciones') y WHERE old.fixture_id=d.fixture_id AND old.kickoff=d.kickoff AND y->>'market'=mk AND y->>'selection'=sk) THEN RETURN false; END IF;
 END LOOP;
 RETURN expected_expiry=d.expires_at;
EXCEPTION WHEN OTHERS THEN RETURN false;
END $function$;

CREATE OR REPLACE FUNCTION public.betags_v25_stage_user_alerts()
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare n integer;
begin
 if current_user not in ('postgres','service_role') then raise exception 'No autorizado' using errcode='42501'; end if;
 if not pg_try_advisory_xact_lock(260025,1) then return jsonb_build_object('estado','OCUPADO','external_calls',0); end if;
 with rules as materialized (
 select b.*,t.chat_id from (select distinct on(user_id,bot_id) * from public.betags_v16_bot_revisions order by user_id,bot_id,revision desc) b
 join public.betags_v25_user_telegram t on t.user_id=b.user_id and t.enabled
 join public.betags_v1_readers a on a.user_id=b.user_id
 join public.betags_v25_members m on m.user_id=b.user_id and m.state='PENDING'
 where not b.paused and b.config->>'model'='AUTO' and public.betags_v16_rule_valid(b.config)
 and not exists(select 1 from public.betags_v23_deleted_bots d where d.user_id=b.user_id and d.bot_id=b.bot_id)
 and not exists(select 1 from public.betags_v23_telegram_ledger_config l where l.user_id=b.user_id)
 ), previews as materialized (
 select b.*,public.betags_v17d_preview_internal(b.user_id,b.bot_id,b.revision) j from rules b
 ), matches as materialized (
 select b.user_id,b.chat_id,b.bot_id,b.revision,b.config->>'market' mk,b.config->>'selection' sk,b.config->>'name' bot_name,b.config cfg,e,
 (e->>'prediction_id')::bigint pid,(e->>'fixture_id')::bigint fid,(e->>'snapshot_id')::bigint sid,(e->>'kickoff')::timestamptz ko,
 (e->>'bookmaker_id')::bigint bk,(e->>'probabilidad')::numeric pr,(e->>'cuota')::numeric q,(e->>'ev')::numeric ev
 from previews b cross join lateral jsonb_array_elements(b.j->'detalle') e
 where b.j->>'estado'='OK_PREVIEW_INTERNO' and b.j->>'limite_200_alcanzado'='false' and e->>'estado'='COINCIDENCIA_CON_CUOTA'
 ), valid as materialized (
 select m.*,g.home_team,g.away_team,o.bookmaker_name,s.captured_at,s.provider_updated_at
 from matches m join public.betags_v1_prediction_log g on g.id=m.pid and g.fixture_id=m.fid and g.kickoff=m.ko
 join public.betags_v1_odds_snapshots s on s.id=m.sid and s.fixture_id=m.fid and s.kickoff=m.ko and md5(s.payload::text)=m.e->>'snapshot_md5'
 cross join lateral public.betags_v1_parse_odds(s.payload,m.fid) o
 where o.market=m.mk and o.selection=m.sk and o.bookmaker_id=m.bk and o.odds=m.q
 and betags_radar_cache.alert_due(m.cfg,m.ko,statement_timestamp(),interval '40 seconds')
 and m.pr>0 and m.pr<1 and m.q>1 and m.ev>=0 and abs(m.ev-(m.pr*m.q-1))<1e-7
 and s.provider_updated_at<=s.captured_at and s.captured_at<=statement_timestamp()
 ), grouped as (
 select user_id,chat_id,fid,ko,mk,sk,bk,pid,sid,pr,q,ev,home_team,away_team,bookmaker_name,captured_at,provider_updated_at,
 min(ko-betags_radar_cache.window_close(cfg)) expires_at,jsonb_agg(jsonb_build_object('bot_id',bot_id,'revision',revision,'name',bot_name,'confidence',e->'confianza','model',e->>'modelo') order by bot_id) bots
 from valid group by user_id,chat_id,fid,ko,mk,sk,bk,pid,sid,pr,q,ev,home_team,away_team,bookmaker_name,captured_at,provider_updated_at
 )
 insert into public.betags_v25_user_alert_outbox(user_id,chat_id,fixture_id,kickoff,market,selection,bookmaker_id,prediction_id,snapshot_id,payload)
 select distinct on(user_id,fid,ko,mk,sk,bk) user_id,chat_id,fid,ko,mk,sk,bk,pid,sid,
 jsonb_build_object('home_team',home_team,'away_team',away_team,'bookmaker_name',bookmaker_name,'probability',pr,'odds',q,'ev',ev,'captured_at',captured_at,'provider_updated_at',provider_updated_at,'expires_at',expires_at,'bots',bots)
 from grouped order by user_id,fid,ko,mk,sk,bk,captured_at desc,pid desc,sid desc
 on conflict(user_id,fixture_id,kickoff,market,selection,bookmaker_id) do nothing;
 get diagnostics n=row_count;
 return jsonb_build_object('estado','STAGED_ONLY','staged',n,'external_calls',0,'telegram_calls',0);
end $function$;

CREATE OR REPLACE FUNCTION public.betags_v25_dispatch_claim()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare c public.betags_v25_dispatch_control%rowtype; a public.betags_v25_user_alert_outbox%rowtype; t timestamptz:=clock_timestamp();
begin
 if not pg_try_advisory_xact_lock(260025,2) then return jsonb_build_object('estado','OCUPADO'); end if;
 select * into strict c from public.betags_v25_dispatch_control where singleton for update;
 if not c.enabled or c.valid_until<=t then return jsonb_build_object('estado','PAUSADO'); end if;
 -- Ambiguous network outcomes are never retried automatically.
 update public.betags_v25_user_alert_outbox set state='UNCERTAIN',finished_at=t where state='CLAIMED' and claimed_at<t-interval '90 seconds';
 update public.betags_v25_user_alert_outbox set state='CANCELLED',finished_at=t where state='STAGED' and coalesce((payload->>'expires_at')::timestamptz,kickoff-interval '3 hours')<=t;
 if (select count(*) from public.betags_v25_user_alert_outbox where claimed_at>=date_trunc('day',t at time zone 'UTC') at time zone 'UTC')>=c.daily_limit then return jsonb_build_object('estado','LIMITE_DIARIO'); end if;
 select o.* into a from public.betags_v25_user_alert_outbox o
 join public.betags_v25_user_telegram d on d.user_id=o.user_id and d.chat_id=o.chat_id and d.enabled
 join public.betags_v25_members m on m.user_id=o.user_id and m.state='PENDING'
 join public.betags_v1_readers r on r.user_id=o.user_id
 where o.state='STAGED' and coalesce((o.payload->>'expires_at')::timestamptz,o.kickoff-interval '3 hours')>t+interval '12 seconds'
 and not exists(select 1 from public.betags_v23_telegram_ledger_config l where l.user_id=o.user_id)
 and exists(select 1 from public.betags_v1_fixtures f where f.fixture_id=o.fixture_id and f.kickoff=o.kickoff and f.status='NS' and f.updated_at between t-interval '6 hours' and t)
 and exists(select 1 from jsonb_array_elements(o.payload->'bots') b join public.betags_v16_bot_revisions v on v.user_id=o.user_id and v.bot_id=(b->>'bot_id')::uuid and v.revision=(b->>'revision')::integer where not v.paused and betags_radar_cache.alert_due(v.config,o.kickoff,t,interval '12 seconds') and not exists(select 1 from public.betags_v16_bot_revisions x where x.user_id=v.user_id and x.bot_id=v.bot_id and x.revision>v.revision) and not exists(select 1 from public.betags_v23_deleted_bots z where z.user_id=v.user_id and z.bot_id=v.bot_id))
 order by o.created_at,o.id limit 1 for update of o skip locked;
 if not found then return jsonb_build_object('estado','SIN_PENDIENTES'); end if;
 update public.betags_v25_user_alert_outbox set state='CLAIMED',claim_token=gen_random_uuid(),claimed_at=t where id=a.id returning * into a;
 return jsonb_build_object('estado','CLAIMED','id',a.id,'token',a.claim_token,'chat_id',a.chat_id::text,'kickoff',a.kickoff,'market',a.market,'selection',a.selection,'payload',a.payload,'expires_at',least(coalesce((a.payload->>'expires_at')::timestamptz,a.kickoff-interval '3 hours'),t+interval '30 seconds',c.valid_until));
end $function$;

CREATE OR REPLACE FUNCTION public.betags_v25_dispatch_recheck(p_id bigint, p_token uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select exists(select 1 from public.betags_v25_user_alert_outbox o
 join public.betags_v25_user_telegram d on d.user_id=o.user_id and d.chat_id=o.chat_id and d.enabled
 join public.betags_v25_members m on m.user_id=o.user_id and m.state='PENDING'
 join public.betags_v1_readers r on r.user_id=o.user_id
 cross join public.betags_v25_dispatch_control c
 where o.id=p_id and o.claim_token=p_token and o.state='CLAIMED' and o.claimed_at>statement_timestamp()-interval '30 seconds'
 and c.singleton and c.enabled and c.valid_until>statement_timestamp()+interval '12 seconds' and coalesce((o.payload->>'expires_at')::timestamptz,o.kickoff-interval '3 hours')>statement_timestamp()+interval '12 seconds'
 and not exists(select 1 from public.betags_v23_telegram_ledger_config l where l.user_id=o.user_id)
 and exists(select 1 from public.betags_v1_fixtures f where f.fixture_id=o.fixture_id and f.kickoff=o.kickoff and f.status='NS' and f.updated_at between statement_timestamp()-interval '6 hours' and statement_timestamp())
 and exists(select 1 from jsonb_array_elements(o.payload->'bots') b join public.betags_v16_bot_revisions v on v.user_id=o.user_id and v.bot_id=(b->>'bot_id')::uuid and v.revision=(b->>'revision')::integer where not v.paused and betags_radar_cache.alert_due(v.config,o.kickoff,statement_timestamp(),interval '12 seconds') and not exists(select 1 from public.betags_v16_bot_revisions x where x.user_id=v.user_id and x.bot_id=v.bot_id and x.revision>v.revision) and not exists(select 1 from public.betags_v23_deleted_bots z where z.user_id=v.user_id and z.bot_id=v.bot_id)));
$function$;

CREATE OR REPLACE FUNCTION betags_backtest.evaluate(c jsonb, p_from date, p_to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
 SET jit TO 'off'
AS $function$
DECLARE g public.betags_v1_prediction_log%ROWTYPE; f public.betags_v23_frozen_auto_models%ROWTYPE; s public.betags_v1_odds_snapshots%ROWTYPE; b record;
 now_at timestamptz:=statement_timestamp(); t timestamptz; ix int; p numeric; q numeric; cf jsonb; info jsonb; model_key text; y boolean; h int; a int; ts timestamptz; n_result bigint; ok boolean;
 total int; excluded_model int:=0; excluded_result int:=0; excluded_odds int:=0; excluded_conf int:=0; filtered_rule int:=0; filtered_conf int:=0; feature_state text; excluded_stat int:=0; filtered_stat int:=0; admitted int:=0;
 rows jsonb:='[]'::jsonb; metrics jsonb; first_quote timestamptz; last_quote timestamptz;
BEGIN
 IF NOT public.betags_v16_rule_valid(c) OR (p_from IS NOT NULL AND p_to IS NOT NULL AND p_from>p_to) THEN RAISE EXCEPTION 'Regla o fechas no validas' USING ERRCODE='22023'; END IF;
 IF c->>'model'<>'AUTO' THEN RETURN jsonb_build_object('estado','MODELO_NO_COMPATIBLE','external_calls',0); END IF;
 SELECT min(captured_at),max(captured_at) INTO first_quote,last_quote FROM public.betags_v1_odds_snapshots;
 ix:=CASE c->>'selection' WHEN 'LOCAL' THEN 0 WHEN 'EMPATE' THEN 1 WHEN 'VISITANTE' THEN 2 WHEN 'OVER_25' THEN 3 WHEN 'UNDER_25' THEN 4 WHEN 'BTTS_SI' THEN 5 WHEN 'BTTS_NO' THEN 6 END;
 SELECT count(*) INTO total FROM public.betags_v1_prediction_log x WHERE x.model_version='GEO_V1_PROSPECTIVO' AND x.kickoff<now_at AND (p_from IS NULL OR (x.kickoff AT TIME ZONE 'America/Mexico_City')::date>=p_from) AND (p_to IS NULL OR (x.kickoff AT TIME ZONE 'America/Mexico_City')::date<=p_to) AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint) AND EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=x.id AND z.settled_at<=now_at);
 IF total>2000 THEN RETURN jsonb_build_object('estado','RANGO_DEMASIADO_AMPLIO','candidatos',total,'limite',2000,'external_calls',0); END IF;
 FOR g IN SELECT x.* FROM public.betags_v1_prediction_log x WHERE x.model_version='GEO_V1_PROSPECTIVO' AND x.kickoff<now_at AND (p_from IS NULL OR (x.kickoff AT TIME ZONE 'America/Mexico_City')::date>=p_from) AND (p_to IS NULL OR (x.kickoff AT TIME ZONE 'America/Mexico_City')::date<=p_to) AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint) AND EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=x.id AND z.settled_at<=now_at) ORDER BY x.kickoff,x.id LOOP
  t:=g.kickoff-CASE WHEN c->>'window_mode' IN ('H1','H3','H6','H12','H24') THEN betags_radar_cache.window_open(c) ELSE interval '3 hours 40 seconds' END;
  IF NOT coalesce(g.source_kind='API_FOOTBALL' AND g.cutoff<=g.generated_at-interval '24 hours' AND g.latest_input_kickoff<g.cutoff AND g.generated_at<=t,false)
   OR EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts x WHERE x.fixture_id=g.fixture_id)
   OR (SELECT count(*) FROM public.betags_v1_prediction_log x WHERE x.fixture_id=g.fixture_id AND x.kickoff=g.kickoff AND x.model_version=g.model_version)<>1 THEN excluded_model:=excluded_model+1;CONTINUE; END IF;
  SELECT * INTO f FROM public.betags_v23_frozen_auto_models x WHERE x.prediction_id=g.id AND x.fixture_id=g.fixture_id AND x.kickoff=g.kickoff AND x.input_md5=md5(g.inputs::text) AND x.frozen_at BETWEEN g.generated_at AND t;
  IF NOT FOUND OR jsonb_typeof(f.historical_probabilities) IS DISTINCT FROM 'array' OR jsonb_array_length(f.historical_probabilities)<>7 OR jsonb_typeof(f.historical_probabilities->ix) IS DISTINCT FROM 'number' THEN excluded_model:=excluded_model+1;CONTINUE;END IF;
  p:=(f.historical_probabilities->>ix)::numeric;
  SELECT x INTO info FROM jsonb_array_elements(f.historical) x WHERE x->>'market'=c->>'market';
  model_key:=info->>'operational_model';
  IF NOT coalesce(p>0 AND p<1 AND model_key IN('GEO','ADAPTIVE','DC','CAL_GEO','REFERENCIA') AND info->>'winner'=model_key,false) THEN excluded_model:=excluded_model+1;CONTINUE;END IF;
  SELECT count(*),min(v.hg),min(v.ag),min(v.settled_at),coalesce(bool_and(coalesce(v.hg>=0 AND v.ag>=0 AND v.fixture_id=g.fixture_id AND v.kickoff=g.kickoff AND v.settled_at>=g.kickoff AND v.settled_at<=now_at,false)) AND min(v.hg)=max(v.hg) AND min(v.ag)=max(v.ag) AND min(v.settled_at)=max(v.settled_at),false)
  INTO n_result,h,a,ts,ok FROM public.betags_v1_adaptive_pair_audit v WHERE v.prediction_id=g.id AND (v.hg IS NOT NULL OR v.ag IS NOT NULL OR v.settled_at IS NOT NULL);
  y:=public.betags_v1_settlement_outcome(c->>'market',c->>'selection',h,a);
  IF n_result=0 OR NOT ok OR y IS NULL THEN excluded_result:=excluded_result+1;CONTINUE;END IF;
  SELECT * INTO s FROM public.betags_v1_odds_snapshots x WHERE x.fixture_id=g.fixture_id AND x.captured_at<=t ORDER BY x.captured_at DESC,x.id DESC LIMIT 1;
  IF NOT FOUND OR s.kickoff IS DISTINCT FROM g.kickoff OR NOT coalesce(s.provider_updated_at<=s.captured_at,false) OR public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,t,s.payload) NOT IN('CAPTURA_VIGENTE','CAPTURA_ANTIGUA') OR s.provider_updated_at IS DISTINCT FROM (s.payload->'response'->0->>'update')::timestamptz THEN excluded_odds:=excluded_odds+1;CONTINUE;END IF;
  SELECT * INTO b FROM public.betags_v45_rule_quotes(s.payload,g.fixture_id,c);
  IF NOT FOUND OR b.odds IS NULL OR b.bookmaker_id IS NULL OR b.bookmaker_name IS NULL THEN excluded_odds:=excluded_odds+1;CONTINUE;END IF;
  q:=b.odds;
  cf:=public.betags_v24_confidence_core(g,f,info,c->>'market',model_key,t);
  IF coalesce((c->>'confidence_min')::int,0)>0 AND NOT coalesce(cf->>'estado'='EXPERIMENTAL' AND (cf->>'report_at')::timestamptz<=t,false) THEN excluded_conf:=excluded_conf+1;CONTINUE;END IF;
  admitted:=admitted+1;
  IF public.betags_v17c_filter(c,p,q)<>'COINCIDENCIA_CON_CUOTA' OR NOT public.betags_v24_favorite_matches(c,s.payload,g.fixture_id,b.bookmaker_id) THEN filtered_rule:=filtered_rule+1;CONTINUE;END IF;
  IF public.betags_v24_confidence_filter(c,cf)<>'COINCIDENCIA_CON_CUOTA' THEN filtered_conf:=filtered_conf+1;CONTINUE;END IF;

   feature_state:=betags_features.check_filters(c,g.fixture_id,g.kickoff,t,false);
   IF feature_state='SIN_ESTADISTICA' THEN excluded_stat:=excluded_stat+1;CONTINUE; END IF;
   IF feature_state='FUERA_ESTADISTICA' THEN filtered_stat:=filtered_stat+1;CONTINUE; END IF;
  rows:=rows||jsonb_build_array(jsonb_build_object('fixture_id',g.fixture_id,'prediction_id',g.id,'league_id',g.league_id,'home',g.home_team,'away',g.away_team,'kickoff',g.kickoff,'cutoff',t,'settled_at',ts,'snapshot_id',s.id,'captured_at',s.captured_at,'provider_updated_at',s.provider_updated_at,'model',model_key,'probability',p,'odds',q,'bookmaker_id',b.bookmaker_id,'bookmaker_name',b.bookmaker_name,'ev',p*q-1,'confidence',CASE WHEN cf->>'estado'='EXPERIMENTAL' AND coalesce((cf->>'report_at')::timestamptz<=t,false) THEN cf->'score' END,'hg',h,'ag',a,'won',y,'profit',CASE WHEN y THEN q-1 ELSE -1 END));
 END LOOP;
 WITH r AS MATERIALIZED (SELECT (x->>'profit')::numeric profit,(x->>'odds')::numeric odds,(x->>'probability')::numeric p,(x->>'ev')::numeric ev,(x->>'won')::boolean won,(x->>'kickoff')::timestamptz ko FROM jsonb_array_elements(rows) x),
 batches AS (SELECT ko,sum(profit) pnl FROM r GROUP BY ko),
 curve AS (SELECT ko,sum(pnl) OVER(ORDER BY ko) balance FROM batches),
 dd AS (SELECT ko,balance,greatest(0,max(balance) OVER(ORDER BY ko))-balance drawdown FROM curve)
 SELECT jsonb_build_object('n',count(*),'wins',count(*) FILTER(WHERE won),'losses',count(*) FILTER(WHERE NOT won),'profit',coalesce(sum(profit),0),'yield',sum(profit)/nullif(count(*),0),'winrate',avg(won::int),'mean_odds',avg(odds),'mean_ev',avg(ev),'mean_probability',avg(r.p),'brier',avg(power(r.p-won::int,2)),'max_drawdown',coalesce((SELECT max(drawdown) FROM dd),0),'curve',coalesce((SELECT jsonb_agg(jsonb_build_object('kickoff',ko,'balance',balance,'drawdown',drawdown) ORDER BY ko) FROM dd),'[]'::jsonb)) INTO metrics FROM r;
 RETURN jsonb_build_object('estado','OK_BACKTEST','version','BETAGS_BACKTEST_V46','modo','RETROSPECTIVO_REGLA_ACTUAL_NO_INDEPENDIENTE','now',now_at,'from',p_from,'to',p_to,'first_quote',first_quote,'last_quote',last_quote,'cutoff',CASE WHEN c->>'window_mode' IN ('H1','H3','H6','H12','H24') THEN 'KICKOFF_MINUS_'||(extract(epoch from betags_radar_cache.window_open(c))/3600)::int||'H' ELSE 'KICKOFF_MINUS_3H40S' END,'window_replay',false,'stake',1,'metrics',metrics,'rows',rows,'candidates',total,'admitted',admitted,'excluded',jsonb_build_object('model',excluded_model,'result',excluded_result,'odds',excluded_odds,'confidence',excluded_conf,'statistics',excluded_stat),'filtered',jsonb_build_object('rule',filtered_rule,'confidence',filtered_conf,'statistics',filtered_stat),'external_calls',0,'envios_habilitados',false,'solo_lectura',true);
END $function$;

CREATE OR REPLACE FUNCTION public.betags_v24_review_favorite_internal(c jsonb, p_before timestamp with time zone)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
 SET "TimeZone" TO 'UTC'
AS $function$
DECLARE g public.betags_v1_prediction_log%ROWTYPE; f public.betags_v23_frozen_auto_models%ROWTYPE; s public.betags_v1_odds_snapshots%ROWTYPE;
 t timestamptz; ix int; p numeric; q numeric; selected_book bigint; model_info jsonb; model_key text; cf jsonb; n_result bigint; h int; a int; ts timestamptz; ok boolean; y boolean;
 scanned int:=0; eligible int:=0; matched int:=0; hits int:=0; no_quote int:=0; no_conf int:=0; p_sum numeric:=0; brier_sum numeric:=0; profit numeric:=0;
BEGIN
 IF NOT public.betags_v16_rule_valid(c) OR c->>'model'<>'AUTO' OR p_before IS NULL OR p_before>statement_timestamp() THEN RAISE EXCEPTION 'Regla o corte no valido'; END IF;
 ix:=CASE c->>'selection' WHEN 'LOCAL' THEN 0 WHEN 'EMPATE' THEN 1 WHEN 'VISITANTE' THEN 2 WHEN 'OVER_25' THEN 3 WHEN 'UNDER_25' THEN 4 WHEN 'BTTS_SI' THEN 5 WHEN 'BTTS_NO' THEN 6 END;
 FOR g IN SELECT x.* FROM public.betags_v1_prediction_log x
 WHERE x.model_version='GEO_V1_PROSPECTIVO' AND x.kickoff<p_before AND (c->>'league_id' IS NULL OR x.league_id=(c->>'league_id')::bigint)
 AND EXISTS(SELECT 1 FROM public.betags_v1_prediction_results z WHERE z.prediction_id=x.id AND z.settled_at<=p_before)
 ORDER BY x.kickoff DESC,x.id DESC LIMIT 200 LOOP
  scanned:=scanned+1; t:=g.kickoff-CASE WHEN c->>'window_mode' IN ('H1','H3','H6','H12','H24') THEN betags_radar_cache.window_open(c) ELSE interval '3 hours 40 seconds' END;
  IF NOT coalesce(g.source_kind='API_FOOTBALL' AND g.cutoff<=g.generated_at-interval '24 hours' AND g.latest_input_kickoff<g.cutoff AND g.generated_at<=t,false)
  OR EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts x WHERE x.fixture_id=g.fixture_id)
  OR (SELECT count(*) FROM public.betags_v1_prediction_log x WHERE x.fixture_id=g.fixture_id AND x.kickoff=g.kickoff AND x.model_version=g.model_version)<>1 THEN CONTINUE; END IF;
  SELECT * INTO f FROM public.betags_v23_frozen_auto_models x WHERE x.prediction_id=g.id AND x.fixture_id=g.fixture_id AND x.kickoff=g.kickoff AND x.input_md5=md5(g.inputs::text) AND x.frozen_at BETWEEN g.generated_at AND t;
  IF NOT FOUND OR jsonb_typeof(f.historical_probabilities) IS DISTINCT FROM 'array' OR jsonb_array_length(f.historical_probabilities)<>7 THEN CONTINUE; END IF;
  IF jsonb_typeof(f.historical_probabilities->ix) IS DISTINCT FROM 'number' THEN CONTINUE; END IF;
  p:=(f.historical_probabilities->>ix)::numeric; IF NOT coalesce(p>0 AND p<1,false) THEN CONTINUE; END IF;
  SELECT count(*),min(v.hg),min(v.ag),min(v.settled_at),coalesce(bool_and(coalesce(v.hg>=0 AND v.ag>=0 AND v.fixture_id=g.fixture_id AND v.kickoff=g.kickoff AND v.settled_at>=g.kickoff AND v.settled_at<=p_before,false)) AND min(v.hg)=max(v.hg) AND min(v.ag)=max(v.ag) AND min(v.settled_at)=max(v.settled_at),false)
  INTO n_result,h,a,ts,ok FROM public.betags_v1_adaptive_pair_audit v WHERE v.prediction_id=g.id AND (v.hg IS NOT NULL OR v.ag IS NOT NULL OR v.settled_at IS NOT NULL);
  IF n_result=0 OR NOT ok THEN CONTINUE; END IF;
  y:=public.betags_v1_settlement_outcome(c->>'market',c->>'selection',h,a); IF y IS NULL THEN CONTINUE; END IF;
  SELECT * INTO s FROM public.betags_v1_odds_snapshots x WHERE x.fixture_id=g.fixture_id AND x.captured_at<=t ORDER BY x.captured_at DESC,x.id DESC LIMIT 1;
  IF NOT FOUND OR s.kickoff IS DISTINCT FROM g.kickoff OR NOT coalesce(s.provider_updated_at<=s.captured_at,false) OR public.betags_v1_odds_payload_status(g.fixture_id,g.kickoff,t,s.payload) NOT IN('CAPTURA_VIGENTE','CAPTURA_ANTIGUA') OR s.provider_updated_at IS DISTINCT FROM (s.payload->'response'->0->>'update')::timestamptz THEN no_quote:=no_quote+1; CONTINUE; END IF;
  SELECT count(*),min(o.odds),min(o.bookmaker_id) INTO n_result,q,selected_book FROM public.betags_v45_rule_quotes(s.payload,g.fixture_id,c) o;
  IF n_result<>1 THEN no_quote:=no_quote+1; CONTINUE; END IF;
  IF coalesce((c->>'confidence_min')::int,0)>0 THEN
   SELECT x INTO model_info FROM jsonb_array_elements(f.historical) x WHERE x->>'market'=c->>'market';
   model_key:=model_info->>'operational_model';
   IF model_info IS NULL OR model_key IS NULL OR model_info->>'winner' IS DISTINCT FROM model_key THEN no_conf:=no_conf+1; CONTINUE; END IF;
   cf:=public.betags_v24_confidence_core(g,f,model_info,c->>'market',model_key,t);
   IF cf->>'estado' IS DISTINCT FROM 'EXPERIMENTAL' OR NOT coalesce((cf->>'report_at')::timestamptz<=t,false) THEN no_conf:=no_conf+1; CONTINUE; END IF;
   IF public.betags_v24_confidence_filter(c,cf)<>'COINCIDENCIA_CON_CUOTA' THEN CONTINUE; END IF;
  END IF;
  eligible:=eligible+1;
  IF betags_features.check_filters(c,g.fixture_id,g.kickoff,t,false)='OK' AND public.betags_v17c_filter(c,p,q)='COINCIDENCIA_CON_CUOTA' AND public.betags_v24_favorite_matches(c,s.payload,g.fixture_id,selected_book) THEN
   matched:=matched+1; hits:=hits+CASE WHEN y THEN 1 ELSE 0 END; p_sum:=p_sum+p; brier_sum:=brier_sum+power(p-CASE WHEN y THEN 1 ELSE 0 END,2); profit:=profit+CASE WHEN y THEN q-1 ELSE -1 END;
  END IF;
 END LOOP;
 RETURN jsonb_build_object('estado','OK_DESCRIPTIVO','modo','RETROSPECTIVO_REGLA_POSTERIOR_NO_INDEPENDIENTE','favorite_mode',coalesce(c->>'favorite_mode','ANY'),'candidatos_revisados',scanned,'conciliados',eligible,'coincidencias',matched,'aciertos',hits,'frecuencia',hits::numeric/nullif(matched,0),'prob_media',p_sum/nullif(matched,0),'brier',brier_sum/nullif(matched,0),'beneficio_simulado',profit,'yield_simulado',profit/nullif(matched,0),'sin_cuota',no_quote,'sin_confianza',no_conf,'limite_candidatos',200,'corte_simulado','KICKOFF_MINUS_3H40S','confianza_alcance','MODELO_LIGA_MERCADO_NO_ESTRATEGIA','external_calls',0,'envios_habilitados',false);
END $function$;
DO $test$
DECLARE t timestamptz:='2026-01-01 12:00:00+00'; c jsonb; h int; k timestamptz; b jsonb; r record; n int:=0;
BEGIN
 c:='{"window_mode":"CONTINUOUS"}';
 IF NOT betags_radar_cache.window_due(c,t+interval '24 hours',t)
 OR betags_radar_cache.window_due(c,t+interval '24 hours 1 second',t)
 OR NOT betags_radar_cache.window_due(c,t+interval '5 minutes 1 second',t)
 OR betags_radar_cache.window_due(c,t+interval '5 minutes',t)
 OR betags_radar_cache.window_due(c,t-interval '1 second',t)
 OR betags_radar_cache.alert_due(c,t+interval '5 minutes 39 seconds',t,interval '40 seconds') THEN RAISE EXCEPTION 'Continuous window boundary regression'; END IF;
 FOREACH h IN ARRAY ARRAY[1,3,6,12,24] LOOP
 c:=jsonb_build_object('window_mode','H'||h); k:=t+make_interval(hours=>h);
 IF NOT betags_radar_cache.window_due(c,k,t) OR betags_radar_cache.window_due(c,k+interval '1 second',t) OR NOT betags_radar_cache.window_due(c,k-interval '4 minutes 59 seconds',t) OR betags_radar_cache.window_due(c,k-interval '5 minutes',t) OR betags_radar_cache.alert_due(c,k-interval '4 minutes 30 seconds',t,interval '40 seconds') THEN RAISE EXCEPTION 'Fixed window regression %',h; END IF;
 END LOOP;
 IF NOT betags_radar_cache.window_due('{}',t+interval '48 hours',t) OR betags_radar_cache.window_due('{}',t+interval '2 hours',t) OR NOT betags_radar_cache.alert_due('{}',t+interval '3 hours 4 minutes',t,interval '40 seconds') OR betags_radar_cache.alert_due('{}',t+interval '4 hours',t,interval '40 seconds') THEN RAISE EXCEPTION 'Legacy policy regression'; END IF;
 FOR r IN SELECT b.* FROM (SELECT DISTINCT ON(user_id,bot_id) * FROM public.betags_v16_bot_revisions ORDER BY user_id,bot_id,revision DESC)b WHERE NOT EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots d WHERE d.user_id=b.user_id AND d.bot_id=b.bot_id) LOOP
 IF NOT public.betags_v16_rule_valid(r.config) THEN RAISE EXCEPTION 'Existing rule invalid'; END IF;
 FOREACH b IN ARRAY ARRAY['"CONTINUOUS"'::jsonb,'"H1"'::jsonb,'"H3"'::jsonb,'"H6"'::jsonb,'"H12"'::jsonb,'"H24"'::jsonb] LOOP
 IF NOT public.betags_v16_rule_valid(r.config||jsonb_build_object('window_mode',b)) THEN RAISE EXCEPTION 'Explicit rule rejected'; END IF;
 END LOOP;
 IF public.betags_v16_rule_valid(r.config||'{"window_mode":"INVALID"}'::jsonb) OR public.betags_v16_rule_valid(r.config||'{"window_mode":null}'::jsonb) THEN RAISE EXCEPTION 'Invalid window accepted'; END IF;
 n:=n+1;
 END LOOP;
END $test$;

DO $job$ DECLARE j bigint; BEGIN
 SELECT c.job_id INTO STRICT j FROM public.betags_v23_bot_auto_control c WHERE c.singleton;
 IF NOT EXISTS(SELECT 1 FROM cron.job WHERE jobid=j AND active AND command LIKE '%betags_v23_bot_auto_tick%') THEN RAISE EXCEPTION 'Auto tick cron mismatch'; END IF;
 PERFORM cron.alter_job(j,schedule:='* * * * *');
END $job$;