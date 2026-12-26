# Protocolo diagnóstico de validación temporal y calibración (Issue #32 · T8)

Primera entrega diagnóstica de solo lectura y pruebas sintéticas (**sin bajar mínimos, sin cambiar modelos ni reglas productivas, y sin publicar métricas ni parámetros reservados**).

## 1. Embudo explícito de fases (nunca convertir ausencia en rendimiento `0`)

| Fase | Qué contabiliza | Requisito faltante / motivo de bloqueo típico |
|---|---|---|
| `1_universe` | Total de registros observados | — |
| `2_pre_cutoff` | Predicciones `origin = 'prospective'` con `observed_at < kick` | `post_cutoff`, `reconstructed_excluded`, `rescheduled` |
| `3_confirmed` | Unidades con resultado confirmado (`FT`/`AET`/`PEN` + marcador completo) | `unconfirmed_result` |
| `4_deduped_unit` | Una sola predicción por `(model, fid, market, horizon)` (desempate determinístico: menor `observed_at`, luego menor `id`) | `duplicate_superseded` |
| `5_common_cohort` | Intersección exacta de unidades donde **todos** los modelos comparados tienen predicción válida | `missing_model_in_unit` |
| `6_evaluated_candidate` | Métricas calculadas sobre la **misma** cohorte común | `insufficient_sample` (sin ranking) |
| `7_simulation` | Señales evaluadas en modo simulación | — |
| `8_authorized` | Unidades autorizadas según permisos vigentes | `zero_authorizations` (distinto de `0 %` de acierto) |
| `9_delivered` | Entregas confirmadas efectivamente | `decided_not_delivered` (no se confunde con `0` decisiones) |

## 2. Reglas de comparabilidad y separación temporal
1. **Prospectivo vs. reconstruido:** registros marcados `origin = 'reconstructed'` jamás entran en la cohorte prospectiva.
2. **Corte temporal estricto:** el ajuste del modelo debe cumplir `fit_cutoff < eval_start`; ningún resultado de evaluación se reutiliza para elegir parámetros.
3. **Mercados binarios vs. mutuamente excluyentes:**
   - Binarios (`O`/`U`/`Y`/`N`): Brier $= \frac{1}{N}\sum (p_i - y_i)^2$, log-loss con recorte explícito $\varepsilon = 10^{-15}$, calibración por rangos (`[0,0.25)`, `[0.25,0.5)`, `[0.5,0.75)`, `[0.75,1]`) y referencia constante (prevalencia de la cohorte).
   - Mutuamente excluyentes 3 vías (`1`/`X`/`2`): Brier multiclase $= \frac{1}{N}\sum \sum_k (p_{i,k} - y_{i,k})^2$, log-loss multiclase $= -\frac{1}{N}\sum \log(\text{clip}(p_{i, y_i}, \varepsilon, 1-\varepsilon))$ y referencia uniforme / prevalencia.
4. **Compuerta de comparabilidad:** si el tamaño de la cohorte común es menor que `minSample`, el diagnóstico devuelve `comparable: false`, `reason: 'insufficient_sample'` y **no emite ranking**.

## 3. Cobertura de pruebas sintéticas ([`tests/validation-calibration.cjs`](../tests/validation-calibration.cjs))
Verifica exactitud matemática contra valores de referencia y los 9 casos borde exigidos en `#32`: resultado no confirmado, predicción posterior al corte, partido reprogramado, duplicados con desempate reproducible, modelo faltante, probabilidades extremas (`0.0`/`1.0`), cohorte pequeña, cero autorizaciones y decisiones sin entrega, además de exclusión de registros reconstruidos.

**Límite honesto:** esta entrega es una referencia sintética ejecutable y especificación de fases; la ejecución sobre funciones SQL reales de evaluación se añadirá en una fase posterior cuando `#21` habilite la línea base y ChatGPT valide la semántica.
