-- Production installation checked original definition, preserved ACL and compared old/new input rows in the same transaction.
-- Scope the unchanged manifest validation to one requested league and season.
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
 -- Scoped materialization: identical manifest rules, only the requested league/season.
 SELECT v.* INTO m FROM (
WITH rows AS MATERIALIZED (
         SELECT betags_v22b_rows_current.league_id,
            betags_v22b_rows_current.season,
            betags_v22b_rows_current.uso,
            betags_v22b_rows_current.source_fetched_at,
            betags_v22b_rows_current.fixture_id,
            betags_v22b_rows_current.home_id,
            betags_v22b_rows_current.away_id,
            betags_v22b_rows_current.home_team,
            betags_v22b_rows_current.away_team,
            betags_v22b_rows_current.kickoff,
            betags_v22b_rows_current.round_label,
            betags_v22b_rows_current.fixture_status,
            betags_v22b_rows_current.hg,
            betags_v22b_rows_current.ag,
            betags_v22b_rows_current.disposition
           FROM public.betags_v22b_rows_current WHERE league_id = p_league_id AND season = p_season
        ), counts AS (
         SELECT rows.league_id,
            rows.season,
            count(*) FILTER (WHERE rows.disposition <> ALL (ARRAY['FASE_ESPECIAL_EXCLUIDA'::text, 'CANCELADO_REEMPLAZADO'::text])) AS total,
            count(DISTINCT rows.fixture_id) FILTER (WHERE rows.disposition <> ALL (ARRAY['FASE_ESPECIAL_EXCLUIDA'::text, 'CANCELADO_REEMPLAZADO'::text])) AS unique_ids,
            count(DISTINCT ROW(rows.home_id, rows.away_id)) FILTER (WHERE rows.disposition <> ALL (ARRAY['FASE_ESPECIAL_EXCLUIDA'::text, 'CANCELADO_REEMPLAZADO'::text])) AS unique_pairs,
            count(*) FILTER (WHERE rows.disposition = 'FT_VALIDO'::text) AS ft,
            count(*) FILTER (WHERE rows.disposition = 'NS_VALIDO'::text) AS ns,
            count(*) FILTER (WHERE rows.disposition = 'PST_SIN_RESULTADO'::text) AS postponed,
            count(*) FILTER (WHERE rows.disposition = 'EN_CURSO_SIN_RESULTADO'::text) AS in_play,
            count(*) FILTER (WHERE rows.disposition = 'CIERRE_ADMINISTRATIVO'::text) AS administrative,
            count(*) FILTER (WHERE rows.disposition <> ALL (ARRAY['FT_VALIDO'::text, 'NS_VALIDO'::text, 'PST_SIN_RESULTADO'::text, 'EN_CURSO_SIN_RESULTADO'::text, 'FASE_ESPECIAL_EXCLUIDA'::text, 'CIERRE_ADMINISTRATIVO'::text, 'CANCELADO_REEMPLAZADO'::text])) AS anomalies
           FROM rows
          GROUP BY rows.league_id, rows.season
        ), teams AS (
         SELECT x.league_id,
            x.season,
            count(DISTINCT x.team_id) AS teams
           FROM ( SELECT rows.league_id,
                    rows.season,
                    rows.home_id AS team_id
                   FROM rows
                  WHERE rows.disposition <> ALL (ARRAY['FASE_ESPECIAL_EXCLUIDA'::text, 'CANCELADO_REEMPLAZADO'::text])
                UNION ALL
                 SELECT rows.league_id,
                    rows.season,
                    rows.away_id
                   FROM rows
                  WHERE rows.disposition <> ALL (ARRAY['FASE_ESPECIAL_EXCLUIDA'::text, 'CANCELADO_REEMPLAZADO'::text])) x
          GROUP BY x.league_id, x.season
        ), checks AS (
         SELECT s.league_id,
            s.season,
            s.uso,
            s.nombre,
            s.formato,
            s.plaza,
            q.expected_teams,
                CASE
                    WHEN s.formato = 'FASES_REGULARES'::text THEN ( SELECT sum(p.expected_fixtures)::integer AS sum
                       FROM public.betags_v24_phase_profiles(s.league_id, s.season) p(phase, teams, rounds, home_min, home_max, expected_fixtures))
                    ELSE q.expected_teams * (q.expected_teams - 1)
                END AS expected_fixtures,
                CASE
                    WHEN s.formato = 'FASES_REGULARES'::text THEN (public.betags_v24_phase_audit(c.payload, s.league_id, s.season, c.fetched_at) ->> 'structure_ok'::text)::boolean
                    ELSE false
                END AS profile_ok,
            c.fetched_at AS source_fetched_at,
            md5(c.payload::text) AS source_hash,
            c.league_id IS NOT NULL AS has_capture,
            public.betags_v22b_payload_ok(c.payload, s.league_id, s.season) AS payload_ok,
            COALESCE(n.total, 0::bigint) AS total,
            COALESCE(n.unique_ids, 0::bigint) AS unique_ids,
            COALESCE(n.unique_pairs, 0::bigint) AS unique_pairs,
            COALESCE(t.teams, 0::bigint) AS teams,
            COALESCE(n.ft, 0::bigint) AS ft,
            COALESCE(n.ns, 0::bigint) AS ns,
            COALESCE(n.postponed, 0::bigint) AS postponed,
            COALESCE(n.in_play, 0::bigint) AS in_play,
            COALESCE(n.administrative, 0::bigint) AS administrative,
            COALESCE(n.anomalies, 0::bigint) AS anomalies
           FROM public.betags_v22a_season_scope s
             LEFT JOIN public.betags_v22b_rules q USING (league_id, season)
             LEFT JOIN public.betags_v1_season_cache c USING (league_id, season)
             LEFT JOIN counts n USING (league_id, season)
             LEFT JOIN teams t USING (league_id, season)
          WHERE s.en_alcance_preparacion AND s.league_id = p_league_id AND s.season = p_season
        ), validated AS (
         SELECT checks.league_id,
            checks.season,
            checks.uso,
            checks.nombre,
            checks.formato,
            checks.plaza,
            checks.expected_teams,
            checks.expected_fixtures,
            checks.source_fetched_at,
            checks.source_hash,
            checks.has_capture,
            checks.payload_ok,
            checks.total,
            checks.unique_ids,
            checks.unique_pairs,
            checks.teams,
            checks.ft,
            checks.ns,
            checks.anomalies,
            ((checks.formato = ANY (ARRAY['IDA_VUELTA'::text, 'FASES_REGULARES'::text])) AND checks.expected_teams IS NOT NULL AND checks.payload_ok AND checks.source_fetched_at <= statement_timestamp() AND checks.total = checks.expected_fixtures AND checks.teams = checks.expected_teams AND checks.unique_ids = checks.total AND
                CASE
                    WHEN checks.formato = 'FASES_REGULARES'::text THEN checks.profile_ok
                    ELSE checks.unique_pairs = checks.total
                END AND checks.anomalies = 0 AND (checks.ft + checks.ns + checks.postponed + checks.in_play + checks.administrative) = checks.total AND (checks.uso = 'ACTUAL'::text OR checks.ns = 0 AND checks.postponed = 0 AND checks.in_play = 0)) IS TRUE AS structure_ok,
            (checks.source_fetched_at >= (statement_timestamp() - '72:00:00'::interval) AND checks.source_fetched_at <= statement_timestamp()) IS TRUE AS fresh72
           FROM checks
        )
 SELECT league_id,
    season,
    uso,
    nombre,
    formato,
    plaza,
    expected_teams,
    expected_fixtures,
    source_fetched_at,
    validated.source_hash,
    has_capture,
    payload_ok,
    total,
    unique_ids,
    unique_pairs,
    teams,
    ft,
    ns,
    anomalies,
    structure_ok,
    fresh72,
    structure_ok AND ft >= 30 AND NOT (league_id = 98 AND season = 2026) AS apta_backtest,
    structure_ok AND ft >= 30 AND uso = 'ACTUAL'::text AND fresh72 AS apta_datos_actuales,
        CASE
            WHEN formato <> ALL (ARRAY['IDA_VUELTA'::text, 'FASES_REGULARES'::text]) THEN 'FORMATO_PENDIENTE'::text
            WHEN expected_teams IS NULL THEN 'REGLA_PENDIENTE'::text
            WHEN NOT has_capture THEN 'SIN_CAPTURA'::text
            WHEN NOT payload_ok THEN 'PAYLOAD_NO_CONCILIADO'::text
            WHEN NOT structure_ok THEN 'ESTRUCTURA_NO_ADMITIDA'::text
            WHEN league_id = 98 AND season = 2026 THEN 'TRANSICION_ARCHIVADA'::text
            WHEN ft < 30 THEN 'MUESTRA_INSUFICIENTE'::text
            WHEN uso = 'ACTUAL'::text AND NOT fresh72 THEN 'ACTUAL_DESACTUALIZADA'::text
            ELSE 'APTA_DATOS'::text
        END AS estado
   FROM validated
 ) v WHERE v.league_id=p_league_id AND v.season=p_season AND v.uso='ACTUAL';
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
