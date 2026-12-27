-- Optimize historical backtest performance and raise function-scoped statement_timeout to 25s
-- for backtest/comparison RPCs (authenticated default is 8s).
-- Fixes two verified bottlenecks without adding tables, columns, or indexes (0 MB storage impact):
--   1. archive_start scanned and unpacked every r2_blocks JSON payload (~4.5s -> ~70ms).
--   2. Joining games directly to scanner.history_all unpacked the same r2_blocks row multiple times
--      per kickoff timestamp and parsed frequency_snapshot even when unused.
-- Preserves all filter semantics, R2 archive guards, 5m slot matching, CLV, settlement, and permissions.

create or replace function scanner.archive_start_for(p_model text, p_house text default null)
returns timestamptz
language plpgsql
stable
set search_path = ''
as $$
declare
  mh_min timestamptz;
  r2_min timestamptz;
  model_min timestamptz;
  house_min timestamptz;
begin
  select min(observed) into mh_min
  from scanner.market_history
  where model = p_model;

  if to_regclass('scanner.r2_blocks') is not null then
    execute $q$
      select min(h.observed)
      from (
        select b.payload
        from scanner.r2_blocks b
        where b.model = $1
          and b.t = (select min(t) from scanner.r2_blocks where model = $1)
      ) b
      cross join lateral json_to_recordset(b.payload::json) as h(observed timestamptz)
    $q$ into r2_min using p_model;
  end if;

  model_min := least(mh_min, r2_min);
  if p_house is null then
    return model_min;
  end if;
  if model_min is null then
    return null;
  end if;

  select min(finished) into house_min
  from scanner.odds_checks
  where error is null
    and finished is not null
    and book_prices is not null
    and book_prices ? p_house;

  if house_min is null then
    return null;
  end if;
  return greatest(model_min, house_min);
end
$$;
revoke all on function scanner.archive_start_for(text, text) from public, anon, authenticated;

create or replace function scanner.r2_history_for_kicks(
  p_model text,
  p_markets text[],
  p_kicks timestamptz[],
  p_include_freq boolean default false
) returns table(
  fid integer,
  lid integer,
  kick timestamptz,
  observed timestamptz,
  seen timestamptz,
  slot integer,
  market text,
  prob numeric,
  lo numeric,
  hi numeric,
  cnt integer,
  book text,
  price numeric,
  in_window boolean,
  home_n bigint,
  away_n bigint,
  frequency_snapshot jsonb
)
language plpgsql
stable
set search_path = ''
as $$
begin
  if to_regclass('scanner.r2_blocks') is null or coalesce(cardinality(p_kicks), 0) = 0 then
    return;
  end if;

  if coalesce(p_include_freq, false) then
    return query execute $q$
      select h.fid, h.lid, rb.kick, h.observed, h.seen, h.slot, h.market, h.prob,
             h.lo, h.hi, h.cnt, h.book, h.price, h.in_window, h.home_n, h.away_n,
             h.frequency_snapshot
      from scanner.r2_blocks rb
      cross join lateral json_to_recordset(rb.payload::json) as h(
        fid integer, lid integer, market text, price numeric, book text, seen timestamptz,
        prob numeric, lo numeric, hi numeric, cnt integer, observed timestamptz,
        slot integer, in_window boolean, home_n bigint, away_n bigint, frequency_snapshot jsonb
      )
      where rb.model = $1
        and rb.kick = any($3)
        and h.market = any($2)
        and h.seen <= h.observed
        and h.seen > h.observed - interval '6 hours'
        and h.observed < rb.kick
    $q$ using p_model, p_markets, p_kicks;
  else
    return query execute $q$
      select h.fid, h.lid, rb.kick, h.observed, h.seen, h.slot, h.market, h.prob,
             h.lo, h.hi, h.cnt, h.book, h.price, h.in_window, h.home_n, h.away_n,
             null::jsonb as frequency_snapshot
      from scanner.r2_blocks rb
      cross join lateral json_to_recordset(rb.payload::json) as h(
        fid integer, lid integer, market text, price numeric, book text, seen timestamptz,
        prob numeric, lo numeric, hi numeric, cnt integer, observed timestamptz,
        slot integer, in_window boolean, home_n bigint, away_n bigint
      )
      where rb.model = $1
        and rb.kick = any($3)
        and h.market = any($2)
        and h.seen <= h.observed
        and h.seen > h.observed - interval '6 hours'
        and h.observed < rb.kick
    $q$ using p_model, p_markets, p_kicks;
  end if;
end
$$;
revoke all on function scanner.r2_history_for_kicks(text, text[], timestamptz[], boolean) from public, anon, authenticated;

