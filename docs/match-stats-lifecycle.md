# Estados terminales y reintentos acotados de estadísticas de partido (Issue #34 · T10)

Entrega en **dos etapas** (**sin duplicar PR #19, sin tocar cron ni consultar producción**).

## Etapa 1 (este PR #38): robustez del worker y diagnósticos

| Señal / respuesta | Causa | Acción inmediata |
|---|---|---|
| `saved` (`error: null`) | Estadísticas válidas de ambos equipos (`normalizeTeams`) | Persiste `payload`, reinicia `failures = 0`; `final = true` al confirmarse terminal (`FT`/`AET`/`PEN` y `kick < now-150m` o doble confirmación `>=50s`). |
| `no_coverage` (`error: null`) | Respuesta válida sin estadísticas numéricas (`full` o `half`) | Contabilizado aparte de errores HTTP; conserva cualquier `payload` previo. |
| `missing` (`error: null`) | `fid` o equipos ausentes en `raw.response` | Contabilizado aparte de `no_coverage` y `provider_error`. |
| `provider_error` / `rate_limited` | HTTP `429`/cuota, `5xx`, error JSON del proveedor o fallo de red/timeout | Detiene el bucle de 3 lotes para proteger cuota. |
| **HTTP `503`** | DB `5xx`, `TimeoutError`, `AbortError` o rechazo de transporte en `fetch` (`DB_TRANSPORT`) | Distingue fallo transitorio de infraestructura frente a autorización. |
| **HTTP `403`** | Token ausente/inválido o rechazo DB `401`/`403` | Denegación de autorización real. |
| **HTTP `500`** | Claim inválido o error interno inesperado | Nunca se enmascara como `403` ni como `503`. |

### Observabilidad actual (consumo de contadores)
- **Hoy**, `{ attempted, saved, missing, no_coverage }` solo se devuelven en el cuerpo HTTP hacia `pg_net` (visible temporalmente en respuesta de invocación), **no se persisten de forma duradera**.
- **Nota de honestidad:** el modelo JS de `tests/match-stats-worker.cjs` solo documenta las invariantes de `sc_match_stats_finish`; **no** ejecuta las funciones SQL reales ni prueba la concurrencia de leases en PostgreSQL.

## Etapa 2 (PR de migración separado, sujeto a revisión y autorización)
1. Persistir agregados seguros diarios/por lote (`missing_n`, `no_coverage_n`, `rate_limited_n`, `provider_error_n`) sin almacenar cuerpos crudos del proveedor (respetando el presupuesto de `500 MB`).
2. Añadir política de enfriamiento/estado terminal explícito en `scanner.match_stat_jobs` / `scanner.match_stat_due()` para evitar que reaperturas de usuario re-encolen indefinidamente partidos sin cobertura tras `FT + 4h` (conservando siempre cualquier `payload` previo).
3. Ejecutar pruebas conductuales reales sobre PostgreSQL aislado cuando `#21` habilite la línea base.

## Reversión
- Solo modifica `scanner-match-stats/index.ts`, docs, test offline y CI (`deno-check`). Reversión: revertir la rama antes de desplegar.
