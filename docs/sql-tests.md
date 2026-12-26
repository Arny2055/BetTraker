# Clasificación y ejecución de pruebas SQL (`tests/*.sql`)

Este documento clasifica las **11 suites SQL** del repositorio según sus dependencias reales (issue **#22** · **T2**).

> **Principio de honestidad:** las comprobaciones estáticas (archivo no vacío, balance `BEGIN`/`ROLLBACK`) **no** se cuentan como evidencia de comportamiento. Solo las suites clasificadas como **Tier A** se ejecutan hoy de forma conductual real en CI sobre un contenedor efímero `postgres:15` sin acceso a producción.

## Matriz de clasificación

| Suite | Nivel | Ejecuta en CI hoy | Dependencias / bloqueo |
|---|---|---|---|
| `tests/live-paper.sql` | **Tier A** | **Sí** | Carga verbatim `scanner.live_paper_offer` y `scanner.live_paper_result` desde `supabase/migrations/`. |
| `tests/live-paper-push.sql` | **Tier A** | **Sí** | Carga verbatim `scanner.live_paper_push_payload` + definición mínima de fila `scanner.live_paper_picks`. |
| `tests/venue_frequency.sql` | **Tier A** | **Sí** | Carga verbatim `scanner.frequency_pass` + definición mínima de fila `public.sc_bots`. |
| `tests/backtesting.sql` | **Tier B** | No (bloqueada por T1) | Requiere esquema completo (`public.sc_backtest`, `scanner.market_history`, `scanner.odds_checks`) y transacción `BEGIN; ... ROLLBACK;`. |
| `tests/live-btts-owner-pilot.sql` | **Tier B** | No (bloqueada por T1) | Requiere `scanner.live_btts_*`, `scanner.live_research_fits` y `public.sc_live_btts_status`. |
| `tests/live-intelligence.sql` | **Tier B** | No (bloqueada por T1) | Requiere `scanner.live_intelligence_*` y `scanner.live_research_feed`. |
| `tests/live-owner-pilots.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `auth.*` + `vault.*`. |
| `tests/rescheduled-signals.sql` | **Tier B** | No (bloqueada por T1) | Requiere `public.sc_games`, `public.sc_picks`, `scanner.fixture_schedule_events`. |
| `tests/scanner.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `auth.*`. |
| `tests/direct-match-dispatch.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `vault.*` + `public.sc_sync`. |
| `tests/match-push-wakeup.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `vault.*` + `pg_net` (`net.*`). |

## Cómo ejecutar Tier A localmente (con Docker)

```bash
docker run -d --name betags-pg-test -e POSTGRES_PASSWORD=test -p 127.0.0.1:54329:5432 postgres:15-alpine
# esperar a que acepte conexiones:
until docker exec betags-pg-test pg_isready -U postgres; do sleep 1; done
TEST_DATABASE_URL="postgresql://postgres:test@127.0.0.1:54329/postgres" python3 scripts/run-sql-ci.py
docker rm -f betags-pg-test
```

`scripts/run-sql-ci.py` rechaza cualquier `TEST_DATABASE_URL` cuyo host no sea `localhost`, `127.0.0.1` o `::1` para evitar ejecuciones accidentales contra bases remotas.

## Plan para Tier B y Tier C (siguiente fase tras #21 · T1)

1. **Tier B:** una vez reconciliado el historial completo de migraciones en **#21 (T1)**, arrancar las migraciones desde cero sobre el contenedor efímero y ejecutar las 4 suites Tier B dentro de transacciones revertidas (`ROLLBACK`).
2. **Tier C:** añadir dobles locales mínimos de `auth.uid()`, `vault.decrypted_secrets` y `net.http_post` exclusivamente en el entorno efímero de pruebas (nunca en migraciones productivas).
