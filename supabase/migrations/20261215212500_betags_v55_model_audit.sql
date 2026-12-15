CREATE OR REPLACE FUNCTION public.betags_v55_model_audit(p_league bigint,p_market text,p_from date,p_to date)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '20s' SET jit TO 'off' AS $fn$
DECLARE u uuid:=auth.uid(); j jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 IF p_market IS NULL OR p_market NOT IN ('1X2','OU25','BTTS') OR p_from IS NULL OR p_to IS NULL OR p_to<p_from OR p_to-p_from>365 OR p_to>(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date OR (p_league IS NOT NULL AND p_league<=0) THEN RAISE EXCEPTION 'Filtros inválidos' USING ERRCODE='22023';END IF;
 WITH raw AS MATERIALIZED (
 SELECT s.id,s.fixture_id,s.league_id,s.kickoff,(s.kickoff AT TIME ZONE 'America/Mexico_City')::date d,s.hg,s.ag,
 ARRAY[s.p_home,s.p_draw,s.p_away,s.p_over25,s.p_under25,s.p_btts_yes,s.p_btts_no] g,
 ARRAY[a.p_home,a.p_draw,a.p_away,a.p_over25,a.p_under25,a.p_btts_yes,a.p_btts_no] ad,
 count(*) over(partition by s.fixture_id) duplicates
 FROM public.betags_v1_prediction_audit_strict s JOIN public.betags_v1_adaptive_pairs a ON a.prediction_id=s.id
 JOIN public.betags_v1_prediction_log l ON l.id=s.id
 JOIN public.betags_v1_prediction_results r ON r.prediction_id=s.id
 WHERE s.estado='EVALUADO' AND s.model_version='GEO_V1_PROSPECTIVO'
 AND l.source_kind='API_FOOTBALL' AND l.generated_at<l.kickoff-interval '5 minutes'
 AND l.latest_input_kickoff<l.generated_at AND a.paired_at>=l.generated_at AND a.paired_at<l.kickoff-interval '5 minutes' AND a.input_md5=md5(l.inputs::text)
 AND r.result_fetched_at>l.kickoff AND r.settled_at>=r.result_fetched_at AND r.settled_at<=statement_timestamp()
 AND s.hg=r.hg AND s.ag=r.ag AND s.hg>=0 AND s.ag>=0
 AND (p_league IS NULL OR s.league_id=p_league)
 AND (s.kickoff AT TIME ZONE 'America/Mexico_City')::date BETWEEN p_from AND p_to
 AND NOT EXISTS(SELECT 1 FROM public.betags_v1_archive_conflicts x WHERE x.fixture_id=s.fixture_id)
 ), normalized AS MATERIALIZED (
 SELECT *,dense_rank() OVER (ORDER BY d) dr FROM raw
 WHERE duplicates=1 AND NOT EXISTS(SELECT 1 FROM unnest(g||ad) x WHERE x IS NULL OR NOT(x BETWEEN 0 AND 1))
 AND abs(g[1]+g[2]+g[3]-1)<1e-8 AND abs(g[4]+g[5]-1)<1e-8 AND abs(g[6]+g[7]-1)<1e-8
 AND abs(ad[1]+ad[2]+ad[3]-1)<1e-8 AND abs(ad[4]+ad[5]-1)<1e-8 AND abs(ad[6]+ad[7]-1)<1e-8
 ), blocks AS MATERIALIZED (
 SELECT *,CASE WHEN dr*1.0/max(dr) OVER ()<=.5 THEN 'BASE' WHEN dr*1.0/max(dr) OVER ()<=.7 THEN 'CALIBRATION_DIAGNOSTIC' WHEN dr*1.0/max(dr) OVER ()<=.85 THEN 'VALIDATION' ELSE 'TEST' END phase
 FROM normalized
 ), samples AS MATERIALIZED (
 SELECT b.fixture_id,b.d,b.phase,b.league_id,m.model,
 CASE p_market WHEN '1X2' THEN m.p[1:3] WHEN 'OU25' THEN m.p[4:5] ELSE m.p[6:7] END p,
 CASE p_market WHEN '1X2' THEN ARRAY[(b.hg>b.ag)::int,(b.hg=b.ag)::int,(b.hg<b.ag)::int]
 WHEN 'OU25' THEN ARRAY[(b.hg+b.ag>=3)::int,(b.hg+b.ag<3)::int]
 ELSE ARRAY[(b.hg>0 AND b.ag>0)::int,(b.hg=0 OR b.ag=0)::int] END y
 FROM blocks b CROSS JOIN LATERAL (VALUES ('GEO',b.g),('ADAPTIVE',b.ad)) m(model,p)
 ), losses AS MATERIALIZED (
 SELECT *,CASE WHEN p_market='1X2' THEN (p[1]-y[1])^2+(p[2]-y[2])^2+(p[3]-y[3])^2 ELSE (p[1]-y[1])^2 END brier,
 -ln(greatest(1e-12,CASE WHEN y[1]=1 THEN p[1] WHEN y[2]=1 THEN p[2] ELSE p[3] END)) ll,
 CASE WHEN p_market='1X2' THEN ((p[1]-y[1])^2+(p[1]+p[2]-y[1]-y[2])^2)/2 END rps
 FROM samples
 ), bins AS (
 SELECT phase,model,least(9,floor(p[i]*10)::int) bin,count(*) n,avg(p[i]) mp,avg(y[i]) my
 FROM samples CROSS JOIN LATERAL generate_subscripts(p,1) i WHERE p_market='1X2' OR i=1 GROUP BY phase,model,bin
 ), ece AS (SELECT phase,model,sum(n*abs(mp-my))/sum(n) ece FROM bins GROUP BY phase,model),
 metrics AS MATERIALIZED (
 SELECT l.phase,l.model,count(*) n,count(distinct l.d) days,min(l.d) from_day,max(l.d) to_day,avg(l.brier) brier,avg(l.ll) logloss,avg(l.rps) rps,e.ece
 FROM losses l JOIN ece e USING(phase,model) GROUP BY l.phase,l.model,e.ece
 ), gates AS (
 SELECT count(*) n,count(*) FILTER(WHERE phase='VALIDATION') nv,count(*) FILTER(WHERE phase='TEST') nt FROM blocks
 )
 SELECT jsonb_build_object('estado','OK_MODEL_AUDIT','version','BETAGS_V55','external_calls',0,'market',p_market,'league_id',p_league,'from',p_from,'to',p_to,
 'mode','STRICT_REGISTERED_PAIRED_OBSERVATIONAL','total_candidates',(SELECT count(*) FROM raw),'paired',(SELECT n FROM gates),
 'validation_n',(SELECT nv FROM gates),'test_n',(SELECT nt FROM gates),'decision','KEEP_BASE',
 'reason',CASE WHEN (SELECT n FROM gates)<200 OR (SELECT nv FROM gates)<40 OR (SELECT nt FROM gates)<40 THEN 'MUESTRA_INSUFICIENTE' ELSE 'REQUIERE_VALIDACION_PROSPECTIVA_INDEPENDIENTE' END,
 'auto_promoted',false,'rows',coalesce((SELECT jsonb_agg(to_jsonb(m) ORDER BY CASE phase WHEN 'BASE' THEN 1 WHEN 'CALIBRATION_DIAGNOSTIC' THEN 2 WHEN 'VALIDATION' THEN 3 ELSE 4 END,model) FROM metrics m),'[]'::jsonb)) INTO j;
 RETURN j;
END $fn$;
REVOKE ALL ON FUNCTION public.betags_v55_model_audit(bigint,text,date,date) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v55_model_audit(bigint,text,date,date) TO authenticated;
DO $test$ DECLARE u text; z jsonb; m text; d date:=(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date; x record; a jsonb; b jsonb;
BEGIN
 SELECT r.user_id::text INTO u FROM public.betags_v1_readers r WHERE NOT EXISTS(SELECT 1 FROM public.betags_v25_members mem WHERE mem.user_id=r.user_id AND mem.state='SUSPENDED') LIMIT 1;
 PERFORM set_config('request.jwt.claim.sub',u,true);
 FOREACH m IN ARRAY ARRAY['1X2','OU25','BTTS'] LOOP
 z:=public.betags_v55_model_audit(NULL,m,d-90,d);
 IF z->>'estado'<>'OK_MODEL_AUDIT' OR z->>'external_calls'<>'0' OR z->>'auto_promoted'<>'false' THEN RAISE EXCEPTION 'Bad contract';END IF;
 FOR x IN SELECT value e FROM jsonb_array_elements(z->'rows') LOOP
 IF (x.e->>'brier')::numeric<0 OR (x.e->>'logloss')::numeric<0 OR NOT ((x.e->>'ece')::numeric BETWEEN 0 AND 1) OR (m='1X2' AND NOT ((x.e->>'rps')::numeric BETWEEN 0 AND 1)) OR (m<>'1X2' AND x.e->>'rps' IS NOT NULL) THEN RAISE EXCEPTION 'Invalid metric';END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(z->'rows') e GROUP BY e->>'phase' HAVING count(*)<>2 OR min((e->>'n')::int)<>max((e->>'n')::int)) THEN RAISE EXCEPTION 'Unpaired split';END IF;
 IF EXISTS(SELECT 1 FROM jsonb_array_elements(z->'rows') e JOIN jsonb_array_elements(z->'rows') f ON e->>'phase'<>f->>'phase' WHERE (e->>'from_day')::date<=(f->>'to_day')::date AND (f->>'from_day')::date<=(e->>'to_day')::date) THEN RAISE EXCEPTION 'Chronological overlap';END IF;
 END LOOP;
 IF has_function_privilege('anon','public.betags_v55_model_audit(bigint,text,date,date)','EXECUTE') OR NOT has_function_privilege('authenticated','public.betags_v55_model_audit(bigint,text,date,date)','EXECUTE') THEN RAISE EXCEPTION 'ACL';END IF;
 BEGIN PERFORM public.betags_v55_model_audit(NULL,'NO',d-90,d);RAISE EXCEPTION 'Invalid input accepted'; EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 BEGIN PERFORM public.betags_v55_model_audit(NULL,'1X2',d-90,d);RAISE EXCEPTION 'No auth accepted'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
END $test$;