# BETAGS PRO · V50 · Football Quant Intelligence

## Auditoría 15 de diciembre de 2026 (UTC)
- Proyecto activo BetAgsPro, PostgreSQL 17; 10 Edge Functions activas. Repo GitHub Pages, rama main, base c48b69f88e1d8b98f26add189daf4bc1feba898c.
- Catálogo 30 ligas: 5 operativas heredadas, 23 en preparación, 2 catalogadas. El guard dinámico habilita 20 en total (incluidas Champions y Saudi). 10 todavía no habilitadas. Estado del catálogo no equivale al guard.
- 202 capturas de cuotas prepartido de 77 encuentros; 61 predicciones registradas de 14 ligas. Archivo de resultados: 14,693 filas de 288 ligas (9–15 dic). El historial de temporada vive también en otras tablas: no confundir el archivo de resultados con toda la historia disponible.
- 20 tareas cron activas; en la ventana de 2 h observada, las ejecuciones registradas reportaron éxito. Esto no certifica que cada alerta o cuota esté completa.
- V49 tiene un evaluador compartido por radar (preview/revisión), auto-simulación, validación Telegram y tres backtests; mercados permitidos por validador: 1X2, OU2.5 y BTTS. Filtros estadísticos V49 son AND, >=/<= y ventanilla de 10 partidos.
- API-Football documenta cuotas prepartido con historia de 7 días y actualización de 3 horas: https://www.api-football.com/documentation_v3 . RLS: https://supabase.com/docs/guides/database/postgres/row-level-security ; Telegram: https://core.telegram.org/bots/api ; GitHub despliegue: https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments .

## V50: cambios compatibles
- Extiende las condiciones estadísticas de AUTO (no modifica reglas guardadas). Sin grupo, una condición individual AND. El mismo entero de grupo (1 a 40) agrupa alternativas OR. Todos los grupos deben pasar. No modifica criterios base de mercado, ventana ni cuotas.
- Operadores gte, lte, gt, lt, eq, between inclusive. Ámbito promedio y tamaño de muestra n. Si ambos equipos son obligatorios, un dato faltante implica desconocido; un OR es verdadero si alguna alternativa comprobada es verdadera; falso si todas son falsas; de otro modo pendiente. Ningún nulo se transforma en cero.
- Se conserva función pública y firma; la fuente histórica y corte siguen en fixture_metrics. El nuevo evaluador puro queda privado, sin EXECUTE para anon/authenticated.
- Pruebas SQL transaccionales: 22 casos sintéticos + validez de todas las revisiones existentes y permisos. Pruebas frontend: sintaxis Node, 10 aserciones (roundtrip legado/nuevo, resumen y valores inválidos). Además se comprobó que las 47 revisiones guardadas seguían válidas tras la migración; en 6 fixtures futuros la ruta de integración coincidió con el evaluador puro (sin cobertura GF/GC en esa muestra). No son una prueba completa de navegador, cron o entrega Telegram.
- No consumir llamadas a API-Football ni emitir notificaciones durante pruebas. No crear apuestas ni modificar bots existentes.
- Reversión: archivo rollback en el repositorio bloquea la restauración si hay revisiones que V49 no entiende. No retroceder el frontend sin comprobar que no existan reglas V50; conservar historial.

## Plan de implementación restante (por dependencias)
1. Consolidar inventario/cobertura por liga y disponibilidad de cuotas, métricas, modelos y resultados; normalizar estados del catálogo y guard. Agregar captura temporal append-only y observabilidad.
2. Expandir modelos probabilísticos con matrices de scores y liquidación por mercado; validar por familia fuera de muestra. Gating de nuevas familias (incl. asiáticos, tiempos y estadísticas no gol) hasta que exista normalización, modelo y liquidación.
3. Extender catálogo y reglas a mercados/ligas/modelos/ventanas adicionales, grupos también para condiciones base, cobertura y selección de muestra. Mantener motor único.
4. Backtesting reproducible con entradas as-of, versiones congeladas, walk-forward, CLV verificado, intervalos y métricas; prospectivo separado de retrospectivo.
5. UI móvil/PWA y navegación solicitada; detalles comparativos y ventanas de estadísticas. Confirmar permisos, cuotas de API y automatizaciones reales con pruebas de integración, móvil y regresión.
6. Revisar asesores de seguridad individualmente (RLS sin políticas puede ser intencional en esquemas internos); probar usuarios aislados y no enviar alertas hasta que el pipeline pase los controles.
