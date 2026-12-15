CREATE OR REPLACE FUNCTION public.betags_v54_read_card_batch(p_fixtures jsonb)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '20s' SET jit TO 'off' AS $fn$
DECLARE u uuid:=auth.uid();item jsonb; fid bigint; kick timestamptz; z jsonb; best jsonb; conf jsonb; outrows jsonb:='[]'::jsonb; seen bigint[]:='{}';
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 IF jsonb_typeof(p_fixtures) IS DISTINCT FROM 'array' OR jsonb_array_length(p_fixtures)>12 THEN RAISE EXCEPTION 'Máximo 12 encuentros por consulta' USING ERRCODE='22023';END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p_fixtures) LOOP
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' OR coalesce(item->>'fixture_id','') !~ '^[1-9][0-9]{0,14}$' OR coalesce(item->>'kickoff','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T' THEN RAISE EXCEPTION 'Identidad inválida' USING ERRCODE='22023';END IF;
  fid:=(item->>'fixture_id')::bigint;kick:=(item->>'kickoff')::timestamptz;
  IF fid=ANY(seen) OR kick<statement_timestamp()-interval '7 days' OR kick>statement_timestamp()+interval '7 days' THEN RAISE EXCEPTION 'Identidad repetida o fecha fuera de ventana' USING ERRCODE='22023';END IF;
  seen:=array_append(seen,fid);
  z:=public.betags_v18c_read_fixture_card(fid,kick);
  IF z->>'estado'<>'OK_TARJETA' OR z->>'version'<>'BETAGS_V18C' OR z->>'external_calls'<>'0' OR (z->>'fixture_id')::bigint IS DISTINCT FROM fid OR (z->>'kickoff')::timestamptz IS DISTINCT FROM kick THEN
   outrows:=outrows||jsonb_build_array(jsonb_build_object('fixture_id',fid,'kickoff',kick,'estado','NO_CONCILIADO'));CONTINUE;
  END IF;
  SELECT coalesce(jsonb_agg(q ORDER BY q->>'market',q->>'selection'),'[]'::jsonb) INTO best FROM (
   SELECT DISTINCT ON (e->>'market',e->>'selection') e q FROM jsonb_array_elements(z->'cuotas') e
   WHERE (e->>'market',e->>'selection') IN (('1X2','LOCAL'),('1X2','EMPATE'),('1X2','VISITANTE'),('OU25','OVER_25'),('OU25','UNDER_25'),('BTTS','BTTS_SI'),('BTTS','BTTS_NO'))
   AND jsonb_typeof(e->'odds')='number' AND (e->>'odds')::numeric>1 AND (e->>'odds')::numeric<=1000
   ORDER BY e->>'market',e->>'selection',(e->>'odds')::numeric DESC,(e->>'bookmaker_id')::bigint
  ) s;
  SELECT coalesce(jsonb_agg(e),'[]'::jsonb) INTO conf FROM jsonb_array_elements(coalesce(z->'confianzas','[]'::jsonb)) e WHERE e->>'politica'='GEO' AND e->>'model'='GEO' AND e->>'market' IN ('1X2','OU25','BTTS');
  outrows:=outrows||jsonb_build_array(jsonb_build_object('estado','OK_TARJETA','fixture_id',fid,'kickoff',kick,'version','BETAGS_V18C','external_calls',0,'evaluado_en',z->'evaluado_en','estado_proveedor',z->'estado_proveedor','prediction',z->'prediction','geo_preview',z->'geo_preview','cuotas_estado',z->'cuotas_estado','captura',z->'captura','cuotas',best,'confianzas',conf));
 END LOOP;
 RETURN jsonb_build_object('estado','OK_CARD_BATCH','version','BETAGS_V54','external_calls',0,'rows',outrows);
END $fn$;
REVOKE ALL ON FUNCTION public.betags_v54_read_card_batch(jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v54_read_card_batch(jsonb) TO authenticated;
DO $test$
DECLARE r jsonb; p jsonb; z jsonb; e jsonb; x jsonb; o jsonb; uid text; n int; started timestamptz:=clock_timestamp();
BEGIN
 SELECT user_id::text INTO uid FROM public.betags_v1_readers rr WHERE NOT EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=rr.user_id AND m.state='SUSPENDED') LIMIT 1;
 IF uid IS NULL THEN RAISE EXCEPTION 'No authorized QA reader';END IF;
 PERFORM set_config('request.jwt.claim.sub',uid,true);
 SELECT jsonb_agg(jsonb_build_object('fixture_id',fixture_id,'kickoff',to_char(kickoff AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"'))) INTO p
 FROM (SELECT fixture_id,kickoff FROM public.betags_v1_fixtures WHERE kickoff BETWEEN statement_timestamp()-interval '48 hours' AND statement_timestamp()+interval '48 hours' ORDER BY abs(extract(epoch from kickoff-statement_timestamp())) LIMIT 12) q;
 IF p IS NULL THEN RAISE EXCEPTION 'No QA fixtures';END IF;
 r:=public.betags_v54_read_card_batch(p);
 IF r->>'estado'<>'OK_CARD_BATCH' OR r->>'external_calls'<>'0' OR jsonb_array_length(r->'rows')<>jsonb_array_length(p) THEN RAISE EXCEPTION 'Batch contract';END IF;
 FOR z IN SELECT value FROM jsonb_array_elements(r->'rows') LOOP
  IF z->>'estado'<>'OK_TARJETA' THEN RAISE EXCEPTION 'Identity mismatch';END IF;
  IF jsonb_array_length(z->'cuotas')>7 THEN RAISE EXCEPTION 'Limit';END IF;
  x:=public.betags_v18c_read_fixture_card((z->>'fixture_id')::bigint,(z->>'kickoff')::timestamptz);
  IF z->'prediction' IS DISTINCT FROM x->'prediction' OR z->'geo_preview' IS DISTINCT FROM x->'geo_preview' OR z->'captura' IS DISTINCT FROM x->'captura' THEN RAISE EXCEPTION 'Source changed';END IF;
  FOR e IN SELECT value FROM jsonb_array_elements(z->'cuotas') LOOP
   IF (e->>'odds')::numeric IS DISTINCT FROM (SELECT max((v->>'odds')::numeric) FROM jsonb_array_elements(x->'cuotas') v WHERE v->>'market'=e->>'market' AND v->>'selection'=e->>'selection') THEN RAISE EXCEPTION 'Not best quote';END IF;
  END LOOP;
 END LOOP;
 IF has_function_privilege('anon','public.betags_v54_read_card_batch(jsonb)','EXECUTE') OR NOT has_function_privilege('authenticated','public.betags_v54_read_card_batch(jsonb)','EXECUTE') THEN RAISE EXCEPTION 'ACL';END IF;
 BEGIN PERFORM public.betags_v54_read_card_batch(p||p);RAISE EXCEPTION 'Limit not checked';EXCEPTION WHEN SQLSTATE '22023' THEN NULL;END;
 PERFORM set_config('request.jwt.claim.sub','',true);
 BEGIN PERFORM public.betags_v54_read_card_batch('[]'::jsonb);RAISE EXCEPTION 'Auth not checked';EXCEPTION WHEN SQLSTATE '42501' THEN NULL;END;
END $test$;