-- Read-only profit for confirmed deliveries, grouped by the first recorded filter mask.
-- Never reconstruct historical filter settings from current configuration or infer a send-time mask.
begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';
create function public.sc_filter_combination_profit()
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
    from public.sc_bots b
    where b.owner=uid and b.active and b.deleted_at is null
      and coalesce(scanner.bot_access_ok(b),false) and cardinality(b.markets)>0
      and ((b.model<>'frequency_pure_v1' and exists (
        select 1 from scanner.bot_ev_filter f where f.bot=b.id and f.enabled
      )) or exists (
        select 1 from scanner.band_config f where f.bot=b.id and f.enabled
          and (f.dim='odds' or (f.dim='prob' and b.model<>'frequency_pure_v1'))
      ))
  ), delivered as (
    select p.bot,p.fid,p.market,p.entry_kick,p.rules,p.created,p.seen,
      p.rules->>'model' as model,p.profit,p.eval_state,ack.sent_at
    from eligible_bots b
    join public.sc_picks p on p.bot=b.id and p.market=any(b.markets)
    cross join lateral (
      -- One economic pick contributes once, even if more than one ACK were returned.
      select max(a.sent_at) as sent_at from scanner.alerts a
      where (a.bot,a.fid,a.market,a.kick)=(p.bot,p.fid,p.market,p.entry_kick)
        and a.model=p.rules->>'model' and a.price=p.price
        and a.book is not distinct from p.book and a.prob is not distinct from p.prob
        and a.ev is not distinct from p.ev and a.seen is not distinct from p.seen
        and a.state='sent' and a.message_id>0 and a.sent_at>=p.created
    ) ack
    where ack.sent_at is not null
  ), classified as materialized (
    select d.model,d.profit,d.eval_state,
      case when l.mask between 1 and 7 and l.passed=l.mask
        and l.model=d.model and l.sig=scanner.ev_rules_signature(d.rules)
        and d.seen<=l.observed_at and d.created<=l.observed_at
        and l.observed_at<d.entry_kick and l.observed_at<=d.sent_at
        then l.mask end as mask
    from delivered d
    left join scanner.band_log l on (l.bot,l.fid,l.market,l.kick)=(d.bot,d.fid,d.market,d.entry_kick)
  ), grouped as (
    select mask,model,count(*) as sent,
      count(*) filter(where eval_state='eligible' and profit>0) as wins,
      count(*) filter(where eval_state='eligible' and profit<0) as losses,
      count(*) filter(where eval_state='eligible' and profit=0) as voids,
      count(*) filter(where eval_state='eligible' and profit is null) as pending,
      count(*) filter(where eval_state is distinct from 'eligible') as excluded,
      coalesce(sum(profit) filter(where eval_state='eligible' and profit<>0),0) as profit
    from classified where mask is not null group by mask,model
  )
  select jsonb_build_object('as_of',now(),'bot_count',(select count(*) from eligible_bots),
    'verified_sent',(select count(*) from classified),
    'unclassified',(select count(*) from classified where mask is null),
    'rows',coalesce((select jsonb_agg(to_jsonb(g) order by g.mask,g.model) from grouped g),'[]'::jsonb))
  into result;
  return result;
end
$$;
revoke all on function public.sc_filter_combination_profit() from public, anon, authenticated;
grant execute on function public.sc_filter_combination_profit() to authenticated;
notify pgrst, 'reload schema';
commit;
