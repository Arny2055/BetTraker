-- V50: grupos de condiciones estadisticas, conservando el formato V49.
CREATE OR REPLACE FUNCTION betags_features.valid_filters(p jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE r jsonb; op text;
BEGIN
 IF jsonb_typeof(p) IS DISTINCT FROM 'array' OR jsonb_array_length(p)>40 THEN RETURN false; END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(p) LOOP
  IF jsonb_typeof(r) IS DISTINCT FROM 'object' OR NOT r?&ARRAY['metric','scope','op','value'] OR (r - ARRAY['metric','scope','op','value','value_max','group']) <> '{}'::jsonb THEN RETURN false; END IF;
  IF NOT coalesce(r->>'metric' IN ('n','gf','gc','attack','defense','over25','under25','btts_yes','btts_no','weighted_form','rest_days','elo','shots','sot','shots_conceded','efficiency','corners','corners_against','yellow','red','gf_ht','gc_ht','gf_2h','gc_2h','over05_ht','opponent_adjusted'),false)
   OR NOT coalesce(r->>'scope' IN ('home','away','both','sum','diff','avg'),false)
   OR NOT coalesce(r->>'op' IN ('gte','lte','gt','lt','eq','between'),false)
   OR jsonb_typeof(r->'value') IS DISTINCT FROM 'number' OR NOT ((r->>'value')::numeric BETWEEN -100000 AND 100000) THEN RETURN false; END IF;
  op:=r->>'op';
  IF op='between' THEN
   IF jsonb_typeof(r->'value_max') IS DISTINCT FROM 'number' OR NOT ((r->>'value_max')::numeric BETWEEN (r->>'value')::numeric AND 100000) THEN RETURN false; END IF;
  ELSIF r?'value_max' THEN RETURN false; END IF;
  IF r?'group' AND (jsonb_typeof(r->'group') IS DISTINCT FROM 'number' OR NOT coalesce(r->>'group' ~ '^([1-9]|[1-3][0-9]|40)$',false)) THEN RETURN false; END IF;
 END LOOP;
 RETURN true;
EXCEPTION WHEN OTHERS THEN RETURN false;
END $fn$;

CREATE OR REPLACE FUNCTION betags_features.compare_v50(v numeric, op text, lo numeric, hi numeric)
RETURNS boolean LANGUAGE sql IMMUTABLE SET search_path TO '' AS $fn$
 SELECT CASE op WHEN 'gte' THEN v>=lo WHEN 'lte' THEN v<=lo WHEN 'gt' THEN v>lo WHEN 'lt' THEN v<lo WHEN 'eq' THEN v=lo WHEN 'between' THEN v BETWEEN lo AND hi ELSE NULL END
$fn$;
REVOKE ALL ON FUNCTION betags_features.compare_v50(numeric,text,numeric,numeric) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION betags_features.evaluate_metrics_v50(filters jsonb, metrics jsonb)
RETURNS text LANGUAGE plpgsql IMMUTABLE SET search_path TO '' AS $fn$
DECLARE r jsonb; h numeric; a numeric; v numeric; lo numeric; hi numeric; op text; scope text; decision boolean; n integer:=0; k text; state text; groups jsonb:='{}'; missing boolean:=false;
BEGIN
 IF NOT betags_features.valid_filters(filters) THEN RETURN 'SIN_ESTADISTICA'; END IF;
 FOR r IN SELECT value FROM jsonb_array_elements(filters) LOOP
  n:=n+1;
  k:=CASE WHEN r?'group' THEN 'or_'||(r->>'group') ELSE 'and_'||n END;
  h:=(metrics->'home'->>(r->>'metric'))::numeric;
  a:=(metrics->'away'->>(r->>'metric'))::numeric;
  lo:=(r->>'value')::numeric;hi:=(r->>'value_max')::numeric;op:=r->>'op';scope:=r->>'scope';
  IF scope='both' THEN
   -- V49: si falta uno de los equipos, la condicion es desconocida.
   decision:=CASE WHEN h IS NULL OR a IS NULL THEN NULL ELSE betags_features.compare_v50(h,op,lo,hi) AND betags_features.compare_v50(a,op,lo,hi) END;
  ELSE
   v:=CASE scope WHEN 'home' THEN h WHEN 'away' THEN a WHEN 'sum' THEN h+a WHEN 'diff' THEN h-a WHEN 'avg' THEN (h+a)/2 END;
   decision:=betags_features.compare_v50(v,op,lo,hi);
  END IF;
  state:=groups->>k;
  groups:=jsonb_set(groups,ARRAY[k],to_jsonb(CASE WHEN state='OK' OR decision IS TRUE THEN 'OK' WHEN state='SIN_ESTADISTICA' OR decision IS NULL THEN 'SIN_ESTADISTICA' ELSE 'FUERA_ESTADISTICA' END),true);
 END LOOP;
 FOR state IN SELECT value FROM jsonb_each_text(groups) LOOP
  IF state='FUERA_ESTADISTICA' THEN RETURN state; END IF;
  IF state='SIN_ESTADISTICA' THEN missing:=true; END IF;
 END LOOP;
 RETURN CASE WHEN missing THEN 'SIN_ESTADISTICA' ELSE 'OK' END;
EXCEPTION WHEN invalid_text_representation OR numeric_value_out_of_range THEN RETURN 'SIN_ESTADISTICA';
END $fn$;
REVOKE ALL ON FUNCTION betags_features.evaluate_metrics_v50(jsonb,jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION betags_features.check_filters(c jsonb,p_fixture bigint,p_ko timestamptz,p_cut timestamptz,p_retro boolean DEFAULT false)
RETURNS text LANGUAGE plpgsql STABLE SET search_path TO '' AS $fn$
BEGIN
 IF NOT (c?'advanced_filters') OR c->'advanced_filters'='[]'::jsonb THEN RETURN 'OK'; END IF;
 IF NOT betags_features.valid_filters(c->'advanced_filters') THEN RETURN 'SIN_ESTADISTICA'; END IF;
 RETURN betags_features.evaluate_metrics_v50(c->'advanced_filters',betags_features.fixture_metrics(p_fixture,p_ko,p_cut,p_retro));
END $fn$;
-- Assertions: a failed test aborts the migration.
DO $test$
DECLARE m jsonb:='{"home":{"gf":2,"gc":1,"n":8},"away":{"gf":1,"gc":2,"n":6}}'; t record; actual text;
BEGIN
 FOR t IN SELECT * FROM (VALUES
 ('empty','[]','OK'),
 ('legacy_and_true','[{"metric":"gf","scope":"home","op":"gte","value":2},{"metric":"gc","scope":"away","op":"lte","value":2}]','OK'),
 ('legacy_and_false','[{"metric":"gf","scope":"home","op":"gte","value":3},{"metric":"gc","scope":"away","op":"lte","value":9}]','FUERA_ESTADISTICA'),
 ('legacy_missing','[{"metric":"shots","scope":"home","op":"gte","value":0}]','SIN_ESTADISTICA'),
 ('avg_between','[{"metric":"gf","scope":"avg","op":"between","value":1.5,"value_max":1.5}]','OK'),
 ('gt_boundary','[{"metric":"gf","scope":"home","op":"gt","value":2}]','FUERA_ESTADISTICA'),
 ('lt_boundary','[{"metric":"gf","scope":"away","op":"lt","value":1}]','FUERA_ESTADISTICA'),
 ('eq_both','[{"metric":"gf","scope":"both","op":"eq","value":2}]','FUERA_ESTADISTICA'),
 ('or_true_false','[{"metric":"gf","scope":"home","op":"gt","value":5,"group":1},{"metric":"gf","scope":"away","op":"eq","value":1,"group":1}]','OK'),
 ('or_unknown_false','[{"metric":"shots","scope":"home","op":"gte","value":0,"group":1},{"metric":"gf","scope":"away","op":"gt","value":1,"group":1}]','SIN_ESTADISTICA'),
 ('or_unknown_true','[{"metric":"shots","scope":"home","op":"gte","value":0,"group":1},{"metric":"gf","scope":"away","op":"eq","value":1,"group":1}]','OK'),
 ('or_false_false','[{"metric":"gf","scope":"home","op":"gt","value":2,"group":1},{"metric":"gf","scope":"away","op":"gt","value":1,"group":1}]','FUERA_ESTADISTICA'),
 ('and_groups','[{"metric":"gf","scope":"home","op":"gte","value":2,"group":1},{"metric":"gc","scope":"away","op":"gt","value":2,"group":2}]','FUERA_ESTADISTICA'),
 ('group_and_legacy','[{"metric":"gf","scope":"home","op":"gte","value":2,"group":1},{"metric":"gf","scope":"away","op":"gt","value":2}]','FUERA_ESTADISTICA'),
 ('sum','[{"metric":"gf","scope":"sum","op":"eq","value":3}]','OK'),
 ('diff','[{"metric":"gf","scope":"diff","op":"eq","value":1}]','OK'),
 ('sample','[{"metric":"n","scope":"both","op":"gte","value":6}]','OK'),
 ('invalid_range','[{"metric":"gf","scope":"home","op":"between","value":3,"value_max":2}]','SIN_ESTADISTICA'),
 ('invalid_group','[{"metric":"gf","scope":"home","op":"gte","value":1,"group":0}]','SIN_ESTADISTICA'),
 ('invalid_extra','[{"metric":"gf","scope":"home","op":"gte","value":1,"other":1}]','SIN_ESTADISTICA'),
 ('invalid_null','[{"metric":"gf","scope":"home","op":"gte","value":null}]','SIN_ESTADISTICA'),
 ('invalid_max','[{"metric":"gf","scope":"home","op":"gte","value":1,"value_max":2}]','SIN_ESTADISTICA')
 ) AS t(name,filters,expected) LOOP
  actual:=betags_features.evaluate_metrics_v50(t.filters::jsonb,m);
  IF actual IS DISTINCT FROM t.expected THEN RAISE EXCEPTION 'V50 test %: % != %',t.name,actual,t.expected; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM public.betags_v16_bot_revisions WHERE NOT public.betags_v16_rule_valid(config)) THEN RAISE EXCEPTION 'Regression: revision anterior invalida'; END IF;
 IF has_function_privilege('anon','betags_features.evaluate_metrics_v50(jsonb,jsonb)','EXECUTE') OR has_function_privilege('authenticated','betags_features.evaluate_metrics_v50(jsonb,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Regression: permiso de helper'; END IF;
END $test$;
