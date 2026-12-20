CREATE FUNCTION public.sc_compare_six(target uuid, first_day date, last_day date, house text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
owner=scanner.verified_account() and owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid;
if not found then raise exception 'Bot no disponible';end if;
if first_day is null or last_day is null or first_day>last_day then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with models as (select * from unnest(array['geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1']) with ordinality as v(engine,pos)), games as materialized (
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
 select fid,market,observed,seen,price,book from valid group by 1,2,3,4,5,6 having count(distinct model)=6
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
end $function$;
revoke all on function public.sc_compare_six(uuid,date,date,text) from public,anon,authenticated;
grant execute on function public.sc_compare_six(uuid,date,date,text) to authenticated;
notify pgrst,'reload schema';