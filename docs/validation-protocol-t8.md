# Protocolo diagnóstico de validación temporal y calibración (Issue #32 · T8)

Primera entrega diagnóstica de solo lectura y pruebas sintéticas (**sin bajar mínimos, sin cambiar modelos ni reglas productivas, y sin publicar métricas ni parámetros reservados**).

## 1. Validación estricta de entradas y horizonte
- **Fechas y calendario:** rechaza cualquier fila con `observed_at`, `current_kick` o `fit_cutoff` ausente/inválido (`invalid_date`), o sin `horizon` positivo (`invalid_horizon`).
- **Horizonte con tolerancia explícita:** solo son elegibles snapshots dentro de `[current_kick - horizon - maxAgeMinutes, current_kick - horizon]` (`outside_horizon` / `stale_snapshot`). Una predicción `1 min` antes del inicio con `horizon = 360` queda excluida. El desempate determinístico elige el **último snapshot elegible** (`max observed_at`, luego mayor `id` lexicográfico).
- **Probabilidades y etiquetas válidas:** rechaza `p` no finita o fuera de `[0, 1]` (`invalid_probability`, p. ej. `p = 1.2`), etiquetas binarias fuera de `{0, 1}` (`invalid_outcome`) y vectores `1X2` inválidos (claves faltantes, valores fuera de `[0, 1]` o suma distinta de `1`, `invalid_three_way_vector`). El recorte `ε = 1e-15` se aplica **exclusivamente** al log-loss de probabilidades válidas extremas (`0.0` / `1.0`).
- **Linaje de ajuste por fila/modelo:** exige `fit_cutoff < observed_at` y `fit_cutoff < eval_start` por cada registro (`fit_after_observation`), no solo un corte global.
- **Liquidación canónica:** el resultado confirmado se une por `(fid, calendar_version, market)`; ante resultados contradictorios entre modelos de la misma unidad, la unidad completa se excluye (`outcome_conflict`).

## 2. Embudo explícito por unidad y por decisión
- Devuelve explícitamente: `universe`, `valid_inputs`, `horizon_eligible`, `confirmed`, `deduped_entries`, `common_cohort`, **`evaluated_candidates`**, **`simulations`**, **`decisions`**, **`authorizations`** y **`deliveries`**.
- **Decisiones y entregas por `(model, unit)`** (nunca `.some()` por partido, para no ocultar una decisión no entregada cuando otro modelo sí entregó).
- Reporta **todas** las causas bloqueantes coexistentes (`blocking_reasons`) además de `first_limiting_condition`.

## 3. Baseline prospectivo congelado vs. descriptivo
- **`frozen_train_baseline`:** prevalencia congelada sobre registros de entrenamiento estrictamente anteriores a `eval_start` del mismo mercado y horizonte.
- **`descriptive_in_sample_baseline`:** prevalencia observada en la misma muestra evaluada (etiquetada explícitamente como descriptiva, nunca como baseline prospectivo).

## 4. Pruebas sintéticas ([`tests/validation-calibration.cjs`](../tests/validation-calibration.cjs))
Cubre todos los contraejemplos de revisión (`observed_at='n/a'`, `p=1.2`, snapshot `1 min` antes del inicio vs elegible, conflicto de resultado entre modelos, `fit_cutoff` tardío por fila, dos decisiones en un mismo partido con una entregada y otra no, vector `1X2` inválido, probabilidades extremas válidas, cohorte pequeña, cero autorizaciones y exclusión de reconstruidos).
