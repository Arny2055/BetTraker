# Evidencia de causa raíz de las 32 fallas conocidas en PG17 (`#21`)

> **Regla:** ninguna falla conocida se silencia ni se oculta. Este mapa clasifica las **32** fallas reproducidas en `pg17-replay` (`78/110` aplicadas en modo `seeded`) separando **4 bloqueadores raíz** de sus **28 cascadas**, utilizando exclusivamente nombres de migraciones y mensajes de error públicos del repositorio.

### Resumen de bloqueadores raíz (4 raíces → 32 fallas)

| Bloqueador raíz | Tipo | Fallas directas + cascadas | Ruta de remediación sin tocar producción |
|---|---|---|---|
| `20261217034500_scanner_private_accounts.sql` (`betags.account_email`) | `synthetic_precondition` | **26** (1 raíz + 23 cascadas de columnas/funciones + 2 guardas de versión `sc_sync` / `sc_backtest_prices`) | Precondición sintética de sesión (`SET betags.account_email = 'owner@example.invalid'`) en arnés aislado, conservando guardas de versión |
| `untracked_base_ddl:scanner.r2_registry` | `missing_untracked_ddl` | **3** (`20261221133000`, `20261221133500`, `20261226150911`) | Reconciliación estructural privada/autorizada (tabla no creada en migraciones históricas); lógica ya probada aisladamente en `scripts/test-pg17-behavioral.py` (`10/10`) |
| `untracked_base_ddl:scanner.account_full` | `missing_untracked_ddl` | **2** (`20261218220247`, `20261219142500`) | Reconciliación estructural autorizada (función no creada en migraciones históricas) |
| `untracked_base_ddl:scanner.telegram_agendas` | `missing_untracked_ddl` | **1** (`20261218182346`) | Reconciliación estructural autorizada (tabla no creada en migraciones históricas) |

### Verificación en CI
- `tests/isolated-replay-baseline.json` (v3) anota cada una de las 32 fallas con `root_blocker`, `is_cascade`, `remediation_track` y `evidence_note`.
- `scripts/test-isolated-replay.py --self-test` verifica que toda cascada apunte a una migración previa o a `untracked_base_ddl:*` y que las 32 fallas permanezcan en el inventario de 110 migraciones.
- `scripts/test-isolated-replay.py --test-nonempty-reject` crea su propia base de datos descartable `ci_nonempty_sentinel_<hex>`, verifica el rechazo y la elimina en `finally`, sin escribir nunca en `/postgres`.
