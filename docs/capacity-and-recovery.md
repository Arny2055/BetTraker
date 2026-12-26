# Capacidad, retención y recuperación verificable del histórico (Issue #31 · T7)

Especificación reproducible de observabilidad, invariantes de archivo/recuperación en Cloudflare R2 y alternativas no destructivas dentro del presupuesto vigente (**500 MB** nominales en plan gratuito). **No** contiene métricas privadas ni autoriza cambios productivos, borrados ni gasto.

## 1. Bandas de capacidad: propuesto vs. implementado en `20261226150911`

| Banda | Umbral | Origen | Comportamiento real |
|---|---:|---|---|
| `healthy` | `< 320 MB` | Base | Retención caliente de `15 días` (`scanner.r2_hot_retention()`). |
| `warn_monitor_proposed` | `>= 320 MB` | **Propuesto (aviso)** | **No** dispara ninguna válvula automática en BD; sirve para revisar `heap_main_fork`, `toast_main_fork`, `índices` y `other_fork_residual_bytes`. |
| `pressure_hot_8d` | `>= 380 MB` | **Implementado** | `scanner.r2_hot_retention()` baja de `15 días` a `8 días`. |
| `emergency_trim_book_prices` | `>= 430 MB` | **Implementado** | Válvula de emergencia en `prune_operational_logs()`: recorta `book_prices` en filas intermedias `> 120 días` de `scanner.odds_checks` (no picks, no cierres `60m`/`5m`). **No** es una compactación general de logs. |
| `guard_block_restore` | `>= 450 MB` | **Implementado** | `scanner.r2_restore_market` bloquea restauraciones de usuario no-probe (`Archive cache capacity guard`). |
| Límite del plan | `500 MB` | Plan | Tope nominal (`476.84 MiB` binarios). |

### Alertas de retraso y salud del archivo (observabilidad)
- **`oldest_eligible_evict_delay_h`:** mide el **retraso real desde que el bloque venció**, usando `greatest(last_kick + hot_retention, coalesce(cache_until, '-infinity'))` (NO desde `hour_utc`, para no marcar como retrasado un bloque recién elegible). Alertar si supera **24 h**. Se reporta `oldest_eligible_abs_age_h` por separado solo como referencia de antigüedad absoluta.
- **`maint_status`:** diferencia explícitamente `'ok'`, `'error'`, `'never_run'` y `'missing_row'` (nunca `NULL` silencioso si falta la fila singleton o nunca corrió mantenimiento). Alertar si `maint_status <> 'ok'` o `hours_since_last_maint_ok > 6`.
- **Desglose físico:** separa `heap_main_fork_bytes`, `toast_main_fork_bytes`, `index_bytes` y `other_fork_residual_bytes` (FSM/VM/init/índices de TOAST) frente a `total_bytes`.

## 2. Cobertura real vs. pendiente de pruebas

| Capa | Archivo | Qué demuestra hoy | Qué sigue pendiente |
|---|---|---|---|
| **SQL exacto en PostgreSQL efímero** | [`tests/capacity-recovery.sql`](../tests/capacity-recovery.sql) | Ejecuta la consulta #3 exacta con reloj fijo sobre fixtures de `r2_registry` y `r2_maintenance_health`: demora desde `last_kick + retention` vs `cache_until`, bloque retenido por lease activo, `missing_row`, `never_run`, `error`, `ok`. | Validación de `r2_evict_verified` / `r2_restore_market` reales (bloqueada por línea base de #21). |
| **Handlers Edge con dobles en memoria** | [`tests/capacity-recovery.cjs`](../tests/capacity-recovery.cjs) | Compresión `gzip`, `SHA-256`, `readExact`, regex de manifiesto, UTF-8 estricto, `401`/`403`, `capacity guard` (`503`) y registro de fallos en mantenimiento. | El doble de BD usa `Map`/contadores; **no** prueba por sí solo conservación transaccional ni idempotencia del SQL real. |

## 3. Alternativas no destructivas y coste

| Alternativa | Impacto en almacenamiento | Riesgo / requisitos reales / reversión | Coste adicional |
|---|---|---|---|
| **A. Ajustar retención caliente y ventanas de logs** | Moderado-alto en crecimiento operativo | Bajo; reversible ajustando intervalos en migración | `$0` |
| **B. Recompactación de índices/tuplas muertas (solo tras auditar SQL #2 y #4)** | Recupera bloat sin borrar filas | **No es de riesgo ni coste operativo nulo:** `VACUUM FULL` requiere **espacio temporal adicional** (copia de tabla e índices durante la reescritura) y bloqueo **`ACCESS EXCLUSIVE`**; ejecutar solo fuera de pico | `$0` (riesgo de disco/lock) |
| **C. Reducir payload de snapshots intermedios manteniendo ganadores de consenso** | Alto en crecimiento diario | Medio; requiere regresión previa de backtesting/CLV | `$0` |
| **D. Ampliación de cuota gestionada** | Elimina presión inmediata de `500 MB` | Bajo; decisión exclusiva del propietario | Plan pago (evaluación privada) |

## 4. Reversión
Este PR solo añade diagnóstico de solo lectura, documentación y pruebas aisladas; no modifica migraciones, cron, políticas ni funciones desplegadas. Reversión: revertir la rama.
