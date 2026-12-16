DO $test$
DECLARE base public.betags_v16_bot_revisions%ROWTYPE; testid uuid:=gen_random_uuid(); cfg jsonb; mode text; j jsonb; r jsonb; rev int:=0;
BEGIN
 SELECT * INTO STRICT base FROM public.betags_v16_bot_revisions b WHERE NOT b.paused AND public.betags_v16_rule_valid(b.config) ORDER BY b.created_at DESC LIMIT 1;
 BEGIN
 FOREACH mode IN ARRAY ARRAY['CONTINUOUS','H1','H3','H6','H12','H24'] LOOP
  rev:=rev+1; cfg:=base.config||jsonb_build_object('window_mode',mode);
  INSERT INTO public.betags_v16_bot_revisions (user_id,bot_id,revision,config,paused) VALUES(base.user_id,testid,rev,cfg,true);
  j:=public.betags_v17d_preview_internal(base.user_id,testid,rev);
  IF j->>'estado' IS DISTINCT FROM 'OK_PREVIEW_INTERNO' OR j->>'external_calls' IS DISTINCT FROM '0' OR EXISTS(SELECT 1 FROM jsonb_array_elements(j->'detalle') x WHERE NOT betags_radar_cache.window_due(cfg,(x->>'kickoff')::timestamptz,(j->>'evaluado_en')::timestamptz)) THEN RAISE EXCEPTION 'Preview integration failed: %',mode; END IF;
  r:=public.betags_v24_bot_radar_internal(base.user_id,testid,rev);
  IF r->>'estado' IS DISTINCT FROM 'OK_RADAR' OR r->>'window_mode' IS DISTINCT FROM mode THEN RAISE EXCEPTION 'Radar integration failed: %',mode; END IF;
  IF mode IN ('CONTINUOUS','H1') THEN
   r:=betags_radar_cache.build_bot_radar(base.user_id,testid,rev);
   IF r->>'estado' IS DISTINCT FROM 'OK_RADAR' OR r->>'window_mode' IS DISTINCT FROM mode THEN RAISE EXCEPTION 'Cache builder integration failed: %',mode; END IF;
  END IF;
 END LOOP;
 RAISE EXCEPTION USING ERRCODE='ZX001', MESSAGE='Rollback temporary paused rules';
 EXCEPTION WHEN SQLSTATE 'ZX001' THEN NULL;
 END;
 IF EXISTS(SELECT 1 FROM public.betags_v16_bot_revisions WHERE bot_id=testid) THEN RAISE EXCEPTION 'Temporary rules survived'; END IF;
END $test$;