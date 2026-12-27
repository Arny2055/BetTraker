-- On-demand read-only RPC returning frozen pre-match model probabilities (for live/finished matches)
-- and pre-kickoff frequency probabilities (Bayesian + v2 scopes for all 7 markets) for any fixture.
-- Zero API-Football calls; zero changes to sc_board, scanner.scan(), bots, or existing tables.
-- Available to all authenticated accounts; consensus_v1 remains gated by scanner.has_access(uid, 'consensus').

create or replace function scanner.match_frequency_snapshot(target integer, cutoff timestamptz)
returns jsonb
language sql
stable
set search_path = ''
as $$
with fixture as (
  select g.id, g.lid, g.season, g.h, g.a, g.kick
  from public.sc_games g
  where g.id = target
),
past as materialized (
  select p.id, p.kick, p.h, p.a, p.hg, p.ag, f.h as target_h, f.a as target_a
  from fixture f
  join public.sc_games p
    on p.lid = f.lid
   and p.season = f.season
  where p.status = 'FT'
    and p.hg >= 0
    and p.ag >= 0
    and p.kick < least(cutoff, f.kick)
    and p.id <> f.id
),
expanded as (
  select p.id, p.kick, s.scope, s.flip, p.hg, p.ag,
    row_number() over (partition by s.scope order by p.kick desc, p.id desc) as rn
  from past p
  cross join lateral (
    values
      ('league', false, true),
      ('home_venue', false, p.h = p.target_h),
      ('away_venue', false, p.a = p.target_a),
      ('home_all', p.a = p.target_h, p.h = p.target_h or p.a = p.target_h),
      ('away_all', p.h = p.target_a, p.h = p.target_a or p.a = p.target_a)
  ) s(scope, flip, eligible)
  where eligible
),
periods as (
  select
    case when n = 0 then scope else scope || '_' || n end as scope,
    case when flip then ag else hg end as h,
    case when flip then hg else ag end as a
  from expanded
  cross join (values (0), (5), (10), (15)) t(n)
  where n = 0 or (scope <> 'league' and rn <= n)
),
agg as (
  select
    scope,
    count(*) as n,
    count(*) filter (where h > a) as w,
    count(*) filter (where h = a) as d,
    count(*) filter (where h < a) as l,
    count(*) filter (where h + a >= 3) as o,
    count(*) filter (where h > 0 and a > 0) as y
  from periods
  group by scope
)
select case when exists (select 1 from fixture) then
  jsonb_build_object(
    'version', 2,
    'at', (select least(cutoff, f.kick) from fixture f),
    'scopes', coalesce(
      (
        select jsonb_object_agg(
          scope,
          jsonb_build_object(
            'n', n,
            'counts', jsonb_build_object('1', w, 'X', d, '2', l, 'O', o, 'U', n - o, 'Y', y, 'N', n - y)
          )
        )
        from agg
      ),
      '{}'::jsonb
    )
  )
end
$$;
revoke all on function scanner.match_frequency_snapshot(integer, timestamptz) from public, anon, authenticated;

create or replace function scanner.match_prematch_snapshot(target integer, allow_consensus boolean default false)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  g record;
  cap_freq jsonb;
  cap_freq_at timestamptz;
  cap_quotes jsonb;
  cap_quotes_at timestamptz;
  cap_probs jsonb;
  freq_snap jsonb;
  freq_source text;
  freq_at timestamptz;
  freq_bayes jsonb;
  models_obj jsonb := '{}'::jsonb;
  prices_obj jsonb := '{}'::jsonb;
  prematch_at timestamptz;
