-- Restore the first-observation interface and gate behavior; retain recorded evidence.
begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';
do $guard$
begin
  if (select md5(prosrc) from pg_proc where oid='scanner.ev_gate_observed(public.sc_bots,scanner.alerts)'::regprocedure) is distinct from '0d0b86ff2feeec2fa7ef06ac4845b9a4' or
     (select md5(prosrc) from pg_proc where oid='public.sc_bot_ev_profit(uuid,integer,text,timestamptz)'::regprocedure) is distinct from '02ad5f44b1578fd911189adc54bc0c46' then
    raise exception 'Unexpected EV observation baseline; stop and review';
  end if;
end $guard$;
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
  insert into scanner.bot_ev_decisions(bot,fid,market,entry_kick,decided_at,revision,decision,model,price,book,ev,seen)
  select p.bot,p.fid,p.market,p.entry_kick,now(),cfg.revision,
    case when silent then 'silent' else 'pass' end,a.model,a.price,a.book,a.ev,a.seen
  from public.sc_picks p
  where p.bot=a.bot and p.fid=a.fid and p.market=a.market and p.entry_kick=a.kick
    and p.created <= now() and p.profit is null and p.eval_state='eligible'
    and p.rules->>'model'=a.model and p.price=a.price
    and p.book is not distinct from a.book and p.ev is not distinct from a.ev and p.seen is not distinct from a.seen
  on conflict (bot,fid,market,entry_kick) do nothing;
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
    select d.fid,d.market,d.entry_kick,d.decision,d.decided_at,d.revision,d.ev,d.price,d.book,d.model,d.seen
    from scanner.bot_ev_decisions d join public.sc_picks p using(bot,fid,market,entry_kick)
    where d.bot=target and (after_fid is null or (d.fid,d.market,d.entry_kick)>(after_fid,after_market,after_kick)) and p.rules->>'model'=d.model and p.price=d.price
      and p.book is not distinct from d.book and p.ev is not distinct from d.ev and p.seen is not distinct from d.seen
    order by d.fid,d.market,d.entry_kick limit 500
  ) q),'[]'::jsonb);
end $$;
notify pgrst,'reload schema';
commit;
