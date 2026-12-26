# Matriz de aislamiento multiusuario y pruebas negativas (Issue #33 · T9)

Cobertura sintética de separación entre cuentas, roles y endpoints internos **sin modificar permisos, políticas RLS ni credenciales reales**. No contiene identificadores reales ni resultados de pruebas sobre producción.

## 1. Capas de evidencia (sin mezclar simulaciones con ejecución real en BD)

| Capa | Estado | Qué demuestra | Qué NO demuestra |
|---|---|---|---|
| **1. Estática SQL** (`tests/isolation-negative.cjs`) | **Ejecutada (verde)** | Presencia de `ENABLE ROW LEVEL SECURITY`, `REVOKE`/`GRANT` y guardas `expected_revision`/target en las migraciones revisadas. | No prueba que las políticas efectivas desplegadas en PostgreSQL coincidan 1:1. |
| **2. Modelo JS de referencia** (`tests/isolation-negative.cjs`) | **Ejecutada (verde)** | Documenta la especificación esperada de independencia de flags VIP, topes (`2`/`10`/`50`), pausa sin borrado y rechazo de revisión obsoleta. | **No** ejecuta PostgreSQL ni RLS/RPC reales. |
| **3. Handlers Edge con dobles fieles** (`tests/isolation-negative.cjs`) | **Ejecutada (verde)** | Rechazos **tempranos** (`401`/`403`/`405`, `Origin` no confiable) y rechazos **posteriores a la entrada** (token `x-worker` de 72 chars inválido contra consulta Vault mock, `Bearer` inválido o bot ajeno devueltos por `sc_archive_plan`, UUID inválido → `400`, cero efectos colaterales ni llamadas a R2). | No sustituye pruebas contra Auth/Vault/PostgREST gestionados. |
| **4. Aislamiento conductual en PostgreSQL / PostgREST aislado** | **PENDIENTE (bloqueado por #21/#22)** | Demostrar con dos roles/cuentas sintéticas reales sobre el motor que ninguna fila/RPC ajena sea legible ni modificable. | Bloqueado hasta disponer de línea base sanitizada aprobada en #21. |

## 2. Roles y fronteras esperadas

| Frontera | `anon` | Cuenta básica | Cuenta VIP | Propietario | Worker interno |
|---|---|---|---|---|---|
| Tablas internas (`account_access`, `match_stat_jobs`, `match_stat_calls`, `match_stat_viewers`) | Denegado (`RLS` + `REVOKE`) | Denegado | Denegado | Solo vía RPC verificada | Vía RPC con token |
| RPCs de worker (`sc_match_stats_claim`, `sc_match_stats_finish`) | Denegado | Denegado | Denegado | Denegado | `service_role` + token |
| Administración de permisos (`sc_owner_permissions`) | Denegado | Denegado | Denegado | Permitido (salvo auto-edición/revisión obsoleta) | Denegado |
| Límite de bots activos/totales | — | `2` | `10` | `50` | — |
| Funciones granulares (`consensus`, `frequency`, `yield_filter`, `league_mutes`) | Denegado | Solo flag explícito | **Independientes** de `vip` | Habilitadas | — |
| Restauración de histórico R2 por usuario | `401` sin/con Bearer inválido | `403` ante bot ajeno | `403` ante bot ajeno | Permitido | Mantenimiento exige `x-worker` válido |

## 3. Separación de responsabilidades y límites
- **Esta entrega solo añade pruebas y matriz documental.** Ningún permiso, política RLS ni credencial real ha sido modificado.
- Cualquier hallazgo sensible futuro se escalará únicamente por canal privado.
