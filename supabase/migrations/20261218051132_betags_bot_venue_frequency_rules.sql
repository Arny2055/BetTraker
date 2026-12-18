
set local lock_timeout='5s';
select pg_advisory_xact_lock(712092);
alter table public.sc_bots add column freq_over_min numeric,
 add column freq_over_max numeric,
 add column freq_under_min numeric,
 add column freq_under_max numeric,
 add column freq_yes_min numeric,
 add column freq_yes_max numeric,
 add column freq_no_min numeric,
 add column freq_no_max numeric;
alter table public.sc_bots add constraint sc_bots_frequency_bounds check ((freq_over_min is null or freq_over_min between 0 and 100) and
 (freq_over_max is null or freq_over_max between 0 and 100) and
 (freq_under_min is null or freq_under_min between 0 and 100) and
 (freq_under_max is null or freq_under_max between 0 and 100) and
 (freq_yes_min is null or freq_yes_min between 0 and 100) and
 (freq_yes_max is null or freq_yes_max between 0 and 100) and
 (freq_no_min is null or freq_no_min between 0 and 100) and
 (freq_no_max is null or freq_no_max between 0 and 100) and
 (freq_over_min is null or freq_over_max is null or freq_over_min<=freq_over_max) and
 (freq_under_min is null or freq_under_max is null or freq_under_min<=freq_under_max) and
 (freq_yes_min is null or freq_yes_max is null or freq_yes_min<=freq_yes_max) and
 (freq_no_min is null or freq_no_max is null or freq_no_min<=freq_no_max) and
 greatest(coalesce(freq_over_min,0),100-coalesce(freq_under_max,100)) <= least(coalesce(freq_over_max,100),100-coalesce(freq_under_min,0)) and
 greatest(coalesce(freq_yes_min,0),100-coalesce(freq_no_max,100)) <= least(coalesce(freq_yes_max,100),100-coalesce(freq_no_min,0)));
grant select(freq_over_min,freq_over_max,freq_under_min,freq_under_max,freq_yes_min,freq_yes_max,freq_no_min,freq_no_max),insert(freq_over_min,freq_over_max,freq_under_min,freq_under_max,freq_yes_min,freq_yes_max,freq_no_min,freq_no_max),update(freq_over_min,freq_over_max,freq_under_min,freq_under_max,freq_yes_min,freq_yes_max,freq_no_min,freq_no_max) on public.sc_bots to authenticated;
alter table scanner.market_history add column frequency_snapshot jsonb;
create index sc_frequency_home on public.sc_games(lid,season,h,kick) include (hg,ag) where status='FT' and hg is not null and ag is not null;
create index sc_frequency_away on public.sc_games(lid,season,a,kick) include (hg,ag) where status='FT' and hg is not null and ag is not null;

-- Actual 90-minute completed fixtures, same league/season, same venue. Equal weighting, not pooled counts.
create function scanner.fixture_frequencies(target integer, cutoff timestamptz)
returns jsonb language sql stable security invoker set search_path='' as $$
select jsonb_build_object('home_n',hh.n,'away_n',aa.n,
 'home_O',hh.o,'home_Y',hh.y,'away_O',aa.o,'away_Y',aa.y,
 'O',case when hh.n>=4 and aa.n>=4 then (hh.o+aa.o)/2 end,
 'U',case when hh.n>=4 and aa.n>=4 then 100-(hh.o+aa.o)/2 end,
 'Y',case when hh.n>=4 and aa.n>=4 then (hh.y+aa.y)/2 end,
 'N',case when hh.n>=4 and aa.n>=4 then 100-(hh.y+aa.y)/2 end)
from public.sc_games g
cross join lateral (
 select count(*) n,100*avg((p.hg+p.ag>=3)::int) o,100*avg((p.hg>0 and p.ag>0)::int) y
 from public.sc_games p
 where p.lid=g.lid and p.season=g.season and p.h=g.h and p.status='FT' and p.hg is not null and p.ag is not null
 and p.kick<least(g.kick,cutoff) and p.id<>g.id
) hh
cross join lateral (
 select count(*) n,100*avg((p.hg+p.ag>=3)::int) o,100*avg((p.hg>0 and p.ag>0)::int) y
 from public.sc_games p
 where p.lid=g.lid and p.season=g.season and p.a=g.a and p.status='FT' and p.hg is not null and p.ag is not null
 and p.kick<least(g.kick,cutoff) and p.id<>g.id
) aa where g.id=target and cutoff is not null
$$;
create function scanner.frequency_rules_enabled(b public.sc_bots)
returns boolean language sql immutable security invoker set search_path='' as $$ select b.freq_over_min is not null or b.freq_over_max is not null or b.freq_under_min is not null or b.freq_under_max is not null or b.freq_yes_min is not null or b.freq_yes_max is not null or b.freq_no_min is not null or b.freq_no_max is not null $$;
create function scanner.frequency_pass(b public.sc_bots,s jsonb)
returns boolean language sql immutable security invoker set search_path='' as $$
select not scanner.frequency_rules_enabled(b) or
 (coalesce((s->>'home_n')::int,0)>=4 and coalesce((s->>'away_n')::int,0)>=4
 and (b.freq_over_min is null or coalesce((s->>'O')::numeric >= b.freq_over_min,false))
 and (b.freq_over_max is null or coalesce((s->>'O')::numeric <= b.freq_over_max,false))
 and (b.freq_under_min is null or coalesce((s->>'U')::numeric >= b.freq_under_min,false))
 and (b.freq_under_max is null or coalesce((s->>'U')::numeric <= b.freq_under_max,false))
 and (b.freq_yes_min is null or coalesce((s->>'Y')::numeric >= b.freq_yes_min,false))
 and (b.freq_yes_max is null or coalesce((s->>'Y')::numeric <= b.freq_yes_max,false))
 and (b.freq_no_min is null or coalesce((s->>'N')::numeric >= b.freq_no_min,false))
 and (b.freq_no_max is null or coalesce((s->>'N')::numeric <= b.freq_no_max,false)))
