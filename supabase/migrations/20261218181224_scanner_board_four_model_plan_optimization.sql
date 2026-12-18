-- Avoid the planner's repeated nested-loop scan of the large home/away CTE.
-- One league-keyed aggregate retains identical GF/GC and sample values.
create or replace view public.sc_board with (security_invoker=true) as
WITH league_stats AS MATERIALIZED (
  SELECT lid,season,
    jsonb_object_agg(team::text,jsonb_build_array(n,gf,gc)) filter(where side='H') home_stats,
    jsonb_object_agg(team::text,jsonb_build_array(n,gf,gc)) filter(where side='A') away_stats,
    sum(gf*n) filter(where side='H') / nullif(sum(n) filter(where side='H'),0) mu_home,
    sum(gc*n) filter(where side='H') / nullif(sum(n) filter(where side='H'),0) mu_away
  FROM public.sc_form GROUP BY lid,season
)
 SELECT g.id,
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
    hh.n AS hn,
    aa.n AS an,
    z.x,
    z.y,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.x, z.y)
            ELSE NULL::jsonb
        END AS probs,
    ( SELECT jsonb_object_agg(sc_prices.market, jsonb_build_array(sc_prices.price, sc_prices.book, sc_prices.seen)) AS jsonb_object_agg
           FROM sc_prices
          WHERE sc_prices.fid = g.id) AS prices,
    z.fx AS force_home,
    z.fy AS force_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND hh.n >= 4 AND aa.n >= 4 THEN sc_poisson(z.fx, z.fy)
            ELSE NULL::jsonb
        END AS force_probs,
    lg.mu_home,
    lg.mu_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.home_lambda
            ELSE NULL::double precision
        END AS maher_home,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick THEN mp.away_lambda
            ELSE NULL::double precision
        END AS maher_away,
        CASE
            WHEN g.status = 'NS'::text AND g.kick > now() AND mp.trained_at < g.kick AND hh.n >= 4 AND aa.n >= 4 THEN mp.probs
            ELSE NULL::jsonb
        END AS maher_probs,
    mp.home_n AS maher_home_n,
    mp.away_n AS maher_away_n,
    mp.trained_at AS maher_trained_at,
    case when g.status='NS' and g.kick>now() and dp.trained_at<g.kick then dp.home_lambda end as dixon_home,
    case when g.status='NS' and g.kick>now() and dp.trained_at<g.kick then dp.away_lambda end as dixon_away,
    case when g.status='NS' and g.kick>now() and dp.trained_at<g.kick and hh.n>=4 and aa.n>=4 then dp.probs end as dixon_probs,
    dp.home_n as dixon_home_n, dp.away_n as dixon_away_n, dp.rho as dixon_rho,
    dp.trained_at as dixon_trained_at, dp.source_maher_at as dixon_source_maher_at
   FROM sc_games g
     JOIN sc_leagues l ON l.id = g.lid AND l.season = g.season AND l.active
     LEFT JOIN league_stats lg ON lg.lid=g.lid AND lg.season=g.season
     CROSS JOIN LATERAL (SELECT (lg.home_stats->(g.h::text)->>0)::bigint n,
       (lg.home_stats->(g.h::text)->>1)::numeric gf,(lg.home_stats->(g.h::text)->>2)::numeric gc) hh
     CROSS JOIN LATERAL (SELECT (lg.away_stats->(g.a::text)->>0)::bigint n,
       (lg.away_stats->(g.a::text)->>1)::numeric gf,(lg.away_stats->(g.a::text)->>2)::numeric gc) aa
     CROSS JOIN LATERAL ( SELECT sqrt(hh.gf * aa.gc)::double precision AS x,
            sqrt(aa.gf * hh.gc)::double precision AS y,
            (hh.gf * aa.gc / NULLIF(lg.mu_home, 0::numeric))::double precision AS fx,
            (aa.gf * hh.gc / NULLIF(lg.mu_away, 0::numeric))::double precision AS fy) z
     LEFT JOIN sc_maher_predictions mp ON mp.lid = g.lid AND mp.season = g.season AND mp.h = g.h AND mp.a = g.a
     LEFT JOIN public.sc_dixon_predictions dp ON dp.lid=g.lid AND dp.season=g.season AND dp.h=g.h AND dp.a=g.a;
notify pgrst,'reload schema';