begin
  select id, lid, season, kick, status, h, a
  into g
  from public.sc_games
  where id = target;

  if not found then
    return null;
  end if;

  -- Latest valid pre-kickoff capture (indexed by odds_latest_capture_idx).
  select c.quotes, c.finished, c.probabilities
  into cap_quotes, cap_quotes_at, cap_probs
  from scanner.odds_checks c
  where c.fid = g.id
    and c.kickoff = g.kick
    and c.error is null
    and c.finished is not null
    and c.finished < g.kick
  order by c.finished desc
  limit 1;

  -- Latest valid pre-kickoff frozen v2 frequency snapshot.
  select c.frequency_snapshot, c.finished
  into cap_freq, cap_freq_at
  from scanner.odds_checks c
  where c.fid = g.id
    and c.kickoff = g.kick
    and c.error is null
    and c.finished is not null
    and c.finished < g.kick
    and c.frequency_snapshot ->> 'version' = '2'
  order by c.finished desc
  limit 1;

  if cap_freq is not null then
    freq_snap := cap_freq;
    freq_source := 'captured';
    freq_at := cap_freq_at;
  else
    freq_snap := scanner.match_frequency_snapshot(g.id, least(now(), g.kick));
    freq_source := 'computed';
    freq_at := least(now(), g.kick);
  end if;

  freq_bayes := scanner.frequency_bayes_v1(freq_snap);

  -- For live or finished fixtures, also return frozen pre-kickoff model probabilities & prices.
  if g.status <> 'NS' or g.kick <= now() then
    with latest_rows as (
      select distinct on (h.model, h.market)
        h.model, h.market, h.prob, h.price, h.book, h.seen, h.observed, h.home_n, h.away_n
      from scanner.market_history h
      where h.fid = g.id
        and h.kick = g.kick
        and h.observed < g.kick
        and h.prob between 0 and 1
        and h.market in ('1', 'X', '2', 'O', 'U', 'Y', 'N')
        and h.model in (
          'geo_poisson_v1', 'force_poisson_v1', 'maher_poisson_v1',
          'dixon_coles_poisson_v1', 'cmp_poisson_v1', 'consensus_v1'
        )
        and (h.model <> 'consensus_v1' or coalesce(allow_consensus, false))
      order by h.model, h.market, h.observed desc
    ),
    by_model as (
      select
        model,
        jsonb_object_agg(market, prob) as probs,
        max(observed) as observed,
        max(home_n) as home_n,
        max(away_n) as away_n
      from latest_rows
      group by model
    ),
    fallback_prices as (
      select distinct on (market)
        market, price, book, seen
      from latest_rows
      where price > 1
      order by market, seen desc, observed desc
    )
    select
      coalesce(
        (
          select jsonb_object_agg(
            model,
            jsonb_build_object(
              'probs', probs,
              'observed', observed,
              'home_n', home_n,
              'away_n', away_n
            )
          )
          from by_model
        ),
        '{}'::jsonb
      ),
      (select max(observed) from by_model),
      coalesce(
        (
          select jsonb_object_agg(market, jsonb_build_array(price, book, seen))
          from fallback_prices
        ),
        '{}'::jsonb
      )
    into models_obj, prematch_at, prices_obj;

    -- Prefer latest pre-kickoff odds capture quotes when available.
    if jsonb_typeof(cap_quotes) = 'array' and jsonb_array_length(cap_quotes) > 0 then
      select coalesce(
        jsonb_object_agg(
          q.market,
          jsonb_build_array(q.price, q.book, cap_quotes_at)
        ),
        prices_obj
      )
      into prices_obj
      from (
        select distinct on (r.market)
          r.market, r.price, r.book
        from jsonb_to_recordset(cap_quotes) as r(market text, price numeric, book text)
        where r.market in ('1', 'X', '2', 'O', 'U', 'Y', 'N')
          and r.price > 1
        order by r.market, r.price desc
      ) q;
    end if;

    -- Legacy fallback: if geo_poisson_v1 was absent from market_history, use frozen capture probabilities.
    if not (models_obj ? 'geo_poisson_v1') and jsonb_typeof(cap_probs) = 'object' then
      models_obj := models_obj || jsonb_build_object(
        'geo_poisson_v1',
        jsonb_build_object('probs', cap_probs, 'observed', cap_quotes_at, 'home_n', null, 'away_n', null)
      );
      prematch_at := coalesce(prematch_at, cap_quotes_at);
    end if;
  end if;

  return jsonb_build_object(
    'fixture', g.id,
    'kickoff', g.kick,
    'status', g.status,
    'prematch_at', coalesce(prematch_at, cap_quotes_at),
    'models', models_obj,
    'prices', prices_obj,
    'frequency_source', freq_source,
    'frequency_at', freq_at,
    'frequency_bayes', freq_bayes,
    'frequency_snapshot', freq_snap
  );
end
$$;
revoke all on function scanner.match_prematch_snapshot(integer, boolean) from public, anon, authenticated;

create or replace function public.sc_match_prematch(target integer)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  uid uuid;
begin
  uid := scanner.verified_account();
  if uid is null then
    raise exception 'Denied' using errcode = '42501';
  end if;
  if target is null then
    return null;
  end if;
  return scanner.match_prematch_snapshot(target, scanner.has_access(uid, 'consensus'));
end
$$;
revoke all on function public.sc_match_prematch(integer) from public, anon;
grant execute on function public.sc_match_prematch(integer) to authenticated;

notify pgrst, 'reload schema';
