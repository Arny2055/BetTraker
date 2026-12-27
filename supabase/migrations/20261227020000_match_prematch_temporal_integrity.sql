-- #54: preserve genuine frozen captures; current-only frequency fallback.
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
  elsif g.status = 'NS' and now() < g.kick then
    -- Current observation: FT results visible now are known before the future kickoff.
    freq_snap := scanner.match_frequency_snapshot(g.id, now());
    freq_source := 'computed_current';
    freq_at := now();
  else
    -- A prior kickoff is not proof that its result was known at the historical cutoff.
    -- Do not reconstruct a frozen snapshot without a recorded pre-kickoff capture.
    freq_snap := null;
    freq_source := 'no_evidence';
    freq_at := null;
  end if;

  freq_bayes := case when freq_snap is not null then scanner.frequency_bayes_v1(freq_snap) end;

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

notify pgrst, 'reload schema';
