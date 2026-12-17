create function public.sc_backtest(target uuid,first_day date,last_day date,page_no integer default 0)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare b public.sc_bots%rowtype; output jsonb; start_at timestamptz; end_at timestamptz;
begin
select * into b from public.sc_bots where id=target and deleted_at is null and
((owner is null and browser_id=scanner.browser_id()) or owner=auth.uid());
if not found then raise exception 'Bot no disponible';end if;
if first_day is null or last_day is null or first_day>last_day or page_no is null or page_no<0 then raise exception 'Revisa las fechas';end if;
start_at:=first_day::timestamp at time zone 'America/Mexico_City';
end_at:=(last_day+1)::timestamp at time zone 'America/Mexico_City';
with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), candidates as materialized (
select h.*,100*(h.price*h.prob-1) ev from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
and (b.scan_mode='continuous48' or (b.scan_mode='window24' and h.in_window)
or (b.scan_mode='hours' and h.slot=any(select x*60 from unnest(b.scan_hours) x)))
and (b.mode='all' or h.cnt=case when h.market in ('1','X','2') then 3 else 2 end)
), chosen as (
select distinct on (fid,market) * from candidates
where prob*100 between b.pmin and b.pmax and price between b.omin and b.omax and ev between b.emin and b.emax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,g.home,g.away,g.hg,g.ag,
case when (case r.market when '1' then hg>ag when 'X' then hg=ag when '2' then hg<ag when 'O' then hg+ag>=3 when 'U' then hg+ag<=2 when 'Y' then least(hg,ag)>0 else least(hg,ag)=0 end) then r.price-1 else -1 end as profit,
100*(r.price/nullif(close.price,0)-1) clv
from chosen r join games g on g.id=r.fid
left join scanner.odds_checks c on c.fid=r.fid and c.kickoff=r.kick and c.minutes_before=5 and c.requested>r.observed and c.finished<r.kick and c.error is null
left join lateral (select price from jsonb_to_recordset(c.quotes) j(market text,price numeric) where j.market=r.market and j.price>1 limit 1) close on true
)
select jsonb_build_object(
'archive_start',(select min(observed) from scanner.market_history),
'finished',(select count(*) from games),
'covered',(select count(distinct fid) from candidates),
'total',count(*),'wins',count(*) filter(where profit>0),'net',coalesce(sum(profit),0)*b.stake,
'roi',round(avg(profit)*100,4),'clv',round(avg(clv),4),'clv_n',count(clv),'stake',b.stake,'unit',b.stake_unit,
'rows',coalesce((select jsonb_agg(to_jsonb(p) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
return output;
end$$;
revoke all on function public.sc_backtest from public;
grant execute on function public.sc_backtest to anon,authenticated;
create index first_market_observation on scanner.market_history(observed);
notify pgrst,'reload schema';