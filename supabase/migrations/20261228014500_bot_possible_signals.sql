-- Informational preview only. Keep scanner.scan(), picks, history and queues unchanged.
-- Mirror the scanner's quote matching, price-family ranking and rule predicates;
-- only the dispatch window is prospective (a future review must remain possible).
create function public.sc_bot_possibles(target uuid)
returns jsonb
language plpgsql stable security definer
set search_path = ''
set statement_timeout = '10s'
as $$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots%rowtype;
  as_of timestamptz := now();
  local_day date := (as_of at time zone 'America/Mexico_City')::date;
  end_at timestamptz := (local_day + 3)::timestamp at time zone 'America/Mexico_City';
  result jsonb;
begin
  if uid is null then raise insufficient_privilege; end if;
  select * into b from public.sc_bots x
  where x.id = target and x.owner = uid and x.deleted_at is null;
  if not found then raise insufficient_privilege; end if;
  if not b.active or not coalesce(scanner.bot_access_ok(b),false) then
    return jsonb_build_object('as_of',as_of,'state','paused','rows','[]'::jsonb);
  end if;

  with boards as materialized (
    select g.id,g.lid,g.home,g.away,g.kick,g.hn,g.an,
      case b.model
        when 'geo_poisson_v1' then g.probs
        when 'force_poisson_v1' then g.force_probs
        when 'maher_poisson_v1' then g.maher_probs
        when 'dixon_coles_poisson_v1' then g.dixon_probs
        when 'cmp_poisson_v1' then g.cmp_probs
        when 'consensus_v1' then g.consensus_probs
      end as model_probs
    from public.sc_board g
    where g.status='NS' and g.kick>as_of and g.kick<end_at
      and g.lid=any(b.leagues)
      and not (g.lid=any(b.muted_leagues))
      and (b.model in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn>=4 and g.an>=4))
      and (
        b.scan_mode='continuous48'
        or (b.scan_mode='window24' and g.kick>=as_of+interval '5 minutes')
        or (b.scan_mode='hours' and (
          exists (select 1 from unnest(scanner.scan_hours_slots(b.scan_hours)) s(minutes_before)
            where g.kick-make_interval(mins=>s.minutes_before)>=as_of)
          or exists (select 1 from scanner.odds_checks c
            where c.fid=g.id and c.kickoff=g.kick and c.evaluated_at is null and c.error is null
              and c.minutes_before=any(scanner.scan_hours_slots(b.scan_hours))
              and c.target between as_of-interval '10 minutes' and as_of)
        ))
      )
  ), raw_quotes as materialized (
    -- Best available prices must match a usable capture for the CURRENT kickoff.
    select g.id,g.lid,g.kick,g.home,g.away,g.model_probs,p.market,p.price,p.book,p.seen,c.frequency_snapshot
    from boards g join public.sc_prices p on p.fid=g.id
    join lateral (
      select s.frequency_snapshot from scanner.odds_checks s
      where s.fid=g.id and s.kickoff=g.kick and s.finished=p.seen and s.error is null
        and scanner.odds_source_usable(s.provider_checked,s.provider_updated_at,s.finished,as_of)
        and scanner.book_price(s.book_prices,s.quotes,p.book,p.market)=p.price
      limit 1
    ) c on true
    where b.bookmaker is null and p.seen>as_of-interval '6 hours' and p.price>1
      and p.market in ('1','X','2','O','U','Y','N')
    union all
    -- A fixed bookmaker uses the latest capture, never a fallback to a different house.
    select g.id,g.lid,g.kick,g.home,g.away,g.model_probs,p.market,p.price,b.bookmaker,c.finished,c.frequency_snapshot
    from boards g cross join lateral (
      select s.finished,s.book_prices,s.frequency_snapshot,s.provider_checked,s.provider_updated_at
      from scanner.odds_checks s
      where s.fid=g.id and s.kickoff=g.kick and s.error is null
        and s.finished>as_of-interval '6 hours' and s.finished<=as_of
      order by s.finished desc,s.minutes_before asc limit 1
    ) c cross join lateral (
      select key as market,value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
      where key in ('1','X','2','O','U','Y','N') and value::numeric>1
    ) p
    where b.bookmaker is not null
      and scanner.odds_source_usable(c.provider_checked,c.provider_updated_at,c.finished,as_of)
  ), modeled as (
    select q.*,case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end family,
      case b.model
        when 'frequency_pure_v1' then case when q.frequency_snapshot is not null then '{}'::jsonb end
        when 'frequency_bayes_v1' then scanner.frequency_bayes_v1(q.frequency_snapshot)
        else q.model_probs
      end as pr
    from raw_quotes q
  ), ranked as (
    -- Rank the WHOLE market family before limiting to selections configured on the bot.
    select q.*,min(price) over w lo,max(price) over w hi,count(*) over w cnt,
      (pr->>market)::numeric prob,100*(price*(pr->>market)::numeric-1) ev
    from modeled q where pr is not null
    window w as (partition by id,family)
  ), eligible as materialized (
    select r.* from ranked r
    left join scanner.bt_league_scope bt_scope on bt_scope.bot=b.id
    where r.market=any(b.markets)
      and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]),false))
      and (b.model='frequency_pure_v1' or (r.prob*100 between b.pmin and b.pmax and r.ev between b.emin and b.emax))
      and r.price between b.omin and b.omax
      and scanner.frequency_pass_v2(b.frequency_rules,r.market,r.frequency_snapshot)
      and (b.mode='all' or (r.cnt=case when r.family=1 then 3 else 2 end
        and ((b.mode in ('min','both') and r.price=r.lo) or (b.mode in ('max','both') and r.price=r.hi))))
      and not exists (select 1 from public.sc_picks p
        where p.bot=b.id and p.fid=r.id and p.market=r.market and p.entry_kick=r.kick)
  ), yield_gates as materialized (
    select k.lid, scanner.yield_silent(b,k.lid,b.model) as blocked
    from (select distinct lid from eligible) k
  ), ev_gates as materialized (
    -- Same EV gate as dispatch; evaluate once per bucket rather than per match.
    select k.bucket,scanner.ev_range_silent(b,b.model,k.ev) as blocked
    from (select scanner.ev_bucket_key(ev) as bucket,min(ev) as ev from eligible group by 1) k
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'fid',r.id,'lid',r.lid,'home',r.home,'away',r.away,'kick',r.kick,
    'day',(r.kick at time zone 'America/Mexico_City')::date-local_day,
    'market',r.market,'price',r.price,'book',r.book,'prob',r.prob,'ev',r.ev,'seen',r.seen
  ) order by r.kick,r.id,r.market),'[]'::jsonb)
  into result
  from eligible r join yield_gates y on y.lid=r.lid
  join ev_gates e on e.bucket is not distinct from scanner.ev_bucket_key(r.ev)
  where not y.blocked and not e.blocked;

  return jsonb_build_object('as_of',as_of,'state','ok','rows',result);
end
$$;
revoke all on function public.sc_bot_possibles(uuid) from public, anon, authenticated;
grant execute on function public.sc_bot_possibles(uuid) to authenticated;
notify pgrst, 'reload schema';
