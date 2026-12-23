
-- BETAGS Copilot v2: opt-in manual Telegram gate, never filters sc_picks or live_paper_picks.
-- No settings are seeded: every bot remains in shadow until the verified owner opts in.
create table scanner.copilot_controls (
 owner uuid not null,
 modality text not null check(modality in ('prematch','live')),
 bot_key text not null,
 mode text not null check(mode in ('shadow','filter')),
 updated_at timestamptz not null default clock_timestamp(),
 primary key(owner,modality,bot_key)
);
alter table scanner.copilot_controls enable row level security;
revoke all on scanner.copilot_controls from public,anon,authenticated;
create table scanner.copilot_dispatch_audit (
 owner uuid not null,
 modality text not null check(modality in ('prematch','live')),
 queue_ref text not null,
 bot_key text not null,
 fid integer not null,
 kick timestamptz not null,
 selection text not null,
 model text not null,
 mode text not null check(mode in ('shadow','filter')),
 action text not null check(action in ('shadow','authorized','blocked')),
 reason text not null,
 checked_at timestamptz not null default clock_timestamp(),
 primary key(modality,queue_ref)
);
alter table scanner.copilot_dispatch_audit enable row level security;
revoke all on scanner.copilot_dispatch_audit from public,anon,authenticated;
create index copilot_audit_owner_recent on scanner.copilot_dispatch_audit(owner,checked_at desc);
-- Actual filter is a claim-time operation, after the underlying pick is committed.
create function scanner.copilot_block_prematch()
returns void language sql set search_path='' as $$
 with blocked as (
  update scanner.alerts a set state='expired'
  from public.sc_bots b,scanner.copilot_controls c,public.sc_games g
  where a.bot=b.id and g.id=a.fid and g.kick=a.kick and g.status='NS'
  and b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid
  and c.owner=b.owner and c.modality='prematch' and c.bot_key=b.id::text and c.mode='filter'
  and b.active and not b.telegram_muted and b.deleted_at is null and scanner.bot_access_ok(b)
  and a.state='queued' and a.due<=now() and a.kick>now()
  and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
  and not exists(select 1 from public.sc_copilot_decisions d
   where d.owner=b.owner and d.modality='prematch' and d.bot_key=b.id::text
   and (d.fid,d.selection,d.model,d.kick)=(a.fid,a.market,a.model,a.kick)
   and d.decision='candidate')
  returning a.id,a.bot,a.fid,a.market,a.model,a.kick
 )
 insert into scanner.copilot_dispatch_audit(owner,modality,queue_ref,bot_key,fid,kick,selection,model,mode,action,reason)
 select b.owner,'prematch',a.id::text,a.bot::text,a.fid,a.kick,a.market,a.model,'filter','blocked',coalesce(d.reason,'snapshot_missing')
 from blocked a join public.sc_bots b on b.id=a.bot
 left join public.sc_copilot_decisions d on d.owner=b.owner and d.modality='prematch' and d.bot_key=a.bot::text
 and (d.fid,d.selection,d.model,d.kick)=(a.fid,a.market,a.model,a.kick)
 on conflict(modality,queue_ref) do update set mode=excluded.mode,action=excluded.action,reason=excluded.reason,checked_at=clock_timestamp()
$$;
create function scanner.copilot_log_prematch(p_id bigint)
returns void language sql set search_path='' as $$
 insert into scanner.copilot_dispatch_audit(owner,modality,queue_ref,bot_key,fid,kick,selection,model,mode,action,reason)
 select b.owner,'prematch',a.id::text,a.bot::text,a.fid,a.kick,a.market,a.model,coalesce(c.mode,'shadow'),
 case when c.mode='filter' then 'authorized' else 'shadow' end,coalesce(d.reason,'snapshot_missing')
 from scanner.alerts a join public.sc_bots b on b.id=a.bot
 left join scanner.copilot_controls c on c.owner=b.owner and c.modality='prematch' and c.bot_key=a.bot::text
 left join public.sc_copilot_decisions d on d.owner=b.owner and d.modality='prematch' and d.bot_key=a.bot::text
 and (d.fid,d.selection,d.model,d.kick)=(a.fid,a.market,a.model,a.kick)
 where a.id=p_id and b.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid
 on conflict(modality,queue_ref) do update set mode=excluded.mode,action=excluded.action,reason=excluded.reason,checked_at=clock_timestamp()
