-- Read-only aggregate of actual EV-authorized alerts with matching recorded picks.
-- Current scope is the account's active, non-deleted, EV-enabled bots and selected markets.
begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';
create function public.sc_ev_profit_by_model()
returns jsonb language plpgsql stable security definer
set search_path = ''
set statement_timeout = '10s'
as $$
declare
  uid uuid := scanner.verified_account();
  result jsonb;
begin
  if uid is null or not coalesce(scanner.has_access(uid,'ev_filter'),false) then
    raise insufficient_privilege;
  end if;

  with eligible_bots as materialized (
    select b.id,b.markets
    from public.sc_bots b join scanner.bot_ev_filter f on f.bot=b.id and f.enabled
    where b.owner=uid and b.deleted_at is null and b.active
      and b.model<>'frequency_pure_v1' and coalesce(scanner.bot_access_ok(b),false)
      and cardinality(b.markets)>0
  ), delivered as (
    select d.model,p.profit,p.eval_state
    from eligible_bots b
    join scanner.bot_ev_decisions d on d.bot=b.id and d.market=any(b.markets)
    join public.sc_picks p on (p.bot,p.fid,p.market,p.entry_kick)=(d.bot,d.fid,d.market,d.entry_kick)
      and p.rules->>'model'=d.model and p.price=d.price
      and p.book is not distinct from d.book and p.ev is not distinct from d.ev
      and p.seen is not distinct from d.seen
    where exists (
      select 1 from scanner.alerts a
      where (a.bot,a.fid,a.market,a.kick)=(d.bot,d.fid,d.market,d.entry_kick)
        and a.model=d.model and a.price=d.price
        and a.book is not distinct from d.book and a.ev is not distinct from d.ev
        and a.seen is not distinct from d.seen
        and a.state='sent' and a.sent_at is not null
        -- A recorded pass must precede delivery. Prefer latest observed decision.
        -- Old evidence with only the original observation may qualify if it was a pass.
        and a.sent_at>=case when d.last_decision='pass' then d.last_decided_at
          when d.last_decision is null and d.decision='pass' then d.decided_at end
    )
  ), grouped as (
    select model,count(*) as sent,
      count(*) filter(where eval_state='eligible' and profit>0) as wins,
      count(*) filter(where eval_state='eligible' and profit<0) as losses,
      count(*) filter(where eval_state='eligible' and profit=0) as voids,
      count(*) filter(where eval_state='eligible' and profit is null) as pending,
      count(*) filter(where eval_state is distinct from 'eligible') as excluded,
      coalesce(sum(profit) filter(where eval_state='eligible' and profit<>0),0) as profit
    from delivered group by model
  )
  select jsonb_build_object('as_of',now(),'bot_count',(select count(*) from eligible_bots),
    'rows',coalesce((select jsonb_agg(to_jsonb(g) order by g.profit desc,g.model) from grouped g),'[]'::jsonb))
  into result;
  return result;
end
$$;
revoke all on function public.sc_ev_profit_by_model() from public, anon, authenticated;
grant execute on function public.sc_ev_profit_by_model() to authenticated;
notify pgrst, 'reload schema';
commit;
