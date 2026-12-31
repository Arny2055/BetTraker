-- Issue #123 rollback: restore exact pre-#123 definitions of:
--   1) scanner.consensus_fit(integer, double precision[])
--   2) public.sc_board (security_invoker=true)
--   3) scanner.poisson_window_fixture(...)
--   4) scanner.refresh_poisson_windows(integer)
-- Preserves all ACLs, tables, fits, bot configs, picks, and cron schedules.

begin;
set local lock_timeout = '3s';
set local statement_timeout = '30s';

create or replace function scanner.consensus_fit(n integer, loss double precision[])
returns jsonb
language plpgsql
immutable
set search_path = ''
as $function$
declare w float8[] := array[3.,3.,1.,1.,1.]; z float8 := 0; learn boolean := coalesce(n>=30 and cardinality(loss)=5,false);
begin
 for i in 1..5 loop
  if learn then w[i] := w[i]*exp(-least(12.0,sqrt(n::float8))*n/(n+100.0)*loss[i]); end if;
  z := z+w[i];
 end loop;
 for i in 1..5 loop w[i] := w[i]/z; end loop;
 return jsonb_build_object('n',n,'learned',learn,'w',w);
end
$function$;
revoke all on function scanner.consensus_fit(integer, double precision[]) from public, anon, authenticated;