$$;
revoke all on function scanner.fixture_frequencies(integer,timestamptz),scanner.frequency_rules_enabled(public.sc_bots),scanner.frequency_pass(public.sc_bots,jsonb) from public,anon,authenticated;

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
select id,lid,kick,probs,force_probs from public.sc_board where kick>now() and kick<=now()+interval '48 hours' and status='NS'
), quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,m.engine,(m.pr->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family
from boards g join public.sc_prices p on p.fid=g.id
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs)) m(engine,pr)
where p.seen>now()-interval '6 hours' and m.pr is not null),
selected_houses as materialized (
select distinct bookmaker from public.sc_bots where active and deleted_at is null and bookmaker is not null
), house_quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,b.bookmaker as book,c.finished as seen,m.engine,(m.pr->>p.market)::numeric prob,
case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end family,b.bookmaker as selected_house
from boards g cross join lateral (
 select s.finished,s.book_prices from scanner.odds_checks s
 where s.fid=g.id and s.kickoff=g.kick and s.error is null and s.finished>now()-interval '6 hours' and s.finished<=now()
 order by s.finished desc,s.minutes_before asc limit 1
) c
cross join selected_houses b
cross join lateral (select key as market,value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
 where key in ('1','X','2','O','U','Y','N') and value::numeric>1) p
cross join lateral (values ('geo_poisson_v1',g.probs),('force_poisson_v1',g.force_probs)) m(engine,pr)
where m.pr is not null
), all_quotes as (
select q.*,null::text as selected_house from quotes q
union all
select * from house_quotes
), ranked as(
select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev
from all_quotes window w as(partition by id,family,engine,selected_house))
,
frequency_by_fixture as materialized (
select x.id,scanner.fixture_frequencies(x.id,now()) as frequency_snapshot
from (select distinct id from ranked) x
), ranked_with_freq as materialized (
select r.*,f.frequency_snapshot from ranked r join frequency_by_fixture f using(id)
), history_write as (
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window,model,frequency_snapshot)
select r.id,r.lid,r.kick,r.market,r.price,r.book,r.seen,r.prob,r.lo,r.hi,r.cnt,now(),c.minutes_before,
r.kick between now()+interval '5 minutes' and now()+interval '24 hours',r.engine,r.frequency_snapshot
from ranked_with_freq r left join fresh_checks c on c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
left join lateral (select h.* from scanner.market_history h where h.fid=r.id and h.kick=r.kick and h.market=r.market and h.model=r.engine order by h.observed desc limit 1) prev on true
where r.selected_house is null and r.seen<=now() and (prev.fid is null or c.fid is not null or
(prev.seen,prev.price,prev.book,prev.prob,prev.lo,prev.hi,prev.cnt,prev.in_window,prev.frequency_snapshot)
is distinct from (r.seen,r.price,r.book,r.prob,r.lo,r.hi,r.cnt,r.kick between now()+interval '5 minutes' and now()+interval '24 hours',r.frequency_snapshot))
on conflict do nothing
), eligible as materialized (
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,(to_jsonb(b)-'owner')||jsonb_build_object('frequency_snapshot',r.frequency_snapshot) as rules,b.owner,b.telegram_muted,r.kick,r.engine from ranked_with_freq r join public.sc_bots b on b.active and b.deleted_at is null and b.bookmaker is not distinct from r.selected_house and b.model=r.engine and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and scanner.frequency_pass(b,r.frequency_snapshot)
and prob*100 between pmin and pmax and price between omin and omax and ev between emin and emax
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
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.market_history h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)
and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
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
), reconstructed as materialized (
select h.fid,h.observed,scanner.fixture_frequencies(h.fid,h.observed-interval '3 hours') frequency_snapshot
from (select distinct fid,observed from candidates where frequency_snapshot is null and scanner.frequency_rules_enabled(b)) h
), evaluated as (
select c.*,coalesce(c.frequency_snapshot,r.frequency_snapshot) evaluated_frequency,
case when c.frequency_snapshot is not null then 'snapshot' when r.frequency_snapshot is not null then 'reconstructed' end frequency_source
from candidates c left join reconstructed r using(fid,observed)
), chosen as (
select distinct on (fid,market) * from evaluated
where scanner.frequency_pass(b,evaluated_frequency)
and prob*100 between b.pmin and b.pmax and price between b.omin and b.omax and ev between b.emin and b.emax
and (b.mode='all' or (b.mode in ('min','both') and price=lo) or (b.mode in ('max','both') and price=hi))
order by fid,market,observed
), results as materialized (
select r.fid,r.kick,r.observed,r.seen,r.slot,r.market,r.price,r.book,r.prob,r.ev,r.evaluated_frequency as frequency_snapshot,r.frequency_source,g.home,g.away,g.hg,g.ag,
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
'rows',coalesce((select jsonb_agg(to_jsonb(p)||jsonb_build_object('movement',(select jsonb_agg(jsonb_build_object('mins',s.minutes_before,'price',v.price,'at',s.finished) order by s.finished)
from scanner.odds_checks s cross join lateral (select scanner.book_price(s.book_prices,s.quotes,p.book,p.market) price) v
where s.fid=p.fid and s.kickoff=p.kick and s.finished<p.kick and s.error is null and v.price>1)) order by p.kick desc,p.fid,p.market)
from (select * from results order by kick desc,fid,market limit 50 offset page_no::bigint*50) p),'[]'::jsonb))
into output from results;
return output;
end$function$
;
notify pgrst,'reload schema';