$$;
create function scanner.copilot_block_live()
returns void language sql set search_path='' as $$
 with blocked as (
  update scanner.live_telegram_outbox q set state='expired',completed_at=clock_timestamp()
  from scanner.live_paper_picks p,scanner.copilot_controls c
  where (q.period,q.fid,q.model)=(p.period,p.fid,p.model)
  and c.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and c.modality='live'
  and c.bot_key='omg:'||p.period||':'||p.model and c.mode='filter'
  and q.kind='entry' and q.recipient=scanner.live_telegram_recipient() and q.state='queued' and q.due<=now() and q.expires_at>now()+interval '3 seconds'
  and not exists(select 1 from public.sc_copilot_decisions d
   where d.owner=c.owner and d.modality='live' and d.bot_key=c.bot_key
   and (d.fid,d.selection,d.model,d.kick)=(p.fid,'OMG '||p.period||' '||p.selection,p.model,p.kick)
   and d.decision='candidate')
  returning q.event_key,q.period,q.fid,q.model
 )
 insert into scanner.copilot_dispatch_audit(owner,modality,queue_ref,bot_key,fid,kick,selection,model,mode,action,reason)
 select '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,'live',q.event_key,'omg:'||p.period||':'||p.model,p.fid,p.kick,
 'OMG '||p.period||' '||p.selection,p.model,'filter','blocked',coalesce(d.reason,'snapshot_missing')
 from blocked q join scanner.live_paper_picks p on (q.period,q.fid,q.model)=(p.period,p.fid,p.model)
 left join public.sc_copilot_decisions d on d.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and d.modality='live'
 and d.bot_key='omg:'||p.period||':'||p.model and (d.fid,d.selection,d.model,d.kick)=(p.fid,'OMG '||p.period||' '||p.selection,p.model,p.kick)
 on conflict(modality,queue_ref) do update set mode=excluded.mode,action=excluded.action,reason=excluded.reason,checked_at=clock_timestamp()
$$;
create function scanner.copilot_log_live(p_event text)
returns void language sql set search_path='' as $$
 insert into scanner.copilot_dispatch_audit(owner,modality,queue_ref,bot_key,fid,kick,selection,model,mode,action,reason)
 select '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid,'live',q.event_key,'omg:'||p.period||':'||p.model,p.fid,p.kick,
 'OMG '||p.period||' '||p.selection,p.model,coalesce(c.mode,'shadow'),
 case when c.mode='filter' then 'authorized' else 'shadow' end,coalesce(d.reason,'snapshot_missing')
 from scanner.live_telegram_outbox q join scanner.live_paper_picks p on (q.period,q.fid,q.model)=(p.period,p.fid,p.model)
 left join scanner.copilot_controls c on c.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and c.modality='live' and c.bot_key='omg:'||p.period||':'||p.model
 left join public.sc_copilot_decisions d on d.owner='725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid and d.modality='live'
 and d.bot_key='omg:'||p.period||':'||p.model and (d.fid,d.selection,d.model,d.kick)=(p.fid,'OMG '||p.period||' '||p.selection,p.model,p.kick)
 where q.event_key=p_event and q.kind='entry'
 on conflict(modality,queue_ref) do update set mode=excluded.mode,action=excluded.action,reason=excluded.reason,checked_at=clock_timestamp()
