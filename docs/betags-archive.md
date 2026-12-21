# BETAGS — Integración Supabase + Cloudflare R2 + GitHub

## Responsabilidades

- GitHub Pages publica `index.html`, la aplicación web. Este repositorio versiona el código de exportación y recuperación y las migraciones de archivo. No guarda datos de usuarios, archivos históricos ni credenciales de R2.
- Supabase mantiene las ligas, partidos, estadísticas, modelos, bots, resultados y capturas operativas. Ejecuta el radar y las funciones de archivo. La API de fútbol sigue entrando únicamente por el backend.
- El bucket privado `betags-historicos` contiene objetos GZIP de `scanner.market_history`, separados por hora observada y anclados por SHA-256. Las claves permanecen en los secretos de las funciones de Supabase; nunca llegan al navegador.

## Flujo y seguridad

1. `betags-r2-archive` copia bloques de más de 24 h, vuelve a leerlos de R2 y verifica el contenido antes de registrar el manifiesto. `scanner.r2_pack` reconstruye la representación comprimida local y solo retira filas originales tras cotejar el SHA-256, el conteo y la representación comprimida.
2. El histórico de mercado permanece disponible localmente los primeros 30 días desde el partido más reciente del bloque. La tarea de mantenimiento vuelve a descargar cada objeto candidato y contrasta su hash con el bloque local antes de retirar **solo la copia de caché en Supabase**. El objeto y el manifiesto sobreviven. Si falla la lectura, no se retira la copia.
3. Antes del backtesting y ambas comparaciones, `sc_archive_plan` verifica al propietario de un bot con cuenta confirmada, concede una reserva temporal de 30 min y determina los objetos fuera de caché del rango solicitado. `betags-r2-history` verifica la sesión mediante Supabase, recupera lotes pequeños y restaura de forma atómica cada objeto; un fallo se revierte. Las consultas SQL rechazan rangos incompletos. Los rangos se limitan a 366 días por consulta; la recuperación temporal se detiene a partir de 350 MB de uso de base de datos.
4. Las tres consultas de simulación siguen usando `scanner.history_all`, que une datos recientes y caché reconstruida. No se reconstruyen predicciones pasadas con información futura.
5. Las filas de `scanner.odds_checks` siguen en Supabase porque son necesarias para validar capturas, comparar casas y calibrar Consensus. Tampoco se retiran fixtures, picks, usuarios o resultados. R2 es un archivo de histórico de mercado, no un respaldo completo de toda la base de datos.

## Automatización (cron del servidor, UTC)

| Tarea | Horario |
| --- | --- |
| betags-r2-market-copy | Cada 5 minutos; solo si hay horas por copiar |
| betags-r2-pack | Cada hora, minuto 23 |
| betags-r2-verified-cache-maintenance | Cada hora, minuto 41 |
| betags-r2-daily-recovery-test | Diario 06:37 UTC |
| betags-storage-daily | Diario 06:17 UTC |
| betags-cron-log-retention | Diario 06:53 UTC; 14 días para ejecuciones exitosas y 90 para fallidas |

No se hacen llamadas adicionales a API-Football como parte del archivado.

## Diagnóstico

Desde una sesión administrativa de PostgreSQL, consultar `select scanner.r2_health();`. Revisar `oldest_unarchived`, `last_recovery`, `maintenance.last_error`, `archive_objects`, `cold_objects` y `db_bytes`. El registro de mantenimiento confirma el resultado real de la función remota, no solo el envío HTTP de cron. Revisar a partir de 250 MB, y especialmente si llega a 300 MB. La restauración tiene el freno de 350 MB; no es un límite absoluto para el resto de las tablas. Vigilar el crecimiento de odds_checks, predicciones, resultados y otros registros, que requieren políticas independientes si crecen.

Las variables secretas que requiere el código son `R2_ENDPOINT`, `R2_BUCKET`, `R2_ACCESS_KEY_ID`, `R2_SECRET_ACCESS_KEY`; el token interno se obtiene del Vault de Supabase. No guardar sus valores aquí. Las funciones usan también las variables estándar de Supabase del entorno. Las migraciones versionadas se aplicaron a una base existente, no son una instalación desde cero. La publicación web de GitHub Pages es independiente del despliegue administrativo de las Edge Functions.

## Prueba de aceptación — 21 de diciembre de 2026

- Lectura de un objeto privado real desde R2; reconstrucción y SHA-256 coincidente de 343 registros.
- Rechazo HTTP 403 al intento de prueba interna sin credencial.
- Prueba transaccional (revertida) de marcado frío, guardia de rango incompleto, planificación con propietario y rechazo a un tercero.
- Prueba transaccional (revertida) de retirada verificada y restauración del mismo bloque.
- Backtesting real a través de su RPC y comparadores de seis modelos y frecuencias ejecutados con el contexto SQL de un propietario autorizado.
- Publicación de la versión web con la recuperación previa a las tres consultas verificada en GitHub Pages.
- Mantenimiento real probado, sin elementos de más de 30 días todavía. No se eliminó historial deportivo. 
    
La prueba de usuario autenticado en la interfaz del navegador y el comportamiento bajo carga prolongada siguen siendo comprobaciones separadas. No se garantiza permanecer un año en un plan de 500 MB únicamente con esta migración.