# Estados terminales y reintentos acotados de estadísticas de partido (Issue #34 · T10)

Documenta el ciclo real de `scanner-match-stats` + `public.sc_match_stats_finish` y la mejora acotada de este PR (**sin duplicar PR #19, sin tocar cron ni consultar producción**).

## 1. Taxonomía de resultados del worker (`scanner-match-stats`)

| Señal | Causa | Acción inmediata |
|---|---|---|
| `saved` (`error: null`) | Estadísticas válidas de ambos equipos (`normalizeTeams`) | Persiste `payload`, reinicia `failures = 0`; si es terminal confirmado (`FT`/`AET`/`PEN` y `kick < now-150m` o doble confirmación `>=50s`), fija `final = true` y `next_at = 'infinity'`. |
| `no_coverage` (`error: null`) | El proveedor respondió correctamente pero la fila (o `half=true`) carece de estadísticas numéricas para ambos equipos | Se contabiliza separado de errores HTTP; **conserva** cualquier `payload` previo. En `sc_match_stats_finish`, si no había `payload`, pasa a `unavailable` con espera de `10 min` (`FT`/`AET`/`PEN`) o `3 min` (en vivo). |
| `missing` (`error: null`) | El `fid` (o sus equipos) no apareció en `raw.response` | Contabilizado aparte de `no_coverage` y de `provider_error`; no borra datos previos. |
| `provider_error` / `rate_limited` | HTTP `429`/cuota, `5xx`, error JSON del proveedor o fallo de red/timeout | Interrumpe el bucle de 3 lotes para proteger cuota y registra el error en `sc_match_stats_finish` (`retry` a `3 min`, `failures + 1`). |
| DB `5xx` / `TimeoutError` / `AbortError` | Fallo transitorio hablando con PostgREST | Ahora devuelve HTTP **`503`** (en lugar de `403` ambiguo), preservando `403` solo para autorización inválida o errores no transitorios. |

## 2. Propuesta de seguimiento en SQL (NO aplicada en este PR)
- Hoy `scanner.match_stat_due()` detiene el reintento automático de partidos terminados cuando `failures >= 3` o `kick < now() - 4h`, **pero** una nueva apertura de usuario (`requested_at >= now() - 50s`) puede volver a encolar partidos sin cobertura histórica.
- En un PR de migración posterior (sujeto a revisión y autorización) conviene añadir un estado terminal explícito para falta permanente de cobertura o un tope de enfriamiento (p. ej. `failures >= 6` tras `FT + 4h`) sin borrar nunca `payload` ya capturado.

## 3. Impacto estimado y reversión
- **Impacto:** cero llamadas adicionales a API-Football; solo añade dos contadores en el JSON de respuesta (`missing`, `no_coverage`) y distingue `503` vs `403` en errores transitorios del worker. Mantiene intacto el contrato con `sc_match_stats_finish`.
- **Reversión:** revertir la rama antes de desplegar.
