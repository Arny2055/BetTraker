-- Add latest explicitly observed EV decision/revision, without inferring old decisions.
-- last_decided_at is the time of the last distinct recorded decision/revision (not a delivery receipt).
begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';
do $guard$
begin
  if (select md5(prosrc) from pg_proc where oid='scanner.ev_gate_observed(public.sc_bots,scanner.alerts)'::regprocedure) is distinct from '283aeacd5c989a4b51163f217fb2dfe7' or
     (select md5(prosrc) from pg_proc where oid='public.sc_bot_ev_profit(uuid,integer,text,timestamptz)'::regprocedure) is distinct from '728f179fa2cc89b92b0a5d4ded8b1fe8' then
    raise exception 'Unexpected EV observation baseline; stop and review';
  end if;
end $guard$;
alter table scanner.bot_ev_decisions
  add column if not exists last_decision text,
  add column if not exists last_revision bigint,
  add column if not exists last_decided_at timestamptz;
-- NULL means no explicit observation under this version. No backfill.
do $constraint$
begin
  if not exists (select 1 from pg_constraint where conrelid='scanner.bot_ev_decisions'::regclass and conname='bot_ev_decisions_latest_complete') then
    alter table scanner.bot_ev_decisions add constraint bot_ev_decisions_latest_complete check (
      (last_decision is null and last_revision is null and last_decided_at is null)
      or (last_decision is not null and last_decision in ('pass','silent') and last_revision is not null and last_decided_at is not null)
    );
  end if;
end $constraint$;
create or replace function scanner.ev_gate_observed(b public.sc_bots, a scanner.alerts)
returns boolean language plpgsql volatile set search_path = '' as $$
declare
  silent boolean;
  cfg scanner.bot_ev_filter%rowtype;
begin
  -- Same predicate and return value as before, even for unobservable alerts.
  silent := scanner.ev_range_silent(b,a.model,a.ev);
  if a.bot is distinct from b.id or a.state is distinct from 'queued' or not b.active
     or silent is null or a.kick is null or a.kick <= now() or a.created is null or a.created > now() or a.model is null
     or a.price is null or not scanner.has_access(b.owner,'ev_filter') then
    return silent;
  end if;
  select * into cfg from scanner.bot_ev_filter where bot=b.id and enabled;
  if not found then return silent; end if;
  -- Only the very same economic signal; never infer a past decision from current ranges.
  insert into scanner.bot_ev_decisions as prior(bot,fid,market,entry_kick,decided_at,revision,decision,model,price,book,ev,seen,last_decision,last_revision,last_decided_at)
  select p.bot,p.fid,p.market,p.entry_kick,now(),cfg.revision,
    case when silent then 'silent' else 'pass' end,a.model,a.price,a.book,a.ev,a.seen,
    case when silent then 'silent' else 'pass' end,cfg.revision,clock_timestamp()
  from public.sc_picks p
  where p.bot=a.bot and p.fid=a.fid and p.market=a.market and p.entry_kick=a.kick
    and p.created <= now() and p.profit is null and p.eval_state='eligible'
    and p.rules->>'model'=a.model and p.price=a.price
    and p.book is not distinct from a.book and p.ev is not distinct from a.ev and p.seen is not distinct from a.seen
  on conflict (bot,fid,market,entry_kick) do update set
    last_decision=excluded.last_decision,last_revision=excluded.last_revision,last_decided_at=excluded.last_decided_at
  -- Never attach a later evaluation of a different economic signal to the first.
  where prior.model=excluded.model and prior.price=excluded.price
    and prior.book is not distinct from excluded.book and prior.ev is not distinct from excluded.ev
    and prior.seen is not distinct from excluded.seen
    and (prior.last_decided_at is null or
      (excluded.last_decided_at >= prior.last_decided_at and
       (prior.last_decision,prior.last_revision) is distinct from (excluded.last_decision,excluded.last_revision)));
  return silent;
end $$;
create or replace function public.sc_bot_ev_profit(target uuid, after_fid integer default null, after_market text default null, after_kick timestamptz default null)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare uid uuid := scanner.verified_account();
begin
  if uid is null or not scanner.has_access(uid,'ev_filter') or not exists(
    select 1 from public.sc_bots b where b.id=target and b.owner=uid and b.deleted_at is null
  ) then raise insufficient_privilege; end if;
  if num_nonnulls(after_fid,after_market,after_kick) not in (0,3) then raise invalid_parameter_value; end if;
  return coalesce((select jsonb_agg(to_jsonb(q) order by q.fid,q.market,q.entry_kick) from (
    select d.fid,d.market,d.entry_kick,d.decision,d.decided_at,d.revision,d.ev,d.price,d.book,d.model,d.seen,
      d.last_decision,d.last_revision,d.last_decided_at
    from scanner.bot_ev_decisions d join public.sc_picks p using(bot,fid,market,entry_kick)
    where d.bot=target and (after_fid is null or (d.fid,d.market,d.entry_kick)>(after_fid,after_market,after_kick)) and p.rules->>'model'=d.model and p.price=d.price
      and p.book is not distinct from d.book and p.ev is not distinct from d.ev and p.seen is not distinct from d.seen
    order by d.fid,d.market,d.entry_kick limit 500
  ) q),'[]'::jsonb);
end $$;
notify pgrst,'reload schema';
commit;
