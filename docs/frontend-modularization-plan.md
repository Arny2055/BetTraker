# Plan de modularización gradual del frontend (`index.html`)

Diseño incremental para **#23 (T6)**, derivado del diagnóstico **#17**. Objetivo: mejorar legibilidad, mantenibilidad y seguridad en revisiones de `index.html` **sin reescritura total, sin bundler pesado y manteniendo compatibilidad 100 % con GitHub Pages y los 11 tests offline acoplados al frontend**.

## Estado base verificado en `main`

- **`index.html`:** `3,186` líneas (`283,945` bytes) en un único archivo:
  - CSS inline (`L2–L391`, `42 KB`; el bloque acotado de tema de Bots comienza en `L268`, verificado por `tests/bot-theme.cjs`).
  - JS inline (`L394–L3186`, `241 KB` / `2,792` líneas, `154` funciones de nivel superior, `0` scripts externos).
- **PWA:** `manifest.webmanifest` y `match-sw.js` (`push` y `notificationclick`).
- **Acoplamiento de pruebas offline (`11` archivos `.cjs`/`.mjs` que leen `index.html`):**
  `bot-sections.cjs`, `bot-theme.cjs`, `domain-cors.cjs`, `favorite-matches.cjs`, `frequency-team-average.cjs`, `frequency-ui.cjs`, `league-profit.cjs`, `match-stats.cjs`, `profit-evolution.cjs`, `rescheduled-signals.cjs`, `vip-permissions.cjs` (más `ux-a11y-errors.cjs` en PR #20).

## Mapa de dominios dentro del `<script type="module">`

| Dominio | Rango aprox. | Funciones representativas | Acoplamiento al DOM / estado global |
|---|---|---|---|
| Utilidades puras y formato | `L395–L405`, `L988–L1047` | `esc`, `time`, `date`, `fmt`, `signed`, `availableModels`, `nation`, `phaseLabel`, `leagueGroupRows` | Bajo (ideales para extraer primero) |
| Notificaciones push / sesión / auth | `L406–L678` | `phoneLinked`, `persistSession`, `authPost`, `ensureSession`, `telegramPanel`, `bindGithub` | Medio (`localStorage`, `sessionStorage`, DOM) |
| Administración propietario / cuenta | `L679–L987` | `ownerReset`, `vipPermissionForm`, `ownerPage`, `apiFootballUsagePanel`, `accountPage`, `login`, `request`, `prepareHistoricalRange` | Medio-Alto (`app.innerHTML`, estado global) |
| Partidos, favoritos y estadísticas | `L1014–L1460` | `guestFavorites`, `groupFavoriteMatches`, `metricData`, `statsDisplayData`, `scoreboard`, `render` | Alto (estado compartido y renderizado) |
| Calidad de cuota pre-partido y CLV | `L1461–L1689` | `preQuoteStatus`, `preQuoteEvText`, `clvSummary`, `profitEvolutionData`, `profitChartSvg`, `marketBreakdown` | Bajo-Medio (muchos cálculos puros) |
| Backtesting y alcance por liga | `L1820–L2423` | `btMetrics`, `btGroups`, `btReplay`, `btCalibration`, `btRobust`, `btIntervalGroups`, `btScopePairs`, `backtestResults` | Medio (cálculos puros + paneles HTML) |
| Copilot V2, supervisor y bots | `L2424–L3186` | `copilotV2UI`, `copilotSupervisorUI`, `copilotShadowPanel`, `botList`, `frequencyPanel`, `edit`, `startApp` | Alto (`app.innerHTML`, listeners, estado global) |

## Estrategia de fases pequeñas e independientes

> **Regla transversal:** cada fase se entrega en un PR aislado, compatible con GitHub Pages (módulos ES nativos sin paso de compilación), manteniendo `index.html` funcionando exactamente igual y pasando CI (`test` + `sql-tests` tras #29) más verificación visual en móvil (`360–390 px`) y escritorio.

### Fase 0 — Prerrequisitos (en curso)
- Integrar **#22 (T2 · PR #29)**, **#24 (T4 · PR #20)** y **#25 (T3 · PR #19)** para consolidar red de pruebas y accesibilidad base.
- Opcional: crear un helper pequeño en `tests/` para cargar `index.html` + módulos JS extraídos de forma uniforme.

### Fase 1 — Extracción de hojas CSS (`styles/base.css` y `styles/bots.css`)
- Mover `L2–L267` a `styles/base.css` y `L268–L391` (`/* BOT VISUAL THEME */`) a `styles/bots.css`.
- Referenciar ambos con `<link rel="stylesheet">` en `index.html`.
- **Beneficio:** reduce `index.html` en ~390 líneas (~42 KB) sin tocar lógica JS.
- **Adaptación de pruebas:** actualizar `tests/bot-theme.cjs` para leer `styles/bots.css` (manteniendo todas las aserciones de scope).
- **Reversión:** restaurar `<style>` inline desde el commit anterior.

### Fase 2 — Extracción de utilidades puras (`js/format.js`, `js/math-metrics.js`)
- Extraer funciones sin efectos secundarios ni referencias al DOM (`esc`, `time`, `date`, `fmt`, `signed`, `nation`, `phaseLabel`, `leagueGroupRows`, `btMetrics`, `btCalibration`, `profitEvolutionData`, `leaguePerformanceData`).
- Importarlas mediante ES modules nativos (`import { ... } from './js/format.js'`).
- **Beneficio:** permite pruebas unitarias directas sin `vm.runInContext` sobre todo el archivo y reduce riesgo en refactors de cálculo.
- **Reversión:** revertir el PR aislado; sin impacto en API ni BD.

### Fase 3 — Módulos de vista puros (renderizadores HTML sin estado global)
- Separar funciones de renderizado que solo reciben datos y devuelven strings HTML/SVG (p. ej. `js/charts.js` con `profitChartSvg`/`btCurve`, `js/backtest-views.js` con tablas de intervalos/métricas).
- Validar paridad visual en escritorio y móvil (`360 px`) antes de integrar cada módulo.

### Fase 4 — Capa de API / sesión y controladores de pantalla (solo si es necesario)
- Aislamiento opcional de `request`, `authPost`, `ensureSession` y `prepareHistoricalRange` en `js/api.js`.
- Mantener la construcción con `esc(...)` y evaluar reemplazo progresivo de `.innerHTML` sensible por construcción DOM en PRs pequeños.
- **Criterio de no-riesgo:** no mezclar cambios funcionales ni de esquema en PRs de extracción estructural.

## Métricas de mantenibilidad para evaluar cada fase

- Líneas y bytes de `index.html` (meta inicial tras Fases 1–2: `< 2,300` líneas / `< 200 KB`).
- Número de suites offline que importan funciones directamente (sin parsing por regex de `index.html`).
- `0` regresiones en `tests/*.cjs`, `tests/*.mjs` y `sql-tests`.
- Paridad visual comprobada en `360 px` móvil y `>= 1024 px` escritorio en rutas `Partidos`, `Bots`, `Editor` y `Backtesting`.
