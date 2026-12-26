# Matriz de aislamiento multiusuario y pruebas negativas (Issue #33 · T9)

Cobertura sintética de separación entre cuentas, roles y endpoints internos **sin modificar permisos, políticas RLS ni credenciales reales**. No contiene identificadores reales ni resultados de pruebas sobre producción.

## 1. Roles y fronteras verificadas offline

| Frontera | `anon` | Cuenta básica | Cuenta VIP | Propietario | Worker interno |
|---|---|---|---|---|---|
| Tablas internas (`account_access`, `match_stat_jobs`, `match_stat_calls`, `match_stat_viewers`) | Denegado (`RLS` + `REVOKE`) | Denegado (`RLS` + `REVOKE`) | Denegado (`RLS` + `REVOKE`) | Solo vía RPC verificada | Vía RPC con token |
| RPCs de worker (`sc_match_stats_claim`, `sc_match_stats_finish`) | Denegado | Denegado | Denegado | Denegado | `service_role` + token |
| Administración de permisos (`sc_owner_permissions`) | Denegado | Denegado | Denegado | Permitido (excepto auto-edición y revisión obsoleta) | Denegado |
| Límite de bots activos/totales | — | `2` | `10` | `50` | — |
| Funciones granulares (`consensus`, `frequency`, `yield_filter`, `league_mutes`) | Denegado | Solo si flag booleano explícito | **Independientes** de `vip` | Habilitadas | — |
| Endpoints HTTP internos (token ausente/inválido) | `403` | `403` | `403` | `403` | `200` solo con token exacto |
| Endpoints de navegador (`Origin` no permitido / vacío) | `403` (sin reflejar `Origin`) | `403` | `403` | `403` | — |
| Restauración de histórico R2 por usuario (sin `Bearer`) | `401` | Permitido solo para su bot/rango | Permitido solo para su bot/rango | Permitido | Modo mantenimiento requiere `x-worker` |

## 2. Separación de responsabilidades
- **Esta entrega solo contiene pruebas y especificación.** Cualquier cambio de políticas, RLS o permisos reales irá en un PR/canal separado y requerirá autorización explícita del propietario.
- Las pruebas negativas en [`tests/isolation-negative.cjs`](../tests/isolation-negative.cjs) usan exclusivamente identidades sintéticas.
- Cualquier hallazgo sensible futuro se comunicará únicamente por canal privado.
