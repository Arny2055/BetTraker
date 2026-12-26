# Propuesta verificable de cierre autónomo extremo a extremo (`#13` · `#32`)

> **Principio rector:** integrar documentación, pruebas aisladas o código en `main` **NO** certifica autonomía productiva. La autonomía solo se certifica cuando cada tramo de la cadena **`captura → decisión → entrega → liquidación → vigilancia`** cumple criterios objetivos de lectura real durante al menos **un ciclo diario completo** y **un ciclo de actualización de ligas**, sin intervención manual ni relajación de guardas.

## 1. Cadena operativa verificable (`captura → decisión → entrega → liquidación → vigilancia`)

| Etapa | Artefacto / evidencia de lectura no mutante | Criterio de aprobado (objetivo) | Qué NO cuenta como aprobado | Reversión / contención |
|---|---|---|---|---|
| **1. Captura** (calendario, cuotas, estadísticas) | `docs/schedule-windows-reconciliation.sql`, `docs/schedule-windows-actionable-alerts.sql` (`#28`), logs HTTP `scanner-match-stats` (`#34`) | `0` alertas `actionable_upcoming_missing` / `actionable_upcoming_overdue` sostenidas sin explicación; `0` cuotas aceptadas con `finished >= kick`; `scanner-match-stats` sin ráfagas `5xx` ni loops en `unavailable` | Cron en `succeeded` sin verificar efecto real; recapturar cuotas post-kick; mezclar catálogo histórico previo a activación | Revertir worker (`cbcfd0c`) o rollback SQL transaccional (`#34`); nunca alterar historial |
| **2. Decisión** (modelos, Copilot, filtros) | `docs/validation-protocol-t8.md`, `tests/validation-calibration.cjs`, `docs/validation-prospective-readiness.sql` (`#32`) | Cero fuga temporal (`fit_cutoff < observed_at`, `known_at < eval_start`); embudo operativo separado de cohorte de calibración; mínimos de muestra intactos (`gates` sin activar hasta contraste prospectivo privado con muestra suficiente) | Tratar falta de muestra como rendimiento `0`; usar historial reconstruido como prospectivo; bajar mínimos | Mantener *gates* desactivados / solo observación |
| **3. Entrega** (Telegram y notificaciones) | Auditoría de cola/intentos Telegram (`éxito`, `rechazo 403`, `reintento`), idempotencia de entrega por `delivery_id`, `tests/live-paper-push.sql` (`#22`) | Cero envíos duplicados por reintento; chats bloqueados (`403`) respetan enfriamiento/exclusión sin saturar cola; autorizaciones ≠ entregas | Asumir entrega a partir de autorización; simular spam en producción | Contener envíos en cola sin borrar auditoría |
| **4. Liquidación** (resultados, CLV, reprogramados) | Integridad de resultados canónicos (`FT`/`AET`/`PEN`), exclusión de reprogramados sin mezcla de kickoffs, `tests/live-paper-push.sql` | Cero liquidaciones con resultado no terminal; eventos reprogramados preservan su `entry_kick` y `eval_state` sin corrupción | Sobrescribir `entry_kick` o liquidar partidos `PST`/`SUSP`/`CANC` | Conservar filas históricas intactas |
| **5. Vigilancia** (capacidad 500 MB, R2, aislamiento, reproducibilidad) | `docs/capacity-and-recovery.sql` (`#31`), `tests/isolation-negative.cjs` + `scripts/test-pg17-behavioral.py` (`#33`), `pg17-replay` inventario `110/110` (`#21`) | BD con margen bajo válvulas implementadas (`380`/`430`/`450 MB`); último mantenimiento R2 `maint_status = 'ok'`; recuperación diaria verificada antes de cualquier evicción; `0` permisos indebidos en `scanner.*` | Confiar en `pg_database_size` sin revisar `maint_status` ni recuperación R2; asumir que *stubs* de CI prueban paridad total | Válvulas automáticas (`380 MB` → `8d` retención; `450 MB` bloquea restore); `VACUUM FULL` solo con ventana autorizada |

## 2. Criterios de evidencia prospectiva para Copilot (`#32` · T8)

Antes de ejecutar el **contraste prospectivo privado** (sin habilitar *gates* ni cambiar reglas):
1. **Muestra mínima prospectiva sin rebaja:** alcanzar `min_sample` en cohorte común `(fid, calendar_version, market, horizon)` con `origin = 'prospective'` y resultado canónico terminal confirmado (`FT`/`AET`/`PEN`).
2. **Corte temporal estricto:** `fit_cutoff < observed_at`, `fit_cutoff < eval_start`, `observed_at >= eval_start`, y en el baseline congelado `known_at < eval_start`.
3. **Auditoría operativa independiente:** decisiones, bloqueos, autorizaciones y entregas reales deduplicadas por identidad propia (`decision_id`/`delivery_id`), reportando aparte cuántas entregas quedaron fuera de calibración y por qué motivo.
4. **Cero conflictos canónicos:** `outcome_conflict = 0` antes de emitir cualquier comparación entre modelos.

## 3. Regla de gobierno
- Ninguna migración DDL, despliegue de Edge Function, activación de *gates* Copilot ni cambio de frecuencia de cron se ejecuta sin autorización explícita y separada del propietario.
- PR `#30` permanece congelado hasta cerrar la certificación operativa autónoma.
