# Ventanas históricas 5 / 10 / 15 / temporada en modelos Poisson (#109)

Permite elegir por bot prepartido la ventana de cálculo de los modelos Poisson (`geo_poisson_v1`, `force_poisson_v1`, `maher_poisson_v1`, `dixon_coles_poisson_v1`, `cmp_poisson_v1`, `consensus_v1`), siempre **local como local** y **visitante como visitante**, sin alterar los bots existentes ni sustituir el laboratorio experimental de precisión (#107/#108).

## Contrato de ventanas y muestra mínima
- `0` (**Temporada actual**, valor por defecto): preserva exactamente el comportamiento vigente (`sc_board`, temporada actual, `home_n >= 4` y `away_n >= 4`), firmas de estrategia, semillas de filtros y cobertura de Backtesting/R2.
- `5`, `10` o `15` (**Últimos 5 / 10 / 15 partidos**): usa exclusivamente los últimos `N` partidos `FT` del equipo local jugando en casa y los últimos `N` partidos `FT` del equipo visitante jugando fuera en la misma liga (`public.sc_games` ∪ `scanner.prev_season_fixtures`, excluyendo IDs en conflicto y duplicados de calendario).
- **Sin sustitución silenciosa:** si cualquiera de los dos equipos no alcanza exactamente `N` partidos elegibles en su condición (o si la liga no alcanza muestra para Fuerzas/Maher/Dixon–Coles/CMP/Consensus), el modelo devuelve `NULL` y no genera señal ni cae silenciosamente a la temporada actual.
- **Sin fuga temporal:** todo partido elegible exige `kick <= cutoff - 90 minutes` y consistencia con `scanner.bt_results` (`known_at <= cutoff` cuando existe); los parámetros ajustados (`scanner.poisson_window_fits`) exigen `trained_at < kick` y `trained_at <= cutoff`.
- **Modelos de frecuencia (`frequency_pure_v1`, `frequency_bayes_v1`):** restringidos por `CHECK` a `poisson_window = 0` (conservan sus propias ventanas por alcance en `frequency_rules`).

## Paridad entre caminos y separación de historiales
- **Clave de historial (`scanner.model_history_key`):** `model` para `0`, y `model || ':w' || poisson_window` (`geo_poisson_v1:w5`, etc.) para ventanas `5/10/15`. Se reutiliza el esquema existente de `scanner.market_history` y `scanner.r2_blocks` sin multiplicar filas cuando ningún bot usa una ventana.
- **Firmas (`ev_rules_signature`, `copilot_strategy_signature`, `bt_scope_status`):** preservan el hash byte a byte para `poisson_window = 0` (o ausente en `rules` históricos) y añaden `:w5` / `:w10` / `:w15` para ventanas, separando automáticamente filtros EV, filtros dinámicos de probabilidad/cuota, Copilot y Profit por modelo/combinación.
- **Motor compartido (`scanner.poisson_window_fixture`):** invocado de forma idéntica por `scanner.scan_poisson_windows()`, `scanner.freeze_model()` y `public.sc_bot_possibles()` (incluyendo vistas de Posibles de hoy).
- **Backtesting, Trainer y Predictive:** `sc_backtest_prices` consulta la clave exacta `model_history_key(b.model, b.poisson_window)`, exige `home_n >= N` y `away_n >= N` sin fallback legacy, y devuelve `poisson_window` en el informe para impedir mezclas en caché o diario local.
- **Almacenamiento y presupuesto API:** 0 llamadas adicionales a API-Football; `scanner.poisson_window_fits` almacena solo parámetros agregados por liga (~1.5 MB para 200 ligas × 3 ventanas) y solo se entrena/captura para ventanas configuradas por bots no eliminados.

## Orden de despliegue y reversión
1. **Fase A (SQL):** aplicar `docs/proposals/bot-poisson-windows.sql` solo tras autorización expresa del propietario y preflight en solo lectura.
2. **Fase B (Frontend):** `index.html` es compatible antes de Fase A (omite `poisson_window` si es `0` y la columna aún no existe en la fila del bot).
3. **Reversión:** ejecutar `docs/proposals/bot-poisson-windows-rollback.sql` (y revertir el commit web si se desea retirar el selector).

## Verificación
- SQL en PostgreSQL efímero: `tests/poisson-windows.sql` (ACL, `CHECK`, firmas legacy vs. ventanas, cruce de temporada, exclusión de conflictos y resultados futuros, rechazo sin sustitución silenciosa, paridad scan/possibles/backtest/profit y rollback).
- Offline + Chromium (320 / 390 / 1280 px): `node tests/poisson-windows.cjs`.
