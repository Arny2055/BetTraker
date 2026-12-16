# BETAGS V63 — Live Goals Radar (modo observación)
- Desplegado: motor SQL local, evaluación cada minuto mediante pg_cron, historial con deduplicación, RPC autenticado y tarjeta independiente de Bots.
- Probabilidades exploratorias: Poisson restante independiente, lambda GEO prospectivo fijado antes del inicio, ajustado por fracción de 90 minutos restante y marcador observado. No usa calibración live, eventos, presión, tarjetas ni tiempo añadido. No equivale a pronósticos operativos.
- Solo fases 1H y 2H, minutos 1–89, liga operativa y match de IDs, temporada, kickoff y goles. Captura de calendario no mayor a 12 minutos, con hora de observación visible; refresco de lectura de 1 minuto no implica captura del proveedor cada minuto.
- OU 0.5–6.5 y BTTS. Los mercados ya determinados por marcador provisional se marcan como tales y no se tratan como alertas.
- Las observaciones guardan únicamente capturas válidas del modelo, no resultados económicos.
- No altera reglas, pronósticos o lógica de bots anteriores; no envía Telegram, no ejecuta apuestas.

## Fase de cuotas en directo (sin activar)
El control de Supabase se instala con odds_enabled=false y daily_limit=0, ambos protegidos por CHECK. No se desplegó un cliente HTTP ni se creó un cron de cuotas; no hay ruta de red desde V63. El normalizador de respuestas /odds/live está en supabase/staged/v63-live-odds.mjs, con pruebas sintéticas. No se integra al runtime por diseño.
La API de cuotas prepartido no es una fuente válida de cuotas live. El normalizador rechaza partidas no conciliadas, mercados suspendidos, precio incompleto, duplicados, tiempo desactualizado y campos desconocidos; no inventa casas de apuestas. Los nombres/IDs de mercado y campos reales requieren comprobación contra el catálogo live del proveedor antes de activar.
Activación futura (requiere aprobación):
1. Acordar tope diario e intervalo; migración dedicada para control con caducidad y presupuesto adicional explícito; no modificar tope global.
2. Implementar transporte server-side con reserva atómica del límite diario propio y del presupuesto global vigente, deduplicación/nonce, bloqueo si no hay partidos elegibles, auditoría pre y post HTTP, sin reintentos automáticos, y conciliación de despachos. Respetar 429 y agotamiento global.
3. Persistir cuotas proveídas por /odds/live antes de habilitar el cálculo de EV, verificar muestra real y compatibilidad exacta de mercado/estado/fecha. No usar como cuotas en vivo datos prepartido. El adaptador actual NO demuestra cobertura del proveedor.
4. Mantener recomendaciones desactivadas hasta validar retrospectivamente calibración por mercado, minuto, marcador, liga y fuente. El backtest de valor económico requiere cuotas históricas reales recogidas en cada corte; no se pueden recuperar las cuotas live pasadas del proveedor.
5. Integrar validación de eventos/fase/edad estricta, y exponer a la app estados de disponibilidad/latencia. No usar clave de proveedor en cliente.
Documentación oficial: https://www.api-football.com/documentation-v3 y https://www.api-football.com/news/post/how-to-get-started-with-api-football-the-complete-beginners-guide.
## Pruebas
node --check assets/v24/app-shell-v63.js
node tests/v63_live_odds.test.mjs
La migración contiene pruebas SQL matemáticas y un escaneo inicial; comprobar cron y control, sin simular proveedores en producción. La ausencia de partidos elegibles no es fallo.