$$;
revoke all on function scanner.copilot_block_prematch(),scanner.copilot_log_prematch(bigint),scanner.copilot_block_live(),scanner.copilot_log_live(text) from public,anon,authenticated;
-- Verified owner only; only one configuration change per call, synchronized with the corresponding claim lock.
create function public.sc_copilot_control(p_modality text default null,p_bot_key text default null,p_mode text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare uid uuid:=scanner.verified_account(); out jsonb;
begin
 if uid is distinct from '725d430d-b52d-4c53-aa43-6779f411cf3d'::uuid then raise insufficient_privilege; end if;
 if p_mode is not null then
  if p_mode not in ('shadow','filter') or p_modality not in ('prematch','live') or p_modality is null or p_bot_key is null then raise exception 'Configuración no válida';end if;
  if p_modality='prematch' then
   perform pg_advisory_xact_lock(712093);
   if not exists(select 1 from public.sc_bots b where b.owner=uid and b.id::text=p_bot_key and b.deleted_at is null) then raise insufficient_privilege;end if;
  else
   perform pg_advisory_xact_lock(61372845);
   if not exists(select 1 from scanner.live_paper_bots b where 'omg:'||b.period||':'||b.model=p_bot_key) then raise insufficient_privilege;end if;
  end if;
  insert into scanner.copilot_controls(owner,modality,bot_key,mode) values(uid,p_modality,p_bot_key,p_mode)
  on conflict(owner,modality,bot_key) do update set mode=excluded.mode,updated_at=clock_timestamp();
 end if;
 with bots as (
  select 'prematch' modality,b.id::text bot_key,b.name label,b.model,b.active,b.telegram_muted muted
  from public.sc_bots b where b.owner=uid and b.deleted_at is null
  union all
  select 'live','omg:'||p.period||':'||p.model,'One More Goal '||p.period,p.model,p.active,false
  from scanner.live_paper_bots p
 ), config as (
  select b.*,coalesce(c.mode,'shadow') mode from bots b left join scanner.copilot_controls c on c.owner=uid and c.modality=b.modality and c.bot_key=b.bot_key
 ), outcomes as (
  select d.modality,d.decision,p.profit profit
  from public.sc_copilot_decisions d join public.sc_picks p on p.bot::text=d.bot_key and p.fid=d.fid and p.market=d.selection and p.entry_kick=d.kick and p.rules->>'model'=d.model
  where d.owner=uid and d.modality='prematch' and p.eval_state='eligible' and p.profit<>0
  union all
  select d.modality,d.decision,p.profit/nullif(p.stake,0)
  from public.sc_copilot_decisions d join scanner.live_paper_picks p on d.bot_key='omg:'||p.period||':'||p.model
  and d.fid=p.fid and d.kick=p.kick and d.selection='OMG '||p.period||' '||p.selection and d.model=p.model
  where d.owner=uid and d.modality='live' and p.result_state in ('won','lost') and p.profit<>0 and p.stake>0
 ), impact as (
  select modality,count(*) settled,count(*) filter(where decision='candidate') candidate_settled,
  coalesce(sum(profit),0) original_profit,coalesce(sum(profit) filter(where decision='candidate'),0) candidate_profit,
  coalesce(-sum(profit) filter(where decision<>'candidate' and profit<0),0) losses_avoided,
  coalesce(sum(profit) filter(where decision<>'candidate' and profit>0),0) wins_foregone
  from outcomes group by modality
 ), dispatch as (
  select modality,count(*) filter(where action='blocked') blocked,count(*) filter(where action='authorized') authorized,count(*) filter(where action='shadow') shadow
  from scanner.copilot_dispatch_audit where owner=uid group by modality
 )
 select jsonb_build_object('bots',(select coalesce(jsonb_agg(to_jsonb(c) order by c.modality,c.active desc,c.label,c.model),'[]'::jsonb) from config c),
 'impact',(select coalesce(jsonb_object_agg(i.modality,to_jsonb(i)-'modality'),'{}'::jsonb) from impact i),
 'dispatch',(select coalesce(jsonb_object_agg(a.modality,to_jsonb(a)-'modality'),'{}'::jsonb) from dispatch a),
 'recent_gate',(select coalesce(jsonb_agg(to_jsonb(a) order by a.checked_at desc),'[]'::jsonb) from (
 select modality,bot_key,fid,selection,model,mode,action,reason,checked_at from scanner.copilot_dispatch_audit where owner=uid order by checked_at desc limit 50) a)
 ) into out;
 return out;
end $$;
revoke all on function public.sc_copilot_control(text,text,text) from public,anon,authenticated;
grant execute on function public.sc_copilot_control(text,text,text) to authenticated;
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
 update scanner.alerts a set state='expired' from public.sc_bots b, public.sc_games g
 where a.state='queued' and b.id=a.bot and g.id=a.fid and b.auto_mute and scanner.yield_silent(b,g.lid,a.model);
 perform scanner.copilot_block_prematch();

if exists(select from scanner.alerts where state='sending') then return null;end if;
select jsonb_build_object('recipient',s.chat_id::text,'id',a.id,'model',a.model,'bot',b.name,'kick',g.kick,'league',l.name,'country',l.country,'home',g.home,'away',g.away,'market',a.market,'prob',a.prob,'ev',a.ev,'price',a.price,'book',a.book)
into payload from scanner.alerts a join public.sc_bots b on b.id=a.bot and b.active and not b.telegram_muted and scanner.bot_access_ok(b)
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
and exists(select 1 from public.sc_picks p where p.bot=a.bot and p.fid=a.fid and p.market=a.market and p.entry_kick=a.kick and p.eval_state='eligible' and
 (a.model='frequency_pure_v1' and p.rules->'frequency_rules' ? a.market and scanner.frequency_pass_v2(p.rules->'frequency_rules',a.market,p.rules->'frequency_snapshot') or (p.rules->>'home_n')::numeric>=4 and (p.rules->>'away_n')::numeric>=4 or
  (p.rules->>'home_n' is null and p.rules->>'away_n' is null and exists(
    select 1 from scanner.odds_checks c where c.fid=a.fid and c.kickoff=a.kick and c.finished=a.seen
    and c.error is null and (c.model_snapshot->>'home_n')::numeric>=4 and (c.model_snapshot->>'away_n')::numeric>=4)))) and a.kick>now() and a.created>now()-interval '15 minutes' and a.seen>now()-interval '6 hours'
order by a.kick,a.id limit 1;
if payload is not null then
 payload:=payload||coalesce((select jsonb_build_object('league_profit',scanner.alert_league_profit(a.bot,a.model,g.lid,a.market,a.fid))
  from scanner.alerts a join public.sc_bots b on b.id=a.bot
  join public.sc_games g on g.id=a.fid and g.kick=a.kick
  where a.id=(payload->>'id')::bigint and scanner.has_access(b.owner,'league_profit')),'{}'::jsonb);
update scanner.alerts set original_signal=payload,state='sending',attempts=attempts+1,due=now()+interval '2 minutes' where id=(payload->>'id')::bigint;
 perform scanner.copilot_log_prematch((payload->>'id')::bigint);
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
CREATE OR REPLACE FUNCTION public.sc_live_telegram_worker(passcode text, report jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare chat bigint; started timestamptz; batch jsonb; code integer; mid bigint; st text; retry_seconds int;
begin
 if passcode is null or not exists(select 1 from vault.decrypted_secrets where name='betags_push_worker' and decrypted_secret=passcode) then raise insufficient_privilege; end if;
 chat:=scanner.live_telegram_recipient();
 if chat is null then return '[]'::jsonb; end if;
 select enabled_at into started from scanner.live_telegram_config where singleton;
 if report is not null then
  code:=coalesce((report->>'code')::int,0);
  mid:=nullif((report->>'mid')::bigint,0);
  st:=case when code=200 and mid>0 then 'sent' when code=429 then 'queued' when code=499 then 'expired' when code=0 or code>=500 then 'unknown' else 'failed' end;
  retry_seconds:=least(300,greatest(1,coalesce((report->>'retry')::int,10)));
  update scanner.live_telegram_outbox q set state=case when st='queued' and (q.attempts>=2 or q.expires_at<=now()+make_interval(secs=>retry_seconds+3)) then 'failed' else st end,
   due=now()+make_interval(secs=>retry_seconds),last_code=code,message_id=case when st='sent' then mid else q.message_id end,completed_at=clock_timestamp()
   where q.event_key=report->>'key' and q.recipient=chat and q.state='sending' and q.attempts=(report->>'attempt')::int;
  return '[]'::jsonb;
 end if;
 perform pg_advisory_xact_lock(61372845);
 -- Do not dispatch obsolete live opportunities even if a queued message exists.
 update scanner.live_telegram_outbox q set state='expired',completed_at=clock_timestamp()
 where q.state='queued' and (q.expires_at<=now()+interval '3 seconds' or (q.kind='entry' and not exists(
  select 1 from scanner.live_paper_picks p join scanner.live_paper_bots b on b.period=p.period and b.model=p.model and b.active
  join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.status=case p.period when 'HT' then '1H' else '2H' end and g.hg=p.hg and g.ag=p.ag and g.elapsed between p.minute and p.minute+1
  where (p.period,p.fid,p.model)=(q.period,q.fid,q.model) and p.result_state='pending'
 )));
 perform scanner.copilot_block_live();
 with candidates as (
  select q.event_key from scanner.live_telegram_outbox q
  where q.state='queued' and q.recipient=chat and q.due<=now() and q.expires_at>now()+interval '3 seconds' and q.attempts<2 and (q.kind='test' or started is not null)
  order by case q.kind when 'entry' then 0 when 'test' then 1 else 2 end,q.created_at limit 5 for update of q skip locked
 ), leased as (
  update scanner.live_telegram_outbox q set state='sending',attempts=q.attempts+1,claimed_at=clock_timestamp()
  from candidates c where q.event_key=c.event_key returning q.*
 )
 select coalesce(jsonb_agg(jsonb_build_object('key',l.event_key,'kind',l.kind,'chat',l.recipient::text,'body',l.body,'mid',l.edit_mid,'expiry',l.expires_at,'attempt',l.attempts) order by case l.kind when 'entry' then 0 when 'test' then 1 else 2 end,l.created_at),'[]'::jsonb) into batch from leased l;
 perform scanner.copilot_log_live(x->>'key') from jsonb_array_elements(batch) x where x->>'kind'='entry';
 return batch;
end $function$;
