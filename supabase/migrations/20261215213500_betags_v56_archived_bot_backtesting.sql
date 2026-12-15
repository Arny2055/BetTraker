CREATE OR REPLACE FUNCTION public.betags_v56_read_bot_revision_catalog()
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '10s' AS $fn$
DECLARE u uuid:=auth.uid();j jsonb;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 WITH r AS MATERIALIZED(SELECT b.bot_id,b.revision,b.config,b.paused,b.created_at,d.deleted_at, max(b.revision) OVER(PARTITION BY b.bot_id) max_revision,public.betags_v16_rule_valid(b.config) valid FROM public.betags_v16_bot_revisions b LEFT JOIN public.betags_v23_deleted_bots d ON d.user_id=b.user_id AND d.bot_id=b.bot_id WHERE b.user_id=u),
 latest AS MATERIALIZED(SELECT * FROM r WHERE revision=max_revision AND deleted_at IS NULL),
 archived AS MATERIALIZED(SELECT * FROM r WHERE revision<>max_revision OR deleted_at IS NOT NULL ORDER BY created_at DESC,bot_id,revision DESC LIMIT 500)
 SELECT jsonb_build_object('estado','OK_BOT_STUDIO','version','BETAGS_V56','external_calls',0,'bots',coalesce((SELECT jsonb_agg(to_jsonb(b) ORDER BY b.created_at DESC) FROM latest b),'[]'::jsonb),'archive',coalesce((SELECT jsonb_agg(to_jsonb(b) ORDER BY b.created_at DESC) FROM archived b),'[]'::jsonb),'archive_total',(SELECT count(*) FROM r WHERE revision<>max_revision OR deleted_at IS NOT NULL),'revision_total',(SELECT count(*) FROM r)) INTO j;
 RETURN j;
END $fn$;
CREATE OR REPLACE FUNCTION public.betags_v56_read_bot_backtest_revision(p_bot_id uuid,p_revision integer,p_from date,p_to date,p_mode text)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO '' SET statement_timeout TO '30s' AS $fn$
DECLARE u uuid:=auth.uid();b public.betags_v16_bot_revisions%ROWTYPE;result jsonb;deleted timestamptz;
BEGIN
 IF u IS NULL OR NOT EXISTS(SELECT 1 FROM public.betags_v1_readers r WHERE r.user_id=u) OR EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=u AND m.state='SUSPENDED') THEN RAISE EXCEPTION 'Usuario no autorizado' USING ERRCODE='42501';END IF;
 IF p_bot_id IS NULL OR p_revision IS NULL OR p_revision<1 OR p_mode IS NULL OR p_mode NOT IN ('AUTO_ESTRICTO','AMPLIADO_3H','AMPLIADO_PREVIO','GEO_RETROSPECTIVO_RECUPERADAS') OR (p_from IS NOT NULL AND p_to IS NOT NULL AND p_from>p_to) THEN RAISE EXCEPTION 'Filtros inválidos' USING ERRCODE='22023';END IF;
 SELECT * INTO b FROM public.betags_v16_bot_revisions x WHERE x.user_id=u AND x.bot_id=p_bot_id AND x.revision=p_revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'Revisión no disponible' USING ERRCODE='42501';END IF;
 IF NOT coalesce(public.betags_v16_rule_valid(b.config),false) THEN RETURN jsonb_build_object('estado','REGLA_NO_COMPATIBLE','bot_id',b.bot_id,'revision',b.revision,'external_calls',0,'solo_lectura',true,'envios_habilitados',false);END IF;
 SELECT d.deleted_at INTO deleted FROM public.betags_v23_deleted_bots d WHERE d.user_id=u AND d.bot_id=b.bot_id;
 result:=CASE WHEN p_mode='AUTO_ESTRICTO' THEN betags_backtest.evaluate(b.config,p_from,p_to) WHEN p_mode='GEO_RETROSPECTIVO_RECUPERADAS' THEN betags_backtest.evaluate_reconstructed(b.config,p_from,p_to) ELSE betags_backtest.evaluate_v47(b.config,p_from,p_to,p_mode) END;
 RETURN result||jsonb_build_object('bot_id',b.bot_id,'revision',b.revision,'config',b.config,'revision_created_at',b.created_at,'deleted_at',deleted,'revision_archived',deleted IS NOT NULL OR EXISTS(SELECT 1 FROM public.betags_v16_bot_revisions q WHERE q.user_id=u AND q.bot_id=b.bot_id AND q.revision>b.revision),'revision_simulation',true);
