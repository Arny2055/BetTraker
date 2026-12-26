# Conciliación de ventanas de captura y calendario vigente (Issue #28)

Especificación de estados mutuamente excluyentes para conciliar ventanas programadas (`scanner.odds_checks`) contra el calendario actual (`public.sc_games`) **sin alterar, sobrescribir ni recalcular históricos**. Evita duplicar el alcance de métricas globales de **#26** (T5).

## 1. Estados mutuamente excluyentes (orden de precedencia)

| Estado | Regla | Significado operativo |
|---|---|---|
| `source_verification_needed` | `finished IS NOT NULL AND error IS NULL` y (`finished >= g.kick` o `provider_at >= g.kick`) **cuando `kickoff = g.kick`** | Posible fuga temporal en ventana vigente: **excluir** de elegibles, estadísticas y CLV hasta verificar origen. |
| `superseded_rescheduled` | `odds_checks.kickoff IS DISTINCT FROM g.kick` | Ventana del calendario anterior (reprogramación hacia adelante o atrás). Se **conserva intacta** como evidencia histórica; no equivale a fallo del proveedor. |
| `suspended_or_postponed` | `g.status IN ('PST','SUSP','CANC','ABD','INT')` | Partido aplazado, suspendido o cancelado. Congelar evaluación sin mezclar con falta de cobertura. |
| `missing_coverage` | `finished IS NOT NULL` y (`error IS NOT NULL`, `quotes IS NULL` o vacío) en ventana vigente no suspendida | Ventana terminada sin cuotas válidas del proveedor. |
| `capture_pending` | `finished IS NULL` y (`target <= now` o `retry_at <= now`) | Captura pendiente o en espera de reintento dentro de su ventana válida. |
| `active_valid` | Resto de ventanas alineadas (`odds_checks.kickoff = g.kick`) | Ventana vigente programada o capturada limpiamente antes de `kick`. |

## 2. Propiedades garantizadas
1. **Conservación histórica:** ninguna clasificación borra ni modifica `odds_checks.kickoff`, `entry_kick` ni `rescheduled_to`.
2. **Idempotencia:** ejecutar la conciliación múltiples veces sobre el mismo corte produce conteos y asignaciones idénticos.
3. **Protección contra fuga temporal:** una captura cuya hora efectiva (`finished` o `provider_at`) sea igual o posterior al inicio real del partido (`g.kick`) nunca entra en el conjunto `active_valid`.
4. **Separación de causas:** distingue explícitamente reprogramación (`superseded_rescheduled`), suspensión (`suspended_or_postponed`), falta de cobertura (`missing_coverage`), captura pendiente (`capture_pending`) y verificación de origen (`source_verification_needed`).

## 3. Verificación y límites
- Consulta read-only: [`schedule-windows-reconciliation.sql`](schedule-windows-reconciliation.sql).
- Fixtures sintéticos offline: [`tests/schedule-windows.cjs`](../tests/schedule-windows.cjs) (reprogramaciones `+21h`, `+17h`, `-4h`, `-30m`, suspensiones, falta de cobertura, pendiente, fuga temporal e idempotencia).
- **Límite:** no ejecuta escrituras ni recalcula señales en producción. La validación estadística de semántica corresponde a ChatGPT.
