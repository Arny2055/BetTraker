# Conciliación de ventanas de captura y calendario vigente (Issue #28)

Especificación de **14 estados mutuamente excluyentes** para conciliar `scanner.odds_checks` contra `public.sc_games` **sin alterar, sobrescribir ni recalcular históricos**. Usa las columnas reales (`provider_checked`, `provider_updated_at`), `LEFT JOIN` para no perder huérfanos y evita duplicar métricas globales de **#26** (T5).

## 1. Estados mutuamente excluyentes (orden exacto de precedencia)

| Estado | Regla | Qué evidencia autoriza / significado |
|---|---|---|
| `orphan_no_catalog_game` | `g.id IS NULL` (`LEFT JOIN`) | Ventana sin partido correspondiente en catálogo (no se oculta). |
| `source_verification_needed` | `kickoff = g.kick AND finished IS NOT NULL AND error IS NULL` y (`finished >= g.kick` o `provider_updated_at >= g.kick`) | Posible fuga temporal en ventana vigente: **excluir** de elegibles, estadísticas y CLV hasta verificar origen. |
| `superseded_rescheduled` | `kickoff IS DISTINCT FROM g.kick` | Ventana del calendario anterior (reprogramación). Se **conserva intacta** como evidencia histórica. |
| `suspended_or_postponed` | `g.status IN ('PST','SUSP','CANC','ABD','INT')` | Partido aplazado, suspendido o cancelado. |
| `overdue_unrequested_after_kick` | `finished IS NULL AND requested IS NULL AND as_of >= g.kick` | Ventana vencida tras el inicio sin haber sido solicitada. |
| `overdue_requested_unfinished_after_kick` | `finished IS NULL AND requested IS NOT NULL AND as_of >= g.kick` | Solicitud iniciada pero sin finalizar después del inicio (**nunca** se etiqueta como `capture_pending`). |
| `operational_error_or_unrun` | `finished IS NOT NULL AND error IS NOT NULL` | Error operativo del worker o ventana con error registrado. |
| `invalid_quotes_payload` | `finished IS NOT NULL AND error IS NULL` y `quotes` es tipo JSON inesperado (distinto de `array`/`object`/`null`) | Payload malformado: **no** prueba ausencia de oferta del proveedor. |
| `no_price_verified_empty` | `finished IS NOT NULL AND error IS NULL`, `quotes` es `NULL`/JSON `null`/`[]`/`{}` y `provider_checked = true` | Captura finalizada sin precio utilizable **con verificación del proveedor**. |
| `no_price_unverified` | `finished IS NOT NULL AND error IS NULL`, `quotes` es `NULL`/JSON `null`/`[]`/`{}` y `provider_checked = false` | Captura finalizada sin precio utilizable **sin verificación**: **no** permite atribuir falta de cobertura al proveedor. |
| `capture_pending` | `finished IS NULL`, anterior a `kick`, y (`target <= as_of` o `retry_at <= as_of`) | Captura pendiente o en espera de reintento antes del inicio. |
| `future_not_due` | `finished IS NULL` y aún no vencida | Ventana futura todavía no exigible (no implica precio disponible). |
| `captured_with_verified_origin` | Capturada sin error, cuotas no vacías, `provider_checked = true` y `provider_updated_at < g.kick` | Precio disponible **y** procedencia del proveedor verificada antes del inicio. |
| `captured_unverified_origin` | Capturada sin error y cuotas no vacías, sin verificación completa de origen | Precio disponible **sin** verificación completa de origen del proveedor. |

## 2. Regla de atribución
- Solo `no_price_verified_empty` cuenta con la bandera `provider_checked = true` para considerar una ausencia verificada.
- `no_price_unverified` y `invalid_quotes_payload` **no** se atribuyen automáticamente a falta de cobertura del proveedor.

## 3. Pruebas reales en PostgreSQL
- [`docs/schedule-windows-reconciliation.sql`](schedule-windows-reconciliation.sql): SQL read-only validado con `EXPLAIN` sobre el esquema vigente.
- [`tests/schedule-windows.sql`](../tests/schedule-windows.sql): ejecutada en contenedor efímero `postgres:15-alpine` por CI (`schedule-windows-sql`), probando los **14 estados** incluyendo filas idénticas con `provider_checked = true` vs `false`, payload JSON inválido y solicitud sin finalizar después del inicio.
- [`tests/schedule-windows.cjs`](../tests/schedule-windows.cjs): verifica higiene read-only, columnas reales y paridad exacta de los 14 estados entre doc, SQL y test SQL.
