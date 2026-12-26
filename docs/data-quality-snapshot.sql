-- BETAGS PRO: snapshot de calidad de datos, solo lectura.
-- Ejecutar manualmente desde una sesión administrativa autorizada.
-- No es una migración ni un cron. Los resultados son internos; no publicarlos.
-- La cobertura de filas de modelos NO certifica calibración o calidad predictiva.
-- La ausencia de cuota puede deberse a que el proveedor aún no la publicó.

WITH
clock AS (SELECT now() AS as_of),
upcoming AS (
  SELECT g.id, g.lid, g.season, g.h, g.a, c.as_of,
    CASE WHEN g.kick < c.as_of + interval '6 hours' THEN 1
         WHEN g.kick < c.as_of + interval '24 hours' THEN 2
         ELSE 3 END AS horizon
  FROM public.sc_games g
  JOIN public.sc_leagues l ON l.id = g.lid AND l.active
  CROSS JOIN clock c
  WHERE g.status = 'NS'
    AND g.kick >= c.as_of AND g.kick < c.as_of + interval '48 hours'
),
fixture_coverage AS (
  SELECT f.id, f.horizon,
    coalesce(p.valid_markets, 0) AS valid_markets,
    coalesce(p.latest_valid >= f.as_of - interval '6 hours', false) AS recent,
    EXISTS (SELECT 1 FROM public.sc_maher_predictions m
      WHERE (m.lid,m.season,m.h,m.a) = (f.lid,f.season,f.h,f.a)) AS maher_row,
    EXISTS (SELECT 1 FROM public.sc_dixon_predictions m
      WHERE (m.lid,m.season,m.h,m.a) = (f.lid,f.season,f.h,f.a)) AS dixon_row,
    EXISTS (SELECT 1 FROM public.sc_cmp_predictions m
      WHERE (m.lid,m.season,m.h,m.a) = (f.lid,f.season,f.h,f.a)) AS cmp_row
  FROM upcoming f
  LEFT JOIN LATERAL (
    SELECT count(DISTINCT q.market) AS valid_markets, max(q.seen) AS latest_valid
    FROM public.sc_prices q
    WHERE q.fid = f.id AND q.price > 1
      AND q.market IN ('1','X','2','O','U','Y','N') AND q.seen <= f.as_of
  ) p ON true
),
horizons AS (
  SELECT h.horizon, h.label, count(f.id) AS fixtures,
    count(f.id) FILTER (WHERE f.valid_markets > 0) AS with_valid_price,
    count(f.id) FILTER (WHERE f.valid_markets = 7) AS seven_selections,
    count(f.id) FILTER (WHERE f.recent) AS with_recent_valid_price,
    count(f.id) FILTER (WHERE f.maher_row) AS with_maher_row,
    count(f.id) FILTER (WHERE f.dixon_row) AS with_dixon_row,
    count(f.id) FILTER (WHERE f.cmp_row) AS with_cmp_row
  FROM (VALUES (1,'0-6h'),(2,'6-24h'),(3,'24-48h')) h(horizon,label)
  LEFT JOIN fixture_coverage f ON f.horizon = h.horizon
  GROUP BY h.horizon,h.label
)
SELECT jsonb_build_object(
  'as_of', (SELECT as_of FROM clock),
  'active_leagues', (SELECT count(*) FROM public.sc_leagues WHERE active),
  'active_leagues_with_load_timestamp',
    (SELECT count(*) FROM public.sc_leagues WHERE active AND loaded IS NOT NULL),
  'fixtures_total', (SELECT count(*) FROM public.sc_games),
  'final_fixtures_missing_score',
    (SELECT count(*) FROM public.sc_games WHERE status IN ('FT','AET','PEN') AND (hg IS NULL OR ag IS NULL)),
  'eligible_final_picks_without_profit',
    (SELECT count(*) FROM public.sc_picks p JOIN public.sc_games g ON g.id = p.fid
      WHERE p.eval_state='eligible' AND p.profit IS NULL AND g.status IN ('FT','AET','PEN')),
  'upcoming_coverage',
    (SELECT jsonb_agg(to_jsonb(h) - 'horizon' ORDER BY h.horizon) FROM horizons h),
  'database_bytes', pg_database_size(current_database())
) AS data_quality_snapshot;
