# Fiabilidad de integraciones externas (`supabase/functions/`)

Inventario y política explícita de límites de tiempo, autenticación, CORS y manejo de errores para las **14 Edge Functions versionadas** en `main` (issue **#25** · **T3**). No incluye identificadores internos, claves ni nombres de secretos.

## Política estándar

1. **Timeouts obligatorios:** toda llamada saliente (`fetch` directo o vía cliente Supabase) debe tener `AbortSignal.timeout(...)` explícito acorde al presupuesto del worker (`4–25 s`).
2. **Mapeo de errores transitorios:** errores `5xx`, `AbortError` y `TimeoutError` deben responder con **`503`** reintentable (nunca `400 invalid` ni `403` ambiguo).
3. **Autorización explícita:**
   - Workers internos / cron: cabecera compartida dedicada validada contra secreto en almacén seguro (sin JWT de usuario).
   - Endpoints de navegador (`scanner-register`, `scanner-owner-reset`, `betags-r2-history`): allowlist estricta de `Origin` (`https://betagspro.com`, `https://www.betagspro.com`, `https://arny2055.github.io`) con `Vary: Origin`.
4. **Cero fugas de secretos:** no registrar tokens, cuerpos de respuesta externos ni trazas internas en logs o respuestas HTTP.
5. **Pruebas offline:** validar éxito, timeout, fallo y CORS mediante dobles locales (`tests/domain-cors.cjs`, `tests/fn-timeouts.cjs`, `tests/free-tier-autonomy.cjs`, `tests/historical-backfill.cjs`).

## Inventario de las 14 Edge Functions versionadas

| Función | Llamadas externas (`fetch`) | Timeout (`ms`) | Autenticación / guarda | Dominios externos principales |
|---|---:|---|---|---|
| `betags-api-usage` | 1 | `12000` | Cabecera `x-scanner` | `v3.football.api-sports.io` |
| `betags-backfill` | 1 | `16000` | Cabecera `x-backfill` (en reposo) | `v3.football.api-sports.io` |
| `betags-live-paper-push` | 2 | `4000` | Token interno / Web Push | Web Push (`web.push.apple.com`, endpoints dinámicos) |
| `betags-live-telegram` | 2 | `5000`, `3500` | Token interno | `api.telegram.org` |
| `betags-match-push` | 2 | `4000` | Token interno / Web Push | Web Push (`web.push.apple.com`, endpoints dinámicos) |
| `betags-r2-archive` | 1 | `15000` | Cabecera `x-worker` | Endpoint S3/R2 por env |
| `betags-r2-history` | 2 | `20000`, `20000` | `x-worker` (mantenimiento) / Bearer + CORS allowlist (usuario) | Endpoint S3/R2 por env |
| `scanner-link` | 1 | `9000` | Cabecera `x-scanner` | `api.telegram.org` |
| `scanner-live-research` | 5 | `20000` (RPC), `18000` (API) | Cabecera `x-scanner` (devuelve `503` en transitorios) | `v3.football.api-sports.io` |
| `scanner-match-stats` | 2 | `10000`, `16000` | Cabecera `x-scanner` | `v3.football.api-sports.io` |
| `scanner-owner-reset` | cliente DB/Auth | `15000` (`global.fetch`, PR #19) | CORS allowlist (devuelve `503 retry` en timeout) | Supabase Auth/REST |
| `scanner-register` | cliente DB/Auth | `15000` (`global.fetch`, PR #19) | CORS allowlist (devuelve `503 failed` en timeout) | Supabase Auth/REST |
| `scanner-sync` | 2 | `16000`, `25000` | Cabecera `x-scanner` | `v3.football.api-sports.io` |
| `scanner-telegram` | 1 | `9000` | Cabecera `x-scanner` | `api.telegram.org` |

## Próxima mejora incremental (fuera del alcance de PR #19)

- Evaluar extraer un helper mínimo compartido (`_shared/cors.ts` y `_shared/http.ts`) solo cuando se toque de nuevo más de una función de navegador, asegurando compatibilidad con `deploy_edge_function` y los tests que cargan cada archivo con `stripTypeScriptTypes`.
- Verificar idempotencia y reintentos acotados en `scanner-telegram` / `betags-match-push` en una tarea separada.
