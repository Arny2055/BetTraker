# BETAGS V60 — Bot de sistema de arbitraje

## Prompt de ingeniería ejecutado
Actúa como arquitecto senior de software, especialista en Supabase/PostgreSQL, desarrollador full-stack, especialista en análisis estadístico deportivo y estrategias cuantitativas. Crea un bot de sistema permanente, independiente de los modelos Poisson, que monitorice las cuotas de las casas almacenadas por BETAGS y busque diferencias positivas en mercados mutuamente excluyentes y exhaustivos. Compara todas las casas de la misma captura, cubre todos los resultados de 1X2, Over/Under 2.5 y BTTS, identifica una combinación de al menos dos casas distintas, calcula la suma de probabilidades implícitas y el margen bruto teórico (1/suma - 1). Excluye mercados incompletos, líneas distintas, cuotas incoherentes, capturas antiguas y partidos iniciados, reprogramados o cancelados. No promete ganancias, no mezcla capturas ni hace apuestas reales. Mantén el bot activo con cron propio cada minuto, sin aumentar llamadas a API-Football; conserva los bots, sus revisiones, controles y permisos. Registra cada detección por captura y mercado sin duplicados, orienta la interfaz a datos actuales y distingue historial de oportunidades vigentes. Incluye pruebas de límites, frescura, integridad, seguridad y cálculo. Implementa la tarjeta de Arbitraje dentro de Bots, siempre activa y sin opciones de pausa o borrado para usuarios.

## Contrato operativo
- Servicio global por sistema, no consume cupo de bots personales; no usa Poisson, predicciones ni confianza.
- Monitoriza ligas operativas con partidos NS entre 24 h y más de 5 min antes del kickoff.
- Solo la última captura completa conocida por partido puede ser candidata; nunca combina snapshots.
- Antigüedad máxima de captura y actualización del proveedor: 15 min; calendario vigente <=6 h. Se comprueba identidad, payload y estado del partido. Se revalida al leer el radar.
- Mínimo dos casas de nombres normalizados distintos; optimización exacta para este requisito con los dos mejores precios por resultado. Si las mejores cuotas son de la misma casa, se prueba la mejor alternativa de otra.
- S = sum(1/odds); cuando S<1, margen teórico = 1/S - 1. Proporciones teóricas = (1/odds)/S. Se registran márgenes positivos mayores que 1e-8 para evitar residuos numéricos. El filtro visual de margen mínimo comienza en 0%.
- No se considera la disponibilidad de saldo, comisiones, impuestos, restricciones, suspensión de cuotas ni las condiciones particulares de liquidación: el margen es bruto y teórico, nunca una garantía.
- Cada nueva combinación positiva vigente se registra una sola vez por snapshot/mercado; historial de últimos 7 días (máximo 20 filas visible). No se registra como apuesta ni como beneficio realizado.
- El cron SQL `betags-v60-arbitrage-minute` se ejecuta cada minuto, sin llamadas externas ni cambios de presupuestos. La actualización de cuotas sigue dependiendo del ingestor autorizado existente. Telegram no se modifica.
- RPC `betags_v60_read_arbitrage()`: SECURITY DEFINER intencional, autenticación y lista de lectores más exclusión de miembros suspendidos. No permite acceso directo al esquema privado ni a sus tablas; RLS sin políticas de acceso directo es intencional.
- Interfaz: vista dentro de Bots, independiente de las revisiones de bots de usuario, estado real del cron, datos obsoletos, oportunidades, cuota/casa/fecha/validez, filtro visual de margen, historial no operativo.
- Rollback no destructivo: desactivar cron y revocar RPC; conservar evidencia. Restaurar index/frontend anterior.
- Validación de lanzamiento: pruebas SQL sintéticas de 8 escenarios y 5 verificaciones de vigencia/identidad, prueba de RPC permitida y denegada, cron exitoso y radar de bots existentes sin cambios.