do $patch$
declare
  ddl text := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
  old_archive_all text := $old$case when house is null then (select min(observed) from scanner.history_all where model=b.model) else (select min(h.observed) from scanner.history_all h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end$old$;
  old_archive_mh text := $old$case when house is null then (select min(observed) from scanner.market_history where model=b.model) else (select min(h.observed) from scanner.market_history h join scanner.odds_checks s on s.fid=h.fid and s.kickoff=h.kick and s.finished=h.seen where h.model=b.model and (s.book_prices->house) ? h.market) end$old$;
  new_archive text := 'scanner.archive_start_for(b.model,house)';
  old_obs_header text := $old$with games as not materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from scanner.history_all h
join games g on g.id=h.fid and g.lid=h.lid and g.kick=h.kick
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)$old$;
  new_obs_header text := $new$with games as materialized (
select g.id,g.lid,g.kick,g.home,g.away,g.hg,g.ag from public.sc_games g
where g.lid=any(b.leagues) and g.kick>=start_at and g.kick<end_at and g.kick<now()
and g.status in ('FT','AET','PEN') and g.hg is not null and g.ag is not null
), game_kicks as materialized (
select coalesce(array_agg(distinct kick),'{}'::timestamptz[]) as kicks from games
), r2_rows as materialized (
select * from scanner.r2_history_for_kicks(b.model,b.markets,(select kicks from game_kicks),b.model='frequency_pure_v1' or coalesce(b.frequency_rules,'{}'::jsonb)<>'{}'::jsonb)
), history_src as (
select h.fid,h.lid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.in_window,h.home_n,h.away_n,h.frequency_snapshot,h.model
from games g join scanner.market_history h on h.fid=g.id and h.kick=g.kick and h.lid=g.lid and h.model=b.model and h.market=any(b.markets)
where h.seen<=h.observed and h.seen>h.observed-interval '6 hours' and h.observed<h.kick
union all
select r.fid,r.lid,r.kick,r.observed,r.seen,r.slot,r.market,r.prob,r.lo,r.hi,r.cnt,r.book,r.price,r.in_window,r.home_n,r.away_n,r.frequency_snapshot,b.model as model
from r2_rows r join games g on g.id=r.fid and g.lid=r.lid and g.kick=r.kick
), observations as (
select h.fid,h.kick,h.observed,h.seen,h.slot,h.market,h.prob,h.lo,h.hi,h.cnt,h.book,h.price,h.frequency_snapshot
from history_src h
where h.model=b.model and h.kick>=start_at and h.kick<end_at and h.market=any(b.markets)$new$;
  old_rows_freq text := $old$to_jsonb(p)||jsonb_build_object('movement',$old$;
  new_rows_freq text := $new$to_jsonb(p)||case when can_frequency and p.frequency_snapshot is null then jsonb_build_object('frequency_snapshot',(select s.frequency_snapshot from scanner.odds_checks s where s.fid=p.fid and s.kickoff=p.kick and s.finished=p.seen and s.error is null limit 1)) else '{}'::jsonb end||jsonb_build_object('movement',$new$;
begin
  if strpos(ddl, new_archive) = 0 then
    if (length(ddl) - length(replace(ddl, old_archive_all, ''))) / length(old_archive_all) = 1 then
      ddl := replace(ddl, old_archive_all, new_archive);
    elsif (length(ddl) - length(replace(ddl, old_archive_mh, ''))) / length(old_archive_mh) = 1 then
      ddl := replace(ddl, old_archive_mh, new_archive);
    else
      raise exception 'Unexpected archive_start expression in public.sc_backtest_prices';
    end if;
  end if;

  if strpos(ddl, 'scanner.r2_history_for_kicks(') = 0 and strpos(ddl, 'from scanner.history_all h') > 0 then
    if (length(ddl) - length(replace(ddl, old_obs_header, ''))) / length(old_obs_header) <> 1 then
      raise exception 'Unexpected observations header in public.sc_backtest_prices';
    end if;
    ddl := replace(ddl, old_obs_header, new_obs_header);
    if strpos(ddl, 'when can_frequency and p.frequency_snapshot is null') = 0 then
      if (length(ddl) - length(replace(ddl, old_rows_freq, ''))) / length(old_rows_freq) <> 1 then
        raise exception 'Unexpected rows serialization in public.sc_backtest_prices';
      end if;
      ddl := replace(ddl, old_rows_freq, new_rows_freq);
    end if;
  end if;

  execute ddl;
end $patch$;

do $timeouts$
declare
  sig text;
begin
  foreach sig in array array[
    'public.sc_backtest_prices(uuid,date,date,text,integer)',
    'public.sc_compare_six(uuid,date,date,text)',
    'public.sc_compare_frequency(uuid,date,date,text)'
  ] loop
    if to_regprocedure(sig) is not null then
      execute format('alter function %s set statement_timeout = %L', sig, '25s');
    end if;
  end loop;
end $timeouts$;

notify pgrst, 'reload schema';
