# BETAGS Scanner

Interfaz estática en index.html. Usa Supabase Auth y PostgreSQL. Las migraciones se aplican en orden a BetAgsPro. El servidor requiere API_FOOTBALL_KEY y las variables estándar de Supabase. La función scanner-sync valida su token contra Vault mediante sc_sync, restringida a service_role. pg_cron invoca descargas y escaneo cada minuto. Presupuesto local máximo de 2500 solicitudes por 24 horas.

El catálogo prioriza una lista editorial de IDs con cobertura de cuotas y completa con cobertura estadística. No mide dinero negociado. Las cuotas se capturan por fecha y página cada cuatro horas. No se garantizan precios disponibles. Solo se simulan señales de prepartido.

Ejecutar tests/scanner.sql en una base de prueba con liga 39. La prueba hace rollback. No registrar secretos en el repositorio.