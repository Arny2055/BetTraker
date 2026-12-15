DO $$ BEGIN
 IF NOT pg_try_advisory_xact_lock(260032,1) OR NOT pg_try_advisory_xact_lock(260047,1) THEN RAISE EXCEPTION 'Director ocupado'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.betags_v1_refresh_auto_control WHERE singleton AND enabled AND valid_until>clock_timestamp() AND daily_limit=3) THEN RAISE EXCEPTION 'Control inesperado'; END IF;
END $$;
ALTER TABLE public.betags_v1_refresh_auto_control DROP CONSTRAINT betags_v1_refresh_auto_control_daily_limit_check;
ALTER TABLE public.betags_v1_refresh_auto_control ADD CONSTRAINT betags_v1_refresh_auto_control_daily_limit_check CHECK(daily_limit BETWEEN 1 AND 15);
UPDATE public.betags_v1_refresh_auto_control SET daily_limit=15,updated_at=clock_timestamp() WHERE singleton;
UPDATE public.betags_v1_telegram_delivery_control t SET valid_until=least(r.valid_until,p.valid_until,c.valid_until),updated_at=clock_timestamp() FROM public.betags_v1_refresh_auto_control r,public.betags_v1_prediction_auto_control p,public.betags_v1_calendar_auto_control c WHERE t.singleton AND t.enabled AND t.valid_until>clock_timestamp() AND r.singleton AND r.enabled AND p.singleton AND p.enabled AND c.singleton AND c.enabled AND least(r.valid_until,p.valid_until,c.valid_until)>t.valid_until;
CREATE OR REPLACE FUNCTION public.betags_v1_refresh_auto_plan()
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 WITH tick AS (SELECT statement_timestamp() AS t),
 budget AS (SELECT b.* FROM tick CROSS JOIN LATERAL public.betags_v1_budget_state(tick.t) b),
 captures AS MATERIALIZED (
  SELECT c.league_id,c.season,c.fetched_at,md5(c.payload::text) AS source_hash
  FROM public.betags_v1_season_cache c WHERE public.betags_v22g4_in_scope(c.league_id,c.season)
 ), candidates AS MATERIALIZED (
  SELECT c.league_id,c.season,c.fetched_at
  FROM captures c JOIN public.betags_v22g4_manifest m USING(league_id,season)
  CROSS JOIN tick
  WHERE m.apta AND m.source_fetched_at=c.fetched_at AND m.source_hash=c.source_hash
   AND c.fetched_at<=tick.t-interval '48 hours'
 AND NOT EXISTS(SELECT 1 FROM public.betags_v23_refresh_quarantine z WHERE z.league_id=c.league_id AND z.season=c.season AND z.resolved_at IS NULL AND z.created_at>=c.fetched_at
 AND NOT (z.league_id IN (88,140) AND z.season=2026 AND z.reason IN ('ERROR_ACTUALIZACION_REVERTIDA','ESTRUCTURA_NO_ADMITIDA') AND z.created_at IN ('2026-12-13 16:37:19.150229+00'::timestamptz,'2026-12-14 05:24:08.035845+00'::timestamptz) AND z.created_at<=tick.t-interval '24 hours' AND (SELECT count(*) FROM public.betags_v1_refresh_attempts a WHERE a.league_id=z.league_id AND a.season=z.season AND a.authorized_at>=z.created_at)=0))
   AND NOT EXISTS(SELECT 1 FROM public.betags_v1_refresh_attempts a
    WHERE a.league_id=c.league_id AND a.season=c.season AND a.day_utc=(tick.t AT TIME ZONE 'UTC')::date)
 ), counts AS (
  SELECT count(*) FILTER(WHERE (d.queued_at AT TIME ZONE 'UTC')::date=(tick.t AT TIME ZONE 'UTC')::date) AS today,
   count(*) FILTER(WHERE NOT d.enqueue_failed AND (a.nonce IS NULL OR a.finished_at IS NULL)) AS outstanding,
   count(*) FILTER(WHERE (d.enqueue_failed OR a.estado='FALLO') AND NOT EXISTS(SELECT 1 FROM public.betags_v23_refresh_quarantine z WHERE z.request_id=d.request_id AND z.league_id=d.league_id AND z.season=d.season AND z.attempt_nonce=a.nonce) AND NOT EXISTS(SELECT 1 FROM public.betags_v24_rejected_refresh_dispatches z WHERE z.nonce=d.nonce AND z.request_id=d.request_id AND d.attempt_nonce IS NULL AND d.enqueue_failed)) AS failed
  FROM tick CROSS JOIN public.betags_v1_refresh_auto_dispatch d
  LEFT JOIN public.betags_v1_refresh_attempts a ON a.nonce=d.attempt_nonce
 ), flags AS (
  SELECT public.betags_v1_season_auto_result_priority() AS priority,
   EXISTS(SELECT 1 FROM public.betags_v1_automation_control WHERE singleton AND enabled) AS director,
   EXISTS(SELECT 1 FROM public.betags_v1_results_endpoint WHERE singleton) AS endpoint,
   (EXISTS(SELECT 1 FROM public.betags_v1_season_auto_dispatch WHERE finished_at IS NULL) OR
    EXISTS(SELECT 1 FROM public.betags_v1_refresh_attempts WHERE finished_at IS NULL)) AS busy
 )
 SELECT jsonb_build_object('estado',CASE
  WHEN NOT cfg.enabled THEN 'DESACTIVADO'
  WHEN cfg.valid_until IS NULL OR cfg.valid_until<=tick.t THEN 'VIGENCIA_AGOTADA'
  WHEN NOT f.director OR NOT f.endpoint THEN 'DIRECTOR_O_ENDPOINT_NO_DISPONIBLE'
  WHEN f.priority THEN 'PRIORIDAD_RESULTADOS'
  WHEN n.outstanding>0 OR n.failed>0 OR f.busy THEN 'REVISAR_DESPACHO_ANTERIOR'
  WHEN n.today>=cfg.daily_limit THEN 'LIMITE_AUTOMATICO'
  WHEN s.last_remaining IS NULL OR s.last_remaining<=1000 THEN 'RESERVA_O_SALDO_DESCONOCIDO'
  WHEN b.manual_remaining<1 THEN 'PRESUPUESTO_AGOTADO'
  WHEN b.cooldown THEN 'ESPERAR_INTERVALO'
  WHEN NOT EXISTS(SELECT 1 FROM candidates) THEN 'SIN_REFRESCOS_PENDIENTES'
  ELSE 'LISTO' END,
 'automatico',cfg.enabled,'vigente_hasta',cfg.valid_until,'limite_auto_diario',cfg.daily_limit,
 'despachos_hoy',n.today,'sin_confirmar',n.outstanding,'fallos',n.failed,
 'refrescos_pendientes',(SELECT count(*) FROM candidates),
 'siguiente',(SELECT to_jsonb(c) FROM candidates c ORDER BY c.fetched_at,c.league_id LIMIT 1),
 'prioridad_resultados',f.priority,'director_activo',f.director,'endpoint_configurado',f.endpoint,
 'manual_remaining',b.manual_remaining,'remaining_proveedor_ultimo',s.last_remaining,'external_calls',0)
 FROM public.betags_v1_refresh_auto_control cfg CROSS JOIN public.betags_v1_season_auto_control s
 CROSS JOIN tick CROSS JOIN budget b CROSS JOIN counts n CROSS JOIN flags f WHERE cfg.singleton AND s.singleton;
