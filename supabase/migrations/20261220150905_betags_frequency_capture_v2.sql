
alter table scanner.odds_checks add column if not exists frequency_snapshot jsonb;
alter table public.sc_bots add column if not exists frequency_rules jsonb not null default '{}'::jsonb;
create or replace function scanner.frequency_capture_v2(target integer, cutoff timestamptz)
returns jsonb language sql stable set search_path='' as $$
with fixture as (select * from public.sc_games where id=target and status='NS' and kick>cutoff),
past as materialized (
 select p.*,g.h as target_h,g.a as target_a from fixture g join public.sc_games p on p.lid=g.lid and p.season=g.season
 where p.status='FT' and p.hg>=0 and p.ag>=0 and p.kick<cutoff and p.id<>g.id
), expanded as (
 select p.id,p.kick,s.scope,s.flip,p.hg,p.ag,
 row_number() over(partition by s.scope order by p.kick desc,p.id desc) rn
 from past p cross join lateral (values
 ('league',false,true),
 ('home_venue',false,p.h=p.target_h),
 ('away_venue',false,p.a=p.target_a),
 ('home_all',p.a=p.target_h,p.h=p.target_h or p.a=p.target_h),
 ('away_all',p.h=p.target_a,p.h=p.target_a or p.a=p.target_a)
 ) s(scope,flip,eligible) where eligible
), periods as (
 select case when n=0 then scope else scope||'_'||n end scope,
 case when flip then ag else hg end h,case when flip then hg else ag end a
 from expanded cross join (values (0),(5),(10),(15)) t(n)
 where n=0 or (scope<>'league' and rn<=n)
), agg as (
 select scope,count(*) n,count(*) filter(where h>a) w,count(*) filter(where h=a) d,count(*) filter(where h<a) l,
 count(*) filter(where h+a>=3) o,count(*) filter(where h>0 and a>0) y
 from periods group by scope
)
select case when exists(select from fixture) then jsonb_build_object('version',2,'at',cutoff,'scopes',
 coalesce((select jsonb_object_agg(scope,jsonb_build_object('n',n,'counts',jsonb_build_object('1',w,'X',d,'2',l,'O',o,'U',n-o,'Y',y,'N',n-y))) from agg),'{}'::jsonb)) end
$$;
create or replace function scanner.frequency_bayes_v1(s jsonb)
returns jsonb language sql immutable set search_path='' as $$
with a as (select s->'scopes'->'league' l,s->'scopes'->'home_venue' h,s->'scopes'->'away_venue' v),
p as (select m,case when m in ('1','X','2') then 3 else 2 end k,
 (l->>'n')::numeric ln,(h->>'n')::numeric hn,(v->>'n')::numeric vn,
 (l->'counts'->>m)::numeric lc,(h->'counts'->>m)::numeric hc,(v->'counts'->>m)::numeric vc
 from a cross join unnest(array['1','X','2','O','U','Y','N']) m),
r as (select m,((hc+10*(lc+1)/(ln+k))/(hn+10)+(vc+10*(lc+1)/(ln+k))/(vn+10))/2 prob
 from p where ln>=4 and hn>=4 and vn>=4)
select jsonb_object_agg(m,prob) from r
$$;
create or replace function scanner.frequency_config_valid_v2(r jsonb, selections text[], engine text)
returns boolean language plpgsql immutable set search_path='' as $$
declare m text; v jsonb; k text; rule jsonb; mi numeric; ma numeric; n numeric;
begin
 if jsonb_typeof(r) is distinct from 'object' then return false;end if;
 for m,v in select * from jsonb_each(r) loop
  if not (m=any(selections)) or jsonb_typeof(v) is distinct from 'object' or v='{}'::jsonb then return false;end if;
  for k,rule in select * from jsonb_each(v) loop
   if k !~ '^(league|((home|away)_(venue|all))(_(5|10|15))?)$' or jsonb_typeof(rule) is distinct from 'object' or not (rule ?& array['min','max','n']) or jsonb_typeof(rule->'min')<>'number' or jsonb_typeof(rule->'max')<>'number' or jsonb_typeof(rule->'n')<>'number' then return false;end if;
   mi:=(rule->>'min')::numeric;ma:=(rule->>'max')::numeric;n:=(rule->>'n')::numeric;
   if mi<0 or ma>100 or mi>ma or n<4 or n>100000 or n<>trunc(n) or (k ~ '_(5|10|15)$' and n>substring(k from '([0-9]+)$')::integer) then return false;end if;
  end loop;
 end loop;
 if engine='frequency_pure_v1' then
  foreach m in array selections loop if not (r ? m) then return false;end if;end loop;
 end if;
 return true;
end $$;
create or replace function scanner.frequency_pass_v2(r jsonb,m text,s jsonb)
returns boolean language sql immutable set search_path='' as $$
select not (coalesce(r,'{}'::jsonb) ? m) or
 (s->>'version'='2' and not exists(
 select 1 from jsonb_each(r->m) e(k,v)
 where not coalesce((s->'scopes'->k->>'n')::numeric >= (v->>'n')::numeric
 and 100*(s->'scopes'->k->'counts'->>m)::numeric/nullif((s->'scopes'->k->>'n')::numeric,0) between (v->>'min')::numeric and (v->>'max')::numeric,false)
 ))
$$;
create or replace function scanner.freeze_frequency_v2()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.error is null and new.finished=now() and new.finished<new.kickoff and jsonb_typeof(new.quotes)='array' and jsonb_array_length(new.quotes)>0 then
  new.frequency_snapshot:=scanner.frequency_capture_v2(new.fid,new.finished);
 end if;
 return new;
end $$;
revoke all on function scanner.frequency_capture_v2(integer,timestamptz),scanner.frequency_bayes_v1(jsonb),scanner.frequency_pass_v2(jsonb,text,jsonb),scanner.freeze_frequency_v2() from public,anon,authenticated;
-- CHECK invokes this pure validator as the writing role; no table access.
revoke all on function scanner.frequency_config_valid_v2(jsonb,text[],text) from public,anon;
grant execute on function scanner.frequency_config_valid_v2(jsonb,text[],text) to authenticated;
alter table public.sc_bots add constraint sc_bots_frequency_config_v2 check(scanner.frequency_config_valid_v2(frequency_rules,markets,model));
create trigger freeze_frequency_v2 before update of finished on scanner.odds_checks for each row when (old.finished is null and new.finished is not null) execute function scanner.freeze_frequency_v2();
