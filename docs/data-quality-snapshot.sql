-- BETAGS PRO: snapshot de calidad de datos v2, solo lectura.
-- Ejecutar manualmente desde una sesión administrativa autorizada.
-- No es una migración ni un cron. Los resultados son internos; no publicarlos.
-- Cobertura: solo temporada activa y próximos 48 h.
-- Presencia/muestra mínima de un modelo no certifican calibración ni autorización de señal.
-- Se cuenta cada selección por separado, no cada casa. Precio local reciente no implica
-- verificación del proveedor. Una cuota ausente no demuestra un fallo del proveedor.

WITH
clock AS (SELECT now() AS as_of),
upcoming AS (
  SELECT g.id, g.lid, g.season, g.h, g.a, g.kick, c.as_of,
    CASE WHEN g.kick < c.as_of + interval '6 hours' THEN 1
         WHEN g.kick < c.as_of + interval '24 hours' THEN 2
         ELSE 3 END AS horizon
  FROM public.sc_games g
  JOIN public.sc_leagues l ON l.id = g.lid AND l.active AND g.season = l.season
  CROSS JOIN clock c
  WHERE g.status = 'NS'
    AND g.kick >= c.as_of AND g.kick < c.as_of + interval '48 hours'
),
fixture_coverage AS (
  SELECT f.id, f.horizon,
    p.valid_markets, p.fresh_markets, p.verified_fresh_markets,
    m.present AS maher_row, m.min_sample AS maher_min_sample,
    d.present AS dixon_row, d.min_sample AS dixon_min_sample,
    cm.present AS cmp_row, cm.min_sample AS cmp_min_sample
  FROM upcoming f
  CROSS JOIN LATERAL (
    SELECT count(DISTINCT q.market) AS valid_markets,
      count(DISTINCT q.market) FILTER (
        WHERE q.seen > f.as_of - interval '6 hours') AS fresh_markets,
      count(DISTINCT q.market) FILTER (
        WHERE q.seen > f.as_of - interval '6 hours' AND EXISTS (
          SELECT 1 FROM scanner.odds_checks v
          WHERE v.fid=f.id AND v.kickoff=f.kick AND v.finished=q.seen
            AND v.error IS NULL AND v.provider_checked IS TRUE
            AND scanner.odds_source_usable(v.provider_checked,v.provider_updated_at,v.finished,f.as_of)
            AND scanner.book_price(v.book_prices,v.quotes,q.book,q.market)=q.price
        )) AS verified_fresh_markets
    FROM public.sc_prices q
    WHERE q.fid=f.id AND q.price>1 AND q.price<'Infinity'::numeric
      AND q.market IN ('1','X','2','O','U','Y','N') AND q.seen<=f.as_of
  ) p
  CROSS JOIN LATERAL (
    SELECT count(*)>0 AS present,
      coalesce(bool_or(home_n>=4 AND away_n>=4 AND trained_at<=f.as_of AND probs IS NOT NULL),false) AS min_sample
    FROM public.sc_maher_predictions m WHERE (m.lid,m.season,m.h,m.a)=(f.lid,f.season,f.h,f.a)
  ) m
  CROSS JOIN LATERAL (
    SELECT count(*)>0 AS present,
      coalesce(bool_or(home_n>=4 AND away_n>=4 AND trained_at<=f.as_of AND probs IS NOT NULL),false) AS min_sample
    FROM public.sc_dixon_predictions d WHERE (d.lid,d.season,d.h,d.a)=(f.lid,f.season,f.h,f.a)
  ) d
  CROSS JOIN LATERAL (
    SELECT count(*)>0 AS present,
      coalesce(bool_or(home_n>=4 AND away_n>=4 AND trained_at<=f.as_of AND probs IS NOT NULL),false) AS min_sample
    FROM public.sc_cmp_predictions cm WHERE (cm.lid,cm.season,cm.h,cm.a)=(f.lid,f.season,f.h,f.a)
  ) cm
),
horizons AS (
  SELECT h.horizon,h.label,count(f.id) AS fixtures,
    count(f.id) FILTER (WHERE f.valid_markets>0) AS with_valid_price,
    count(f.id) FILTER (WHERE f.valid_markets=7) AS seven_selections,
    count(f.id) FILTER (WHERE f.fresh_markets>0) AS with_recent_valid_price,
    count(f.id) FILTER (WHERE f.fresh_markets=7) AS seven_recent_selections,
    count(f.id) FILTER (WHERE f.verified_fresh_markets>0) AS with_verified_recent_selection,
    count(f.id) FILTER (WHERE f.verified_fresh_markets=7) AS seven_verified_recent_selections,
    count(f.id) FILTER (WHERE f.maher_row) AS with_maher_row,
    count(f.id) FILTER (WHERE f.maher_min_sample) AS with_maher_min_sample,
    count(f.id) FILTER (WHERE f.dixon_row) AS with_dixon_row,
    count(f.id) FILTER (WHERE f.dixon_min_sample) AS with_dixon_min_sample,
    count(f.id) FILTER (WHERE f.cmp_row) AS with_cmp_row,
    count(f.id) FILTER (WHERE f.cmp_min_sample) AS with_cmp_min_sample
  FROM (VALUES (1,'0-6h'),(2,'6-24h'),(3,'24-48h')) h(horizon,label)
  LEFT JOIN fixture_coverage f ON f.horizon=h.horizon
  GROUP BY h.horizon,h.label
),
archive_health AS MATERIALIZED (SELECT scanner.r2_health() AS h),
top_tables AS (
  SELECT schemaname AS schema_name,relname AS table_name,pg_total_relation_size(relid) AS bytes
  FROM pg_stat_user_tables WHERE schemaname IN ('public','scanner')
  ORDER BY bytes DESC LIMIT 10
)
SELECT jsonb_build_object(
  'schema_version',2,
  'as_of',(SELECT as_of FROM clock),
  'active_leagues',(SELECT count(*) FROM public.sc_leagues WHERE active),
  'active_leagues_with_load_timestamp',
    (SELECT count(*) FROM public.sc_leagues WHERE active AND loaded IS NOT NULL),
  'active_leagues_loaded_gt_7d',
    (SELECT count(*) FROM public.sc_leagues l CROSS JOIN clock c WHERE l.active AND l.loaded<c.as_of-interval '7 days'),
  'fixtures_total',(SELECT count(*) FROM public.sc_games),
  'final_fixtures_missing_score',
    (SELECT count(*) FROM public.sc_games WHERE status IN ('FT','AET','PEN') AND (hg IS NULL OR ag IS NULL)),
  'ft_missing_score',
    (SELECT count(*) FROM public.sc_games WHERE status='FT' AND (hg IS NULL OR ag IS NULL)),
  'aet_pen_missing_score',
    (SELECT count(*) FROM public.sc_games WHERE status IN ('AET','PEN') AND (hg IS NULL OR ag IS NULL)),
  'eligible_final_picks_without_profit',
    (SELECT count(*) FROM public.sc_picks p JOIN public.sc_games g ON g.id=p.fid
      WHERE p.eval_state='eligible' AND p.profit IS NULL AND g.status IN ('FT','AET','PEN') AND p.entry_kick=g.kick),
  'eligible_picks_kick_mismatch',
    (SELECT count(*) FROM public.sc_picks p JOIN public.sc_games g ON g.id=p.fid
      WHERE p.eval_state='eligible' AND p.entry_kick IS DISTINCT FROM g.kick),
  'upcoming_coverage',
    (SELECT jsonb_agg(to_jsonb(h)-'horizon' ORDER BY h.horizon) FROM horizons h),
  'database_bytes',pg_database_size(current_database()),
  'largest_relations',
    (SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY t.bytes DESC),'[]'::jsonb) FROM top_tables t),
  'archive', (SELECT jsonb_build_object(
    'older_unarchived_data_present',coalesce(h->>'oldest_unarchived' IS NOT NULL,false),
    'last_archive',h->'last_archive',
    'last_recovery',h->'last_recovery',
    'maintenance_present',coalesce(jsonb_typeof(h->'maintenance')='object',false),
    'maintenance_last_attempt',h->'maintenance'->'last_attempt',
    'maintenance_last_success',h->'maintenance'->'last_success',
    'maintenance_error_present',nullif(h->'maintenance'->>'last_error','') IS NOT NULL
  ) FROM archive_health),
  'isolated_backfill',jsonb_build_object(
    'historic_odds_rows',(SELECT count(*) FROM scanner.historical_odds_backfill),
    'previous_season_fixture_rows',(SELECT count(*) FROM scanner.prev_season_fixtures)
  )
) AS data_quality_snapshot;
