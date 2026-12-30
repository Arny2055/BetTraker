-- Issue #109: Pre-match Poisson venue windows (5 / 10 / 15 / current season) with strict temporal coherence.
-- Proposal artifact (Fase A). Do NOT apply to production without explicit owner authorization.
-- Preserves all existing bots (default poisson_window = 0 = current season), legacy signatures,
-- historical picks, market_history/R2 archive, permissions, API-Football budget (0 extra calls),
-- and the experimental Precision/Window Lab (#107/#108).

begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';

select pg_advisory_xact_lock(712092);
select pg_advisory_xact_lock(712093);

-- 1. Bot configuration column (default 0 = current season; existing bots unchanged).
alter table public.sc_bots
  add column if not exists poisson_window integer not null default 0;

alter table public.sc_bots
  drop constraint if exists sc_bots_poisson_window_check,
  add constraint sc_bots_poisson_window_check check (
    poisson_window in (0, 5, 10, 15)
    and (
      poisson_window = 0
      or model in (
        'geo_poisson_v1',
        'force_poisson_v1',
        'maher_poisson_v1',
        'dixon_coles_poisson_v1',
        'cmp_poisson_v1',
        'consensus_v1'
      )
    )
  );

grant select(poisson_window), insert(poisson_window), update(poisson_window)
  on public.sc_bots to authenticated;

-- 2. Partial composite indexes for fast chronological venue-window lookups (0 extra API calls).
create index if not exists sc_games_lid_ft_kick_idx
  on public.sc_games (lid, kick desc, id desc)
  where status = 'FT';

do $$
begin
  if to_regclass('scanner.prev_season_fixtures') is not null then
    execute 'create index if not exists prev_season_fixtures_lid_ft_kick_idx
      on scanner.prev_season_fixtures (lid, kick desc, id desc)
      where status = ''FT''';
  end if;
end $$;

-- 3. Deterministic history key & sample-size helpers.
create or replace function scanner.model_history_key(p_model text, p_window integer default 0)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when coalesce(p_window, 0) in (5, 10, 15)
     and p_model in (
       'geo_poisson_v1',
       'force_poisson_v1',
       'maher_poisson_v1',
       'dixon_coles_poisson_v1',
       'cmp_poisson_v1',
       'consensus_v1'
     )
    then p_model || ':w' || p_window::text
    else p_model
  end
$$;
revoke all on function scanner.model_history_key(text, integer) from public, anon, authenticated;

create or replace function scanner.model_min_samples(p_window integer default 0)
returns integer
language sql
immutable
set search_path = ''
as $$
  select case when coalesce(p_window, 0) in (5, 10, 15) then p_window else 4 end
$$;
revoke all on function scanner.model_min_samples(integer) from public, anon, authenticated;

-- 4. Strategy signatures: byte-identical legacy hashes when poisson_window = 0 (or absent),
-- strictly separated (:w5 / :w10 / :w15) when a rolling venue window is configured.
create or replace function scanner.ev_rules_signature(r jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select 'v2:' || md5(jsonb_build_object(
    'model',r->'model','bookmaker',r->'bookmaker','leagues',r->'leagues',
    'markets',r->'markets','pmin',r->'pmin','pmax',r->'pmax',
    'omin',r->'omin','omax',r->'omax','emin',r->'emin','emax',r->'emax',
    'mode',r->'mode','scan_mode',r->'scan_mode','scan_hours',r->'scan_hours',
    'frequency_rules',coalesce(r->'frequency_rules','{}'::jsonb)
  )::text)
  || case
       when coalesce(nullif(r->>'poisson_window','')::integer, 0) in (5, 10, 15)
       then ':w' || (r->>'poisson_window')
       else ''
     end
$$;
revoke all on function scanner.ev_rules_signature(jsonb) from public, anon, authenticated;

create or replace function scanner.copilot_strategy_signature(rules jsonb)
returns text
language sql
immutable
set search_path = ''
as $$
  select md5(jsonb_build_object(
    'leagues',rules->'leagues','markets',rules->'markets','pmin',rules->'pmin','pmax',rules->'pmax',
    'omin',rules->'omin','omax',rules->'omax','emin',rules->'emin','emax',rules->'emax',
    'mode',rules->'mode','scan_mode',rules->'scan_mode','scan_hours',rules->'scan_hours',
    'model',rules->'model','bookmaker',rules->'bookmaker','frequency_rules',coalesce(rules->'frequency_rules','{}'::jsonb)
  )::text)
  || case
       when coalesce(nullif(rules->>'poisson_window','')::integer, 0) in (5, 10, 15)
       then ':w' || (rules->>'poisson_window')
       else ''
     end
$$;
revoke all on function scanner.copilot_strategy_signature(jsonb) from public, anon, authenticated;

-- 5. Compact league-level parameter cache for rolling-window Maher / Dixon-Coles / CMP / Consensus.
-- Stores league parameters only (no N*(N-1) pair explosion; ~1.5 MB for 200 leagues x 3 windows).
create table if not exists scanner.poisson_window_fits (
  lid integer not null,
  season integer not null,
  win integer not null check (win in (5, 10, 15)),
  source_signature text,
  trained_at timestamptz not null,
  maher_status text not null,
  matches integer not null default 0,
  mu_home float8,
  mu_away float8,
  maher_params jsonb not null default '{}'::jsonb,
  dixon_status text not null default 'insufficient_maher',
  dixon_rho float8,
  dixon_trained_at timestamptz,
  cmp_status text not null default 'insufficient_maher',
  cmp_nu float8,
  cmp_trained_at timestamptz,
  consensus_weights jsonb,
  consensus_trained_at timestamptz,
  primary key (lid, season, win)
);
alter table scanner.poisson_window_fits enable row level security;
revoke all on scanner.poisson_window_fits from public, anon, authenticated;

-- 6. Strict chronologically filtered FT results across current + previous-season stores.
-- Excludes conflicting IDs across stores, duplicate FT calendar fixtures, and future/unconfirmed outcomes.
create or replace function scanner.window_training_games(p_lid integer, p_cutoff timestamptz)
returns table (
  id integer,
  season integer,
  kick timestamptz,
  h integer,
  a integer,
  hg integer,
  ag integer,
  known_at timestamptz
)
language plpgsql
stable
set search_path = ''
as $$
begin
  if to_regclass('scanner.prev_season_fixtures') is not null then
    return query
    with raw_union as materialized (
      select g.id, g.season, g.kick, g.status, g.h, g.a, g.hg, g.ag
      from public.sc_games g
      where g.lid = p_lid
      union
      select p.id, p.season, p.kick, p.status, p.h, p.a, p.hg, p.ag
      from scanner.prev_season_fixtures p
      where p.lid = p_lid
    ),
    conflict_ids as (
      select r.id from raw_union r group by r.id having count(*) > 1
    ),
    ft_clean as materialized (
      select r.id, r.season, r.kick, r.h, r.a, r.hg, r.ag
      from raw_union r
      where not exists (select 1 from conflict_ids c where c.id = r.id)
        and r.status = 'FT'
        and r.id > 0 and r.season is not null
        and r.h > 0 and r.a > 0 and r.h <> r.a
        and r.hg between 0 and 30 and r.ag between 0 and 30
        and r.kick <= p_cutoff - interval '90 minutes'
    ),
    dup_calendar as (
      select fc.season, fc.h, fc.a, fc.kick
      from ft_clean fc
      group by fc.season, fc.h, fc.a, fc.kick
      having count(*) > 1
    )
    select fc.id, fc.season, fc.kick, fc.h, fc.a, fc.hg, fc.ag, bt.known_at
    from ft_clean fc
    left join scanner.bt_results bt on bt.fid = fc.id
    where not exists (
      select 1 from dup_calendar dc
      where dc.season = fc.season and dc.h = fc.h and dc.a = fc.a and dc.kick = fc.kick
    )
    and (
      bt.fid is null
      or (
        (bt.kick, bt.hg, bt.ag) is not distinct from (fc.kick, fc.hg, fc.ag)
        and bt.known_at >= fc.kick
        and bt.known_at <= p_cutoff
      )
    );
  else
    return query
    with ft_clean as materialized (
      select g.id, g.season, g.kick, g.h, g.a, g.hg, g.ag
      from public.sc_games g
      where g.lid = p_lid
        and g.status = 'FT'
        and g.id > 0 and g.season is not null
        and g.h > 0 and g.a > 0 and g.h <> g.a
        and g.hg between 0 and 30 and g.ag between 0 and 30
        and g.kick <= p_cutoff - interval '90 minutes'
    ),
    dup_calendar as (
      select fc.season, fc.h, fc.a, fc.kick
      from ft_clean fc
      group by fc.season, fc.h, fc.a, fc.kick
      having count(*) > 1
    )
    select fc.id, fc.season, fc.kick, fc.h, fc.a, fc.hg, fc.ag, bt.known_at
    from ft_clean fc
    left join scanner.bt_results bt on bt.fid = fc.id
    where not exists (
      select 1 from dup_calendar dc
      where dc.season = fc.season and dc.h = fc.h and dc.a = fc.a and dc.kick = fc.kick
    )
    and (
      bt.fid is null
      or (
        (bt.kick, bt.hg, bt.ag) is not distinct from (fc.kick, fc.hg, fc.ag)
        and bt.known_at >= fc.kick
        and bt.known_at <= p_cutoff
      )
    );
  end if;
end
$$;
revoke all on function scanner.window_training_games(integer, timestamptz) from public, anon, authenticated;

-- 7. Fit rolling-window Maher, Dixon-Coles, and COM-Poisson parameters for one (lid, season, win).
-- Strictly uses each team's last p_win home games at home and last p_win away games away.
create or replace function scanner.fit_poisson_window(p_lid integer, p_season integer, p_win integer)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  fitted_at timestamptz := statement_timestamp();
  teams integer[];
  u_ids integer[];
  h_hi integer[]; h_ai integer[]; h_hg float8[]; h_ag float8[];
  a_hi integer[]; a_ai integer[]; a_hg float8[]; a_ag float8[];
  n integer := 0; m_home integer := 0; m_away integer := 0; m_union integer := 0;
  k integer; i integer; j integer; t integer; iter integer := 0;
  nh integer[]; na integer[];
  sh float8[]; sa float8[]; ch float8[]; ca float8[];
  ah float8[]; aa float8[]; dh float8[]; da float8[];
  den1 float8[]; den2 float8[];
  prev float8; dif float8; conv boolean := false;
  mh float8; ma float8; prior float8 := 3;
  src_sig text;
  v_maher_status text := 'insufficient_league_samples';
  v_params jsonb := '{}'::jsonb;
  v_dixon_status text := 'insufficient_maher';
  v_dixon_rho float8 := null;
  v_dixon_at timestamptz := null;
  v_cmp_status text := 'insufficient_maher';
  v_cmp_nu float8 := null;
  v_cmp_at timestamptz := null;
  -- Dixon-Coles locals
  max_lambda float8; max_product float8;
  d_lo float8; d_hi float8; d_mid float8; d_score float8;
  d_n int := 0; d_low_n int := 0; d_low_w float8 := 0;
  d_coeff float8[]; d_weights float8[];
  -- CMP locals
  c_obs int := 0; c_n int := 0; c_means float8[]; c_counts int[];
  c_target_v float8; c_pred_v float8;
  c_lo float8 := 0.65; c_hi float8 := 1.5; c_mid float8;
  eligible_teams int := 0;
begin
  if p_win not in (5, 10, 15) then
    raise exception 'Invalid poisson window: %', p_win using errcode = '22023';
  end if;

  with all_g as materialized (
    select * from scanner.window_training_games(p_lid, fitted_at)
  ),
  active_teams as (
    select distinct team from (
      select g.h as team from public.sc_games g where g.lid = p_lid and g.season = p_season and g.h > 0
      union
      select g.a as team from public.sc_games g where g.lid = p_lid and g.season = p_season and g.a > 0
    ) s
  ),
  home_ranked as (
    select g.*, row_number() over (partition by g.h order by g.kick desc, g.id desc) rn
    from all_g g
    where not exists (select 1 from active_teams) or g.h in (select team from active_teams)
  ),
  away_ranked as (
    select g.*, row_number() over (partition by g.a order by g.kick desc, g.id desc) rn
    from all_g g
    where not exists (select 1 from active_teams) or g.a in (select team from active_teams)
  ),
  home_win as materialized (select * from home_ranked where rn <= p_win),
  away_win as materialized (select * from away_ranked where rn <= p_win),
  union_win as materialized (
    select distinct id, kick, h, a, hg, ag from (
      select id, kick, h, a, hg, ag from home_win
      union all
      select id, kick, h, a, hg, ag from away_win
    ) u
  ),
  team_list as (
    select array_agg(team order by team) as teams from (
      select h as team from union_win
      union
      select a as team from union_win
    ) tset
  )
  select
    tl.teams,
    (select array_agg(x.id order by x.id) from union_win x),
    (select array_agg(array_position(tl.teams, x.h) order by x.id) from home_win x),
    (select array_agg(array_position(tl.teams, x.a) order by x.id) from home_win x),
    (select array_agg(x.hg::float8 order by x.id) from home_win x),
    (select array_agg(x.ag::float8 order by x.id) from home_win x),
    (select array_agg(array_position(tl.teams, x.h) order by x.id) from away_win x),
    (select array_agg(array_position(tl.teams, x.a) order by x.id) from away_win x),
    (select array_agg(x.hg::float8 order by x.id) from away_win x),
    (select array_agg(x.ag::float8 order by x.id) from away_win x),
    (select count(*)::integer from union_win),
    (select avg(x.hg)::float8 from union_win x),
    (select avg(x.ag)::float8 from union_win x),
    'vw-' || p_win::text || '-v1:' || md5(coalesce((
      select string_agg(x.id::text||':'||x.h::text||':'||x.a::text||':'||extract(epoch from x.kick)::text||':'||x.hg::text||':'||x.ag::text, ',' order by x.id)
      from union_win x
    ), ''))
  into teams, u_ids, h_hi, h_ai, h_hg, h_ag, a_hi, a_ai, a_hg, a_ag, m_union, mh, ma, src_sig
  from team_list tl;

  n := coalesce(cardinality(teams), 0);
  m_home := coalesce(cardinality(h_hi), 0);
  m_away := coalesce(cardinality(a_hi), 0);

  if n >= 4 and m_union >= greatest(20, least(40, n * 2)) and mh > 0 and ma > 0 then
    nh := array_fill(0, array[n]); na := array_fill(0, array[n]);
    sh := array_fill(0::float8, array[n]); sa := sh; ch := sh; ca := sh;
    ah := array_fill(1::float8, array[n]); aa := ah; dh := ah; da := ah;

    for k in 1..m_home loop
      i := h_hi[k];
      nh[i] := nh[i] + 1;
      sh[i] := sh[i] + h_hg[k];
      ch[i] := ch[i] + h_ag[k];
    end loop;
    for k in 1..m_away loop
      j := a_ai[k];
      na[j] := na[j] + 1;
      sa[j] := sa[j] + a_ag[k];
      ca[j] := ca[j] + a_hg[k];
    end loop;

    for iteration_no in 1..100 loop
      iter := iteration_no;
      dif := 0;
      den1 := array_fill(0::float8, array[n]);
      den2 := array_fill(0::float8, array[n]);
      for k in 1..m_home loop
        den1[h_hi[k]] := den1[h_hi[k]] + da[h_ai[k]];
      end loop;
      for k in 1..m_away loop
        den2[a_ai[k]] := den2[a_ai[k]] + dh[a_hi[k]];
      end loop;
      for t in 1..n loop
        prev := ah[t]; ah[t] := (sh[t] + prior * mh) / (mh * (den1[t] + prior)); dif := greatest(dif, abs(ln(ah[t] / prev)));
        prev := aa[t]; aa[t] := (sa[t] + prior * ma) / (ma * (den2[t] + prior)); dif := greatest(dif, abs(ln(aa[t] / prev)));
      end loop;
      den1 := array_fill(0::float8, array[n]);
      den2 := array_fill(0::float8, array[n]);
      for k in 1..m_home loop
        den1[h_hi[k]] := den1[h_hi[k]] + aa[h_ai[k]];
      end loop;
      for k in 1..m_away loop
        den2[a_ai[k]] := den2[a_ai[k]] + ah[a_hi[k]];
      end loop;
      for t in 1..n loop
        prev := dh[t]; dh[t] := (ch[t] + prior * ma) / (ma * (den1[t] + prior)); dif := greatest(dif, abs(ln(dh[t] / prev)));
        prev := da[t]; da[t] := (ca[t] + prior * mh) / (mh * (den2[t] + prior)); dif := greatest(dif, abs(ln(da[t] / prev)));
      end loop;
      if dif < 0.00001 then conv := true; exit; end if;
    end loop;

    if conv then
      select count(*)::int,
        coalesce(jsonb_object_agg(
          teams[s.i]::text,
          jsonb_build_array(nh[s.i], na[s.i], ah[s.i], aa[s.i], dh[s.i], da[s.i])
        ), '{}'::jsonb)
      into eligible_teams, v_params
      from generate_series(1, n) s(i);

      if exists (select 1 from generate_series(1, n) s(i) where nh[s.i] = p_win)
         and exists (select 1 from generate_series(1, n) s(i) where na[s.i] = p_win) then
        v_maher_status := 'ready';
      else
        v_maher_status := 'insufficient_team_samples';
      end if;
    else
      v_maher_status := 'not_converged';
    end if;
  end if;

  if v_maher_status = 'ready' then
    -- Fit Dixon-Coles rho on eligible window matchups (both teams meet exact p_win samples).
    select max(greatest(mh * ah[u.i] * da[v.j], ma * aa[v.j] * dh[u.i])),
           max((mh * ah[u.i] * da[v.j]) * (ma * aa[v.j] * dh[u.i]))
    into max_lambda, max_product
    from generate_series(1, n) u(i) cross join generate_series(1, n) v(j)
    where u.i <> v.j and nh[u.i] = p_win and na[v.j] = p_win;

    with union_games as materialized (
      select distinct on (g.id) g.id, g.kick, g.hg, g.ag,
        mh * ((v_params->g.h::text)->>2)::float8 * ((v_params->g.a::text)->>5)::float8 as home_lambda,
        ma * ((v_params->g.a::text)->>3)::float8 * ((v_params->g.h::text)->>4)::float8 as away_lambda,
        ((v_params->g.h::text)->>0)::int as home_n,
        ((v_params->g.a::text)->>1)::int as away_n
      from scanner.window_training_games(p_lid, fitted_at) g
      where g.id = any(u_ids)
        and v_params ? g.h::text and v_params ? g.a::text
        and ((v_params->g.h::text)->>0)::int = p_win
        and ((v_params->g.a::text)->>1)::int = p_win
      order by g.id
    ),
    obs as (
      select
        case
          when hg = 0 and ag = 0 then -home_lambda * away_lambda
          when hg = 0 and ag = 1 then home_lambda
          when hg = 1 and ag = 0 then away_lambda
          when hg = 1 and ag = 1 then -1::float8
          else null
        end as coeff,
        exp(-ln(2.0::float8) * extract(epoch from (fitted_at - kick)) / 86400 / 60)::float8 as wt
      from union_games
      where home_lambda > 0 and away_lambda > 0
    )
    select count(*)::int, count(o.coeff)::int, coalesce(sum(o.wt) filter (where o.coeff is not null), 0),
           array_agg(o.coeff) filter (where o.coeff is not null), array_agg(o.wt) filter (where o.coeff is not null)
    into d_n, d_low_n, d_low_w, d_coeff, d_weights
    from obs o;

    v_dixon_status := 'insufficient_low_score_samples';
    if d_n >= 30 and d_low_n >= 10 and d_low_w >= 6 and max_lambda > 0 and max_product > 0 then
      d_lo := greatest(-0.25, -0.95 / nullif(max_lambda, 0));
      d_hi := least(0.25, 0.95 / nullif(max_product, 0), 0.95);
      for step in 1..50 loop
        d_mid := (d_lo + d_hi) / 2;
        d_score := -d_mid / 0.01;
        for i in 1..d_low_n loop
          d_score := d_score + d_weights[i] * d_coeff[i] / (1 + d_coeff[i] * d_mid);
        end loop;
        if d_score > 0 then d_lo := d_mid; else d_hi := d_mid; end if;
        exit when d_hi - d_lo < 0.00000001;
      end loop;
      v_dixon_rho := (d_lo + d_hi) / 2;
      v_dixon_status := 'ready';
      v_dixon_at := fitted_at;
    end if;

    -- Fit COM-Poisson nu on eligible window matchups (requires scanner.cmp_variance).
    if to_regprocedure('scanner.cmp_variance(double precision,double precision)') is not null then
      with union_games as materialized (
        select distinct on (g.id) g.id, g.hg, g.ag,
          mh * ((v_params->g.h::text)->>2)::float8 * ((v_params->g.a::text)->>5)::float8 as home_lambda,
          ma * ((v_params->g.a::text)->>3)::float8 * ((v_params->g.h::text)->>4)::float8 as away_lambda,
          least(0.45, 1.0 / (p_win + 3) + 1.0 / (p_win + 3) + 1.0 / greatest(m_union, 1))::float8 as leverage
        from scanner.window_training_games(p_lid, fitted_at) g
        where g.id = any(u_ids)
          and v_params ? g.h::text and v_params ? g.a::text
          and ((v_params->g.h::text)->>0)::int = p_win
          and ((v_params->g.a::text)->>1)::int = p_win
        order by g.id
      ),
      observations as (
        select v.goals, v.mu, g.leverage
        from union_games g
        cross join lateral (values (g.hg, g.home_lambda), (g.ag, g.away_lambda)) v(goals, mu)
        where v.mu > 0
      ),
      bins as (
        select round(mu * 4) as bin, avg(mu)::float8 as mu, count(*)::int as n,
          sum((goals - mu) * (goals - mu) / (1 - leverage))::float8 as sse
        from observations
        group by round(mu * 4)
      )
      select coalesce(sum(b.n), 0)::int,
        array_agg(b.mu order by b.bin),
        array_agg(b.n order by b.bin),
        (sum(b.sse) + 80 * sum(b.mu * b.n) / nullif(sum(b.n), 0)) / (sum(b.n) + 80)
      into c_obs, c_means, c_counts, c_target_v
      from bins b;

      c_n := c_obs / 2;
      v_cmp_status := 'insufficient_samples';
      if c_n >= 30 and c_target_v is not null then
        for step in 1..15 loop
          c_mid := (c_lo + c_hi) / 2;
          c_pred_v := 0;
          for i in 1..array_length(c_means, 1) loop
            c_pred_v := c_pred_v + c_counts[i] * scanner.cmp_variance(c_means[i], c_mid);
          end loop;
          if c_pred_v is null then exit; end if;
          if c_pred_v / c_obs > c_target_v then c_lo := c_mid; else c_hi := c_mid; end if;
        end loop;
        if c_pred_v is not null then
          v_cmp_nu := (c_lo + c_hi) / 2;
          v_cmp_status := 'ready';
          v_cmp_at := fitted_at;
        end if;
      end if;
    end if;
  end if;

  insert into scanner.poisson_window_fits (
    lid, season, win, source_signature, trained_at,
    maher_status, matches, mu_home, mu_away, maher_params,
    dixon_status, dixon_rho, dixon_trained_at,
    cmp_status, cmp_nu, cmp_trained_at,
    consensus_weights, consensus_trained_at
  )
  values (
    p_lid, p_season, p_win, src_sig, fitted_at,
    v_maher_status, m_union, mh, ma, v_params,
    v_dixon_status, v_dixon_rho, v_dixon_at,
    v_cmp_status, v_cmp_nu, v_cmp_at,
    jsonb_build_object(
      '1X2', scanner.consensus_fit(0, null),
      'OU',  scanner.consensus_fit(0, null),
      'BTTS',scanner.consensus_fit(0, null)
    ),
    fitted_at
  )
  on conflict (lid, season, win) do update set
    source_signature = excluded.source_signature,
    trained_at = excluded.trained_at,
    maher_status = excluded.maher_status,
    matches = excluded.matches,
    mu_home = excluded.mu_home,
    mu_away = excluded.mu_away,
    maher_params = excluded.maher_params,
    dixon_status = excluded.dixon_status,
    dixon_rho = excluded.dixon_rho,
    dixon_trained_at = excluded.dixon_trained_at,
    cmp_status = excluded.cmp_status,
    cmp_nu = excluded.cmp_nu,
    cmp_trained_at = excluded.cmp_trained_at,
    consensus_weights = coalesce(scanner.poisson_window_fits.consensus_weights, excluded.consensus_weights),
    consensus_trained_at = coalesce(scanner.poisson_window_fits.consensus_trained_at, excluded.consensus_trained_at);

  return eligible_teams;
end
$$;
revoke all on function scanner.fit_poisson_window(integer, integer, integer) from public, anon, authenticated;

-- 8. Refresh rolling-window fits ONLY for windows actively configured on non-deleted bots.
create or replace function scanner.refresh_poisson_windows(p_limit integer default 10)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  r record;
  done int := 0;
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
    )
    select l.id as lid, l.season, w.win
    from public.sc_leagues l
    cross join active_wins w
    left join scanner.poisson_window_fits f
      on f.lid = l.id and f.season = l.season and f.win = w.win
    where l.active and l.loaded is not null
      and (f.trained_at is null or f.trained_at < l.loaded)
    order by f.trained_at nulls first, l.rank, w.win
    limit least(greatest(coalesce(p_limit, 10), 1), 30)
  loop
    perform scanner.fit_poisson_window(r.lid, r.season, r.win);
    done := done + 1;
  end loop;
  return jsonb_build_object('fitted', done);
end
$$;
revoke all on function scanner.refresh_poisson_windows(integer) from public, anon, authenticated;

-- 9. Refresh rolling-window consensus weights strictly from same-window captured odds_checks snapshots.
create or replace function scanner.refresh_consensus_windows()
returns integer
language plpgsql
set search_path = ''
as $$
declare
  w integer;
  wkey text;
  total_updated integer := 0;
  n_upd integer := 0;
begin
  if not pg_try_advisory_xact_lock(728198) then
    return 0;
  end if;
  for w in
    select distinct b.poisson_window
    from public.sc_bots b
    where b.deleted_at is null and b.poisson_window in (5, 10, 15) and b.model = 'consensus_v1'
  loop
    wkey := 'w' || w::text;
    with snapshots as materialized (
      select distinct on (g.id) g.id, g.lid, g.season, g.hg, g.ag,
        array[
          c.model_snapshot#>array['windows',wkey,'geo_poisson_v1','probabilities'],
          c.model_snapshot#>array['windows',wkey,'force_poisson_v1','probabilities'],
          c.model_snapshot#>array['windows',wkey,'maher_poisson_v1','probabilities'],
          c.model_snapshot#>array['windows',wkey,'dixon_coles_poisson_v1','probabilities'],
          c.model_snapshot#>array['windows',wkey,'cmp_poisson_v1','probabilities']
        ] as ps
      from scanner.odds_checks c
      join scanner.training_games g on g.id = c.fid and g.kick = c.kickoff
      join public.sc_leagues l on l.id = g.lid and l.active and l.season = g.season
      where g.status = 'FT' and g.hg >= 0 and g.ag >= 0 and g.kick < now()
        and c.finished < g.kick and c.error is null
        and (c.model_snapshot->>'at')::timestamptz < g.kick
        and (c.model_snapshot->>'season')::int = g.season
        and (c.model_snapshot->>'home')::int = g.h
        and (c.model_snapshot->>'away')::int = g.a
        and scanner.valid_market_probabilities(c.model_snapshot#>array['windows',wkey,'geo_poisson_v1','probabilities'])
        and scanner.valid_market_probabilities(c.model_snapshot#>array['windows',wkey,'force_poisson_v1','probabilities'])
        and scanner.valid_market_probabilities(c.model_snapshot#>array['windows',wkey,'maher_poisson_v1','probabilities'])
        and scanner.valid_market_probabilities(c.model_snapshot#>array['windows',wkey,'dixon_coles_poisson_v1','probabilities'])
        and scanner.valid_market_probabilities(c.model_snapshot#>array['windows',wkey,'cmp_poisson_v1','probabilities'])
      order by g.id, c.finished desc, c.minutes_before
    ),
    scores as (
      select s.lid, s.season, s.id, f.family, m.i,
        -ln(greatest(0.000001, least(1, (m.p->>f.outcome)::float8))) as loss
      from snapshots s
      cross join lateral unnest(s.ps) with ordinality m(p, i)
      cross join lateral (values
        ('1X2', case when hg > ag then '1' when hg = ag then 'X' else '2' end),
        ('OU',  case when hg + ag >= 3 then 'O' else 'U' end),
        ('BTTS',case when hg > 0 and ag > 0 then 'Y' else 'N' end)
      ) f(family, outcome)
    ),
    per_model as (
      select lid, season, family, i, count(*)::int as n, avg(loss) as loss
      from scores group by lid, season, family, i
    ),
    grouped as (
      select lid, season, family, min(n) as n, array_agg(loss order by i) as losses
      from per_model group by lid, season, family
      having count(*) = 5 and min(n) = max(n)
    ),
    next_weights as (
      select l.id as lid, l.season,
        jsonb_object_agg(f.family, scanner.consensus_fit(coalesce(g.n, 0), g.losses)) as weights
      from public.sc_leagues l
      cross join (values ('1X2'), ('OU'), ('BTTS')) f(family)
      left join grouped g on g.lid = l.id and g.season = l.season and g.family = f.family
      where l.active and l.season is not null
      group by l.id, l.season
    )
    update scanner.poisson_window_fits pf
    set consensus_weights = nw.weights,
        consensus_trained_at = now()
    from next_weights nw
    where pf.lid = nw.lid and pf.season = nw.season and pf.win = w
      and pf.consensus_weights is distinct from nw.weights;

    get diagnostics n_upd = row_count;
    total_updated := total_updated + n_upd;
  end loop;
  return total_updated;
end
$$;
revoke all on function scanner.refresh_consensus_windows() from public, anon, authenticated;

-- 10. Single shared prediction function for rolling venue windows (5 / 10 / 15).
-- Used identically by scanner.scan_poisson_windows(), scanner.freeze_model(), and public.sc_bot_possibles().
-- STRICT sample enforcement: requires exact home_n = p_win and away_n = p_win; NEVER falls back to season.
create or replace function scanner.poisson_window_fixture(
  p_lid integer,
  p_season integer,
  p_h integer,
  p_a integer,
  p_kick timestamptz,
  p_win integer,
  p_cutoff timestamptz default now()
)
returns table (
  home_n integer,
  away_n integer,
  geo_home float8,
  geo_away float8,
  geo_probs jsonb,
  force_home float8,
  force_away float8,
  force_probs jsonb,
  mu_home float8,
  mu_away float8,
  maher_home float8,
  maher_away float8,
  maher_probs jsonb,
  maher_home_n integer,
  maher_away_n integer,
  maher_trained_at timestamptz,
  dixon_probs jsonb,
  dixon_rho float8,
  dixon_trained_at timestamptz,
  cmp_probs jsonb,
  cmp_nu float8,
  cmp_trained_at timestamptz,
  consensus_probs jsonb,
  consensus_weights jsonb,
  consensus_trained_at timestamptz
)
language plpgsql
stable
set search_path = ''
as $$
declare
  eff_cut timestamptz := least(p_kick, p_cutoff);
  v_hn int := 0; v_an int := 0;
  v_hf float8; v_hc float8; v_af float8; v_ac float8;
  v_lg_n int := 0; v_mu_h float8; v_mu_a float8;
  v_gx float8; v_gy float8; v_gp jsonb := null;
  v_fx float8; v_fy float8; v_fp jsonb := null;
  f scanner.poisson_window_fits%rowtype;
  v_hp jsonb; v_ap jsonb;
  v_mhn int := null; v_man int := null;
  v_mx float8 := null; v_my float8 := null; v_mp jsonb := null; v_mt timestamptz := null;
  v_dp jsonb := null; v_dr float8 := null; v_dt timestamptz := null;
  v_cp jsonb := null; v_cn float8 := null; v_ct timestamptz := null;
  v_cons jsonb := null; v_cw jsonb := null; v_cwt timestamptz := null;
begin
  if p_win not in (5, 10, 15) then
    return;
  end if;

  with eligible as materialized (
    select * from scanner.window_training_games(p_lid, eff_cut)
  ),
  active_teams as (
    select distinct team from (
      select g.h as team from public.sc_games g where g.lid = p_lid and g.season = p_season and g.h > 0
      union
      select g.a as team from public.sc_games g where g.lid = p_lid and g.season = p_season and g.a > 0
    ) s
  ),
  hh as (
    select count(*)::int as n, avg(hg)::float8 as gf, avg(ag)::float8 as gc
    from (
      select hg, ag from eligible where h = p_h order by kick desc, id desc limit p_win
    ) s
  ),
  aa as (
    select count(*)::int as n, avg(ag)::float8 as gf, avg(hg)::float8 as gc
    from (
      select hg, ag from eligible where a = p_a order by kick desc, id desc limit p_win
    ) s
  ),
  lg_pool as (
    select distinct id, hg, ag from (
      select id, hg, ag from (
        select id, hg, ag, row_number() over (partition by h order by kick desc, id desc) rn
        from eligible
        where not exists (select 1 from active_teams) or h in (select team from active_teams)
      ) r1 where rn <= p_win
      union all
      select id, hg, ag from (
        select id, hg, ag, row_number() over (partition by a order by kick desc, id desc) rn
        from eligible
        where not exists (select 1 from active_teams) or a in (select team from active_teams)
      ) r2 where rn <= p_win
    ) u
  ),
  lg as (
    select count(*)::int as n, avg(hg)::float8 as mh, avg(ag)::float8 as ma from lg_pool
  )
  select hh.n, hh.gf, hh.gc, aa.n, aa.gf, aa.gc, lg.n, lg.mh, lg.ma
  into v_hn, v_hf, v_hc, v_an, v_af, v_ac, v_lg_n, v_mu_h, v_mu_a
  from hh, aa, lg;

  -- Exact venue sample requirement (no silent substitution when < p_win).
  if v_hn = p_win and v_an = p_win then
    v_gx := sqrt(v_hf * v_ac);
    v_gy := sqrt(v_af * v_hc);
    if v_gx >= 0 and v_gy >= 0 and v_gx <= 100 and v_gy <= 100 then
      v_gp := public.sc_poisson(v_gx, v_gy);
    end if;
    if v_lg_n >= 20 and v_mu_h > 0 and v_mu_a > 0 then
      v_fx := (v_hf * v_ac) / v_mu_h;
      v_fy := (v_af * v_hc) / v_mu_a;
      if v_fx >= 0 and v_fy >= 0 and v_fx <= 100 and v_fy <= 100 then
        v_fp := public.sc_poisson(v_fx, v_fy);
      end if;
    end if;
  end if;

  select * into f
  from scanner.poisson_window_fits pf
  where pf.lid = p_lid and pf.season = p_season and pf.win = p_win;

  if found and f.maher_status = 'ready' and f.trained_at < p_kick and f.trained_at <= eff_cut then
    v_hp := f.maher_params -> p_h::text;
    v_ap := f.maher_params -> p_a::text;
    if v_hp is not null and v_ap is not null then
      v_mhn := (v_hp->>0)::int;
      v_man := (v_ap->>1)::int;
      if v_mhn = p_win and v_man = p_win and f.mu_home > 0 and f.mu_away > 0 then
        v_mx := f.mu_home * (v_hp->>2)::float8 * (v_ap->>5)::float8;
        v_my := f.mu_away * (v_ap->>3)::float8 * (v_hp->>4)::float8;
        if v_mx > 0 and v_my > 0 and v_mx <= 100 and v_my <= 100 then
          v_mp := public.sc_poisson(v_mx, v_my);
          v_mt := f.trained_at;
        end if;
      end if;
    end if;

    if v_mp is not null and f.dixon_status = 'ready' and f.dixon_rho is not null
       and f.dixon_trained_at is not null and f.dixon_trained_at < p_kick and f.dixon_trained_at <= eff_cut then
      v_dp := scanner.dixon_probabilities(v_mp, v_mx, v_my, f.dixon_rho);
      if v_dp is not null then
        v_dr := f.dixon_rho;
        v_dt := f.dixon_trained_at;
      end if;
    end if;

    if v_mp is not null and f.cmp_status = 'ready' and f.cmp_nu is not null
       and f.cmp_trained_at is not null and f.cmp_trained_at < p_kick and f.cmp_trained_at <= eff_cut
       and to_regprocedure('scanner.cmp_market_probs(double precision,double precision,double precision)') is not null then
      v_cp := scanner.cmp_market_probs(v_mx, v_my, f.cmp_nu);
      if v_cp is not null then
        v_cn := f.cmp_nu;
        v_ct := f.cmp_trained_at;
      end if;
    end if;

    if v_gp is not null and v_fp is not null and v_mp is not null and v_dp is not null and v_cp is not null
       and f.consensus_weights is not null and f.consensus_trained_at is not null
       and f.consensus_trained_at < p_kick and f.consensus_trained_at <= eff_cut then
      v_cons := public.sc_consensus_probs(v_gp, v_fp, v_mp, v_dp, v_cp, f.consensus_weights);
      if v_cons is not null then
        v_cw := f.consensus_weights;
        v_cwt := f.consensus_trained_at;
      end if;
    end if;
  end if;

  return query select
    v_hn, v_an,
    v_gx, v_gy, v_gp,
    v_fx, v_fy, v_fp,
    v_mu_h, v_mu_a,
    v_mx, v_my, v_mp, v_mhn, v_man, v_mt,
    v_dp, v_dr, v_dt,
    v_cp, v_cn, v_ct,
    v_cons, v_cw, v_cwt;
end
$$;
revoke all on function scanner.poisson_window_fixture(integer, integer, integer, integer, timestamptz, integer, timestamptz) from public, anon, authenticated;

-- 11. Dedicated scanner routine for rolling-window bots (5 / 10 / 15).
-- Leaves the existing season (poisson_window = 0) scanner path untouched while guaranteeing
-- identical quote hygiene, frequency rules, league scope, EV/band filters, history keys, and alerts.
create or replace function scanner.scan_poisson_windows(p_as_of timestamptz default now())
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.sc_bots b
    where b.deleted_at is null and b.poisson_window in (5, 10, 15)
  ) then
    return;
  end if;

  with active_win_models as materialized (
    select distinct b.poisson_window as win, m.engine
    from public.sc_bots b
    cross join lateral (
      select unnest(
        case
          when b.model = 'consensus_v1' then array['geo_poisson_v1','force_poisson_v1','maher_poisson_v1','dixon_coles_poisson_v1','cmp_poisson_v1','consensus_v1']
          else array[b.model]
        end
      ) as engine
    ) m
    where b.deleted_at is null and b.poisson_window in (5, 10, 15)
  ),
  active_wins as materialized (
    select distinct win from active_win_models
  ),
  active_leagues as materialized (
    select distinct b.poisson_window as win, unnest(b.leagues) as lid
    from public.sc_bots b
    where b.deleted_at is null and b.poisson_window in (5, 10, 15)
  ),
  authorized_bots as materialized (
    select * from public.sc_bots b
    where b.active and b.deleted_at is null
      and b.poisson_window in (5, 10, 15)
      and scanner.bot_access_ok(b)
  ),
  selected_houses as materialized (
    select distinct bookmaker from authorized_bots where bookmaker is not null
  ),
  recent_checks as materialized (
    select c.fid, c.kickoff, c.minutes_before, c.finished
    from scanner.odds_checks c
    where c.error is null and c.finished <= p_as_of
      and (c.evaluated_at is null or c.evaluated_at = p_as_of)
      and c.minutes_before in (2880, 1440, 720, 360, 180, 60, 5)
      and c.target <= p_as_of and c.target >= p_as_of - interval '10 minutes'
      and c.requested >= c.target and c.finished >= c.requested
  ),
  fixtures as materialized (
    select g.id, g.lid, g.season, g.h, g.a, g.kick, w.win, wf.*
    from public.sc_games g
    join public.sc_leagues l on l.id = g.lid and l.season = g.season and l.active
    join active_leagues al on al.lid = g.lid
    join active_wins w on w.win = al.win
    cross join lateral scanner.poisson_window_fixture(g.lid, g.season, g.h, g.a, g.kick, w.win, p_as_of) wf
    where g.status = 'NS' and g.kick > p_as_of and g.kick <= p_as_of + interval '48 hours'
  ),
  quotes as materialized (
    select g.id, g.lid, g.kick, g.win, p.market, p.price, p.book, p.seen,
      m.engine, scanner.model_history_key(m.engine, g.win) as hist_model,
      (m.pr->>p.market)::numeric as prob,
      case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end as family,
      c.frequency_snapshot,
      m.hn, m.an, null::text as selected_house
    from fixtures g
    join public.sc_prices p on p.fid = g.id
    join lateral (
      select s.frequency_snapshot from scanner.odds_checks s
      where s.fid = g.id and s.kickoff = g.kick and s.finished = p.seen and s.error is null
        and scanner.odds_source_usable(s.provider_checked, s.provider_updated_at, s.finished, p_as_of)
        and scanner.book_price(s.book_prices, s.quotes, p.book, p.market) = p.price
      limit 1
    ) c on true
    cross join lateral (values
      ('geo_poisson_v1',         g.geo_probs,       g.home_n,       g.away_n),
      ('force_poisson_v1',       g.force_probs,     g.home_n,       g.away_n),
      ('maher_poisson_v1',       g.maher_probs,     g.maher_home_n, g.maher_away_n),
      ('dixon_coles_poisson_v1', g.dixon_probs,     g.maher_home_n, g.maher_away_n),
      ('cmp_poisson_v1',         g.cmp_probs,       g.maher_home_n, g.maher_away_n),
      ('consensus_v1',           g.consensus_probs, g.maher_home_n, g.maher_away_n)
    ) m(engine, pr, hn, an)
    join active_win_models awm on awm.win = g.win and awm.engine = m.engine
    where p.seen > p_as_of - interval '6 hours' and p.seen <= p_as_of
      and p.price > 1 and m.pr is not null and m.hn = g.win and m.an = g.win
  ),
  house_quotes as materialized (
    select g.id, g.lid, g.kick, g.win, p.market, p.price, sh.bookmaker as book, c.finished as seen,
      m.engine, scanner.model_history_key(m.engine, g.win) as hist_model,
      (m.pr->>p.market)::numeric as prob,
      case when p.market in ('1','X','2') then 1 when p.market in ('O','U') then 2 else 3 end as family,
      c.frequency_snapshot,
      m.hn, m.an, sh.bookmaker as selected_house
    from fixtures g
    cross join lateral (
      select s.finished, s.book_prices, s.frequency_snapshot, s.provider_checked, s.provider_updated_at
      from scanner.odds_checks s
      where s.fid = g.id and s.kickoff = g.kick and s.error is null
        and s.finished > p_as_of - interval '6 hours' and s.finished <= p_as_of
      order by s.finished desc, s.minutes_before asc limit 1
    ) c
    cross join selected_houses sh
    cross join lateral (
      select key as market, value::numeric as price
      from jsonb_each_text(c.book_prices -> sh.bookmaker)
      where key in ('1','X','2','O','U','Y','N') and value::numeric > 1
    ) p
    cross join lateral (values
      ('geo_poisson_v1',         g.geo_probs,       g.home_n,       g.away_n),
      ('force_poisson_v1',       g.force_probs,     g.home_n,       g.away_n),
      ('maher_poisson_v1',       g.maher_probs,     g.maher_home_n, g.maher_away_n),
      ('dixon_coles_poisson_v1', g.dixon_probs,     g.maher_home_n, g.maher_away_n),
      ('cmp_poisson_v1',         g.cmp_probs,       g.maher_home_n, g.maher_away_n),
      ('consensus_v1',           g.consensus_probs, g.maher_home_n, g.maher_away_n)
    ) m(engine, pr, hn, an)
    join active_win_models awm on awm.win = g.win and awm.engine = m.engine
    where scanner.odds_source_usable(c.provider_checked, c.provider_updated_at, c.finished, p_as_of)
      and m.pr is not null and m.hn = g.win and m.an = g.win
  ),
  all_quotes as (
    select * from quotes
    union all
    select * from house_quotes
  ),
  ranked as (
    select *,
      min(price) over w as lo,
      max(price) over w as hi,
      count(*) over w as cnt,
      100 * (price * prob - 1) as ev
    from all_quotes
    window w as (partition by id, family, hist_model, selected_house)
  ),
  history_write as (
    insert into scanner.market_history (
      fid, lid, kick, market, price, book, seen, prob, lo, hi, cnt,
      observed, slot, in_window, model, home_n, away_n, frequency_snapshot
    )
    select r.id, r.lid, r.kick, r.market, r.price, r.book, r.seen, r.prob, r.lo, r.hi, r.cnt,
      p_as_of, c.minutes_before,
      r.kick between p_as_of + interval '5 minutes' and p_as_of + interval '24 hours',
      r.hist_model, r.hn, r.an, r.frequency_snapshot
    from ranked r
    left join recent_checks c on c.fid = r.id and c.kickoff = r.kick and c.finished = r.seen
    left join lateral (
      select h.* from scanner.market_history h
      where h.fid = r.id and h.kick = r.kick and h.market = r.market and h.model = r.hist_model
      order by h.observed desc limit 1
    ) prev on true
    where r.selected_house is null and r.seen <= p_as_of
      and (
        prev.fid is null or c.fid is not null or
        (prev.seen, prev.price, prev.book, prev.prob, prev.lo, prev.hi, prev.cnt, prev.frequency_snapshot, prev.in_window)
        is distinct from
        (r.seen, r.price, r.book, r.prob, r.lo, r.hi, r.cnt, r.frequency_snapshot, r.kick between p_as_of + interval '5 minutes' and p_as_of + interval '24 hours')
      )
    on conflict do nothing
  ),
  eligible as materialized (
    select b.id as bot, r.id as fid, r.market, r.price, r.book, r.prob, r.ev, r.seen,
      to_jsonb(b) - 'owner' - array['freq_over_min','freq_over_max','freq_under_min','freq_under_max','freq_yes_min','freq_yes_max','freq_no_min','freq_no_max']::text[]
        || jsonb_build_object('home_n', r.hn, 'away_n', r.an, 'poisson_window', b.poisson_window, 'window_version', 'venue-window-v1')
        || case
             when r.engine = 'consensus_v1' then jsonb_build_object('weights', src.consensus_weights, 'trained_at', src.consensus_trained_at)
             when r.engine = 'cmp_poisson_v1' then jsonb_build_object('nu', src.cmp_nu, 'trained_at', src.cmp_trained_at)
             when r.engine = 'dixon_coles_poisson_v1' then jsonb_build_object('rho', src.dixon_rho, 'trained_at', src.dixon_trained_at)
             else '{}'::jsonb
           end
        || case
             when b.frequency_rules ? r.market then jsonb_build_object('frequency_snapshot', r.frequency_snapshot)
             else '{}'::jsonb
           end as rules,
      b.owner, b.telegram_muted, r.kick, r.engine
    from ranked r
    join fixtures src on src.id = r.id and src.win = r.win
    join authorized_bots b
      on b.bookmaker is not distinct from r.selected_house
     and b.model = r.engine
     and b.poisson_window = r.win
     and r.lid = any(b.leagues)
     and not (r.lid = any(b.muted_leagues))
     and r.market = any(b.markets)
    left join scanner.bt_league_scope bt_scope on bt_scope.bot = b.id
    where (bt_scope.selection is null or coalesce((bt_scope.selection->r.market) @> to_jsonb(array[r.lid]), false))
      and (
        b.scan_mode = 'continuous48'
        or (b.scan_mode = 'window24' and r.kick between p_as_of + interval '5 minutes' and p_as_of + interval '24 hours')
        or (b.scan_mode = 'hours' and exists (
          select 1 from recent_checks c
          where c.fid = r.id and c.kickoff = r.kick and c.finished = r.seen
            and c.minutes_before = any(scanner.scan_hours_slots(b.scan_hours))
        ))
      )
      and r.prob * 100 between b.pmin and b.pmax
      and r.ev between b.emin and b.emax
      and r.price between b.omin and b.omax
      and scanner.frequency_pass_v2(b.frequency_rules, r.market, r.frequency_snapshot)
      and (b.mode = 'all' or (r.cnt = case when r.family = 1 then 3 else 2 end
        and ((b.mode in ('min','both') and r.price = r.lo) or (b.mode in ('max','both') and r.price = r.hi))))
  ),
  recorded as (
    insert into public.sc_picks (bot, fid, market, price, book, prob, ev, seen, rules, entry_kick)
    select bot, fid, market, price, book, prob, ev, seen, rules, kick
    from eligible
    on conflict do nothing
    returning bot, fid, market, entry_kick
  )
  insert into scanner.alerts (bot, fid, market, price, book, prob, ev, seen, kick, model)
  select e.bot, e.fid, e.market, e.price, e.book, e.prob, e.ev, e.seen, e.kick, e.engine
  from eligible e
  join recorded new_pick on (new_pick.bot, new_pick.fid, new_pick.market, new_pick.entry_kick) = (e.bot, e.fid, e.market, e.kick)
  join scanner.telegram_links s on s.account_id = e.owner
  where not e.telegram_muted
    and not exists (
      select 1 from public.sc_picks p
      where p.bot = e.bot and p.fid = e.fid and p.market = e.market
        and p.entry_kick = e.kick and p.rules->>'telegram_muted' = 'true'
    )
  on conflict do nothing;
end
$$;
revoke all on function scanner.scan_poisson_windows(timestamptz) from public, anon, authenticated;

-- 11b. Separate auto-mute league yield history strictly by poisson_window so changing window never mixes picks.
create or replace function scanner.yield_silent(b public.sc_bots, l integer, m text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select case when not b.auto_mute then false else
  (select case when count(*) < b.mute_sample then b.mute_wait else sum(p.profit) * 100 < b.mute_yield * count(*) end
   from public.sc_picks p join public.sc_games g on g.id = p.fid
   where p.bot = b.id and g.lid = l and p.rules->>'model' = m
     and coalesce(nullif(p.rules->>'poisson_window', '')::integer, 0) = coalesce(b.poisson_window, 0)
     and p.eval_state = 'eligible' and p.profit <> 0) end
$$;
revoke all on function scanner.yield_silent(public.sc_bots, integer, text) from public, anon, authenticated;

-- 12. Hook scanner.freeze_model() to include configured window snapshots (only when active bots use 5/10/15).
create or replace function scanner.freeze_model()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  win_map jsonb := '{}'::jsonb;
  w integer;
  wf record;
  g_row record;
begin
  if new.kickoff > now() then
    select b.probs, jsonb_build_object(
      'engine','geo_poisson_v1','at',now(),'data_policy','ft90-v1',
      'maher_source_signature',(select m.source_signature from scanner.maher_fits m where m.lid=b.lid and m.season=b.season),
      'home_lambda',b.x,'away_lambda',b.y,'home_n',b.hn,'away_n',b.an,'home',b.h,'away',b.a,'lid',b.lid,'season',b.season,
      'force_poisson_v1',jsonb_build_object('home_lambda',b.force_home,'away_lambda',b.force_away,'mu_home',b.mu_home,'mu_away',b.mu_away,'probabilities',b.force_probs),
      'maher_poisson_v1',jsonb_build_object('home_lambda',b.maher_home,'away_lambda',b.maher_away,'home_n',b.maher_home_n,'away_n',b.maher_away_n,'trained_at',b.maher_trained_at,'probabilities',b.maher_probs),
      'dixon_coles_poisson_v1',jsonb_build_object('home_lambda',b.dixon_home,'away_lambda',b.dixon_away,'home_n',b.dixon_home_n,'away_n',b.dixon_away_n,'rho',b.dixon_rho,'trained_at',b.dixon_trained_at,'source_maher_at',b.dixon_source_maher_at,'probabilities',b.dixon_probs),
      'cmp_poisson_v1',jsonb_build_object('home_mean',b.cmp_home,'away_mean',b.cmp_away,'home_n',b.cmp_home_n,'away_n',b.cmp_away_n,'nu',b.cmp_nu,'trained_at',b.cmp_trained_at,'source_maher_at',b.cmp_source_maher_at,'probabilities',b.cmp_probs),
      'consensus_v1',jsonb_build_object('probabilities',b.consensus_probs,'weights',b.consensus_weights,'trained_at',b.consensus_trained_at)
    )
    into new.probabilities, new.model_snapshot
    from public.sc_board b where b.id = new.fid and b.status = 'NS' and b.kick = new.kickoff;

    if new.model_snapshot is not null and exists (
      select 1 from public.sc_bots sb where sb.deleted_at is null and sb.poisson_window in (5, 10, 15)
    ) then
      select id, lid, season, h, a, kick into g_row
      from public.sc_games where id = new.fid and status = 'NS' and kick = new.kickoff;
      if found then
        for w in
          select distinct sb.poisson_window from public.sc_bots sb
          where sb.deleted_at is null and sb.poisson_window in (5, 10, 15)
            and g_row.lid = any(sb.leagues)
          order by 1
        loop
          select * into wf from scanner.poisson_window_fixture(g_row.lid, g_row.season, g_row.h, g_row.a, g_row.kick, w, now());
          if found then
            win_map := win_map || jsonb_build_object(
              'w' || w::text,
              jsonb_build_object(
                'window', w, 'window_version', 'venue-window-v1',
                'home_n', wf.home_n, 'away_n', wf.away_n,
                'geo_poisson_v1', jsonb_build_object('home_lambda', wf.geo_home, 'away_lambda', wf.geo_away, 'probabilities', wf.geo_probs),
                'force_poisson_v1', jsonb_build_object('home_lambda', wf.force_home, 'away_lambda', wf.force_away, 'mu_home', wf.mu_home, 'mu_away', wf.mu_away, 'probabilities', wf.force_probs),
                'maher_poisson_v1', jsonb_build_object('home_lambda', wf.maher_home, 'away_lambda', wf.maher_away, 'home_n', wf.maher_home_n, 'away_n', wf.maher_away_n, 'trained_at', wf.maher_trained_at, 'probabilities', wf.maher_probs),
                'dixon_coles_poisson_v1', jsonb_build_object('rho', wf.dixon_rho, 'trained_at', wf.dixon_trained_at, 'probabilities', wf.dixon_probs),
                'cmp_poisson_v1', jsonb_build_object('nu', wf.cmp_nu, 'trained_at', wf.cmp_trained_at, 'probabilities', wf.cmp_probs),
                'consensus_v1', jsonb_build_object('weights', wf.consensus_weights, 'trained_at', wf.consensus_trained_at, 'probabilities', wf.consensus_probs)
              )
            );
          end if;
        end loop;
        if win_map <> '{}'::jsonb then
          new.model_snapshot := new.model_snapshot || jsonb_build_object('windows', win_map);
        end if;
      end if;
    end if;
  end if;
  return new;
end
$function$;

-- 13. Update public.sc_bot_possibles(uuid) to use identical venue-window calculation when b.poisson_window in (5,10,15),
-- while keeping season (0) behavior and dynamic band/EV/yield gates 100% consistent.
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
    select * from boards_window where hn = b.poisson_window and an = b.poisson_window and model_probs is not null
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
  into result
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

  return jsonb_build_object('as_of', as_of, 'state', 'ok', 'poisson_window', b.poisson_window, 'rows', result);
end
$$;
revoke all on function public.sc_bot_possibles(uuid) from public, anon, authenticated;
grant execute on function public.sc_bot_possibles(uuid) to authenticated;

-- 14. Separate profit reporting by window key (season keeps base model; 5/10/15 becomes model:wN).
do $$
begin
  if to_regprocedure('public.sc_ev_profit_by_model()') is not null then
    execute $fn$
      create or replace function public.sc_ev_profit_by_model()
      returns jsonb language plpgsql stable security definer
      set search_path = ''
      set statement_timeout = '10s'
      as $body$
      declare
        uid uuid := scanner.verified_account();
        result jsonb;
      begin
        if uid is null or not coalesce(scanner.has_access(uid,'ev_filter'),false) then
          raise insufficient_privilege;
        end if;
        with eligible_bots as materialized (
          select b.id, b.markets
          from public.sc_bots b join scanner.bot_ev_filter f on f.bot = b.id and f.enabled
          where b.owner = uid and b.deleted_at is null and b.active
            and b.model <> 'frequency_pure_v1' and coalesce(scanner.bot_access_ok(b), false)
            and cardinality(b.markets) > 0
        ), delivered as (
          select scanner.model_history_key(d.model, coalesce(nullif(p.rules->>'poisson_window','')::int, 0)) as model,
            p.profit, p.eval_state
          from eligible_bots b
          join scanner.bot_ev_decisions d on d.bot = b.id and d.market = any(b.markets)
          join public.sc_picks p on (p.bot, p.fid, p.market, p.entry_kick) = (d.bot, d.fid, d.market, d.entry_kick)
            and p.rules->>'model' = d.model and p.price = d.price
            and p.book is not distinct from d.book and p.ev is not distinct from d.ev
            and p.seen is not distinct from d.seen
          where exists (
            select 1 from scanner.alerts a
            where (a.bot, a.fid, a.market, a.kick) = (d.bot, d.fid, d.market, d.entry_kick)
              and a.model = d.model and a.price = d.price
              and a.book is not distinct from d.book and a.ev is not distinct from d.ev
              and a.seen is not distinct from d.seen
              and a.state = 'sent' and a.sent_at is not null and a.message_id > 0
              and a.sent_at >= case when d.last_decision = 'pass' then d.last_decided_at
                when d.last_decision is null and d.decision = 'pass' then d.decided_at end
          )
        ), grouped as (
          select model, count(*) as sent,
            count(*) filter(where eval_state = 'eligible' and profit > 0) as wins,
            count(*) filter(where eval_state = 'eligible' and profit < 0) as losses,
            count(*) filter(where eval_state = 'eligible' and profit = 0) as voids,
            count(*) filter(where eval_state = 'eligible' and profit is null) as pending,
            count(*) filter(where eval_state is distinct from 'eligible') as excluded,
            coalesce(sum(profit) filter(where eval_state = 'eligible' and profit <> 0), 0) as profit
          from delivered group by model
        )
        select jsonb_build_object('as_of', now(), 'bot_count', (select count(*) from eligible_bots),
          'rows', coalesce((select jsonb_agg(to_jsonb(g) order by g.profit desc, g.model) from grouped g), '[]'::jsonb))
        into result;
        return result;
      end
      $body$;
    $fn$;
  end if;

  if to_regprocedure('public.sc_filter_combination_profit()') is not null then
    execute $fn$
      create or replace function public.sc_filter_combination_profit()
      returns jsonb language plpgsql stable security definer
      set search_path = ''
      set statement_timeout = '10s'
      as $body$
      declare
        uid uuid := scanner.verified_account();
        result jsonb;
      begin
        if uid is null or not coalesce(scanner.has_access(uid,'ev_filter'),false) then
          raise insufficient_privilege;
        end if;
        with eligible_bots as materialized (
          select b.id, b.markets
          from public.sc_bots b
          where b.owner = uid and b.active and b.deleted_at is null
            and coalesce(scanner.bot_access_ok(b), false) and cardinality(b.markets) > 0
            and ((b.model <> 'frequency_pure_v1' and exists (
              select 1 from scanner.bot_ev_filter f where f.bot = b.id and f.enabled
            )) or exists (
              select 1 from scanner.band_config f where f.bot = b.id and f.enabled
                and (f.dim = 'odds' or (f.dim = 'prob' and b.model <> 'frequency_pure_v1'))
            ))
        ), delivered as (
          select p.bot, p.fid, p.market, p.entry_kick, p.rules, p.created, p.seen,
            p.rules->>'model' as base_model,
            scanner.model_history_key(p.rules->>'model', coalesce(nullif(p.rules->>'poisson_window','')::int, 0)) as model,
            p.profit, p.eval_state, ack.sent_at
          from eligible_bots b
          join public.sc_picks p on p.bot = b.id and p.market = any(b.markets)
          cross join lateral (
            select max(a.sent_at) as sent_at from scanner.alerts a
            where (a.bot, a.fid, a.market, a.kick) = (p.bot, p.fid, p.market, p.entry_kick)
              and a.model = p.rules->>'model' and a.price = p.price
              and a.book is not distinct from p.book and a.prob is not distinct from p.prob
              and a.ev is not distinct from p.ev and a.seen is not distinct from p.seen
              and a.state = 'sent' and a.message_id > 0 and a.sent_at >= p.created
          ) ack
          where ack.sent_at is not null
        ), classified as materialized (
          select d.model, d.profit, d.eval_state,
            case when l.mask between 1 and 7 and l.passed = l.mask
              and l.model = d.base_model and l.sig = scanner.ev_rules_signature(d.rules)
              and d.seen <= l.observed_at and d.created <= l.observed_at
              and l.observed_at < d.entry_kick and l.observed_at <= d.sent_at
              then l.mask end as mask
          from delivered d
          left join scanner.band_log l on (l.bot, l.fid, l.market, l.kick) = (d.bot, d.fid, d.market, d.entry_kick)
        ), grouped as (
          select mask, model, count(*) as sent,
            count(*) filter(where eval_state = 'eligible' and profit > 0) as wins,
            count(*) filter(where eval_state = 'eligible' and profit < 0) as losses,
            count(*) filter(where eval_state = 'eligible' and profit = 0) as voids,
            count(*) filter(where eval_state = 'eligible' and profit is null) as pending,
            count(*) filter(where eval_state is distinct from 'eligible') as excluded,
            coalesce(sum(profit) filter(where eval_state = 'eligible' and profit <> 0), 0) as profit
          from classified where mask is not null group by mask, model
        )
        select jsonb_build_object('as_of', now(), 'bot_count', (select count(*) from eligible_bots),
          'verified_sent', (select count(*) from classified),
          'unclassified', (select count(*) from classified where mask is null),
          'rows', coalesce((select jsonb_agg(to_jsonb(g) order by g.mask, g.model) from grouped g), '[]'::jsonb))
        into result;
        return result;
      end
      $body$;
    $fn$;
  end if;
end $$;

-- 15. Guarded patches to scanner.scan(), scanner.refresh_maher(), scanner.refresh_consensus(),
-- and public.sc_backtest_prices() so every deployed routine honors poisson_window cleanly.
do $patch$
declare
  ddl text;
  old_auth text := 'select * from public.sc_bots b where active and deleted_at is null and scanner.bot_access_ok(b)';
  new_auth text := 'select * from public.sc_bots b where active and deleted_at is null and coalesce(b.poisson_window,0)=0 and scanner.bot_access_ok(b)';
  old_end text := E'on conflict do nothing;\nend$function$';
  new_end text := E'on conflict do nothing;\nperform scanner.scan_poisson_windows();\nend$function$';
begin
  if to_regprocedure('scanner.scan()') is not null then
    ddl := pg_get_functiondef('scanner.scan()'::regprocedure);
    if strpos(ddl, new_auth) = 0 then
      if (length(ddl) - length(replace(ddl, old_auth, ''))) / length(old_auth) <> 1 then
        raise exception 'Unexpected scanner.scan() authorized_bots definition';
      end if;
      ddl := replace(ddl, old_auth, new_auth);
    end if;
    if strpos(ddl, 'scanner.scan_poisson_windows()') = 0 then
      if (length(ddl) - length(replace(ddl, old_end, ''))) / length(old_end) <> 1 then
        raise exception 'Unexpected scanner.scan() tail marker';
      end if;
      ddl := replace(ddl, old_end, new_end);
    end if;
    execute ddl;
  end if;
end $patch$;

do $patch$
declare
  ddl text;
  old_ret text := $old$return jsonb_build_object('leagues',done,'matchups',pairs);$old$;
  new_ret text := $new$perform scanner.refresh_poisson_windows(p_limit); return jsonb_build_object('leagues',done,'matchups',pairs);$new$;
begin
  if to_regprocedure('scanner.refresh_maher(integer)') is not null then
    ddl := pg_get_functiondef('scanner.refresh_maher(integer)'::regprocedure);
    if strpos(ddl, 'scanner.refresh_poisson_windows(') = 0 then
      if (length(ddl) - length(replace(ddl, old_ret, ''))) / length(old_ret) <> 1 then
        raise exception 'Unexpected scanner.refresh_maher() return marker';
      end if;
      execute replace(ddl, old_ret, new_ret);
    end if;
  end if;
end $patch$;

do $patch$
declare
  ddl text;
  old_ret text := 'get diagnostics num=row_count;return num;';
  new_ret text := 'get diagnostics num=row_count;num:=num+scanner.refresh_consensus_windows();return num;';
begin
  if to_regprocedure('scanner.refresh_consensus()') is not null then
    ddl := pg_get_functiondef('scanner.refresh_consensus()'::regprocedure);
    if strpos(ddl, 'scanner.refresh_consensus_windows()') = 0 then
      if (length(ddl) - length(replace(ddl, old_ret, ''))) / length(old_ret) <> 1 then
        raise exception 'Unexpected scanner.refresh_consensus() return marker';
      end if;
      execute replace(ddl, old_ret, new_ret);
    end if;
  end if;
end $patch$;

do $patch$
declare
  ddl text;
begin
  if to_regprocedure('public.sc_backtest_prices(uuid,date,date,text,integer)') is not null then
    ddl := pg_get_functiondef('public.sc_backtest_prices(uuid,date,date,text,integer)'::regprocedure);
    if strpos(ddl, 'scanner.model_history_key(b.model,b.poisson_window)') = 0 then
      -- 1) Archive start uses exact window history key
      if strpos(ddl, 'scanner.archive_start_for(b.model,house)') > 0 then
        ddl := replace(ddl, 'scanner.archive_start_for(b.model,house)', 'scanner.archive_start_for(scanner.model_history_key(b.model,b.poisson_window),house)');
      end if;
      -- 2) R2 history lookup uses exact window history key
      if strpos(ddl, 'scanner.r2_history_for_kicks(b.model,') > 0 then
        ddl := replace(ddl, 'scanner.r2_history_for_kicks(b.model,', 'scanner.r2_history_for_kicks(scanner.model_history_key(b.model,b.poisson_window),');
      end if;
      -- 3) Market history / history_src model filter uses exact window history key
      ddl := replace(ddl, 'h.model=b.model', 'h.model=scanner.model_history_key(b.model,b.poisson_window)');
      ddl := replace(ddl, ',b.model as model', ',scanner.model_history_key(b.model,b.poisson_window) as model');
      -- 4) Enforce exact sample threshold for rolling windows without legacy null-count fallback
      ddl := replace(
        ddl,
        '((h.home_n>=4 and h.away_n>=4) or (h.home_n is null and h.away_n is null',
        '((h.home_n>=scanner.model_min_samples(b.poisson_window) and h.away_n>=scanner.model_min_samples(b.poisson_window)) or (b.poisson_window=0 and h.home_n is null and h.away_n is null'
      );
      -- 5) Expose poisson_window in report output
      if strpos(ddl, '''poisson_window'',b.poisson_window') = 0 then
        ddl := replace(ddl, '''model'',b.model,', '''model'',b.model,''poisson_window'',b.poisson_window,');
      end if;
      execute ddl;
    end if;
  end if;
end $patch$;

notify pgrst, 'reload schema';
commit;
