-- Issue #111. Replace two existing functions; retain ACLs, schedules, gates and bot state.
create or replace function scanner.refresh_poisson_windows(p_limit integer default 10)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  r record;
  done int := 0;
  cap int := least(greatest(coalesce(p_limit, 10), 1), 30);
begin
  if not pg_try_advisory_xact_lock(728197) then
    return jsonb_build_object('busy', true);
  end if;
  for r in
    with active_wins as (
      select distinct b.poisson_window as win
      from public.sc_bots b
      where b.deleted_at is null
        and b.poisson_window in (5, 10, 15)
        and b.model in ('maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1')
    ), requested as materialized (
      select distinct b.poisson_window as win, u.lid
      from public.sc_bots b cross join lateral unnest(b.leagues) u(lid)
      where b.active and b.deleted_at is null and scanner.bot_access_ok(b)
        and b.poisson_window in (5, 10, 15)
        and b.model in ('maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1')
        and not (u.lid = any(b.muted_leagues))
    ), upcoming as materialized (
      select g.lid,g.season,min(g.kick) next_kick
      from public.sc_games g
      where g.status='NS' and g.kick>now()
        and g.kick<((now() at time zone 'America/Mexico_City')::date+3)::timestamp at time zone 'America/Mexico_City'
        and exists(select 1 from requested q where q.lid=g.lid)
      group by g.lid,g.season
    ), candidates as materialized (
      select l.id lid,l.season,w.win,l.rank,f.trained_at,u.next_kick,
        case when q.lid is not null and u.next_kick is not null then 0
             when q.lid is not null then 1 else 2 end as tier
      from public.sc_leagues l cross join active_wins w
      left join scanner.poisson_window_fits f on f.lid=l.id and f.season=l.season and f.win=w.win
      left join requested q on q.lid=l.id and q.win=w.win
      left join upcoming u on u.lid=l.id and u.season=l.season
      where l.active and l.loaded is not null and (f.trained_at is null or f.trained_at<l.loaded)
    ), priority as materialized (
      -- Reserve one slot for oldest work when the batch contains multiple slots.
      select c.* from candidates c where c.tier<2
      order by c.tier,c.trained_at nulls first,c.next_kick nulls last,c.rank,c.lid,c.win
      limit case when cap>1 then cap-1 else cap end
    ), background as (
      select c.* from candidates c
      where not exists(select 1 from priority q where (q.lid,q.season,q.win)=(c.lid,c.season,c.win))
      order by c.trained_at nulls first,c.rank,c.lid,c.win
      limit (cap-(select count(*) from priority))
    )
    select picked.lid,picked.season,picked.win
    from (
      select p.*,0 as queue from priority p
      union all
      select b.*,1 as queue from background b
    ) picked
    order by picked.queue,picked.tier,picked.trained_at nulls first,picked.next_kick nulls last,picked.rank,picked.lid,picked.win
  loop
    perform scanner.fit_poisson_window(r.lid, r.season, r.win);
    done := done + 1;
  end loop;
  return jsonb_build_object('fitted', done);
end
$$;