do $view$
begin
  set local search_path = public, pg_catalog;
  execute $ddl$
    create or replace view public.sc_board with (security_invoker=true) as
    with league_stats as materialized (
      select sc_form.lid,
        sc_form.season,
        jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) filter (where sc_form.side = 'H'::text) as home_stats,
        jsonb_object_agg(sc_form.team::text, jsonb_build_array(sc_form.n, sc_form.gf, sc_form.gc)) filter (where sc_form.side = 'A'::text) as away_stats,
        sum(sc_form.gf * sc_form.n::numeric) filter (where sc_form.side = 'H'::text) / nullif(sum(sc_form.n) filter (where sc_form.side = 'H'::text), 0::numeric) as mu_home,
        sum(sc_form.gc * sc_form.n::numeric) filter (where sc_form.side = 'H'::text) / nullif(sum(sc_form.n) filter (where sc_form.side = 'H'::text), 0::numeric) as mu_away
      from sc_form
      group by sc_form.lid, sc_form.season
    )
    select g.id,
      g.lid,
      g.season,
      g.kick,
      g.status,
      g.h,
      g.a,
      g.home,
      g.away,
      g.hg,
      g.ag,
      hh.n as hn,
      aa.n as an,
      z.x,
      z.y,
      case
        when g.status = 'NS'::text and g.kick > now() and hh.n >= 4 and aa.n >= 4 then sc_poisson(z.x, z.y)
        else null::jsonb
      end as probs,
      (select jsonb_object_agg(sc_prices.market, jsonb_build_array(sc_prices.price, sc_prices.book, sc_prices.seen)) as jsonb_object_agg
       from sc_prices
       where sc_prices.fid = g.id) as prices,
      z.fx as force_home,
      z.fy as force_away,
      case
        when g.status = 'NS'::text and g.kick > now() and hh.n >= 4 and aa.n >= 4 then sc_poisson(z.fx, z.fy)
        else null::jsonb
      end as force_probs,
      lg.mu_home,
      lg.mu_away,
      case
        when g.status = 'NS'::text and g.kick > now() and mp.trained_at < g.kick then mp.home_lambda
        else null::double precision
      end as maher_home,
      case
        when g.status = 'NS'::text and g.kick > now() and mp.trained_at < g.kick then mp.away_lambda
        else null::double precision
      end as maher_away,
      case
        when g.status = 'NS'::text and g.kick > now() and mp.trained_at < g.kick and hh.n >= 4 and aa.n >= 4 then mp.probs
        else null::jsonb
      end as maher_probs,
      mp.home_n as maher_home_n,
      mp.away_n as maher_away_n,
      mp.trained_at as maher_trained_at,
      case
        when g.status = 'NS'::text and g.kick > now() and dp.trained_at < g.kick then dp.home_lambda
        else null::double precision
      end as dixon_home,
      case
        when g.status = 'NS'::text and g.kick > now() and dp.trained_at < g.kick then dp.away_lambda
        else null::double precision
      end as dixon_away,
      case
        when g.status = 'NS'::text and g.kick > now() and dp.trained_at < g.kick and hh.n >= 4 and aa.n >= 4 then dp.probs
        else null::jsonb
      end as dixon_probs,
      dp.home_n as dixon_home_n,
      dp.away_n as dixon_away_n,
      dp.rho as dixon_rho,
      dp.trained_at as dixon_trained_at,
      dp.source_maher_at as dixon_source_maher_at,
      case
        when g.status = 'NS'::text and g.kick > now() and cp.trained_at < g.kick then cp.home_mean
        else null::double precision
      end as cmp_home,
      case
        when g.status = 'NS'::text and g.kick > now() and cp.trained_at < g.kick then cp.away_mean
        else null::double precision
      end as cmp_away,
      case
        when g.status = 'NS'::text and g.kick > now() and cp.trained_at < g.kick and hh.n >= 4 and aa.n >= 4 then cp.probs
        else null::jsonb
      end as cmp_probs,
      cp.home_n as cmp_home_n,
      cp.away_n as cmp_away_n,
      cp.nu as cmp_nu,
      cp.trained_at as cmp_trained_at,
      cp.source_maher_at as cmp_source_maher_at,
      case
        when g.status = 'NS'::text and g.kick > now() and hh.n >= 4 and aa.n >= 4 and dp.trained_at < g.kick and cp.trained_at < g.kick and mp.trained_at < g.kick and cw.trained_at < g.kick and dp.source_maher_at = mp.trained_at then sc_consensus_probs(sc_poisson(z.x, z.y), sc_poisson(z.fx, z.fy), mp.probs, dp.probs, cp.probs, cw.weights)
        else null::jsonb
      end as consensus_probs,
      cw.weights as consensus_weights,
      cw.trained_at as consensus_trained_at,
      g.elapsed,
      g.added
    from sc_games g
      join sc_leagues l on l.id = g.lid and l.season = g.season and l.active
      left join league_stats lg on lg.lid = g.lid and lg.season = g.season
      cross join lateral (
        select ((lg.home_stats -> g.h::text) ->> 0)::bigint as n,
          ((lg.home_stats -> g.h::text) ->> 1)::numeric as gf,
          ((lg.home_stats -> g.h::text) ->> 2)::numeric as gc
      ) hh
      cross join lateral (
        select ((lg.away_stats -> g.a::text) ->> 0)::bigint as n,
          ((lg.away_stats -> g.a::text) ->> 1)::numeric as gf,
          ((lg.away_stats -> g.a::text) ->> 2)::numeric as gc
      ) aa
      cross join lateral (
        select sqrt(hh.gf * aa.gc)::double precision as x,
          sqrt(aa.gf * hh.gc)::double precision as y,
          (hh.gf * aa.gc / nullif(lg.mu_home, 0::numeric))::double precision as fx,
          (aa.gf * hh.gc / nullif(lg.mu_away, 0::numeric))::double precision as fy
      ) z
      left join sc_maher_predictions mp on mp.lid = g.lid and mp.season = g.season and mp.h = g.h and mp.a = g.a
      left join sc_dixon_predictions dp on dp.lid = g.lid and dp.season = g.season and dp.h = g.h and dp.a = g.a and dp.source_maher_at = mp.trained_at
      left join sc_cmp_predictions cp on cp.lid = g.lid and cp.season = g.season and cp.h = g.h and cp.a = g.a and cp.source_maher_at = mp.trained_at
      left join sc_consensus_weights cw on cw.lid = g.lid and cw.season = g.season
  $ddl$;
end $view$;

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
as $function$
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

  if found and v_hn = p_win and v_an = p_win
     and f.maher_status = 'ready' and f.trained_at < p_kick and f.trained_at <= eff_cut then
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
$function$;
revoke all on function scanner.poisson_window_fixture(integer, integer, integer, integer, timestamptz, integer, timestamptz) from public, anon, authenticated;

create or replace function scanner.refresh_poisson_windows(p_limit integer default 10)
returns jsonb
language plpgsql
set search_path = ''
as $function$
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
$function$;
revoke all on function scanner.refresh_poisson_windows(integer) from public, anon, authenticated;

notify pgrst, 'reload schema';
commit;
