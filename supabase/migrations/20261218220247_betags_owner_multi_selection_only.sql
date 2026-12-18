-- Exclusive multi-selection access for the established BETAGS administrator.
CREATE OR REPLACE FUNCTION scanner.enforce_bot_selection_limit()
RETURNS trigger LANGUAGE plpgsql SECURITY INVOKER SET search_path='' AS $fn$
BEGIN
  IF NEW.deleted_at IS NOT NULL OR NEW.owner IS NOT DISTINCT FROM '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid OR cardinality(NEW.markets)=1 THEN
    RETURN NEW;
  END IF;
  IF TG_OP='INSERT' THEN
    RAISE EXCEPTION 'Tu cuenta permite una sola selección por bot.' USING ERRCODE='23514';
  END IF;
  IF NEW.active OR NEW.markets IS DISTINCT FROM OLD.markets OR NEW.owner IS DISTINCT FROM OLD.owner OR OLD.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'Tu cuenta permite una sola selección por bot. Edita las selecciones antes de activar.' USING ERRCODE='23514';
  END IF;
  RETURN NEW;
END
$fn$;
REVOKE ALL ON FUNCTION scanner.enforce_bot_selection_limit() FROM PUBLIC, anon, authenticated;

CREATE TRIGGER sc_selection_limit BEFORE INSERT OR UPDATE OF markets,owner,active,deleted_at ON public.sc_bots
FOR EACH ROW EXECUTE FUNCTION scanner.enforce_bot_selection_limit();

-- Preserve picks, bot identity and settings; only pause noncompliant active bots.
UPDATE public.sc_bots SET active=false
WHERE owner IS DISTINCT FROM '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid
AND deleted_at IS NULL AND active AND cardinality(markets)>1;

-- Keep existing API contract and add a server-derived capability.
CREATE OR REPLACE FUNCTION public.sc_capacity()
RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path='' AS $fn$
SELECT jsonb_build_object('full',scanner.account_full(),'bot_limit',scanner.bot_cap(auth.uid()),
'allow_multi_selection',coalesce(auth.uid()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false))
$fn$;

-- Transactional regression checks against an isolated temporary table.
DO $test$
DECLARE guest uuid:='00000000-0000-0000-0000-000000000001'; admin uuid:='725d430d-b52d-4c53-aa43-6779f411cf3d';
BEGIN
  CREATE TEMP TABLE selection_limit_probe(id integer,owner uuid,markets text[],active boolean,deleted_at timestamptz) ON COMMIT DROP;
  INSERT INTO selection_limit_probe VALUES (1,guest,ARRAY['Y','N'],true,NULL);
  CREATE TRIGGER probe BEFORE INSERT OR UPDATE OF markets,owner,active,deleted_at ON selection_limit_probe FOR EACH ROW EXECUTE FUNCTION scanner.enforce_bot_selection_limit();
  INSERT INTO selection_limit_probe VALUES (2,admin,ARRAY['Y','N','O'],true,NULL),(3,guest,ARRAY['Y'],true,NULL);
  BEGIN INSERT INTO selection_limit_probe VALUES (4,guest,ARRAY['Y','N'],false,NULL); RAISE EXCEPTION 'guest multi insert was allowed'; EXCEPTION WHEN check_violation THEN NULL; END;
  BEGIN UPDATE selection_limit_probe SET markets=ARRAY['O','U'] WHERE id=3; RAISE EXCEPTION 'guest multi update was allowed'; EXCEPTION WHEN check_violation THEN NULL; END;
  UPDATE selection_limit_probe SET active=false WHERE id=1;
  BEGIN UPDATE selection_limit_probe SET active=true WHERE id=1; RAISE EXCEPTION 'invalid bot reactivation was allowed'; EXCEPTION WHEN check_violation THEN NULL; END;
  UPDATE selection_limit_probe SET markets=ARRAY['N'] WHERE id=1;
  UPDATE selection_limit_probe SET active=true WHERE id=1;
  DROP TABLE selection_limit_probe;
END
$test$;
