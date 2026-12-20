
create table scanner.account_access (
 account_id uuid primary key references auth.users(id) on delete cascade,
 vip boolean not null default false,
 consensus boolean not null default false,
 frequency boolean not null default false,
 league_profit boolean not null default false,
 comparisons boolean not null default false,
 yield_filter boolean not null default false,
 league_mutes boolean not null default false,
 revision bigint not null default 1 check(revision>0),
 updated_at timestamptz not null default now(),
 updated_by uuid not null
);
alter table scanner.account_access enable row level security;
revoke all on scanner.account_access from public,anon,authenticated;
create function scanner.has_access(account_id uuid,feature text) returns boolean
language sql stable security definer set search_path='' as $$
select case when feature not in ('vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes') or feature is null then false
 when account_id='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then true
 else coalesce((select (to_jsonb(a)->>feature)::boolean from scanner.account_access a where a.account_id=$1),false) end
$$;
revoke all on function scanner.has_access(uuid,text) from public,anon,authenticated;
create function scanner.account_access_json(account_id uuid) returns jsonb
language sql stable security definer set search_path='' as $$
select jsonb_build_object('vip',scanner.has_access($1,'vip'),'consensus',scanner.has_access($1,'consensus'),
'frequency',scanner.has_access($1,'frequency'),'league_profit',scanner.has_access($1,'league_profit'),
'comparisons',scanner.has_access($1,'comparisons'),'yield_filter',scanner.has_access($1,'yield_filter'),
'league_mutes',scanner.has_access($1,'league_mutes'),'revision',coalesce((select revision from scanner.account_access a where a.account_id=$1),0))
$$;
revoke all on function scanner.account_access_json(uuid) from public,anon,authenticated;
create function public.sc_has_permission(feature text) returns boolean
language sql stable security definer set search_path='' as $$
select scanner.has_access(scanner.verified_account(),feature)
$$;
revoke all on function public.sc_has_permission(text) from public,anon,authenticated;
grant execute on function public.sc_has_permission(text) to authenticated,anon;
create or replace function scanner.bot_cap(account_id uuid) returns integer
language sql stable security definer set search_path='' as $$
select case when account_id='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then 50 when scanner.has_access(account_id,'vip') then 10 else 2 end
$$;
create or replace function public.sc_capacity() returns jsonb
language sql security definer set search_path='' as $$
select jsonb_build_object('manage_accounts',coalesce(scanner.verified_account()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false),
'allow_consensus',scanner.has_access(scanner.verified_account(),'consensus'),'full',scanner.account_full(),
'bot_limit',scanner.bot_cap(scanner.verified_account()),'allow_multi_selection',coalesce(scanner.verified_account()='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,false),
'permissions',scanner.account_access_json(scanner.verified_account()))
$$;
create or replace function scanner.check_guest_limit() returns trigger
language plpgsql security definer set search_path='' as $$
declare cap int;
begin
 if new.deleted_at is not null or new.owner is null then return new;end if;
 if tg_op='UPDATE' and old.owner=new.owner and old.deleted_at is null then return new;end if;
 perform pg_advisory_xact_lock(hashtextextended(new.owner::text,1));
 cap:=scanner.bot_cap(new.owner);
 if (select count(*) from public.sc_bots where owner=new.owner and deleted_at is null)>=cap then raise exception 'Límite de % bots por cuenta. Elimina uno para crear otro.',cap;end if;
 return new;
end $$;
create function scanner.bot_access_ok(b public.sc_bots) returns boolean
language sql stable security definer set search_path='' as $$
select (b.model<>'consensus_v1' or scanner.has_access(b.owner,'consensus'))
 and ((b.model not in ('frequency_pure_v1','frequency_bayes_v1') and b.frequency_rules='{}'::jsonb) or scanner.has_access(b.owner,'frequency'))
 and ((not b.auto_mute and b.mute_sample=50 and b.mute_yield=3 and b.mute_wait) or scanner.has_access(b.owner,'yield_filter'))
 and (cardinality(b.muted_leagues)=0 or scanner.has_access(b.owner,'league_mutes'))
$$;
revoke all on function scanner.bot_access_ok(public.sc_bots) from public,anon,authenticated;
create function scanner.enforce_bot_access_vip() returns trigger
language plpgsql security definer set search_path='' as $$
declare cap int;
begin
 if new.deleted_at is not null then return new;end if;
 -- Revoked bots can be paused/removed without destroying their saved configuration.
 if tg_op='UPDATE' then
  if not new.active and row(new.owner,new.model,new.frequency_rules,new.auto_mute,new.mute_sample,new.mute_yield,new.mute_wait,new.muted_leagues)
    is not distinct from row(old.owner,old.model,old.frequency_rules,old.auto_mute,old.mute_sample,old.mute_yield,old.mute_wait,old.muted_leagues) then return new;end if;
 end if;
 perform pg_advisory_xact_lock(hashtextextended(new.owner::text,1));
 if not scanner.bot_access_ok(new) then raise exception 'Tu cuenta no tiene permiso para una o más funciones del bot. Edita las reglas o solicita acceso al administrador.' using errcode='42501';end if;
 if new.active and (tg_op='INSERT' or (tg_op='UPDATE' and (old.active is not true or old.deleted_at is not null or old.owner is distinct from new.owner))) then
  perform pg_advisory_xact_lock(hashtextextended(new.owner::text,1));
  cap:=scanner.bot_cap(new.owner);
  if (select count(*) from public.sc_bots where owner=new.owner and deleted_at is null and active and id is distinct from new.id)>=cap then
   raise exception 'Límite de % bots activos. Pausa otro bot antes de activarlo.',cap;
  end if;
 end if;
 return new;
end $$;
revoke all on function scanner.enforce_bot_access_vip() from public,anon,authenticated;
alter table public.sc_bots drop constraint sc_bots_consensus_owner;
alter table public.sc_bots drop constraint premium_yield_owner;
create trigger zz_vip_bot_guard before insert or update on public.sc_bots for each row execute function scanner.enforce_bot_access_vip();
create function public.sc_owner_permissions(target uuid,expected_revision bigint,permissions jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare current_revision bigint; paused int:=0; capacity int; paused_ids uuid[]; who uuid:=scanner.verified_account(); k text;
begin
 if who is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege;end if;
 if target is null or target=who or not exists(select from auth.users where id=target and deleted_at is null and not is_anonymous) then raise exception 'No puedes modificar esta cuenta';end if;
 if jsonb_typeof(permissions) is distinct from 'object' or not (permissions ?& array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes']) or (select count(*) from jsonb_object_keys(permissions))<>7 then raise exception 'Permisos inválidos';end if;
 foreach k in array array['vip','consensus','frequency','league_profit','comparisons','yield_filter','league_mutes'] loop
  if jsonb_typeof(permissions->k) is distinct from 'boolean' then raise exception 'Permisos inválidos';end if;
 end loop;
 perform pg_advisory_xact_lock(hashtextextended(target::text,1));
 perform pg_advisory_xact_lock(712092);
 perform pg_advisory_xact_lock(712093);
 select coalesce((select revision from scanner.account_access where account_id=target),0) into current_revision;
 if expected_revision is distinct from current_revision then raise exception 'Los permisos cambiaron. Actualiza antes de guardar.';end if;
 insert into scanner.account_access(account_id,vip,consensus,frequency,league_profit,comparisons,yield_filter,league_mutes,updated_by)
 values(target,(permissions->>'vip')::boolean,(permissions->>'consensus')::boolean,(permissions->>'frequency')::boolean,(permissions->>'league_profit')::boolean,(permissions->>'comparisons')::boolean,(permissions->>'yield_filter')::boolean,(permissions->>'league_mutes')::boolean,who)
 on conflict(account_id) do update set vip=excluded.vip,consensus=excluded.consensus,frequency=excluded.frequency,league_profit=excluded.league_profit,comparisons=excluded.comparisons,yield_filter=excluded.yield_filter,league_mutes=excluded.league_mutes,revision=scanner.account_access.revision+1,updated_at=now(),updated_by=who;
 capacity:=scanner.bot_cap(target);
 -- If too many are active, do not choose arbitrarily which survive; pause and let the user choose.
 with changed as (
 update public.sc_bots b set active=false
 where b.owner=target and b.deleted_at is null and b.active and
 (not scanner.bot_access_ok(b) or (select count(*) from public.sc_bots t where t.owner=target and t.deleted_at is null and t.active)>capacity)
 returning b.id)
 select coalesce(array_agg(id),'{}'::uuid[]) into paused_ids from changed;
 paused:=cardinality(paused_ids);
 update scanner.alerts set state='expired' where bot=any(paused_ids) and state='queued';
 return jsonb_build_object('permissions',scanner.account_access_json(target),'bot_limit',capacity,'paused',paused);
end $$;
revoke all on function public.sc_owner_permissions(uuid,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.sc_owner_permissions(uuid,bigint,jsonb) to authenticated;

CREATE OR REPLACE FUNCTION scanner.validate_league_mutes()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if cardinality(new.muted_leagues)>0 then
  if not scanner.has_access(new.owner,'league_mutes') or scanner.verified_account() is distinct from new.owner then
   raise exception 'Tu cuenta no tiene permiso para silenciar ligas' using errcode='42501';
  end if;
  if cardinality(new.muted_leagues)>100 or array_ndims(new.muted_leagues)<>1 or array_position(new.muted_leagues,null) is not null then raise exception 'Lista de ligas inválida'; end if;
  new.muted_leagues:=array(select distinct x from unnest(new.muted_leagues) x where x=any(new.leagues) order by x);
 end if;
 if tg_op='UPDATE' and new.muted_leagues is distinct from old.muted_leagues then
  perform pg_advisory_xact_lock(712092);
  perform pg_advisory_xact_lock(712093);
  update scanner.alerts a set state='expired' from public.sc_games g where a.bot=new.id and a.state='queued' and g.id=a.fid and g.lid=any(new.muted_leagues);
 end if;
 return new;
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_owner_accounts()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if scanner.verified_account() is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege; end if;
 return (select coalesce(jsonb_agg(jsonb_build_object(
 'id',u.id,'email',u.email,'created', (u.created_at at time zone 'America/Mexico_City')::date,
 'is_owner',u.id='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,'bot_limit',scanner.bot_cap(u.id),'permissions',scanner.account_access_json(u.id),
 'active_bots',(select count(*) from public.sc_bots b where b.owner=u.id and b.deleted_at is null and b.active),
 'bots',(select count(*) from public.sc_bots b where b.owner=u.id and b.deleted_at is null),
 'payments',coalesce((select jsonb_agg(to_jsonb(p)-'account_id' order by p.paid_on desc,p.recorded_at desc) from scanner.account_payments p where p.account_id=u.id),'[]'::jsonb)
 ) order by u.created_at desc),'[]'::jsonb) from auth.users u where u.deleted_at is null and not u.is_anonymous);
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_consensus_probs(geo jsonb, force_p jsonb, maher jsonb, dixon jsonb, cmp jsonb, weights jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE STRICT
 SET search_path TO ''
AS $function$
declare ps jsonb[]:=array[geo,force_p,maher,dixon,cmp]; a float8:=0;d float8:=0;o float8:=0;y float8:=0;w float8;p jsonb;
begin
 if current_user not in ('postgres','service_role','supabase_admin') and not public.sc_has_permission('consensus') then return null;end if;
 for i in 1..5 loop
  p:=ps[i]; if not(p ?& array['1','X','2','O','U','Y','N']) then return null;end if;
  w:=(weights->'1X2'->'w'->>(i-1))::float8;
  a:=a+w*(p->>'1')::float8;d:=d+w*(p->>'X')::float8;
  o:=o+(weights->'OU'->'w'->>(i-1))::float8*(p->>'O')::float8;
  y:=y+(weights->'BTTS'->'w'->>(i-1))::float8*(p->>'Y')::float8;
 end loop;
 if a is null or d is null or o is null or y is null or least(a,d,o,y)<0 or greatest(a+d,o,y)>1.0000001 then return null;end if;
 a:=least(a,1);d:=least(d,1-a);o:=least(o,1);y:=least(y,1);
 return jsonb_build_object('1',a,'X',d,'2',1-a-d,'O',o,'U',1-o,'Y',y,'N',1-y);
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_compare_six(target uuid, first_day date, last_day date, house text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account() and scanner.has_access(owner,'comparisons');
if not found then raise exception 'Bot no disponible';end if;
if first_day is null or last_day is null or first_day>last_day then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with models as (select * from unnest(array['geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1']) with ordinality as v(engine,pos) where engine<>'consensus_v1' or scanner.has_access(b.owner,'consensus')), games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.model,h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model in(select engine from models) and h.prob between 0 and 1 and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
)))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.model,o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), valid as materialized (
select c.*,case c.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end as win
from candidates c join games g on g.id=c.fid
where price between b.omin and b.omax and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
), shared as materialized (
 select v.* from valid v join (
 select fid,market,observed,seen,price,book from valid group by 1,2,3,4,5,6 having count(distinct model)=(select count(*) from models)
 ) s using(fid,market,observed,seen,price,book)
), base as materialized (
 select distinct on (model,fid,market) * from shared order by model,fid,market,observed,seen desc,book,price desc
), signals as (
 select distinct on (model,fid,market) *,case when win then price-1 else -1 end net from shared
 where prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax
 order by model,fid,market,observed,seen desc,book,price desc
), scores as (
 select model,count(*) samples,avg(power(prob-win::int,2)) brier,
 avg(-ln(greatest(1e-15,case when win then prob else 1-prob end))) logloss
 from base group by model
), perf as (
 select model,count(*) picks,count(*) filter(where win) wins,sum(net)*b.stake profit,100*avg(net) yield_pct from signals group by model
)
select jsonb_build_object('matches',(select count(distinct fid) from base),'available',(select count(distinct fid) from valid),
 'stake',b.stake,'unit',b.stake_unit,'rows',jsonb_agg(jsonb_build_object('model',engine,'samples',coalesce(samples,0),'brier',brier,'logloss',logloss,'picks',coalesce(picks,0),'wins',coalesce(wins,0),'profit',profit,'yield_pct',yield_pct) order by pos)) into output
from models m left join scores s on s.model=m.engine left join perf p on p.model=m.engine;
return output;
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_compare_frequency(target uuid, first_day date, last_day date, house text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz; base_model text;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account() and scanner.has_access(owner,'comparisons') and scanner.has_access(owner,'frequency');
if not found then raise exception 'Bot no disponible o sin permiso para comparar frecuencias';end if;
if b.model='consensus_v1' and not scanner.has_access(b.owner,'consensus') then raise insufficient_privilege;end if;
if first_day is null or last_day is null or first_day>last_day then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
base_model:=case when b.model in ('frequency_pure_v1','frequency_bayes_v1') then 'geo_poisson_v1' else b.model end;
with models as (select * from unnest(array[base_model,'frequency_pure_v1','frequency_bayes_v1','hybrid_frequency_v1']) with ordinality as v(engine,pos)), games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.model,h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model in(base_model,'frequency_pure_v1','frequency_bayes_v1') and (h.model='frequency_pure_v1' or h.prob between 0 and 1) and h.frequency_snapshot->>'version'='2' and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and (h.model='frequency_pure_v1' or ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.model,o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric,o.frequency_snapshot
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), valid as materialized (
select c.*,case c.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end as win
from candidates c join games g on g.id=c.fid
where price between b.omin and b.omax and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
), shared as materialized (
 select v.* from valid v join (
 select fid,market,observed,seen,price,book from valid group by 1,2,3,4,5,6 having count(distinct model)=3
 ) s using(fid,market,observed,seen,price,book)
), variants as materialized (
 select v.*,v.model as strategy from shared v union all select v.*,'hybrid_frequency_v1' as strategy from shared v where v.model=base_model
), base as materialized (
 select distinct on (strategy,fid,market) * from variants order by strategy,fid,market,observed,seen desc,book,price desc
), signals as (
 select distinct on (strategy,fid,market) *,case when win then price-1 else -1 end net from variants
 where (strategy='frequency_pure_v1' or (prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax))
 and (strategy not in ('frequency_pure_v1','hybrid_frequency_v1') or (b.frequency_rules ? market and scanner.frequency_pass_v2(b.frequency_rules,market,frequency_snapshot)))
 order by strategy,fid,market,observed,seen desc,book,price desc
), scores as (
 select strategy as model,count(*) samples,avg(power(prob-win::int,2)) brier,
 avg(case when prob is not null then -ln(greatest(1e-15,case when win then prob else 1-prob end)) end) logloss
 from base group by strategy
), perf as (
 select strategy as model,count(*) picks,count(*) filter(where win) wins,sum(net)*b.stake profit,100*avg(net) yield_pct from signals group by strategy
)
select jsonb_build_object('matches',(select count(distinct fid) from base),'available',(select count(distinct fid) from valid),
 'base_model',base_model,'has_rules',b.frequency_rules<>'{}'::jsonb,'stake',b.stake,'unit',b.stake_unit,'rows',jsonb_agg(jsonb_build_object('model',engine,'samples',coalesce(samples,0),'brier',brier,'logloss',logloss,'picks',coalesce(picks,0),'wins',coalesce(wins,0),'profit',profit,'yield_pct',yield_pct) order by pos)) into output
from models m left join scores s on s.model=m.engine left join perf p on p.model=m.engine;
return output;
end $function$
;
CREATE OR REPLACE FUNCTION public.sc_backtest_prices(target uuid, first_day date, last_day date, house text, page_no integer DEFAULT 0)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then raise exception 'Bot no disponible';end if;
if (b.model='consensus_v1' and not scanner.has_access(b.owner,'consensus')) or ((b.model in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules<>'{}'::jsonb) and not scanner.has_access(b.owner,'frequency')) then raise exception 'Esta estrategia requiere un permiso activo. Edita el bot o solicita acceso.' using errcode='42501';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and scanner.frequency_pass_v2(b.frequency_rules,h.market,h.frequency_snapshot)
and (h.model='frequency_pure_v1' and h.frequency_snapshot->>'version'='2' or ((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null and exists (
 select 1 from scanner.odds_checks s where s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen
 and s.finished<=h.observed and s.error is null 
 and (s.model_snapshot->>'home_n')::numeric>=4 and (s.model_snapshot->>'away_n')::numeric>=4
))))
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
), priced as (
select * from observations where house is null
union all
select o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric,o.frequency_snapshot
from observations o join scanner.odds_checks s on s.fid=o.fid and s.kickoff=o.kick and s.finished=o.seen
cross join lateral (
 select min(value::numeric) lo,max(value::numeric) hi,count(*) cnt
 from jsonb_each_text(s.book_prices->house)
 where value::numeric>1 and key=any(case when o.market in ('1','X','2') then array['1','X','2'] when o.market in ('O','U') then array['O','U'] else array['Y','N'] end)
) f
where house is not null and s.book_prices is not null and s.error is null and (s.book_prices->house->>o.market)::numeric>1
and not exists(select from scanner.odds_checks newer where newer.fid=s.fid and newer.kickoff=s.kickoff and newer.error is null and newer.finished>s.finished and newer.finished<=o.observed)
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from priced h
where b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end
), chosen as (
select distinct on (fid,market) * from candidates
where (b.model='frequency_pure_v1' or (prob*100 between b.pmin and b.pmax and ev between b.emin and b.emax)) and price between b.omin and b.omax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed,seen desc,book,price desc
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,case when scanner.has_access(b.owner,'frequency') then r.frequency_snapshot end as frequency_snapshot,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
close.price close_price,100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null
left join lateral (select scanner.book_price(c.book_prices,c.quotes,r.book,r.market) price) close on close.price>1
)
select jsonb_build_object(
'model',b.model,'frequency_rules',b.frequency_rules,'house',house,'archive_start',case when house is null then (select min(observed) from scanner.market_history where model=b.model) else (select min(h.observed) from scanner.market_history h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end,
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
-- Aggregate across all simulated results, before the page limit.
'premium_report',scanner.has_access(b.owner,'comparisons'), 'allow_yield',scanner.has_access(b.owner,'yield_filter'), 'allow_league_profit',scanner.has_access(b.owner,'league_profit'), 'allow_frequency',scanner.has_access(b.owner,'frequency'), 'allow_consensus',scanner.has_access(b.owner,'consensus'),
'series',coalesce((select jsonb_agg(jsonb_build_array(
 r.fid,g.lid,r.market,r.profit,r.prob,extract(epoch from r.kick),extract(epoch from r.observed),
 case when scanner.has_access(b.owner,'yield_filter') then extract(epoch from t.known_at) end,
 case when scanner.has_access(b.owner,'yield_filter') then t.source end,
 case when scanner.has_access(b.owner,'comparisons') then jsonb_build_array(r.price,r.ev,r.book) end
 ) order by r.kick,r.fid,r.market)
 from results r join games g on r.fid=g.id left join scanner.bt_results t on t.fid=g.id and t.kick=r.kick and t.hg=g.hg and t.ag=g.ag and t.known_at>r.kick),'[]'::jsonb),
'selection_stats',coalesce((
 select jsonb_agg(jsonb_build_object(
 'market',s.market,'total',s.total,'wins',s.wins,'losses',s.total-s.wins,
 'net',s.net,'roi',s.roi,'clv',s.clv,'clv_n',s.clv_n,
 'covered',(select count(distinct cand.fid) from candidates cand where cand.market=s.market)
 ) order by s.position)
 from (
 select m.market,m.position,count(r.fid) total,count(r.fid) filter(where r.profit>0) wins,
 coalesce(sum(r.profit),0)*b.stake net,round(avg(r.profit)*100,4) roi,
 round(avg(r.clv),4) clv,count(r.clv) clv_n
 from (select u.market,min(u.position) position from unnest(b.markets) with ordinality u(market,position) group by u.market) m
 left join results r on r.market=m.market
 group by m.market,m.position
 ) s
),'[]'::jsonb),
'rows',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object('movement',(select jsonb_agg(jsonb_build_object('mins',s.minutes_before,'price',v.price,'at',s.finished) order by s.finished)
from scanner.odds_checks s cross join lateral (select scanner.book_price(s.book_prices,s.quotes,p.book,p.market) price) v
where s.fid=p.fid and s.kickoff=p.kick and s.finished<p.kick and s.error is null and v.price>1)) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
return output;
end$function$
;
CREATE OR REPLACE FUNCTION scanner.scan()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
perform pg_advisory_xact_lock(712092);
update public.sc_picks p set profit=case when g.status in ('CANC','ABD','AWD','WO') then 0 when (case p.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then price-1 else -1 end
from public.sc_games g where g.id=p.fid and p.profit is null and ((g.status in ('FT','PEN','AET') and hg is not null and ag is not null) or g.status in ('CANC','ABD','AWD','WO'));

with fresh_checks as (
update scanner.odds_checks c set evaluated_at=now()
where c.evaluated_at is null and c.finished<=now() and c.error is null
and c.minutes_before in (2880,1440,720,360,180,60)
and c.target<=now() and c.target>=now()-interval '10 minutes'
and c.requested>=c.target and c.finished>=c.requested
returning c.fid,c.kickoff,c.minutes_before,c.finished
), boards as materialized (
select id,lid,kick,probs,force_probs,maher_probs,maher_home_n,maher_away_n,dixon_probs,dixon_home_n,dixon_away_n,dixon_rho,dixon_trained_at,cmp_probs,cmp_home_n,cmp_away_n,cmp_nu,cmp_trained_at,cmp_source_maher_at,consensus_probs,consensus_weights,consensus_trained_at,hn,an from public.sc_board where kick>now() and kick<=now()+interval '48 hours' and status='NS'
), quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,m.engine,(m.pr->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family,c.frequency_snapshot
from boards g join public.sc_prices p on p.fid=g.id
left join lateral (select s.frequency_snapshot from scanner.odds_checks s where s.fid=g.id and s.kickoff=g.kick and s.finished=p.seen and s.error is null and s.frequency_snapshot is not null limit 1) c on true
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs),('consensus_v1',g.consensus_probs),('frequency_pure_v1',case when c.frequency_snapshot is not null then '{}'::jsonb end),('frequency_bayes_v1',scanner.frequency_bayes_v1(c.frequency_snapshot))) m(engine,pr)
where p.seen>now()-interval '6 hours' and m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))),
authorized_bots as materialized (
select * from public.sc_bots b where active and deleted_at is null and scanner.bot_access_ok(b)
), selected_houses as materialized (
select distinct bookmaker from authorized_bots where bookmaker is not null
), house_quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,b.bookmaker as book,c.finished as seen,m.engine,(m.pr->>p.market)::numeric prob,
case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end family,c.frequency_snapshot,b.bookmaker as selected_house
from boards g cross join lateral (
 select s.finished,s.book_prices,s.frequency_snapshot from scanner.odds_checks s
 where s.fid=g.id and s.kickoff=g.kick and s.error is null and s.finished>now()-interval '6 hours' and s.finished<=now()
 order by s.finished desc,s.minutes_before asc limit 1
) c
cross join selected_houses b
cross join lateral (select key as market,value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
 where key in ('1','X','2','O','U','Y','N') and value::numeric>1) p
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs),('maher_poisson_v1',g.maher_probs),('dixon_coles_poisson_v1',g.dixon_probs),('cmp_poisson_v1',g.cmp_probs),('consensus_v1',g.consensus_probs),('frequency_pure_v1',case when c.frequency_snapshot is not null then '{}'::jsonb end),('frequency_bayes_v1',scanner.frequency_bayes_v1(c.frequency_snapshot))) m(engine,pr)
where m.pr is not null and (m.engine in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
), all_quotes as (
select q.*,null::text as selected_house from quotes q
union all
select * from house_quotes
), ranked as(
select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev
from all_quotes window w as(partition by id,family,engine,selected_house))
, history_write as (
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,home_n,away_n,frequency_snapshot)
select r.id,r.lid,r.kick,r.market,r.price,r.book,r.seen,r.prob,r.lo,r.hi,r.cnt,now(),c.minutes_before,
r.kick between now()+interval '5 minutes' and now()+interval '24 hours',r.engine,case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'home_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'away_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end,r.frequency_snapshot
from ranked r join boards src on src.id=r.id left join fresh_checks c on c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
left join lateral (select h.* from scanner.market_history h where h.fid=r.id and h.kick=r.kick and h.market=r.market and h.model=r.engine order by h.observed desc limit 1) prev on true
where r.selected_house is null and r.seen<=now() and (prev.fid is null or c.fid is not null or
(prev.seen,prev.price,prev.book,prev.prob,prev.lo,prev.hi,prev.cnt,prev.frequency_snapshot,prev.in_window)
is distinct from (r.seen,r.price,r.book,r.prob,r.lo,r.hi,r.cnt,r.frequency_snapshot,r.kick between now()+interval '5 minutes' and now()+interval '24 hours'))
on conflict do nothing
), eligible as materialized (
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,to_jsonb(b)-'owner'-array['freq_over_min','freq_over_max','freq_under_min','freq_under_max','freq_yes_min','freq_yes_max','freq_no_min','freq_no_max']::text[] ||jsonb_build_object('home_n',case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'home_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_home_n when r.engine='dixon_coles_poisson_v1' then src.dixon_home_n when r.engine='maher_poisson_v1' then src.maher_home_n else src.hn end,'away_n',case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') then (r.frequency_snapshot->'scopes'->'away_venue'->>'n')::bigint when r.engine='cmp_poisson_v1' then src.cmp_away_n when r.engine='dixon_coles_poisson_v1' then src.dixon_away_n when r.engine='maher_poisson_v1' then src.maher_away_n else src.an end) || case when r.engine='consensus_v1' then jsonb_build_object('weights',src.consensus_weights,'trained_at',src.consensus_trained_at) when r.engine='cmp_poisson_v1' then jsonb_build_object('nu',src.cmp_nu,'trained_at',src.cmp_trained_at,'source_maher_at',src.cmp_source_maher_at) when r.engine='dixon_coles_poisson_v1' then jsonb_build_object('rho',src.dixon_rho,'trained_at',src.dixon_trained_at) else '{}'::jsonb end || case when r.engine in ('frequency_pure_v1','frequency_bayes_v1') or b.frequency_rules ? r.market then jsonb_build_object('frequency_snapshot',r.frequency_snapshot) else '{}'::jsonb end as rules,b.owner,b.telegram_muted,r.kick,r.engine from ranked r join boards src on src.id=r.id join authorized_bots b on b.bookmaker is not distinct from r.selected_house and b.model=r.engine and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and (r.engine='frequency_pure_v1' or (prob*100 between pmin and pmax and ev between emin and emax)) and price between omin and omax
and scanner.frequency_pass_v2(b.frequency_rules,r.market,r.frequency_snapshot)
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode in ('min','both') and price=lo) or (mode in ('max','both') and price=hi))))
), recorded as (
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules)
select bot,fid,market,price,book,prob,ev,seen,rules from eligible on conflict do nothing returning bot,fid,market
)
insert into scanner.alerts(bot,fid,market,price,book,prob,ev,seen,kick,model)
select e.bot,e.fid,e.market,e.price,e.book,e.prob,e.ev,e.seen,e.kick,e.engine from eligible e
join recorded new_pick using(bot,fid,market)
join scanner.telegram_links s on s.account_id=e.owner
where not e.telegram_muted and not exists (
 select from public.sc_picks p where p.bot=e.bot and p.fid=e.fid and p.market=e.market
 and p.rules->>'telegram_muted'='true'
)
on conflict do nothing;
end$function$
;
CREATE OR REPLACE FUNCTION public.sc_telegram(token text, action text, item bigint, mid bigint, delay integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare payload jsonb;
begin
if token is null or token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
if action='auth' then return 'true'::jsonb;end if;
perform pg_advisory_xact_lock(712093);
if action='claim' then
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and b.auto_mute and scanner.yield_silent(b,g.lid,a.model);

if exists(select from scanner.alerts where state='sending') then return null;end if;
select jsonb_build_object('recipient',s.chat_id::text,'id',a.id,'model',a.model,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active and not b.telegram_muted and scanner.bot_access_ok(b)
join scanner.telegram_links s on s.account_id=b.owner
join public.sc_games g on g.id=a.fid and g.kick=a.kick and g.status='NS'
join public.sc_leagues l on l.id=g.lid and l.active
where a.state='queued' and a.due<=now()
-- Keep recording every pick, but avoid hammering a recipient who has returned 403.
and not exists (
 select 1 from scanner.alerts f join public.sc_bots fb on fb.id=f.bot
 where fb.owner=b.owner and f.state='failed' and f.last_error_code=403
 and f.original_signal->>'recipient'=s.chat_id::text
 and f.due>now()-interval '10 minutes' and f.due>=s.linked_at
 and not exists(select 1 from scanner.alerts ok join public.sc_bots ob on ob.id=ok.bot
 where ob.owner=b.owner and ok.state='sent' and ok.sent_at>f.due and ok.original_signal->>'recipient'=s.chat_id::text)
)
and exists(select 1 from public.sc_picks p where p.bot=a.bot and p.fid=a.fid and p.market=a.market and
 (a.model='frequency_pure_v1' and p.rules->'frequency_rules' ? a.market and scanner.frequency_pass_v2(p.rules->'frequency_rules',a.market,p.rules->'frequency_snapshot') or (p.rules->>'home_n')::numeric>=4 and (p.rules->>'away_n')::numeric>=4 or
  (p.rules->>'home_n' is null and p.rules->>'away_n' is null and exists(
    select 1 from scanner.odds_checks c where c.fid=a.fid and c.kickoff=a.kick and c.finished=a.seen
    and c.error is null and (c.model_snapshot->>'home_n')::numeric>=4 and (c.model_snapshot->>'away_n')::numeric>=4)))) and a.kick>now() and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
order by a.kick,a.id limit 1;
if payload is not null then
update scanner.alerts set original_signal=payload,state='sending',attempts=attempts+1,due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
end if;
return payload;
elsif action='claim_result' then
 select v.body into payload from scanner.pending_results v order by v.id limit 1;
 if payload is not null then
 update scanner.alerts set result_attempts=result_attempts+1,result_due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
 end if;
 return payload;
elsif action in ('edited','edit_retry','edit_failed') then
 update scanner.alerts set
 result_at=case when action='edited' then now() end,
 result_failed=action='edit_failed' or (action='edit_retry' and result_attempts>=10),
 result_due=now()+make_interval(secs=>greatest(30,delay))
 where id=item and message_id=mid and state='sent' and result_at is null;
elsif action='sent' and mid>0 then
update scanner.alerts set state='sent',message_id=mid,sent_at=now(),last_error_code=null where id=item and state='sending';
elsif action in ('unknown','retry','expired','failed') then
update scanner.alerts set state=case when action='retry' and exists(select from public.sc_bots b where b.id=bot and b.telegram_muted) then 'expired' when action='retry' and attempts<4 then 'queued' when action='retry' then 'failed' else action end,last_error_code=case when action in ('retry','failed') and mid between 100 and 599 then mid::integer else last_error_code end,due=now()+make_interval(secs=>greatest(1,delay)) where id=item and state='sending';
else raise exception 'Bad status';end if;
return null;
end$function$
;

drop policy if exists consensus_read on public.sc_consensus_weights;
drop policy if exists consensus_owner_only on public.sc_consensus_weights;
create policy consensus_authorized on public.sc_consensus_weights for select to authenticated using ((select public.sc_has_permission('consensus')));
