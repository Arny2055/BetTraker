-- 1. Skip sending Telegram alerts to chats already listed in scanner.telegram_agenda_blocked
--    (preserves all picks and alert history; automatically resumes if user re-links or a newer alert succeeds).
create or replace function public.sc_telegram(token text, action text, item bigint, mid bigint, delay integer)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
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
-- Skip recipients known to have blocked the bot (403 on linked chat/agenda) until they re-link or a newer send succeeds.
and not exists (
 select 1 from scanner.telegram_agenda_blocked blk
 where blk.account_id=b.owner and blk.chat_id=s.chat_id
)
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

create or replace function scanner.telegram_dispatch()
 returns void
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
update scanner.alerts set state='unknown' where state='sending' and due<now();
update scanner.alerts a set state='expired' where state='queued' and (created<=now()-interval '15 minutes' or kick<=now() or seen<=now()-interval '6 hours' or not exists(select from public.sc_bots b join public.sc_games g on g.id=a.fid where b.id=a.bot and b.active and g.status='NS' and g.kick=a.kick));
if exists(select from scanner.pending_results) or exists(
 select 1 from scanner.alerts a
 join public.sc_bots b on b.id=a.bot
 join scanner.telegram_links s on s.account_id=b.owner
 where a.state='queued' and a.due<=now()
 and not exists(select 1 from scanner.telegram_agenda_blocked blk where blk.account_id=b.owner and blk.chat_id=s.chat_id)
) and not exists(select from scanner.alerts where state='sending')
or exists (
 select 1 from scanner.telegram_agenda_desired d
 left join scanner.telegram_agendas a using(account_id,chat_id,agenda_day,page,thread_id)
 where not exists(select 1 from scanner.telegram_agenda_blocked b where b.account_id=d.account_id and b.chat_id=d.chat_id)
 and (a.id is null or (a.state='ready' and a.due<=now() and a.published_hash is distinct from d.desired_hash)
 or (a.state='failed' and a.last_error_code=403)
 or (a.state in ('sending','editing') and a.due<=now()))
)
or exists(select 1 from scanner.telegram_agenda_channels r where r.status='pending' and r.check_due<=now())
or exists(select 1 from scanner.telegram_agenda_channels r join scanner.telegram_agendas a on a.account_id=r.account_id and a.chat_id=r.chat_id and a.agenda_day=(now() at time zone 'America/Mexico_City')::date and a.page=1
 where r.status='verified' and not exists(select 1 from scanner.telegram_agenda_forums f where f.account_id=r.account_id and f.status='verified') and a.message_id is not null and r.pin_due<=now() and (r.pending_pin_mid is distinct from a.message_id or r.pin_attempts<6) and r.pinned_mid is distinct from a.message_id
 and not exists(select 1 from scanner.telegram_agenda_blocked b where b.account_id=r.account_id and b.chat_id=r.chat_id))
or exists(select 1 from scanner.telegram_agenda_forums f where f.status='pending' and f.check_due<=now())
or exists(select 1 from scanner.telegram_agenda_topics t join scanner.telegram_agenda_forums f using(account_id) where f.status='provisioning' and t.state in ('pending','creating') and t.due<=now())
or exists(select 1 from scanner.telegram_agenda_topics t join scanner.telegram_agenda_forums f using(account_id) join scanner.telegram_agendas a on a.account_id=f.account_id and a.chat_id=f.chat_id and a.thread_id=t.thread_id and a.agenda_day=(now() at time zone 'America/Mexico_City')::date and a.page=1
where f.status='verified' and t.state='ready' and a.message_id is not null and t.pin_due<=now() and t.pinned_mid is distinct from a.message_id and (t.pending_pin_mid is distinct from a.message_id or t.pin_attempts<6)
and not exists(select 1 from scanner.telegram_agenda_blocked b where b.account_id=f.account_id and b.chat_id=f.chat_id))
then
perform net.http_post(url:='https://djvjhtkvghxnwlmaldiz.supabase.co/functions/v1/scanner-telegram',headers:=jsonb_build_object('Content-Type','application/json','x-scanner',(select decrypted_secret from vault.decrypted_secrets where name='scanner_token')),body:='{}',timeout_milliseconds:=90000);
end if;
end$function$;

