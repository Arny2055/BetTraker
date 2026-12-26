# Capacidad, retención y recuperación verificable del histórico (Issue #31 · T7)

Especificación reproducible de observabilidad, invariantes de archivo/recuperación en Cloudflare R2 y alternativas no destructivas dentro del presupuesto vigente (**500 MB** nominales en plan gratuito). **No** contiene métricas privadas ni autoriza cambios productivos, borrados ni gasto.

## 1. Bandas de capacidad y alertas (alineadas con `20261226150911`)

| Banda | Umbral | Comportamiento actual / acción sugerida |
|---|---:|---|
| `healthy` | `< 320 MB` | Retención caliente de `15 días` (`scanner.r2_hot_retention()`). |
| `warn_monitor` | `>= 320 MB` | Revisar desglose heap/TOAST/índices con [`capacity-and-recovery.sql`](capacity-and-recovery.sql) y crecimiento semanal. |
| `pressure_hot_8d` | `>= 380 MB` | Válvula automática: retención caliente baja a `8 días`. Auditar antigüedad de bloques pendientes de expulsión. |
| `emergency_compaction` | `>= 430 MB` | Compactación de logs operativos reforzada. Congelar restauraciones no urgentes y evaluar limpieza de bloat. |
| `guard_block_restore` | `>= 450 MB` | `scanner.r2_restore_market` bloquea restauraciones de usuario (`capacity guard`) para no agotar el disco. |
| Límite del plan | `500 MB` | Tope nominal (`476.84 MiB` binarios). |

### Alertas de antigüedad y salud del archivo (observabilidad)
- **Bloques elegibles sin expulsar (`oldest_eligible_evict_age_h`):** alertar si un bloque elegible supera **24 h** tras vencer `r2_hot_retention()`.
- **Último mantenimiento exitoso (`hours_since_last_maint_ok`):** alertar si supera **6 h** o si `maint_error_present = true`.
- **Proporción de índices / tuplas muertas:** vigilar tablas con `index_share_pct > 45 %` o `est_dead_rows` altos antes de decidir recompactación fuera de pico.

## 2. Invariantes de archivo y recuperación verificados offline

[`tests/capacity-recovery.cjs`](../tests/capacity-recovery.cjs) ejecuta `betags-r2-archive/index.ts` y `betags-r2-history/index.ts` verbatim con compresión `gzip` y `SHA-256` reales contra un doble en memoria de R2:

1. **Integridad de ruta y manifiesto:** solo se aceptan rutas `market/v1/YYYY-MM-DDTHH-<sha256>.json.gz` que terminan en `<sha256>.json.gz` (previene traversal y desajuste de manifiesto antes de cualquier `GET`).
2. **Lectura exacta (`readExact`):** rechaza respuestas truncadas o infladas frente a `gzip_bytes` y `raw_bytes` (límite duro de `32 MB` por objeto).
3. **Verificación criptográfica y UTF-8 estricto:** exige coincidencia exacta `SHA-256` tras descomprimir y decodificación `TextDecoder('utf-8', { fatal: true })`; si falla, **no** invoca `r2_evict_verified` ni `r2_restore_market`.
4. **Idempotencia:** archivar la misma hora dos veces genera ruta/hash idénticos (`on conflict do nothing` en `scanner.r2_registry`); restaurar dos veces el mismo bloque mantiene integridad.
5. **Protección de capacidad:** si `scanner.r2_restore_market` devuelve `capacity guard`, la función responde `503` con mensaje claro sin devolver resultados parciales.
6. **Trazabilidad sin fugas:** en fallo de mantenimiento, `scanner.r2_maintenance_health` registra `last_failure` y `last_error` (`stage`), sin registrar credenciales ni contenido de objetos.

## 3. Alternativas no destructivas y coste

| Alternativa | Impacto en almacenamiento | Riesgo / reversión | Coste adicional |
|---|---|---|---|
| **A. Ajustar retención caliente y compactación de logs operativos** (sin borrar picks, bots ni históricos) | Moderado-alto; reduce picos de `odds_checks`, `log` y `job_run_details` | Bajo; reversible ajustando intervalos en migración | `$0` |
| **B. Recompactación controlada de índices/tuplas muertas (solo tras auditar con SQL #2 y #4)** | Recupera bloat real sin perder filas ni alterar historial | Medio (bloqueos breves si es `VACUUM FULL`); ejecutar en ventana de baja carga | `$0` |
| **C. Reducir payload de snapshots intermedios manteniendo ganadores de consenso y metadatos** | Alto en crecimiento diario | Medio; requiere regresión previa de backtesting/CLV | `$0` |
| **D. Ampliación de cuota gestionada (solo si A+B+C no sostienen margen)** | Elimina presión inmediata de `500 MB` | Bajo; decisión exclusiva del propietario | Plan pago (pendiente de evaluación privada) |

## 4. Reversión
Este PR solo añade diagnóstico de solo lectura, documentación y pruebas offline; no modifica migraciones, cron, políticas ni funciones desplegadas. Reversión: revertir la rama o eliminar los tres archivos añadidos.
