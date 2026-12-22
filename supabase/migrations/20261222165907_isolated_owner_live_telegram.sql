-- Isolated private Telegram transport for existing simulated OMG live signals.
create table scanner.live_telegram_config (
 singleton boolean primary key default true check(singleton),
 enabled_at timestamptz
);
insert into scanner.live_telegram_config(singleton) values(true);

create table scanner.live_telegram_outbox (
 event_key text primary key,
 kind text not null check(kind in ('test','entry','result')),
 recipient bigint not null check(recipient>0),
 period text, fid integer, model text,
 body text not null,
 edit_mid bigint,
 expires_at timestamptz not null,
 due timestamptz not null default now(),
 state text not null default 'queued' check(state in ('queued','sending','sent','failed','expired','unknown')),
 attempts int not null default 0,
 created_at timestamptz not null default now(),
 claimed_at timestamptz,
 completed_at timestamptz,
 message_id bigint,
 last_code int,
 check((kind='test' and period is null and fid is null and model is null) or (kind in ('entry','result') and period in ('HT','FT') and fid is not null and model is not null)),
 check(kind<>'result' or edit_mid>0)
);
create index live_telegram_queue_due on scanner.live_telegram_outbox(due) where state='queued';
alter table scanner.live_telegram_outbox enable row level security;
alter table scanner.live_telegram_config enable row level security;
revoke all on scanner.live_telegram_outbox,scanner.live_telegram_config from public,anon,authenticated;

create function scanner.live_telegram_recipient() returns bigint
language sql stable set search_path='' as $$
 select l.chat_id from scanner.owner_recovery r
 join scanner.telegram_links l on l.account_id=r.account_id and l.chat_id=r.chat_id
 where r.singleton and l.chat_id>0
$$;
revoke all on function scanner.live_telegram_recipient() from public,anon,authenticated;

create function scanner.run_live_telegram() returns bigint
language plpgsql set search_path='' as $$
declare chat bigint:=scanner.live_telegram_recipient(); started timestamptz; rid bigint;
begin
 if chat is null then return null; end if;
 select enabled_at into started from scanner.live_telegram_config where singleton;
 if started is not null then
  insert into scanner.live_telegram_outbox(event_key,kind,recipient,period,fid,model,body,expires_at)
  select 'entry:'||p.period||':'||p.fid||':'||p.model,'entry',chat,p.period,p.fid,p.model,
   (v.payload->>'title')||E'\n\n'||(v.payload->>'body')||E'\n\nEstado: Pendiente',
   least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds')
  from scanner.live_paper_picks p
  join scanner.live_paper_bots b on b.period=p.period and b.model=p.model and b.active
  join public.sc_games g on g.id=p.fid and g.kick=p.kick and g.status=case p.period when 'HT' then '1H' else '2H' end and g.hg=p.hg and g.ag=p.ag and g.elapsed between p.minute and p.minute+1
  cross join lateral (select scanner.live_paper_push_payload(p) payload) v
  where p.result_state='pending' and p.recorded_at>=started and p.recorded_at>now()-interval '30 seconds' and p.captured_at>now()-interval '40 seconds'
  and least(p.captured_at+interval '60 seconds',p.provider_at+interval '90 seconds',p.recorded_at+interval '60 seconds')>now()+interval '3 seconds'
  on conflict(event_key) do nothing;

  insert into scanner.live_telegram_outbox(event_key,kind,recipient,period,fid,model,body,edit_mid,expires_at)
  select 'result:'||p.period||':'||p.fid||':'||p.model,'result',chat,p.period,p.fid,p.model,
   replace(e.body,E'\n\nEstado: Pendiente','')||E'\n\nESTADO: '||
   case p.result_state when 'won' then '✅ Ganada' when 'lost' then '❌ Perdida' else '⚪ Anulada' end||
   case when p.result_h is not null and p.result_a is not null then E'\nMarcador '||p.period||': '||p.result_h||'–'||p.result_a else '' end||
   case when p.profit is not null then E'\nProfit simulado: '||round(p.profit,2)||' u' else '' end,
   e.message_id,now()+interval '7 days'
  from scanner.live_telegram_outbox e
  join scanner.live_paper_picks p on (p.period,p.fid,p.model)=(e.period,e.fid,e.model)
  where e.kind='entry' and e.state='sent' and e.message_id>0 and e.recipient=chat and p.result_state in ('won','lost','void')
  on conflict(event_key) do nothing;
 end if;
 update scanner.live_telegram_outbox set state='expired',completed_at=clock_timestamp()
 where state='queued' and expires_at<=now();
 update scanner.live_telegram_outbox set state='unknown',completed_at=clock_timestamp()
 where state='sending' and claimed_at<now()-interval '60 seconds';
 if exists(select 1 from scanner.live_telegram_outbox where state='queued' and recipient=chat and due<=now() and expires_at>now()
    and (kind='test' or started is not null))
 and current_setting('betags.live_telegram_wakeup',true) is distinct from '1' then
  select net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/betags-live-telegram',
    headers:=jsonb_build_object('Content-Type','application/json','x-betags-worker',(select decrypted_secret from vault.decrypted_secrets where name='betags_push_worker')),
    body:='{}'::jsonb,timeout_milliseconds:=30000) into rid;
  perform set_config('betags.live_telegram_wakeup','1',true);
 end if;
 return rid;
end $$;
revoke all on function scanner.run_live_telegram() from public,anon,authenticated;

create function scanner.wake_live_telegram() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from new_picks) then perform scanner.run_live_telegram(); end if;
 return null;
exception when others then raise warning 'BETAGS LIVE Telegram wake failed %',sqlstate; return null;
end $$;
revoke all on function scanner.wake_live_telegram() from public,anon,authenticated;
create trigger betags_wake_live_telegram after insert on scanner.live_paper_picks
 referencing new table as new_picks for each statement execute function scanner.wake_live_telegram();

create function public.sc_live_telegram_worker(passcode text,report jsonb default null) returns jsonb
language plpgsql security definer set search_path='' as $$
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
 with candidates as (
  select q.event_key from scanner.live_telegram_outbox q
  where q.state='queued' and q.recipient=chat and q.due<=now() and q.expires_at>now()+interval '3 seconds' and q.attempts<2 and (q.kind='test' or started is not null)
  order by case q.kind when 'entry' then 0 when 'test' then 1 else 2 end,q.created_at limit 5 for update of q skip locked
 ), leased as (
  update scanner.live_telegram_outbox q set state='sending',attempts=q.attempts+1,claimed_at=clock_timestamp()
  from candidates c where q.event_key=c.event_key returning q.*
 )
 select coalesce(jsonb_agg(jsonb_build_object('key',l.event_key,'kind',l.kind,'chat',l.recipient::text,'body',l.body,'mid',l.edit_mid,'expiry',l.expires_at,'attempt',l.attempts) order by case l.kind when 'entry' then 0 when 'test' then 1 else 2 end,l.created_at),'[]'::jsonb) into batch from leased l;
 return batch;
end $$;
revoke all on function public.sc_live_telegram_worker(text,jsonb) from public,anon,authenticated;
grant execute on function public.sc_live_telegram_worker(text,jsonb) to service_role;
select cron.schedule('betags-live-telegram','15 seconds',$job$select scanner.run_live_telegram();$job$);
