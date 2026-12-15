CREATE OR REPLACE FUNCTION public.betags_v57_read_model_catalog()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '10s' AS $fn$
DECLARE u uuid:=auth.uid(); j jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 WITH valid AS MATERIALIZED (SELECT h.* FROM betags_features.history h WHERE NOT h.invalid AND h.seen_at<=statement_timestamp() AND h.kickoff<h.seen_at AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts x WHERE x.fixture_id=h.fixture_id)),
 counts AS (SELECT h.league_id,count(*) history_n,min(h.kickoff)::date first_day,max(h.kickoff)::date last_day,count(*) FILTER(WHERE h.hh IS NOT NULL AND h.ah IS NOT NULL) half_n,
 count(*) FILTER(WHERE hs.shots IS NOT NULL AND hs.sot IS NOT NULL AND aws.shots IS NOT NULL AND aws.sot IS NOT NULL AND hs.captured_at<=statement_timestamp() AND aws.captured_at<=statement_timestamp()) advanced_n
 FROM valid h LEFT JOIN betags_features.stats hs ON hs.fixture_id=h.fixture_id AND hs.team_id=h.home_id
 LEFT JOIN betags_features.stats aws ON aws.fixture_id=h.fixture_id AND aws.team_id=h.away_id GROUP BY h.league_id)
 SELECT jsonb_build_object('estado','OK_MODEL_CATALOG','version','BETAGS_V57','external_calls',0,'leagues',coalesce(jsonb_agg(jsonb_build_object('id',l.league_id,'name',l.nombre,'format',l.formato,'history_n',coalesce(c.history_n,0),'first_day',c.first_day,'last_day',c.last_day,'half_n',coalesce(c.half_n,0),'advanced_n',coalesce(c.advanced_n,0),'xg_state','NO_CAPTURADO') ORDER BY l.nombre),'[]'::jsonb)) INTO j
 FROM public.betags_v22a_leagues l LEFT JOIN counts c USING(league_id) WHERE l.formato='IDA_VUELTA';
 RETURN j;
END $fn$;
REVOKE ALL ON FUNCTION public.betags_v57_read_model_catalog() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v57_read_model_catalog() TO authenticated;
DO $test$
DECLARE u uuid; z jsonb;
BEGIN
 SELECT r.user_id INTO u FROM public.betags_v1_readers r WHERE NOT EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=r.user_id AND m.state='SUSPENDED') LIMIT 1;PERFORM set_config('request.jwt.claim.sub',u::text,true);
 z:=public.betags_v57_read_model_catalog();
 IF z->>'estado'<>'OK_MODEL_CATALOG' OR z->>'external_calls'<>'0' OR NOT EXISTS(SELECT 1 FROM jsonb_array_elements(z->'leagues') q WHERE q->>'id'='39' AND (q->>'history_n')::int>100) OR EXISTS(SELECT 1 FROM jsonb_array_elements(z->'leagues') q WHERE (q->>'advanced_n')::int>(q->>'history_n')::int OR q->>'format'<>'IDA_VUELTA') OR has_function_privilege('anon','public.betags_v57_read_model_catalog()','EXECUTE') THEN RAISE EXCEPTION 'Catalog invalid';END IF;
END $test$;
