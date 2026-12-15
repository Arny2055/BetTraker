# BETAGS V53 · Dashboard, navegación y PWA

- Dashboard y Partidos comparten el lector rápido V43 de Supabase, sin peticiones API-Football. Cinco días relativos a America/Mexico_City; filtros separados para incidencias.
- Navegación principal: Dashboard, Partidos, Bots, Backtesting y Bitácora. El antiguo resumen permanece en el menú secundario como Resumen operativo.
- Manifiesto e iconos PNG, identidad instalable en navegadores compatibles. El service worker solo almacena una página pública de desconexión; nunca guarda datos de usuario, cuotas, tokens, resultados o respuestas de Supabase. No se promete análisis sin conexión.
- Prueba automatizada: `node tests/betags-v53-navigation.test.cjs`. Prueba de dispositivo iOS/Android, sesión autenticada y alta en pantalla de inicio pendiente de validación interactiva.
- Sin migración, sin cambios a bots, sin consumo adicional de API-Football. Reversión: volver a index.html de V52 y retirar el registro del service worker; la versión V53 solo intercepta una navegación del mismo sitio cuando falla la red.
