-- Definir betags.account_email en la transacción privada con el correo del titular verificado para la migración. No incluir el correo en Git.
select pg_advisory_xact_lock(712092);
select pg_advisory_xact_lock(712093);
alter table scanner.telegram_source add column account_id uuid unique references auth.users(id);
do $migration$
declare account uuid;
begin
select id into strict account from auth.users where lower(email)=lower(current_setting('betags.account_email')) and deleted_at is null;
if (select count(*) from scanner.telegram_source)<>1 or exists(select from public.sc_bots b where b.owner is null and not exists(select from scanner.telegram_source s where s.browser_id=b.browser_id)) then raise exception 'Check previous ownership';end if;
update scanner.telegram_source set account_id=account where account_id is null;
update public.sc_bots b set owner=s.account_id,browser_id=null from scanner.telegram_source s where b.owner is null and b.browser_id=s.browser_id;
end$migration$;
alter table scanner.telegram_source alter column account_id set not null;
alter table public.sc_bots alter column owner set not null,alter column browser_id drop default;
drop policy guest_bots on public.sc_bots;
drop policy guest_picks on public.sc_picks;
revoke all on public.sc_bots,public.sc_picks from anon,authenticated;
revoke insert(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,active,scan_mode,scan_hours),update(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,active,scan_mode,scan_hours,stake,stake_unit) on public.sc_bots from anon,authenticated;
grant select on public.sc_bots,public.sc_picks to authenticated;
grant insert(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,active,scan_mode,scan_hours),update(name,leagues,markets,pmin,pmax,omin,omax,emin,emax,mode,active,scan_mode,scan_hours,stake,stake_unit) on public.sc_bots to authenticated;
create function scanner.verified_account() returns uuid stable language sql security definer set search_path='' as $$
select id from auth.users where id=(select auth.uid()) and email_confirmed_at is not null and deleted_at is null and not is_anonymous
$$;
revoke all on function scanner.verified_account() from public,anon;
grant execute on function scanner.verified_account() to authenticated;
alter policy own on public.sc_bots using(owner=(select scanner.verified_account())) with check(owner=(select scanner.verified_account()) and cardinality(leagues)<=100 and cardinality(markets)<=7 and abs(emin)<=1000000 and abs(emax)<=1000000 and omax<=100000);
create or replace function scanner.check_guest_limit() returns trigger language plpgsql security definer set search_path='' as $$
begin
if new.owner is not null then
perform pg_advisory_xact_lock(hashtextextended(new.owner::text,1));
if (select count(*) from public.sc_bots where owner=new.owner and deleted_at is null)>=50 then raise exception 'Límite de 50 bots por cuenta';end if;
end if;return new;
end$$;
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
select b.id as bot,r.id as fid,market,price,book,prob,ev,seen,to_jsonb(b)-'owner' as rules,b.owner,r.kick from ranked r join public.sc_bots b on b.active and r.lid=any(b.leagues) and market=any(b.markets)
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
join scanner.telegram_source s on s.account_id=e.owner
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
if exists(select from scanner.alerts where state='sending') then return null;end if;
select jsonb_build_object('id',a.id,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active
join scanner.telegram_source s on s.account_id=b.owner
join public.sc_games g on g.id=a.fid and g.kick=a.kick and g.status='NS'
join public.sc_leagues l on l.id=g.lid and l.active
where a.state='queued' and a.due<=now() and a.kick>now() and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
order by a.kick,a.id limit 1;
if payload is not null then
update scanner.alerts set state='sending',attempts=attempts+1,due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
end if;
return payload;
elsif action='sent' and mid>0 then
update scanner.alerts set state='sent',message_id=mid,sent_at=now() where id=item and state='sending';
elsif action in ('unknown','retry','expired','failed') then
update scanner.alerts set state=case when action='retry' and attempts<4 then 'queued' when action='retry' then 'failed' else action end,due=now()+make_interval(secs=>greatest(1,delay)) where id=item and state='sending';
else raise exception 'Bad status';end if;
return null;
end$function$
;
CREATE OR REPLACE FUNCTION public.sc_remove_bot(target uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$

begin
perform pg_advisory_xact_lock(712092);
perform pg_advisory_xact_lock(712093);
update public.sc_bots set deleted_at=now(),active=false
where id=target and deleted_at is null and
owner=scanner.verified_account();
if not found then return false;end if;
update scanner.alerts set state='expired' where bot=target and state='queued';
return true;
end$function$
;
CREATE OR REPLACE FUNCTION public.sc_backtest(target uuid, first_day date, last_day date, page_no integer DEFAULT 0)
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
end$function$
;
revoke all on function public.sc_remove_bot(uuid),public.sc_backtest(uuid,date,date,integer) from public,anon;
grant execute on function public.sc_remove_bot(uuid),public.sc_backtest(uuid,date,date,integer) to authenticated;
notify pgrst,'reload schema';