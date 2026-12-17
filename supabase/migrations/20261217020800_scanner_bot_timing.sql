select pg_advisory_xact_lock(712092);
alter table public.sc_bots
add column scan_mode text not null default 'continuous48' check(scan_mode in ('continuous48','window24','hours')),
add column scan_hours integer[] not null default '{}'::integer[],
add constraint valid_bot_schedule check(
cardinality(scan_hours)<=6 and array_position(scan_hours,null) is null
and scan_hours <@ array[48,24,12,6,3,1]
and (scan_mode='hours')=(cardinality(scan_hours)>0));
alter table public.sc_bots alter column scan_mode set default 'window24';
grant insert(scan_mode,scan_hours),update(scan_mode,scan_hours) on public.sc_bots to anon,authenticated;
alter table scanner.odds_checks add column evaluated_at timestamptz;
create index odds_target_ready on scanner.odds_checks(target) where evaluated_at is null and finished is not null;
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
if not exists(select from public.sc_bots where active) then return;end if;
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
insert into public.sc_picks(bot,fid,market,price,book,prob,ev,seen,rules)
select b.id,r.id,market,price,book,prob,ev,seen,to_jsonb(b)-'owner' from ranked r join public.sc_bots b on b.active and r.lid=any(b.leagues) and market=any(b.markets)
where (b.scan_mode='continuous48'
or (b.scan_mode='window24' and r.kick between now()+interval '5 minutes' and now()+interval '24 hours')
or (b.scan_mode='hours' and exists(
select 1 from fresh_checks c where c.fid=r.id and c.kickoff=r.kick and c.finished=r.seen
and c.minutes_before/60=any(b.scan_hours))))
and prob*100 between pmin and pmax and price between omin and omax and ev between emin and emax
and (mode='all' or (cnt=case when family=1 then 3 else 2 end and ((mode in ('min','both') and price=lo) or (mode in ('max','both') and price=hi))))
on conflict do nothing;
end$function$
;
notify pgrst,'reload schema';