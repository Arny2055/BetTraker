# Propuesta verificable de cierre autónomo extremo a extremo (`#13` · `#32`)

> **Principio rector:** integrar documentación, pruebas aisladas o código en `main` **NO** certifica autonomía productiva. La autonomía solo se certifica cuando cada tramo de la cadena **`captura → decisión → entrega → liquidación → vigilancia`** pasa de `NO_EVIDENCE` a **`PASS`** con lecturas no mutantes tras al menos **un ciclo diario completo** y **un ciclo de actualización de ligas**, sin intervención manual ni relajación de guardas.

## 1. Matriz instrumentada de estado (`PASS` / `FAIL` / `NO_EVIDENCE` — sin cifras privadas)

| Etapa | Sub-tramo | Estado actual | Ventana / periodo observado | Referencia de evidencia (no sensible) | Bloqueo / condición para `PASS` |
|---|---|---|---|---|---|
| **1. Captura** | Calendario y ventanas futuras (`#28`) | **`NO_EVIDENCE`** | Pendiente ciclo diario + actualización de ligas | `docs/schedule-windows-reconciliation.sql`, `docs/schedule-windows-actionable-alerts.sql` (CI ✅) | Confirmar `0` alertas `actionable_upcoming_*` sostenidas y revisar `unknown_enablement` en ciclo natural |
| **1. Captura** | Estadísticas en vivo (`#34` `v7`) | **`NO_EVIDENCE`** | Post-despliegue `v7` (1 ejecución natural `200`/`ok` observada; sin transitorio real) | Issue `#34`, `tests/match-stats-worker.cjs`, PR `#44` PostgREST HTTP RPC ✅ | Observar ciclo diario completo + autorización separada de Etapa 2 SQL/worker |
| **2. Decisión** | Validación prospectiva Copilot (`#32` · T8) | **`NO_EVIDENCE`** | Diagnóstico sintético y SQL ejecutable listos; contraste privado pendiente de muestra | `docs/validation-prospective-readiness.sql`, `tests/validation-calibration.cjs` (CI ✅) | Alcanzar `min_prospective_sample >= 50` sin rebajas y ejecutar contraste privado (`gates` desactivados) |
| **3. Entrega** | Despacho y deduplicación Telegram (`#22`) | **`NO_EVIDENCE`** | Actividad reciente confirmada en lectura; sin auditoría de ciclo diario completo | `tests/live-paper-push.sql` en `sql-tests` (CI ✅) | Confirmar en ciclo natural: `0` duplicados por `delivery_id`, `403` con enfriamiento, autorizaciones ≠ entregas |
| **4. Liquidación** | Resultados canónicos y reprogramados | **`NO_EVIDENCE`** | Reglas SQL validadas en pruebas aisladas; falta cierre de ciclo diario completo | `tests/live-paper-push.sql`, `docs/schedule-windows-reconciliation.sql` | Confirmar `0` liquidaciones no terminales y preservación de `entry_kick`/`eval_state` en ciclo real |
| **5. Vigilancia** | Capacidad y recuperación de histórico (`#31`) | **`PASS` (parcial) / `NO_EVIDENCE` (ciclo diario)** | Lectura reciente con margen bajo umbrales aprobados y último mantenimiento sin error; falta siguiente ciclo diario | `docs/capacity-and-recovery.sql`, `capacity-sql`, `scripts/test-pg17-behavioral.py` (`10/10` ✅) | Confirmar siguiente `betags-r2-daily-recovery-test` y `betags-storage-daily` en verde |
| **5. Vigilancia** | Aislamiento multiusuario (`#33`) y reproducibilidad (`#21`) | **`PASS` (capas 1–3 + suite PG17 sintética) / `NO_EVIDENCE` (reconstrucción total)** | Edge Functions de registro/recuperación alineadas byte a byte con `main`; inventario `110/110` | `tests/isolation-negative.cjs`, `scripts/test-pg17-behavioral.py` (`13/13` ✅), `pg17-replay` | Resolver reconciliación privada autorizada de bloqueadores `#21` sin silenciar fallas |

## 2. Reglas de verificación por etapa (`captura → decisión → entrega → liquidación → vigilancia`)

- **Captura:** `0` cuotas aceptadas con `finished >= kick`; `0` recapturas post-inicio; gracia por ventana acotada antes del kickoff (`5m → 2m`); `unknown_enablement` reportado sin ocultar ligas activas.
- **Decisión:** `fit_cutoff < observed_at`, `fit_cutoff < eval_start`, `known_at < eval_start` en baseline; `no_events_observed_unverified_opportunities` (también con snapshots elegibles) no acredita que se evaluaron oportunidades; `insufficient_prospective_sample` ≠ rendimiento `0`; `gates_enabled = false`.
- **Entrega:** `decision_id`/`delivery_id` deduplicados; una confirmación normalizada compartida por varias decisiones se marca `delivery_identity_conflict` y no cuenta como cobertura. Envíos agrupados requieren evidencia individual; sin spam ni pruebas mutantes en producción.
- **Liquidación:** solo `FT`/`AET`/`PEN`; reprogramados sin sobrescribir `entry_kick`.
- **Vigilancia:** `maint_status = 'ok'`, recuperación diaria verificada antes de evicción, margen bajo umbrales aprobados, cero permisos de `anon`/`authenticated` en `scanner.*`.

## 3. Regla de gobierno
- Ninguna migración DDL, despliegue de Edge Function, activación de *gates* Copilot ni cambio de cron se ejecuta sin autorización explícita y separada del propietario.
- PR `#30` permanece congelado hasta cerrar la certificación operativa autónoma.
