CREATE OR REPLACE FUNCTION public.sc_telegram_agenda(token text, action text, item bigint DEFAULT 0, mid bigint DEFAULT 0, delay integer DEFAULT 0, error_code integer DEFAULT 0, claim_hash text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare agenda_row scanner.telegram_agendas%rowtype;
begin
 if token is null or token is distinct from (select decrypted_secret from vault.decrypted_secrets where name='scanner_token') then raise exception 'Denied'; end if;
 perform pg_advisory_xact_lock(712094);
 if action='claim' then
  update scanner.telegram_agendas a set state='ready',attempts=0,due=now(),last_error_code=null,last_error_at=null where a.state='failed' and a.last_error_code=403 and not exists(select 1 from scanner.telegram_agenda_blocked b where b.account_id=a.account_id and b.chat_id=a.chat_id);
  update scanner.telegram_agendas set state=case when state='sending' then 'unknown' else 'ready' end,due=now()+interval '1 minute'
  where state in ('sending','editing') and due<=now();
  insert into scanner.telegram_agendas(account_id,chat_id,agenda_day,page,body,desired_hash,thread_id)
  select account_id,chat_id,agenda_day,page,body,desired_hash,thread_id from scanner.telegram_agenda_desired
  on conflict(account_id,chat_id,agenda_day,page,thread_id) do update set body=excluded.body,desired_hash=excluded.desired_hash,updated_at=now()
  where scanner.telegram_agendas.desired_hash is distinct from excluded.desired_hash;
  select ag.* into agenda_row from scanner.telegram_agendas ag
  join scanner.telegram_links s on s.account_id=ag.account_id
  left join scanner.telegram_agenda_channels r on r.account_id=ag.account_id and r.status='verified'
  left join scanner.telegram_agenda_forums f on f.account_id=ag.account_id and f.status='verified'
  where ag.chat_id=coalesce(f.chat_id,r.chat_id,s.chat_id) and ag.state='ready' and ag.due<=now() and not exists(select 1 from scanner.telegram_agenda_blocked b where b.account_id=ag.account_id and b.chat_id=ag.chat_id) and ag.published_hash is distinct from ag.desired_hash
  and ag.agenda_day >= (now() at time zone 'America/Mexico_City')::date-7
  order by ag.agenda_day,ag.page,ag.id limit 1;
  if not found then return null;end if;
  update scanner.telegram_agendas set state=case when message_id is null then 'sending' else 'editing' end,
  claimed_hash=desired_hash,attempts=attempts+1,due=now()+interval '3 minutes' where id=agenda_row.id;
  return jsonb_build_object('id',agenda_row.id,'recipient',agenda_row.chat_id::text,'day',agenda_row.agenda_day,'page',agenda_row.page,'mid',agenda_row.message_id,'hash',agenda_row.desired_hash,'rows',agenda_row.body,'thread',agenda_row.thread_id);
 elsif action='done' and mid>0 then
  update scanner.telegram_agendas set message_id=mid,published_hash=claimed_hash,state='ready',due=now()+interval '15 seconds',attempts=0,last_error_code=null,last_error_at=null
  where id=item and claimed_hash=claim_hash and state in ('sending','editing') and (message_id is null or message_id=mid);
 elsif action='missing_message' and mid>0 and error_code=400 then
  -- The provider explicitly confirmed that the old message no longer exists.
  -- Only reset that exact claimed message; a timeout never leads to a new send.
  update scanner.telegram_agendas set message_id=null,published_hash=null,state='ready',
  due=now(),attempts=0,last_error_code=400,last_error_at=now()
  where id=item and claimed_hash=claim_hash and state='editing' and message_id=mid;
 elsif action in ('retry','unknown','failed') then
  update scanner.telegram_agendas set state=case when action='retry' and attempts<6 then 'ready' when action='retry' then 'failed' else action end,
  due=now()+make_interval(secs=>least(3600,greatest(30,delay))),last_error_code=nullif(error_code,0),last_error_at=now()
  where id=item and claimed_hash=claim_hash and state in ('sending','editing');
 else raise exception 'Bad action';end if;
 return null;
end$function$;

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
select jsonb_build_object('recipient',s.chat_id::text,'id',a.id,'model',a.model,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active and not b.telegram_muted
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
 ((p.rules->>'home_n')::numeric>=4 and (p.rules->>'away_n')::numeric>=4 or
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
end$function$;

CREATE OR REPLACE FUNCTION public.sc_link(action text DEFAULT 'status'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare uid uuid:=scanner.verified_account(); code text; recipient bigint; until_at timestamptz; delivery_blocked boolean:=false;
begin
if uid is null then raise exception 'Confirma tu correo para conectar Telegram';end if;
if action not in ('status','start','unlink','cancel') then raise exception 'Acción no válida';end if;
perform pg_advisory_xact_lock(712093);
select chat_id into recipient from scanner.telegram_links where account_id=uid;
if action in ('unlink','cancel') then
delete from scanner.telegram_requests where account_id=uid;
if action='unlink' then
delete from scanner.telegram_links where account_id=uid;
update scanner.alerts a set state='expired' from public.sc_bots b where a.bot=b.id and b.owner=uid and a.state='queued';
recipient:=null;
end if;
elsif action='start' and recipient is null then
code:=encode(extensions.gen_random_bytes(24),'hex');
until_at:=now()+interval '10 minutes';
insert into scanner.telegram_requests(account_id,digest,expires_at)
values(uid,sha256(convert_to(code,'UTF8')),until_at)
on conflict(account_id) do update set digest=excluded.digest,expires_at=excluded.expires_at;
return jsonb_build_object('linked',false,'code',code,'expires',until_at);
end if;
if recipient is not null then
 select coalesce((select a.state='failed' and a.last_error_code=403 from scanner.alerts a join public.sc_bots b on b.id=a.bot join scanner.telegram_links s on s.account_id=b.owner
 where b.owner=uid and s.chat_id=recipient and a.original_signal->>'recipient'=recipient::text
 and ((a.state='sent' and a.sent_at>=s.linked_at) or (a.state='failed' and a.last_error_code=403 and a.due>=s.linked_at))
 order by case when a.state='sent' then a.sent_at else a.due end desc limit 1),false) into delivery_blocked;
end if;
return jsonb_build_object('linked',recipient is not null,'suffix',right(recipient::text,4),'delivery_blocked',delivery_blocked);
end$function$;
