# Conciliación de ventanas de captura y calendario vigente (Issue #28)

Especificación de **11 estados mutuamente excluyentes** para conciliar `scanner.odds_checks` contra `public.sc_games` **sin alterar, sobrescribir ni recalcular históricos**. Usa las columnas reales del esquema (`provider_checked`, `provider_updated_at`), `LEFT JOIN` para no perder huérfanos y evita duplicar métricas globales de **#26** (T5).

## 1. Estados mutuamente excluyentes (orden exacto de precedencia)

| Estado | Regla | Significado operativo |
|---|---|---|
| `orphan_no_catalog_game` | `g.id IS NULL` (`LEFT JOIN`) | Ventana sin partido correspondiente en catálogo (no se oculta). |
| `source_verification_needed` | `kickoff = g.kick AND finished IS NOT NULL AND error IS NULL` y (`finished >= g.kick` o `provider_updated_at >= g.kick`) | Posible fuga temporal en ventana vigente: **excluir** de elegibles, estadísticas y CLV hasta verificar origen. |
| `superseded_rescheduled` | `kickoff IS DISTINCT FROM g.kick` | Ventana del calendario anterior (reprogramación). Se **conserva intacta** como evidencia histórica. |
| `suspended_or_postponed` | `g.status IN ('PST','SUSP','CANC','ABD','INT')` | Partido aplazado, suspendido o cancelado. |
| `overdue_unrequested_after_kick` | `finished IS NULL AND requested IS NULL AND as_of >= g.kick` | Ventana vencida tras el inicio sin haber sido solicitada. |
| `operational_error_or_unrun` | `finished IS NOT NULL AND error IS NOT NULL` | Error operativo del worker o ventana no ejecutada con mensaje de error. |
| `provider_no_coverage` | `finished IS NOT NULL AND error IS NULL` y `quotes` es `NULL`, JSON `null`, `[]`, `{}` o tipo inesperado | Respuesta procesada sin cuotas válidas disponibles (separado de error operativo). |
| `capture_pending` | `finished IS NULL` y (`target <= as_of` o `retry_at <= as_of`) | Captura pendiente o en espera de reintento dentro de su ventana válida. |
| `future_not_due` | `finished IS NULL` y aún no vencida | Ventana futura todavía no exigible (no implica precio disponible). |
| `captured_with_verified_origin` | Capturada sin error, cuotas no vacías, `provider_checked = true` y `provider_updated_at < g.kick` | Precio disponible **y** procedencia del proveedor verificada antes del inicio. |
| `captured_unverified_origin` | Capturada sin error y cuotas no vacías, sin `provider_checked`/`provider_updated_at` válido | Precio disponible **sin** verificación completa de origen del proveedor. |

## 2. Propiedades garantizadas
1. **Conservación total:** `SUM(windows_n) = COUNT(*) FROM scanner.odds_checks` (ninguna fila omitida ni modificada).
2. **Separación de semántica:** precio disponible (`captured_unverified_origin`) ≠ origen verificado (`captured_with_verified_origin`); error operativo ≠ sin cobertura; futura ≠ vencida sin solicitar ≠ pendiente.
3. **Procedencia real:** nunca sustituye `finished` por `provider_updated_at` ni mezcla `provider_checked` con captura.

## 3. Pruebas reales en PostgreSQL
- [`docs/schedule-windows-reconciliation.sql`](schedule-windows-reconciliation.sql): validada con `EXPLAIN` de solo lectura contra el esquema vigente.
- [`tests/schedule-windows.sql`](../tests/schedule-windows.sql): ejecutada en contenedor efímero `postgres:15-alpine` por CI (`sql-tests`) contra tablas sintéticas, probando los **11 estados**, JSON `null`/string/`[]`/`{}`, `provider_checked=true` con `provider_updated_at=NULL`, huérfanos, hora de corte fija e invariante total de filas.
- [`tests/schedule-windows.cjs`](../tests/schedule-windows.cjs): verifica higiene read-only y paridad exacta de nombres de estado entre doc, SQL y suite SQL.
