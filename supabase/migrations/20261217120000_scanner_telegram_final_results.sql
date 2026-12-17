alter table scanner.alerts
 add column original_signal jsonb,
 add column result_at timestamptz,
 add column result_attempts integer not null default 0,
 add column result_due timestamptz not null default now(),
 add column result_failed boolean not null default false;
create index scanner_open_results on scanner.alerts(fid,bot,market) where state='sent' and result_at is null and not result_failed;
-- Existing messages predate per-chat routing only for the original owner.
update scanner.alerts a set original_signal=jsonb_build_object(
 'recipient',s.chat_id::text,'id',a.id,'bot',b.name,'kick',a.kick,
 'league',l.name,'country',l.country,'home',g.home,'away',g.away,
 'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
from public.sc_bots b join scanner.telegram_links s on s.account_id=b.owner,
public.sc_games g join public.sc_leagues l on l.id=g.lid
where a.bot=b.id and g.id=a.fid and a.state='sent' and a.message_id>0
and (a.sent_at>=s.linked_at or exists(select 1 from scanner.owner_recovery r where r.account_id=b.owner and r.chat_id=s.chat_id and r.linked_at=s.linked_at));
create view scanner.pending_results with (security_invoker=true) as
select a.id,a.original_signal||jsonb_build_object('mid',a.message_id,'hg',g.hg,'ag',g.ag,'status',g.status,
'outcome',case when p.profit=0 then 'void' when p.profit>0 then 'won' else 'lost' end) body
from scanner.alerts a join public.sc_picks p using(bot,fid,market)
join public.sc_games g on g.id=a.fid
join public.sc_bots b on b.id=a.bot
join scanner.telegram_links s on s.account_id=b.owner and s.chat_id::text=a.original_signal->>'recipient'
where a.state='sent' and a.message_id>0 and a.result_at is null and not a.result_failed
and a.result_due<=now() and p.profit is not null
and ((g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null)
or (g.status in ('CANC','ABD','AWD','WO') and p.profit=0));
revoke all on scanner.pending_results from public,anon,authenticated;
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
select jsonb_build_object('recipient',s.chat_id::text,'id',a.id,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active
join scanner.telegram_links s on s.account_id=b.owner
join public.sc_games g on g.id=a.fid and g.kick=a.kick and g.status='NS'
join public.sc_leagues l on l.id=g.lid and l.active
where a.state='queued' and a.due<=now() and a.kick>now() and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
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
update scanner.alerts set state='sent',message_id=mid,sent_at=now() where id=item and state='sending';
elsif action in ('unknown','retry','expired','failed') then
update scanner.alerts set state=case when action='retry' and attempts<4 then 'queued' when action='retry' then 'failed' else action end,due=now()+make_interval(secs=>greatest(1,delay)) where id=item and state='sending';
else raise exception 'Bad status';end if;
return null;
end$function$
;
CREATE OR REPLACE FUNCTION scanner.telegram_dispatch()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
update scanner.alerts set state='unknown' where state='sending' and due<now();
update scanner.alerts a set state='expired' where state='queued' and (created<=now()-interval '15 minutes' or kick<=now() or seen<=now()-interval '6 hours' or not exists(select from public.sc_bots b join public.sc_games g on g.id=a.fid where b.id=a.bot and b.active and g.status='NS' and g.kick=a.kick));
if exists(select from scanner.pending_results) or exists(select from scanner.alerts where state='queued' and due<=now()) and not exists(select from scanner.alerts where state='sending') then
perform net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-telegram',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:='{}',timeout_milliseconds:=90000);
end if;
end$function$
;