create or replace function public.sc_bot_possibles(target uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
set statement_timeout = '10s'
as $$
declare
  uid uuid := scanner.verified_account();
  b public.sc_bots%rowtype;
  as_of timestamptz := now();
  local_day date := (as_of at time zone 'America/Mexico_City')::date;
  end_at timestamptz := (local_day + 3)::timestamp at time zone 'America/Mexico_City';
  has_band_cfg boolean := to_regclass('scanner.band_config') is not null
    and to_regprocedure('scanner.band_range_silent(public.sc_bots,text,text,numeric,numeric)') is not null;
  result jsonb;
  diagnostics jsonb;
begin
  if uid is null then raise insufficient_privilege; end if;
  select * into b from public.sc_bots x
  where x.id = target and x.owner = uid and x.deleted_at is null;
  if not found then raise insufficient_privilege; end if;
  if not b.active or not coalesce(scanner.bot_access_ok(b), false) then
    return jsonb_build_object('as_of', as_of, 'state', 'paused', 'rows', '[]'::jsonb);
  end if;

  with boards_season as materialized (
    select g.id, g.lid, g.home, g.away, g.kick, g.hn, g.an,
      case b.model
        when 'geo_poisson_v1' then g.probs
        when 'force_poisson_v1' then g.force_probs
        when 'maher_poisson_v1' then g.maher_probs
        when 'dixon_coles_poisson_v1' then g.dixon_probs
        when 'cmp_poisson_v1' then g.cmp_probs
        when 'consensus_v1' then g.consensus_probs
      end as model_probs
    from public.sc_board g
    where b.poisson_window = 0
      and g.status = 'NS' and g.kick > as_of and g.kick < end_at
      and g.lid = any(b.leagues)
      and not (g.lid = any(b.muted_leagues))
      and (b.model in ('frequency_pure_v1','frequency_bayes_v1') or (g.hn >= 4 and g.an >= 4))
      and (
        b.scan_mode = 'continuous48'
        or (b.scan_mode = 'window24' and g.kick >= as_of + interval '5 minutes')
        or (b.scan_mode = 'hours' and (
          exists (select 1 from unnest(scanner.scan_hours_slots(b.scan_hours)) s(minutes_before)
            where g.kick - make_interval(mins => s.minutes_before) >= as_of)
          or exists (select 1 from scanner.odds_checks c
            where c.fid = g.id and c.kickoff = g.kick and c.evaluated_at is null and c.error is null
              and c.minutes_before = any(scanner.scan_hours_slots(b.scan_hours))
              and c.target between as_of - interval '10 minutes' and as_of)
        ))
      )
  ),
  boards_window as materialized (
    select g.id, g.lid, g.home, g.away, g.kick,
      wf.home_n as raw_hn,wf.away_n as raw_an,
      case when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.home_n else wf.maher_home_n end as hn,
      case when b.model in ('geo_poisson_v1','force_poisson_v1') then wf.away_n else wf.maher_away_n end as an,
      case b.model
        when 'geo_poisson_v1' then wf.geo_probs
        when 'force_poisson_v1' then wf.force_probs
        when 'maher_poisson_v1' then wf.maher_probs
        when 'dixon_coles_poisson_v1' then wf.dixon_probs
        when 'cmp_poisson_v1' then wf.cmp_probs
        when 'consensus_v1' then wf.consensus_probs
      end as model_probs
    from public.sc_games g
    join public.sc_leagues l on l.id = g.lid and l.season = g.season and l.active
    cross join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick, b.poisson_window, as_of) wf
    where b.poisson_window in (5, 10, 15)
      and g.status = 'NS' and g.kick > as_of and g.kick < end_at
      and g.lid = any(b.leagues)
      and not (g.lid = any(b.muted_leagues))
      and (
        b.scan_mode = 'continuous48'
        or (b.scan_mode = 'window24' and g.kick >= as_of + interval '5 minutes')
        or (b.scan_mode = 'hours' and (
          exists (select 1 from unnest(scanner.scan_hours_slots(b.scan_hours)) s(minutes_before)
            where g.kick - make_interval(mins => s.minutes_before) >= as_of)
          or exists (select 1 from scanner.odds_checks c
            where c.fid = g.id and c.kickoff = g.kick and c.evaluated_at is null and c.error is null
              and c.minutes_before = any(scanner.scan_hours_slots(b.scan_hours))
              and c.target between as_of - interval '10 minutes' and as_of)
        ))
      )
  ),
  boards as (
    select * from boards_season
    union all
    select id,lid,home,away,kick,hn,an,model_probs from boards_window where hn = b.poisson_window and an = b.poisson_window and model_probs is not null
  ),
  raw_quotes as materialized (
    select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, p.book, p.seen, c.frequency_snapshot
    from boards g join public.sc_prices p on p.fid = g.id
    join lateral (
      select s.frequency_snapshot from scanner.odds_checks s
      where s.fid = g.id and s.kickoff = g.kick and s.finished = p.seen and s.error is null
        and scanner.odds_source_usable(s.provider_checked, s.provider_updated_at, s.finished, as_of)
        and scanner.book_price(s.book_prices, s.quotes, p.book, p.market) = p.price
      limit 1
    ) c on true
    where b.bookmaker is null and p.seen > as_of - interval '6 hours' and p.price > 1
      and p.market in ('1','X','2','O','U','Y','N')
    union all
    select g.id, g.lid, g.kick, g.home, g.away, g.model_probs, p.market, p.price, b.bookmaker, c.finished, c.frequency_snapshot
    from boards g cross join lateral (
      select s.finished, s.book_prices, s.frequency_snapshot, s.provider_checked, s.provider_updated_at
      from scanner.odds_checks s
      where s.fid = g.id and s.kickoff = g.kick and s.error is null
        and s.finished > as_of - interval '6 hours' and s.finished <= as_of
      order by s.finished desc, s.minutes_before asc limit 1
    ) c cross join lateral (
      select key as market, value::numeric as price from jsonb_each_text(c.book_prices->b.bookmaker)
      where key in ('1','X','2','O','U','Y','N') and value::numeric > 1
    ) p
    where b.bookmaker is not null
      and scanner.odds_source_usable(c.provider_checked, c.provider_updated_at, c.finished, as_of)
  ),
  modeled as (
    select q.*,
      case when market in ('1','X','2') then 1 when market in ('O','U') then 2 else 3 end as family,
      case b.model
        when 'frequency_pure_v1' then case when q.frequency_snapshot is not null then '{}'::jsonb end
        when 'frequency_bayes_v1' then scanner.frequency_bayes_v1(q.frequency_snapshot)
        else q.model_probs
      end as pr
    from raw_quotes q
  ),
  ranked as (
    select q.*, min(price) over w as lo, max(price) over w as hi, count(*) over w as cnt,
      (pr->>market)::numeric as prob, 100 * (price * (pr->>market)::numeric - 1) as ev
    from modeled q where pr is not null
    window w as (partition by id, family)
  ),
  eligible as materialized (
    select r.* from ranked r
    left join scanner.bt_league_scope bt_scope on bt_scope.bot = b.id
    where r.market = any(b.markets)
      and (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and (b.model = 'frequency_pure_v1' or (r.prob * 100 between b.pmin and b.pmax and r.ev between b.emin and b.emax))
      and r.price between b.omin and b.omax
      and scanner.frequency_pass_v2(b.frequency_rules, r.market, r.frequency_snapshot)
      and (b.mode = 'all' or (r.cnt = case when r.family = 1 then 3 else 2 end
        and ((b.mode in ('min','both') and r.price = r.lo) or (b.mode in ('max','both') and r.price = r.hi))))
      and not exists (select 1 from public.sc_picks p
        where p.bot = b.id and p.fid = r.id and p.market = r.market and p.entry_kick = r.kick)
  ),
  yield_gates as materialized (
    select k.lid, scanner.yield_silent(b, k.lid, b.model) as blocked
    from (select distinct lid from eligible) k
  ),
  ev_gates as materialized (
    select k.bucket, scanner.ev_range_silent(b, b.model, k.ev) as blocked
    from (select scanner.ev_bucket_key(ev) as bucket, min(ev) as ev from eligible group by 1) k
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'fid', r.id, 'lid', r.lid, 'home', r.home, 'away', r.away, 'kick', r.kick,
    'day', (r.kick at time zone 'America/Mexico_City')::date - local_day,
    'market', r.market, 'price', r.price, 'book', r.book, 'prob', r.prob, 'ev', r.ev, 'seen', r.seen
  ) order by r.kick, r.id, r.market), '[]'::jsonb)
  , case when b.poisson_window in (5,10,15) then jsonb_build_object(
      'fixtures',(select count(*) from boards_window),
      'sample_insufficient',(select count(*) from boards_window w where (w.raw_hn is distinct from b.poisson_window or w.raw_an is distinct from b.poisson_window) and not exists(select 1 from boards g where g.id=w.id)),
      'model_pending',(select count(*) from boards_window w where w.raw_hn=b.poisson_window and w.raw_an=b.poisson_window and not exists(select 1 from boards g where g.id=w.id)),
      'model_ready',(select count(*) from boards),
      'quoted',(select count(distinct q.id) from raw_quotes q where q.market=any(b.markets) and q.model_probs->>q.market is not null),
      'pre_gates',(select count(*) from eligible)
    ) end
  into result,diagnostics
  from eligible r
  join yield_gates y on y.lid = r.lid
  join ev_gates e on e.bucket is not distinct from scanner.ev_bucket_key(r.ev)
  where not y.blocked and not e.blocked
    and (
      not has_band_cfg
      or not exists (
        select 1 from scanner.band_config c
        where c.bot = b.id and c.enabled
          and scanner.band_range_silent(b, c.dim, b.model, r.prob, r.price)
      )
    );

  return jsonb_build_object('as_of', as_of, 'state', 'ok', 'poisson_window', b.poisson_window, 'rows', result)
    || case when diagnostics is null then '{}'::jsonb else jsonb_build_object('diagnostics',diagnostics) end;
end
$$;
