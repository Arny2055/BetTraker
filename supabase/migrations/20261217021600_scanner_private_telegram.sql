select pg_advisory_xact_lock(712092);
create table scanner.telegram_source(browser_id text primary key);
insert into scanner.telegram_source select distinct browser_id from public.sc_bots where browser_id is not null;
do $$begin if (select count(*) from scanner.telegram_source)<>1 then raise exception 'Ambiguous source';end if;end$$;
create table scanner.alerts(
id bigint generated always as identity primary key,bot uuid not null,fid int not null,market text not null,price numeric,book text,prob numeric,ev numeric,seen timestamptz,kick timestamptz,
created timestamptz default now(),state text default 'queued',due timestamptz default now(),attempts int default 0,sent_at timestamptz,message_id bigint,unique(bot,fid,market));
create index alert_due on scanner.alerts(due) where state='queued';
revoke all on scanner.alerts,scanner.telegram_source from public,anon,authenticated;
create function public.sc_telegram(token text,action text,item bigint,mid bigint,delay int) returns jsonb
language plpgsql security definer set search_path='' as $$
declare payload jsonb;
begin
if token is null or token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied';end if;
if action='auth' then return 'true'::jsonb;end if;
perform pg_advisory_xact_lock(712093);
if action='claim' then
if exists(select from scanner.alerts where state='sending') then return null;end if;
select jsonb_build_object('id',a.id,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active
join scanner.telegram_source s on s.browser_id=b.browser_id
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
end$$;
revoke all on function public.sc_telegram from public,anon,authenticated;
grant execute on function public.sc_telegram to service_role;
create function scanner.telegram_dispatch() returns void language plpgsql security definer set search_path='' as $$
begin
update scanner.alerts set state='unknown' where state='sending' and due<now();
update scanner.alerts a set state='expired' where state='queued' and (created<=now()-interval '15 minutes' or kick<=now() or seen<=now()-interval '6 hours' or not exists(select from public.sc_bots b join public.sc_games g on g.id=a.fid where b.id=a.bot and b.active and g.status='NS' and g.kick=a.kick));
if exists(select from scanner.alerts where state='queued' and due<=now()) and not exists(select from scanner.alerts where state='sending') then
perform net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-telegram',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:='{}',timeout_milliseconds:=90000);
end if;
end$$;
revoke all on function scanner.telegram_dispatch from public,anon,authenticated;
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
, eligible as materialized (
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
create function scanner.scan_and_notify() returns void language plpgsql security definer set search_path='' as $wrapper$
begin
perform scanner.scan();
begin
perform scanner.telegram_dispatch();
exception when others then raise warning 'Telegram queue pending %',sqlstate;
end;
end$wrapper$;
revoke all on function scanner.scan_and_notify from public,anon,authenticated;
select cron.schedule('scanner-bots','* * * * *','select scanner.scan_and_notify()');
notify pgrst,'reload schema';