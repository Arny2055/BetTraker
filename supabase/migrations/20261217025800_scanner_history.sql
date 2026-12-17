select pg_advisory_xact_lock(712091);
select pg_advisory_xact_lock(712092);
alter table scanner.odds_checks add column probabilities jsonb, add column model_snapshot jsonb;
create function scanner.freeze_model() returns trigger language plpgsql security definer set search_path='' as $$
begin
if new.kickoff>now() then
select b.probs,jsonb_build_object('engine','geo_poisson_v1','at',now(),'home_lambda',b.x,'away_lambda',b.y,'home_n',b.hn,'away_n',b.an,'home',b.h,'away',b.a,'lid',b.lid,'season',b.season)
into new.probabilities,new.model_snapshot
from public.sc_board b where b.id=new.fid and b.status='NS' and b.kick=new.kickoff;
end if;
return new;
end$$;
revoke all on function scanner.freeze_model from public,anon,authenticated;
create trigger freeze_model before update of finished on scanner.odds_checks for each row
when(old.finished is null and new.finished is not null) execute function scanner.freeze_model();
create table scanner.market_history(
fid int not null,lid int not null,kick timestamptz not null,market text not null,
price numeric not null,book text,seen timestamptz not null,prob numeric not null,
lo numeric not null,hi numeric not null,cnt int not null,observed timestamptz not null,
slot int,in_window boolean not null,model text not null default 'geo_poisson_v1',
primary key(fid,kick,market,observed),check(seen<=observed and observed<kick));
create index market_history_period on scanner.market_history(kick,lid,market);
revoke all on scanner.market_history from public,anon,authenticated;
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
), quotes as materialized (
select g.id,g.lid,g.kick,p.market,p.price,p.book,p.seen,(g.probs->>p.market)::numeric prob,
case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family
from public.sc_board g join public.sc_prices p on p.fid=g.id
where g.kick>now() and g.kick<=now()+interval '48 hours' and g.status='NS' and p.seen>now()-interval '6 hours' and g.probs is not null),
ranked as(select *,min(price) over w lo,max(price) over w hi,count(*) over w cnt,100*(price*prob-1) ev from quotes window w as(partition by id,family))
, history_write as (
insert into scanner.market_history(fid,lid,kick,market,price,book,seen,prob,lo,hi,cnt,observed,slot,in_window)
select r.id,r.lid,r.kick,r.market,r.price,r.book,r.seen,r.prob,r.lo,r.hi,r.cnt,now(),c.minutes_before,
r.kick between now()+interval '5 minutes' and now()+interval '24 hours'
from ranked r left join fresh_checks c on c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
left join lateral (select h.* from scanner.market_history h where h.fid=r.id and h.kick=r.kick and h.market=r.market order by h.observed desc limit 1) prev on true
where r.seen<=now() and (prev.fid is null or c.fid is not null or
(prev.seen,prev.price,prev.book,prev.prob,prev.lo,prev.hi,prev.cnt,prev.in_window)
is distinct from (r.seen,r.price,r.book,r.prob,r.lo,r.hi,r.cnt,r.kick between now()+interval '5 minutes' and now()+interval '24 hours'))
on conflict do nothing
), eligible as materialized (
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,to_jsonb(b)-'owner' as rules,b.browser_id,r.kick from ranked r join public.sc_bots b on b.active and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and prob*100 between pmin and pmax and price between omin and omax and ev between emin and emax
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode in ('min','both') and price=lo) or (mode in ('max','both') and price=hi))))
), recorded as (
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules)
select bot,fid,market,price,book,prob,ev,seen,rules from eligible on conflict do nothing returning bot
)
insert into scanner.alerts(bot,fid,market,price,book,prob,ev,seen,kick)
select e.bot,e.fid,e.market,e.price,e.book,e.prob,e.ev,e.seen,e.kick from eligible e
join scanner.telegram_source s on s.browser_id=e.browser_id
on conflict do nothing;
end$function$
;
