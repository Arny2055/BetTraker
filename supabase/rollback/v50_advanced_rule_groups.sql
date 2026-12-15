-- Ejecutar solo tras comprobar que no existen reglas V50 incompatibles.
BEGIN;
CREATE OR REPLACE FUNCTION betags_features.check_filters(c jsonb, p_fixture bigint, p_ko timestamp with time zone, p_cut timestamp with time zone, p_retro boolean DEFAULT false)
 RETURNS text
 LANGUAGE plpgsql
 STABLE
 SET search_path TO ''
AS $function$
declare j jsonb;r jsonb;h numeric;a numeric;v numeric;n numeric;scope text;op text;missing boolean:=false;
begin
 if not (c?'advanced_filters') or c->'advanced_filters'='[]'::jsonb then return 'OK';end if;
 if not betags_features.valid_filters(c->'advanced_filters') then return 'SIN_ESTADISTICA';end if;
 j:=betags_features.fixture_metrics(p_fixture,p_ko,p_cut,p_retro);
 for r in select value from jsonb_array_elements(c->'advanced_filters') loop
 h:=(j->'home'->>(r->>'metric'))::numeric;a:=(j->'away'->>(r->>'metric'))::numeric;n:=(r->>'value')::numeric;scope:=r->>'scope';op:=r->>'op';
 if scope='both' then
 if h is null or a is null then missing:=true;continue;end if;
 if (op='gte' and (h<n or a<n)) or (op='lte' and (h>n or a>n)) then return 'FUERA_ESTADISTICA';end if;
 else
 v:=case scope when 'home' then h when 'away' then a when 'sum' then h+a when 'diff' then h-a end;
 if v is null then missing:=true;continue;end if;
 if (op='gte' and v<n) or (op='lte' and v>n) then return 'FUERA_ESTADISTICA';end if;
 end if;
 end loop;
 return case when missing then 'SIN_ESTADISTICA' else 'OK' end;
end $function$

;
CREATE OR REPLACE FUNCTION betags_features.valid_filters(p jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
declare r jsonb;
begin
 if jsonb_typeof(p) is distinct from 'array' or jsonb_array_length(p)>40 then return false;end if;
 for r in select value from jsonb_array_elements(p) loop
 if jsonb_typeof(r) is distinct from 'object' or not r?&array['metric','scope','op','value'] or (select count(*) from jsonb_object_keys(r))<>4
 or not coalesce(r->>'metric' in ('gf','gc','attack','defense','over25','under25','btts_yes','btts_no','weighted_form','rest_days','elo','shots','sot','shots_conceded','efficiency','corners','corners_against','yellow','red','gf_ht','gc_ht','gf_2h','gc_2h','over05_ht','opponent_adjusted'),false)
 or not coalesce(r->>'scope' in ('home','away','both','sum','diff'),false)
 or not coalesce(r->>'op' in ('gte','lte'),false)
 or jsonb_typeof(r->'value') is distinct from 'number' or not ((r->>'value')::numeric between -100000 and 100000) then return false;end if;
 end loop;
 return true;
exception when others then return false;
end $function$

;
DO $test$ BEGIN IF EXISTS (SELECT 1 FROM public.betags_v16_bot_revisions WHERE NOT public.betags_v16_rule_valid(config)) THEN RAISE EXCEPTION 'Rollback bloqueado: existen revisiones V50, conservar el evaluador'; END IF; END $test$;
DROP FUNCTION betags_features.evaluate_metrics_v50(jsonb,jsonb);
DROP FUNCTION betags_features.compare_v50(numeric,text,numeric,numeric);
COMMIT;