END $fn$;
REVOKE ALL ON FUNCTION public.betags_v56_read_bot_revision_catalog() FROM PUBLIC,anon,authenticated;
REVOKE ALL ON FUNCTION public.betags_v56_read_bot_backtest_revision(uuid,integer,date,date,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v56_read_bot_revision_catalog() TO authenticated;
GRANT EXECUTE ON FUNCTION public.betags_v56_read_bot_backtest_revision(uuid,integer,date,date,text) TO authenticated;
DO $test$ DECLARE u uuid; j jsonb; r record; d date:=(statement_timestamp() AT TIME ZONE 'America/Mexico_City')::date; a jsonb;b jsonb; n int;
BEGIN
 SELECT br.user_id INTO u FROM public.betags_v16_bot_revisions br JOIN public.betags_v1_readers rr ON rr.user_id=br.user_id WHERE NOT EXISTS(SELECT 1 FROM public.betags_v25_members m WHERE m.user_id=br.user_id AND m.state='SUSPENDED') LIMIT 1;
 IF u IS NULL THEN RAISE EXCEPTION 'No QA reader with revisions';END IF;
 PERFORM set_config('request.jwt.claim.sub',u::text,true);
 j:=public.betags_v56_read_bot_revision_catalog();
 SELECT count(*) INTO n FROM public.betags_v16_bot_revisions WHERE user_id=u;
 IF j->>'version'<>'BETAGS_V56' OR j->>'external_calls'<>'0' OR (j->>'revision_total')::int<>n OR jsonb_array_length(j->'bots')+(j->>'archive_total')::int<>n THEN RAISE EXCEPTION 'Catalog mismatch';END IF;
 SELECT bot_id,revision,config INTO r FROM public.betags_v16_bot_revisions z WHERE z.user_id=u AND public.betags_v16_rule_valid(z.config) AND EXISTS(SELECT 1 FROM public.betags_v23_deleted_bots q WHERE q.user_id=u AND q.bot_id=z.bot_id) ORDER BY revision DESC LIMIT 1;
 IF FOUND THEN
 a:=public.betags_v56_read_bot_backtest_revision(r.bot_id,r.revision,d,d,'AUTO_ESTRICTO');
 b:=betags_backtest.evaluate(r.config,d,d);
 IF a->>'revision_archived'<>'true' OR a->'config' IS DISTINCT FROM r.config OR a->'metrics' IS DISTINCT FROM b->'metrics' OR a->'rows' IS DISTINCT FROM b->'rows' OR a->>'external_calls'<>'0' THEN RAISE EXCEPTION 'Archived evaluation mismatch';END IF;
 END IF;
 BEGIN PERFORM public.betags_v56_read_bot_backtest_revision('00000000-0000-0000-0000-000000000000',1,d,d,'AUTO_ESTRICTO');RAISE EXCEPTION 'Unauthorized revision accepted'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
 IF has_function_privilege('anon','public.betags_v56_read_bot_revision_catalog()','EXECUTE') OR has_function_privilege('anon','public.betags_v56_read_bot_backtest_revision(uuid,integer,date,date,text)','EXECUTE') THEN RAISE EXCEPTION 'ACL';END IF;
 PERFORM set_config('request.jwt.claim.sub','',true);BEGIN PERFORM public.betags_v56_read_bot_revision_catalog();RAISE EXCEPTION 'Unauthenticated catalog accepted'; EXCEPTION WHEN SQLSTATE '42501' THEN NULL; END;
END $test$;