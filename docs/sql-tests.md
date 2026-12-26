# Clasificación y ejecución de pruebas SQL (`tests/*.sql`)

Este documento clasifica las **11 suites SQL** del repositorio según sus dependencias reales (issue **#22** · **T2**).

> **Principio de honestidad:** las comprobaciones estáticas (archivo no vacío, balance `BEGIN`/`ROLLBACK`) **no** se cuentan como evidencia de comportamiento. Solo las suites clasificadas como **Tier A** se ejecutan hoy de forma conductual real en CI sobre un contenedor efímero `postgres:15-alpine` sin acceso a producción.

## Funciones extraídas verbatim por `scripts/run-sql-ci.py` (5 en total)

Un guardia automático (`assert_latest_sources()`) verifica que cada función se extrae de la **migración más reciente** que la define en `supabase/migrations/`:

1. `scanner.frequency_rules_enabled` — `20261218051132_betags_bot_venue_frequency_rules.sql` (dependencia auxiliar)
2. `scanner.frequency_pass` — `20261218051132_betags_bot_venue_frequency_rules.sql`
3. `scanner.live_paper_result` — `20261220043440_live_paper_bots_owner_trial.sql`
4. `scanner.live_paper_offer` — `20261220044057_live_paper_adjustable_minutes_and_prices.sql`
5. `scanner.live_paper_push_payload` — `20261220232403_live_owner_pilot_models_all_leagues.sql` (preserva precisión de cuota `p.price::text`, etiqueta de modelo y marcas de captura/vencimiento)

## Matriz de clasificación

| Suite | Nivel | Ejecuta en CI hoy | Dependencias / bloqueo |
|---|---|---|---|
| `tests/live-paper.sql` | **Tier A** | **Sí** | Carga verbatim `scanner.live_paper_offer` y `scanner.live_paper_result`. |
| `tests/live-paper-push.sql` | **Tier A** | **Sí** | Carga verbatim `scanner.live_paper_push_payload` vigente (incluye regresión >2 decimales y etiquetas de modelo). |
| `tests/venue_frequency.sql` | **Tier A** | **Sí** | Carga verbatim `scanner.frequency_rules_enabled` + `scanner.frequency_pass` con `plpgsql.check_asserts=on`. |
| `tests/backtesting.sql` | **Tier B** | No (bloqueada por T1) | Requiere esquema completo (`public.sc_backtest`, `scanner.market_history`, `scanner.odds_checks`) y transacción `BEGIN; ... ROLLBACK;`. |
| `tests/live-btts-owner-pilot.sql` | **Tier B** | No (bloqueada por T1) | Requiere `scanner.live_btts_*`, `scanner.live_research_fits` y `public.sc_live_btts_status`. |
| `tests/live-intelligence.sql` | **Tier B** | No (bloqueada por T1) | Requiere `scanner.live_intelligence_*` y `scanner.live_research_feed`. |
| `tests/live-owner-pilots.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `auth.*` + `vault.*`. |
| `tests/rescheduled-signals.sql` | **Tier B** | No (bloqueada por T1) | Requiere `public.sc_games`, `public.sc_picks`, `scanner.fixture_schedule_events`. |
| `tests/scanner.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `auth.*`. |
| `tests/direct-match-dispatch.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `vault.*` + `public.sc_sync`. |
| `tests/match-push-wakeup.sql` | **Tier C** | No (T1 + mocks) | Requiere esquema completo + `vault.*` + `pg_net` (`net.*`). |

## Seguridad y uso local (solo contenedor efímero)

- **Prohibido usar contra túneles SSH, proxies o instancias locales persistentes.**
- `scripts/run-sql-ci.py` valida que el destino sea `localhost`/`127.0.0.1`/`::1` con puerto explícito y base `/postgres` o `/test`, **rechaza** query strings/fragmentos y variables `PGHOST`, `PGHOSTADDR`, `PGSERVICE`, `PGSERVICEFILE`, `PGPASSFILE`, `PGPORT`, `PGDATABASE`, `PGOPTIONS`, `PGSYSCONFDIR`, `PGCLIENTENCODING`, ejecuta `psql -X` (ignora `.psqlrc`) y fuerza `plpgsql.check_asserts=on`.
- Paridad de motor: CI actual usa `postgres:15-alpine` para verificar el subconjunto Tier A; en una fase posterior (tras #21 · T1) conviene añadir una matriz con **PostgreSQL 17** para mayor paridad con el entorno gestionado.

```bash
python3 scripts/run-sql-ci.py --self-test
docker run -d --name betags-pg-test -e POSTGRES_PASSWORD=test -p 127.0.0.1:54329:5432 postgres:15-alpine
until docker exec betags-pg-test pg_isready -U postgres; do sleep 1; done
TEST_DATABASE_URL="postgresql://postgres:test@127.0.0.1:54329/postgres" python3 scripts/run-sql-ci.py
docker rm -f betags-pg-test
```
