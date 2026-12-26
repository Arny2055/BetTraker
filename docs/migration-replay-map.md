# Mapa de replay aislado de migraciones en PostgreSQL 17 (Issue #21 · T1)

Diagnóstico reproducible ejecutando las **110 migraciones del repositorio** en un contenedor efímero **`postgres:17-alpine`** sin modificar migraciones aplicadas, sin eliminar guardas y sin usar filas, identificadores ni secretos de producción.

> **Advertencia de alcance:** los stubs de [`tests/isolated-replay-fixtures.sql`](../tests/isolated-replay-fixtures.sql) y la semilla sintética de [`scripts/test-isolated-replay.py`](../scripts/test-isolated-replay.py) sirven **únicamente** para diagnosticar dependencias de replay en un contenedor aislado. **No** constituyen evidencia de paridad funcional con Auth, Vault, `pg_net` o `pg_cron` gestionados.

## 1. Resumen de ejecuciones aisladas

| Modo | Resultado en `postgres:17-alpine` | Primer bloqueo |
|---|---|---|
| `--raw` (sin semilla sintética) | `52 / 110` pasan · `58` fallan | `20261217021600_scanner_private_telegram.sql` (`ERROR: Ambiguous source`) |
| `--seeded` (1 fila sintética en `public.sc_bots`) | **`78 / 110` pasan** · `32` fallan (**+26 desbloqueadas**) | `20261217034500_scanner_private_accounts.sql` (`unrecognized configuration parameter "betags.account_email"`) |

## 2. Causas raíz de las 32 fallas restantes (tras la semilla #1)

| Clase | Migración de origen | Dependencia faltante / efecto cascada |
|---|---|---|
| `seed_precondition` | `20261217034500_scanner_private_accounts.sql` | Requiere parámetro de sesión `betags.account_email`. Su rollback provoca cascada en `account_id`, `scanner.owner_recovery`, `scanner.verified_account()`, `scanner.account_full()`, `public.sc_has_permission()`, `scanner.has_access()` y `scanner.bot_access_ok()` (~15 migraciones). |
| `missing_prior_ddl` | `20261218182346_telegram_safe_missing_message_and_forbidden_cooldown.sql` | `scanner.telegram_agendas` (DDL previo fuera de `supabase/migrations/`). |
| `missing_prior_ddl` | `20261221133000_betags_r2_cold_archive_restore_verified.sql` | `scanner.r2_registry` (DDL previo fuera de `supabase/migrations/`; bloquea también `20261221133500` y `20261226150911`). |
| `version_guard` | `20261221144000_pre_odds_quality.sql` | Guarda explícita de versión de función (`public.sc_sync`). |
| `version_guard` | `20261221144500_pre_odds_quality_historical_consistency.sql` | Guarda explícita de versión de función (`public.sc_backtest_prices`). |
| `cascade` | Resto de migraciones dependientes | Columnas/tablas creadas en las migraciones bloqueadas arriba (p. ej. `result_at`, `book_prices`, `entry_kick`, `bookmaker`, `scanner.book_catalog`, `scanner.bt_results`, `scanner.copilot_supervisor_current`, `scanner.copilot_v2_candidates`). |

## 3. Ejecución local segura (solo contenedor efímero)

```bash
python3 scripts/test-isolated-replay.py --self-test
docker run --rm -d --name betags-pg17-test -e POSTGRES_PASSWORD=test -p 127.0.0.1:54331:5432 postgres:17-alpine
until docker exec betags-pg17-test pg_isready -U postgres; do sleep 1; done
TEST_DATABASE_URL="postgresql://postgres:test@127.0.0.1:54331/postgres" python3 scripts/test-isolated-replay.py --seeded
docker rm -f betags-pg17-test
```

## 4. Qué desbloquea y qué sigue bloqueado
- **No** se editó ninguna migración aplicada ni se tocó producción.
- **Tier B/C de `#22`**, recuperación SQL real de **`#31`**, aislamiento SQL real de **`#33`** y Etapa 2 de **`#34`** siguen bloqueados hasta que el propietario apruebe una línea base DDL sanitizada (o un harness de replay aislado con la segunda precondición sintética) y ChatGPT revise este mapa.
