-- Optional 50/50 team frequency filters. Use immutable v2 captures; no data writes or new API calls.
CREATE OR REPLACE FUNCTION scanner.frequency_config_valid_v2(r jsonb, selections text[], engine text)
 RETURNS boolean
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
declare m text; v jsonb; k text; rule jsonb; mi numeric; ma numeric; n numeric;
begin
 if jsonb_typeof(r) is distinct from 'object' then return false;end if;
 for m,v in select * from jsonb_each(r) loop
  if not (m=any(selections)) or jsonb_typeof(v) is distinct from 'object' or v='{}'::jsonb then return false;end if;
  for k,rule in select * from jsonb_each(v) loop
   if k !~ '^(league|((home|away|both)_(venue|all))(_(5|10|15))?)$' or jsonb_typeof(rule) is distinct from 'object' or not (rule ?& array['min','max','n']) or jsonb_typeof(rule->'min')<>'number' or jsonb_typeof(rule->'max')<>'number' or jsonb_typeof(rule->'n')<>'number' then return false;end if;
   mi:=(rule->>'min')::numeric;ma:=(rule->>'max')::numeric;n:=(rule->>'n')::numeric;
   if mi<0 or ma>100 or mi>ma or n<4 or n>100000 or n<>trunc(n) or (k ~ '_(5|10|15)$' and n>substring(k from '([0-9]+)$')::integer) then return false;end if;
  end loop;
 end loop;
 if engine='frequency_pure_v1' then
  foreach m in array selections loop if not (r ? m) then return false;end if;end loop;
 end if;
 return true;
end $function$
;
CREATE OR REPLACE FUNCTION scanner.frequency_pass_v2(r jsonb, m text, s jsonb)
 RETURNS boolean
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
select not (coalesce(r,'{}'::jsonb) ? m) or
 (s->>'version'='2' and not exists(
 select 1 from jsonb_each(r->m) e(k,v)
 cross join lateral (select
 (s->'scopes'->replace(k,'both_','home_')->>'n')::numeric hn,
 (s->'scopes'->replace(k,'both_','away_')->>'n')::numeric an,
 (s->'scopes'->replace(k,'both_','home_')->'counts'->>m)::numeric hc,
 (s->'scopes'->replace(k,'both_','away_')->'counts'->>m)::numeric ac
 ) pair
 where not coalesce(case when k ~ '^both_(venue|all)(_(5|10|15))?$' then
 hn >= (v->>'n')::numeric and an >= (v->>'n')::numeric
 and hc between 0 and hn and ac between 0 and an
 -- Equal weights for the two percentages; cross-multiply to avoid rounding at the boundary.
 and 100*(hc*an+ac*hn) between (v->>'min')::numeric*2*hn*an and (v->>'max')::numeric*2*hn*an
 else (s->'scopes'->k->>'n')::numeric >= (v->>'n')::numeric
 and 100*(s->'scopes'->k->'counts'->>m)::numeric/nullif((s->'scopes'->k->>'n')::numeric,0) between (v->>'min')::numeric and (v->>'max')::numeric
 end,false)
 ))
$function$
;
DO $tests$
declare
 s jsonb := '{"version":2,"scopes":{"home_venue":{"n":10,"counts":{"O":7,"Y":4,"1":6,"2":2,"X":2}},"away_venue":{"n":20,"counts":{"O":10,"Y":12,"1":12,"2":4,"X":4}},"home_all_5":{"n":5,"counts":{"O":3}},"away_all_5":{"n":4,"counts":{"O":2}}}}';
 r jsonb := '{"O":{"both_venue":{"min":60,"max":60,"n":4}}}';
begin
 if scanner.frequency_config_valid_v2(r,array['O'],'frequency_pure_v1') is not true
 or scanner.frequency_config_valid_v2('{"O":{"both_all_5":{"min":55,"max":55,"n":4}}}',array['O'],'geo_poisson_v1') is not true
 or scanner.frequency_config_valid_v2('{"O":{"both_all_10":{"min":0,"max":100,"n":10},"both_venue_15":{"min":0,"max":100,"n":15}}}',array['O'],'frequency_bayes_v1') is not true
 or scanner.frequency_config_valid_v2('{"O":{"both_venue_7":{"min":0,"max":100,"n":4}}}',array['O'],'geo_poisson_v1') is not false
 or scanner.frequency_config_valid_v2('{"O":{"both_all_5":{"min":0,"max":100,"n":6}}}',array['O'],'geo_poisson_v1') is not false
 or scanner.frequency_config_valid_v2(r,array['Y'],'frequency_pure_v1') is not false
 or scanner.frequency_config_valid_v2(r,array['O','Y'],'frequency_pure_v1') is not false then
 raise exception 'team average: config validation failed'; end if;
 if scanner.frequency_pass_v2(r,'O',s) is not true
 or scanner.frequency_pass_v2('{"O":{"both_venue":{"min":61,"max":100,"n":4}}}','O',s) is not false
 or scanner.frequency_pass_v2('{"O":{"both_venue":{"min":0,"max":59,"n":4}}}','O',s) is not false
 or scanner.frequency_pass_v2('{"O":{"both_venue":{"min":0,"max":100,"n":11}}}','O',s) is not false
 or scanner.frequency_pass_v2(r,'O',s #- '{scopes,away_venue}') is not false
 or scanner.frequency_pass_v2(r,'O',s #- '{scopes,away_venue,counts,O}') is not false
 or scanner.frequency_pass_v2(r,'O',null) is true
 or scanner.frequency_pass_v2(r,'Y',null) is not true
 or scanner.frequency_pass_v2('{"Y":{"both_venue":{"min":50,"max":50,"n":4}}}','Y',s) is not true
 or scanner.frequency_pass_v2('{"1":{"both_venue":{"min":60,"max":60,"n":4}}}','1',s) is not true
 or scanner.frequency_pass_v2('{"O":{"both_all_5":{"min":55,"max":55,"n":4}}}','O',s) is not true
 or scanner.frequency_pass_v2('{"O":{"both_all_5":{"min":0,"max":100,"n":5}}}','O',s) is not false
 or scanner.frequency_pass_v2('{"O":{"home_venue":{"min":70,"max":70,"n":4}}}','O',s) is not true
 or scanner.frequency_pass_v2('{"O":{"home_venue":{"min":71,"max":100,"n":4}}}','O',s) is not false
 or scanner.frequency_pass_v2('{"O":{"both_venue":{"min":60,"max":60,"n":4},"home_venue":{"min":71,"max":100,"n":4}}}','O',s) is not false then
 raise exception 'team average: filter regression failed'; end if;
end $tests$;
