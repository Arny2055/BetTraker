set local lock_timeout='3s';
create table scanner.bt_results(
 fid integer primary key, kick timestamptz not null, hg integer, ag integer,
 known_at timestamptz, source text not null
);
alter table scanner.bt_results enable row level security;
revoke all on scanner.bt_results from public,anon,authenticated;
create function scanner.bt_record_result() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.status in ('FT','AET','PEN') and new.hg is not null and new.ag is not null then
  insert into scanner.bt_results values(new.id,new.kick,new.hg,new.ag,clock_timestamp(),'sync')
  on conflict(fid) do update set kick=excluded.kick,hg=excluded.hg,ag=excluded.ag,known_at=excluded.known_at,source='sync';
 elsif tg_op='UPDATE' and old.status in ('FT','AET','PEN') then
  delete from scanner.bt_results where fid=new.id;
 end if;
 return new;
end $$;
revoke all on function scanner.bt_record_result() from public,anon,authenticated;
create trigger bt_result_new after insert on public.sc_games for each row when (new.status in ('FT','AET','PEN')) execute function scanner.bt_record_result();
create trigger bt_result_change after update of status,kick,hg,ag on public.sc_games for each row when ((old.status,old.kick,old.hg,old.ag) is distinct from (new.status,new.kick,new.hg,new.ag)) execute function scanner.bt_record_result();
insert into scanner.bt_results
select g.id,g.kick,g.hg,g.ag,min(a.result_at),'telegram'
from scanner.alerts a join public.sc_bots b on b.id=a.bot
join public.sc_games g on g.id=a.fid and g.kick=a.kick
join public.sc_picks p on p.bot=a.bot and p.fid=a.fid and p.market=a.market
where b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d' and a.result_at>g.kick and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
and p.profit<>0 and (p.profit>0)=(case p.market when '1' then g.hg>g.ag when 'X' then g.hg=g.ag when '2' then g.hg<g.ag when 'O' then g.hg+g.ag>=3 when 'U' then g.hg+g.ag<=2 when 'Y' then least(g.hg,g.ag)>0 when 'N' then least(g.hg,g.ag)=0 end)
group by g.id,g.kick,g.hg,g.ag on conflict do nothing;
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
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
house:=case when house is null then b.bookmaker else nullif(house,'') end;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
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
select o.fid,o.kick,o.observed,o.seen,o.slot,o.market,o.prob,f.lo,f.hi,f.cnt,house,(s.book_prices->house->>o.market)::numeric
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
where prob*100 between b.pmin and b.pmax and price between b.omin and b.omax and ev between b.emin and b.emax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed,seen desc,book,price desc
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
close.price close_price,100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null
left join lateral (select scanner.book_price(c.book_prices,c.quotes,r.book,r.market) price) close on close.price>1
)
select jsonb_build_object(
'model',b.model,'house',house,'archive_start',case when house is null then (select min(observed) from scanner.market_history where model=b.model) else (select min(h.observed) from scanner.market_history h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end,
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
-- Aggregate across all simulated results, before the page limit.
'premium_report',b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d',
'series',coalesce((select jsonb_agg(jsonb_build_array(
 r.fid,g.lid,r.market,r.profit,r.prob,extract(epoch from r.kick),extract(epoch from r.observed),
 case when b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d' then extract(epoch from t.known_at) end,
 case when b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d' then t.source end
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