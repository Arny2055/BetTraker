# Protocolo diagnóstico de validación temporal y calibración (Issue #32 · T8)

Entrega diagnóstica de solo lectura y pruebas sintéticas (**sin bajar mínimos, sin cambiar modelos ni reglas productivas, y sin publicar métricas ni parámetros reservados**).

## 1. Cohorte solicitada y claves estructuradas
- Filtra explícitamente cada fila contra la cohorte solicitada **`(market, horizon, calendar_version)`** (`outside_requested_cohort`). Si se pide `O / 360` y solo entran registros `X / 60`, devuelve `common_cohort = 0` y `comparable = false`.
- Usa claves estructuradas (`JSON.stringify([...])`) en lugar de concatenación con delimitadores para evitar colisiones.

## 2. Validación estricta y horizonte (binario y `1X2`)
- Rechaza fechas inválidas (`invalid_date`), `horizon <= 0` (`invalid_horizon`), probabilidades fuera de `[0,1]` o no finitas (`invalid_probability`), etiquetas fuera de `{0,1}` (`invalid_outcome`) y vectores `1X2` inválidos (`invalid_three_way_vector`).
- Exige `observed_at` dentro de `[current_kick - horizon - maxAgeMinutes, current_kick - horizon]` y `fit_cutoff < min(observed_at, eval_start)` por fila/modelo.
- **Resultado canónico:** une por `(fid, calendar_version, market)`; excluye unidades con resultados contradictorios entre modelos (`outcome_conflict`).
- **Mismas guardas en `1X2`:** `evalThreeWay` aplica idénticos filtros de cohorte, calendario, horizonte, `fit_cutoff`, resultado canónico y validación vectorial.

## 3. Baseline prospectivo congelado (confirmación temporal real)
- Exige **`known_at < eval_start`** (no basta `observed_at < eval_start`), `observed_at < eval_start`, `origin = 'prospective'`, mismo `(market, horizon, calendar_version)`, desenlace canónico confirmado y deduplicación por unidad/origen. Registra filas descartadas por desenlace tardío o no confirmado (`train_excluded_late_or_unconfirmed`).

## 4. Dos embudos separados (operación real vs. calibración comparativa)
- **`operations` (embudo operativo real):** contabiliza decisiones, bloqueadas, autorizaciones y entregas sobre **todos** los registros prospectivos válidos de la cohorte solicitada — **aunque falte el snapshot de otro modelo**. Deduplica por `decision_id` y `delivery_id` para que reintentos jamás inflen conteos, y nunca equipara `decisions` con `authorizations`.
- **`phases.common_cohort` (embudo comparativo):** restringe exclusivamente el cálculo de Brier, log-loss y calibración a unidades donde todos los modelos comparados tienen snapshot válido.
- Reporta **todas** las causas bloqueantes coexistentes (`blocking_reasons`) más `first_limiting_condition`.
