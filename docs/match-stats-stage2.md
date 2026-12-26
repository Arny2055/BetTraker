# `scanner-match-stats` Etapa 2 — Migración, Worker y Rollback (`#34` · T10)

> **Estado:** Preparado para revisión y pruebas aisladas (migración + worker coordinados + PostgREST RPC + rollback). **NO aplicado ni desplegado en producción**; requiere autorización explícita del propietario.

### Precisión sobre el estado vigente (`v7`)
`scanner.match_stat_due()` **ya** acota el reintento autónomo (demanda activa reciente o partido `FT`/`AET`/`PEN` `< 4 h` con `failures < 3`); por tanto no equivale a llamadas ilimitadas en todos los casos. Sin embargo, ante ausencias (`no_coverage` / `missing`), `sc_match_stats_finish` deja `state='unavailable'` sin presupuesto compartido de ausencias ni métricas agregadas durables.

### Qué implementa Etapa 2 (alineado 1:1 con el SQL)
1. **Métricas agregadas durables** en `scanner.match_stat_calls`: `missing_count`, `no_coverage_count`, `unclassified_count`, `error_category` (`rate_limited`, `provider_error`, `missing`, `no_coverage`, `unclassified_no_data`, `mixed_no_data`, `ok`).
2. **Categoría neutral compatible con `v7`:** si una llamada de 5 argumentos omite `p_missing_fids`/`p_no_coverage_fids` (o un `fid` del `claim` no aparece ni en `p_items` ni en los arrays), se clasifica como **`unclassified_no_data`** (`terminal_unclassified`), nunca como `no_coverage` ni `missing`. Los arrays explícitos se validan como disjuntos y miembros del `claim` (`SQLSTATE 22023`).
3. **Presupuesto compartido de ausencias (`no_data_total_attempts`) e intervalos:**
   - Intervalos compartidos para toda ausencia sin error transitorio: **`3 min` tras intento 1, `10 min` tras intento 2, congelación tras intento 3** (tope total = **`3`** incluso alternando categorías).
   - **Preservación de caché válida:** si el partido ya tenía `payload` válido, al alcanzar el tope conserva `state='ready'` y su `payload`, activando `fetch_frozen = true` y `next_at = 'infinity'` para detener el polling sin perder las estadísticas cacheadas.
   - Sin `payload` previo, transiciona a `terminal_no_coverage`, `terminal_missing` o `terminal_unclassified` con `fetch_frozen = true` y `next_at = 'infinity'`.
4. **Backoff transitorio separado del presupuesto de ausencia:** `provider_error` y `rate_limited` incrementan únicamente `failures`, aplican backoff exponencial **`3m → 6m → 12m → 24m → 30m`**, preservan el `payload` previo y **no** consumen `no_data_total_attempts`.
5. **Reactivación `FT` única y acotada:** un trabajo congelado antes de `FT` (`terminal_status_at_freeze` no terminal) puede reactivarse **una sola vez** (`reactivation_count <= 1`) al pasar el partido a `FT`/`AET`/`PEN` con demanda interactiva vigente, bajo un presupuesto propio de **`2` intentos** (`3 min` tras intento 1, congelación permanente tras intento 2).
6. **Plan ordenado de despliegue y reversión (cero downtime):**
   - **Fase A (SQL):** aplicar [`supabase/migrations/20261226213000_match_stats_stage2_terminal_policy.sql`](../supabase/migrations/20261226213000_match_stats_stage2_terminal_policy.sql) (incluye `NOTIFY pgrst, 'reload schema'`). El worker `v7` actual (5 args) sigue funcionando sin errores ni atribución falsa.
   - **Fase B (Worker):** desplegar [`supabase/functions/scanner-match-stats/index.ts`](../supabase/functions/scanner-match-stats/index.ts) preservando `verify_jwt: false`; transmite `p_missing_fids` y `p_no_coverage_fids` disjuntos cuando `error === null`, y `null` cuando existe error transitorio.
   - **Reversión ordenada:** (1) redesplegar el worker `v7` (`cbcfd0c`, 5 args) con `verify_jwt: false`; (2) ejecutar [`docs/proposals/match-stats-stage2-rollback.sql`](proposals/match-stats-stage2-rollback.sql) (`BEGIN; ... NOTIFY pgrst, 'reload schema'; COMMIT;`).
