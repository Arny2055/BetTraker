CREATE OR REPLACE FUNCTION public.betags_v22h2_inputs(p_fixture_id bigint, p_league_id bigint, p_season integer, p_home_id bigint, p_away_id bigint, p_t timestamp with time zone)
 RETURNS TABLE(estado text, source_kind text, source_time timestamp with time zone, source_hash text, source_sha256 text, league_pj bigint, home_pj bigint, away_pj bigint, league_home numeric, league_away numeric, home_gf numeric, home_gc numeric, away_gf numeric, away_gc numeric, latest_kickoff timestamp with time zone, latest_day date, input_ids jsonb, lambda_home double precision, lambda_away double precision)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
 DECLARE f record; m record; cap jsonb; matches bigint; cut timestamptz;
 BEGIN
 IF p_t IS NULL OR p_t<statement_timestamp()-interval '2 minutes' OR p_t>clock_timestamp() OR p_fixture_id IS NULL OR p_league_id IS NULL OR p_season IS NULL OR p_home_id IS NULL OR p_away_id IS NULL OR p_home_id=p_away_id THEN estado:='IDENTIDAD_O_CORTE_INVALIDO'; RETURN NEXT; RETURN; END IF;
 cut:=p_t-interval '24 hours';
 IF NOT EXISTS(SELECT 1 FROM public.betags_v22a_leagues l WHERE l.league_id=p_league_id AND l.temporada_actual=p_season AND l.plaza IS NOT NULL AND l.formato IN ('IDA_VUELTA','FASES_REGULARES') AND l.estado IN ('OPERATIVA_HEREDADA','EN_PREPARACION')) THEN estado:='LIGA_O_TEMPORADA_FUERA_DE_CATALOGO'; RETURN NEXT; RETURN; END IF;
 SELECT v.* INTO f FROM public.betags_v1_fixtures v WHERE v.fixture_id=p_fixture_id AND v.league_id=p_league_id AND v.season=p_season AND v.home_id=p_home_id AND v.away_id=p_away_id;
 IF NOT FOUND OR f.status IS DISTINCT FROM 'NS' OR f.kickoff IS NULL OR f.kickoff<=p_t+interval '5 minutes' OR f.updated_at IS NULL OR f.updated_at NOT BETWEEN p_t-interval '6 hours' AND p_t THEN estado:='KICKOFF_O_CALENDARIO_NO_CONCILIADO'; RETURN NEXT; RETURN; END IF;
 SELECT c.payload,c.fetched_at,md5(c.payload::text) INTO cap,source_time,source_hash FROM public.betags_v1_season_cache c WHERE c.league_id=p_league_id AND c.season=p_season;
 IF NOT FOUND OR source_time IS NULL OR source_time NOT BETWEEN p_t-interval '72 hours' AND p_t THEN estado:='HISTORIAL_DESACTUALIZADO'; RETURN NEXT; RETURN; END IF;
 source_kind:='API_FOOTBALL';
 SELECT v.* INTO m FROM public.betags_v22b_manifest v WHERE v.league_id=p_league_id AND v.season=p_season AND v.uso='ACTUAL';
 IF NOT FOUND OR m.structure_ok IS DISTINCT FROM true OR m.apta_backtest IS DISTINCT FROM true OR m.source_fetched_at IS DISTINCT FROM source_time OR m.source_hash IS DISTINCT FROM source_hash THEN estado:='FASE_O_TEMPORADA_NO_ADMITIDA'; RETURN NEXT; RETURN; END IF;
 WITH rows AS MATERIALIZED (SELECT * FROM public.betags_v22b_rows(cap,p_league_id,p_season,source_time))
 SELECT count(*) FILTER(WHERE r.fixture_id=p_fixture_id AND r.home_id=p_home_id AND r.away_id=p_away_id AND r.disposition='NS_VALIDO' AND (r.kickoff=f.kickoff OR (
   p_league_id=307 AND r.kickoff>p_t+interval '5 minutes'
   AND (r.kickoff AT TIME ZONE 'America/Mexico_City')::date=(f.kickoff AT TIME ZONE 'America/Mexico_City')::date
   AND abs(extract(epoch FROM (r.kickoff-f.kickoff)))<=10800
   AND EXISTS (
     SELECT 1 FROM public.betags_v1_calendar_cache cc
     CROSS JOIN LATERAL (
       SELECT count(*) AS same_id,
         count(*) FILTER (WHERE e#>>'{league,id}'=p_league_id::text
           AND e#>>'{league,season}'=p_season::text
           AND e#>>'{teams,home,id}'=p_home_id::text
           AND e#>>'{teams,away,id}'=p_away_id::text
           AND e#>>'{fixture,status,short}'='NS'
           AND (e#>>'{fixture,date}')::timestamptz=f.kickoff) AS exact_match
       FROM jsonb_array_elements(cc.payload->'response') e
       WHERE e#>>'{fixture,id}'=p_fixture_id::text
     ) checked
     WHERE cc.day=(f.kickoff AT TIME ZONE 'America/Mexico_City')::date
       AND cc.fetched_at=f.updated_at AND cc.fetched_at>source_time
       AND cc.fetched_at BETWEEN p_t-interval '6 hours' AND p_t
       AND checked.same_id=1 AND checked.exact_match=1
   )
 ))),
 count(*) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut),
 count(*) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut AND r.home_id=p_home_id),
 count(*) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut AND r.away_id=p_away_id),
 avg(r.hg) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut),
 avg(r.ag) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut),
 avg(r.hg) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut AND r.home_id=p_home_id),
 avg(r.ag) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut AND r.home_id=p_home_id),
 avg(r.ag) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut AND r.away_id=p_away_id),
 avg(r.hg) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut AND r.away_id=p_away_id),
 max(r.kickoff) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut),
 jsonb_agg(r.fixture_id ORDER BY r.fixture_id) FILTER(WHERE r.disposition='FT_VALIDO' AND r.fixture_id<>p_fixture_id AND r.kickoff<cut)
 INTO matches,league_pj,home_pj,away_pj,league_home,league_away,home_gf,home_gc,away_gf,away_gc,latest_kickoff,input_ids FROM rows r;
 IF matches<>1 THEN estado:='IDENTIDAD_NS_NO_CONCILIADA'; RETURN NEXT; RETURN; END IF;
 IF (league_pj>=30 AND home_pj>=5 AND away_pj>=5 AND league_home>0 AND league_away>0 AND latest_kickoff<cut) IS NOT TRUE THEN estado:='MUESTRA_INSUFICIENTE'; RETURN NEXT; RETURN; END IF;
 lambda_home:=sqrt(home_gf*away_gc)::double precision; lambda_away:=sqrt(away_gf*home_gc)::double precision;
 IF (lambda_home>0 AND lambda_home<=100 AND lambda_away>0 AND lambda_away<=100) IS NOT TRUE THEN estado:='LAMBDAS_INVALIDAS'; RETURN NEXT; RETURN; END IF;
 estado:='DATOS_SUFICIENTES'; RETURN NEXT;
 END $function$;