$function$;
CREATE OR REPLACE FUNCTION public.betags_v24_phase_kind(p_league bigint, p_season integer, p_round text)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 select coalesce((select v.phase from public.betags_v24_phase_profiles(p_league,p_season) v
 where btrim(p_round) ~ ('^'||v.phase||' - [1-9][0-9]?$')
 and case when btrim(p_round) ~ ' - [1-9][0-9]?$' then substring(btrim(p_round) from '([0-9]+)$')::int between 1 and v.rounds else false end
 limit 1),
 case when p_league=2 and p_season between 2024 and 2026 and btrim(p_round) ~ '^(1st Qualifying Round|2nd Qualifying Round|3rd Qualifying Round|Play-offs|Knockout Round Play-offs|Round of 32|Round of 16|Quarter-finals|Semi-finals|Final)$' then 'SPECIAL'
 when p_league=98 and p_season=2026 and btrim(p_round) ~ '^(Final|3rd place|5th place|7th place|9th place|11th place|13th place|15th place|17th place|19th place)$' then 'SPECIAL'
 when p_league=128 and p_season in (2025,2026) and btrim(p_round) ~ '^((1st Phase|2nd Phase|Apertura|Clausura) - )?(8th Finals|Round of 16|Quarter-finals|Semi-finals|Final)$' then 'SPECIAL'
 when p_league=179 and p_season in (2025,2026) and btrim(p_round) ~ '^((Championship Group|Relegation Group) - (34|35|36|37|38)|Final|Quarter-finals|Semi-finals)$' then 'SPECIAL'
 when p_league=180 and p_season=2025 and btrim(p_round) IN ('Final','Semi-finals') then 'SPECIAL'
 when p_league=253 and p_season in (2025,2026) and btrim(p_round) ~ '^(Round of (16|32)|Quarter-finals|Semi-finals|Final|Wild Card)$' then 'SPECIAL'
 end)
$function$;
INSERT INTO public.betags_v22b2_special_rules(league_id,season,round_label,referencia)
SELECT league_id,season,round_label,'V31: etiqueta exacta de eliminatoria fuera de fase regular; se conserva en captura original'
FROM (VALUES (62::bigint,2025,'Final'),(62,2025,'Promotion - Playoffs'),(89,2025,'Final'),(89,2025,'Quarter-finals'),(89,2025,'Round of 16'),(89,2025,'Semi-finals'),(95,2025,'Final'),(204,2025,'Final'),(204,2025,'Quarter-finals'),(204,2025,'Semi-finals')) x(league_id,season,round_label)
ON CONFLICT DO NOTHING;