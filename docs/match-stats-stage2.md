# Propuesta SQL — `scanner-match-stats` Etapa 2 (`#34` · T10)

> **Estado:** PROPUESTA en `docs/proposals/` (NO incluida en `supabase/migrations/`, NO aplicada en producción). Requiere revisión y autorización explícita antes de migrar.

### Precisión sobre el estado vigente
`scanner.match_stat_due()` **ya** restringe el reintento autónomo (demanda activa reciente o partido `FT`/`AET`/`PEN` dentro de las últimas 4 h con `failures < 3`); por tanto no equivale a llamadas ilimitadas en todos los casos. Sin embargo, cuando el proveedor devuelve respuesta sin datos (`no_coverage` o `missing`), `sc_match_stats_finish` deja `state='unavailable'` sin contador terminal por categoría ni persistencia agregada.

### Qué propone Etapa 2
1. **Métricas agregadas durables** en `scanner.match_stat_calls`: `missing_count`, `no_coverage_count`, `error_category`.
2. **Política terminal acotada por categoría** en `scanner.match_stat_jobs`:
   - `provider_error` / `rate_limited` (transitorio): backoff exponencial (`3m → 6m → 12m → 24m → 30m`), **preserva `payload` válido** y nunca marca terminal de cobertura.
   - `no_coverage`: 3 intentos (`3m → 10m → terminal_no_coverage`).
   - `missing`: 3 intentos (`5m → 15m → terminal_missing`).
3. **Reactivación por evidencia nueva:** un trabajo `terminal_no_coverage`/`terminal_missing` congelado antes de `FT` puede reactivarse **solo** cuando `sc_games.status` pasa a `FT`/`AET`/`PEN` con demanda interactiva vigente.
4. **Compatibilidad hacia atrás:** parámetros opcionales con `default null` en `sc_match_stats_finish` (el worker `v7` actual sigue operando sin cambios).
5. **Reversión explícita:** [`docs/proposals/match-stats-stage2-rollback.sql`](proposals/match-stats-stage2-rollback.sql).