-- 2. Exclude prematch signals created before provider_checked instrumentation (2026-12-21 14:40Z)
--    from quote_quality and divide verified_n by quality_n instead of total signals.
create or replace view scanner.copilot_v2_health with (security_invoker=true) as
with e as materialized (
  select x.modality,
    x.bot_key,
    x.bot_label,
    x.lid,
    x.selection,
    x.model,
    x.signature,
    x.fid,
    x.kick,
    x.signal_at,
    x.known_at,
    x.profit,
    x.prob,
    x.clv,
    case
      when x.modality = 'prematch'::text then
        case
          when x.signal_at < '2026-12-21 14:40:00+00'::timestamptz then null::boolean
          else (
            select coalesce(o.provider_checked, false) and scanner.odds_source_usable(o.provider_checked, o.provider_updated_at, o.finished, p.created)
            from public.sc_picks p
            join scanner.odds_checks o on o.fid = p.fid and o.kickoff = p.entry_kick and o.finished = p.seen and o.error is null
            where p.bot::text = x.bot_key and p.fid = x.fid and p.entry_kick = x.kick and p.market = x.selection and p.created = x.signal_at
            limit 1
          )
        end
      else (
        select p.provider_at is not null and p.provider_at <= (p.recorded_at + '00:00:05'::interval) and p.provider_at > (p.recorded_at - '00:01:30'::interval)
        from scanner.live_paper_picks p
        where ((('omg:'::text || p.period) || ':'::text) || p.model) = x.bot_key and p.fid = x.fid and p.kick = x.kick
        limit 1
      )
    end as quote_verified
  from scanner.copilot_supervisor_current x
  where x.known_at < now()
), metrics as (
  select e.modality,
    e.bot_key,
    e.bot_label,
    e.model,
    count(*) as signals,
    count(distinct e.fid) as fixtures,
    100::numeric * avg(e.profit) as yield_pct,
    count(*) filter (where e.prob >= 0::numeric and e.prob <= 1::numeric) as calibration_n,
    avg(power(e.prob - (e.profit > 0::numeric)::integer::numeric, 2::numeric)) filter (where e.prob >= 0::numeric and e.prob <= 1::numeric) as brier,
    count(e.quote_verified) as quality_n,
    count(*) filter (where e.quote_verified) as verified_n,
    (scanner.copilot_supervisor_health(array_agg(e.profit order by e.signal_at desc, e.fid desc, e.selection)) ->> 'drawdown'::text)::numeric as drawdown
  from e
  group by e.modality, e.bot_key, e.bot_label, e.model
), components as (
  select m.modality,
    m.bot_key,
    m.bot_label,
    m.model,
    m.signals,
    m.fixtures,
    m.yield_pct,
    m.calibration_n,
    m.brier,
    m.quality_n,
    m.verified_n,
    m.drawdown,
    greatest(0::numeric, least(100::numeric, 100::numeric - 100::numeric * m.drawdown / greatest(10::numeric, least(m.signals, 100::bigint)::numeric * 0.25))) as stability,
    greatest(0::numeric, least(100::numeric, 50::numeric + 2::numeric * m.yield_pct)) as profitability,
    case
      when m.calibration_n >= 20 then greatest(0::numeric, least(100::numeric, 100::numeric * (1::numeric - m.brier)))
      else null::numeric
    end as calibration,
    case
      when m.quality_n >= 20 then 100::numeric * m.verified_n::numeric / nullif(m.quality_n, 0)::numeric
      else null::numeric
    end as quote_quality,
    least(100::numeric, m.fixtures::numeric) as sample_score
  from metrics m
)
select modality,
  bot_key,
  bot_label,
  model,
  signals,
  fixtures,
  yield_pct,
  calibration_n,
  brier,
  quality_n,
  verified_n,
  drawdown,
  stability,
  profitability,
  calibration,
  quote_quality,
  sample_score,
  case
    when fixtures >= 30 and calibration_n >= 20 and quality_n >= 20 then round(0.25 * stability + 0.25 * profitability + 0.20 * calibration + 0.15 * quote_quality + 0.15 * sample_score)::integer
    else null::integer
  end as score
from components c;

revoke all on scanner.copilot_v2_health from public, anon, authenticated;
