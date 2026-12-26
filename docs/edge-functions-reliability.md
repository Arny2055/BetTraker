# Fiabilidad de integraciones externas (`supabase/functions/`)

Inventario y política explícita de límites de tiempo, autenticación, CORS y manejo de errores para las **14 Edge Functions versionadas** en `main` (issue **#25** · **T3**). No incluye identificadores internos, claves ni nombres de secretos.

## Política estándar

1. **Timeouts obligatorios:** toda llamada saliente (`fetch` directo o vía cliente Supabase) debe tener `AbortSignal.timeout(...)` explícito acorde al presupuesto del worker (`4–25 s`).
2. **Mapeo de errores transitorios vs. resultado incierto:**
   - En `scanner-register`, `sc_registration_limit` **sí** puede incrementar el contador de rate-limit si alcanza Postgres antes de vencer; sin embargo, no crea ninguna cuenta, por lo que `503` `{ code: "failed" }` con `X-Retryable: true` indica ausencia de riesgo de cuenta duplicada (sujeto al límite por IP), no ausencia absoluta de efectos secundarios.
   - Durante o después de una operación no idempotente (`sc_owner_consume`, `auth.admin.createUser`, `auth.admin.updateUserById`): un timeout, fallo de red (`AuthRetryableFetchError`/`status: 0`) o `5xx` responde con **`503`** `{ code: "uncertain" }` y **`X-Retryable: false`** — **nunca** promete reintento automático seguro.
   - `timedFetch` combina la señal del llamador (`init.signal` o `Request.signal`) con `AbortSignal.timeout(15000)` vía `AbortSignal.any`; si `AbortSignal.any` no está disponible en el runtime, recurre a `AbortController` + `setTimeout(15000)` con limpieza en `finally`.
   - En `scanner-register` y `scanner-owner-reset`, el tope de `15 s` es **por llamada** (hasta `~30 s` en el peor caso de dos llamadas secuenciales: RPC + Auth Admin). El cliente en `index.html` no ejecuta reintentos automáticos y muestra mensajes explícitos de verificación previa ante `code === "uncertain"`.
3. **Autorización explícita:**
   - Workers internos / cron: cabecera compartida dedicada validada contra secreto en almacén seguro (sin JWT de usuario).
   - Endpoints de navegador (`scanner-register`, `scanner-owner-reset`, `betags-r2-history`): allowlist estricta de `Origin` (`https://betagspro.com`, `https://www.betagspro.com`, `https://arny2055.github.io`) con `Vary: Origin`.
4. **Cero fugas de secretos:** no registrar tokens, cuerpos de respuesta externos ni trazas internas en logs o respuestas HTTP.
5. **Pruebas offline:** validar éxito, timeout, errores devueltos por el SDK, resultado incierto (`X-Retryable: false`), cancelación de `Request.signal` y CORS mediante dobles locales (`tests/domain-cors.cjs`, `tests/fn-timeouts.cjs`, `tests/free-tier-autonomy.cjs`, `tests/historical-backfill.cjs`).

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
| `scanner-owner-reset` | cliente DB/Auth | `15000` por llamada (`~30 s` máx., PR #19) | CORS allowlist (`503 uncertain`, `X-Retryable: false` en fallo ambiguo) | Supabase Auth/REST |
| `scanner-register` | cliente DB/Auth | `15000` por llamada (`~30 s` máx., PR #19) | CORS allowlist (`503 failed` pre-mutación; `503 uncertain`, `X-Retryable: false` en `createUser`) | Supabase Auth/REST |
| `scanner-sync` | 2 | `16000`, `25000` | Cabecera `x-scanner` | `v3.football.api-sports.io` |
| `scanner-telegram` | 1 | `9000` | Cabecera `x-scanner` | `api.telegram.org` |

## Próxima mejora incremental (fuera del alcance de PR #19)

- Evaluar extraer un helper mínimo compartido (`_shared/cors.ts` y `_shared/http.ts`) solo cuando se toque de nuevo más de una función de navegador, asegurando compatibilidad con `deploy_edge_function` y los tests que cargan cada archivo con `stripTypeScriptTypes`.
- Verificar idempotencia y reintentos acotados en `scanner-telegram` / `betags-match-push` en una tarea separada.
