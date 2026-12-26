# Cohorte exigible real y alertas accionables de ventanas (`#28` fase 3)

Consulta **exclusivamente de solo lectura** ([`docs/schedule-windows-actionable-alerts.sql`](schedule-windows-actionable-alerts.sql)) diseñada para distinguir alertas accionables antes del inicio sin falsas recapturas ni ocultar ligas habilitadas sin capturas.

### Reglas clave
1. **Gracia por ventana acotada antes del kickoff:** `5 min → 2 min`, `60 min → 5 min`, `180 min → 8 min`, `>= 360 min → 10 min`, siempre acotada por `least(expected_target + grace, kick - 1 min)`. Así la ventana de cierre de `5 min` sí es detectable antes del kickoff.
2. **Rechazo de partidos ya iniciados con kickoff obsoleto:** exige tanto `kick > as_of` como `status in ('NS', 'TBD')`. Un partido ya `1H`/`LIVE`/`FT` con `kick` futuro obsoleto se clasifica `already_started_stale_kickoff_no_recapture` (`recapture_allowed = false`).
3. **Catálogo habilitado vs. evidencia observada (`liga × ventana`):**
   - Parte de ligas activas en `public.sc_leagues` (`active = true`, sobreescribible vía `explicit_lids`).
   - Evalúa activación por **`(lid, minutes_before)`**; una liga activa sin capturas observadas en esa ventana se reporta explícitamente como **`unknown_enablement_no_league_window_evidence`** (`alert_level = 'unknown_enablement'`), nunca ocultada silenciosamente.
4. **Reparación tardía prospectiva ≠ reconstrucción retrospectiva:**
   - Solo `actionable_upcoming_*` marca `recapture_mode = 'late_prospective_repair_only'` (captura prospectiva antes del kickoff con timestamp real, sin sobrescribir horizonte ni fabricar CLV).
   - Todo faltante post-inicio (`historical_unrecoverable_*`) y toda guarda temporal (`source_verification_needed_post_kick`) llevan `recapture_allowed = false`, `recapture_mode = 'forbidden_retrospective'`.
5. **Validez numérica (`#42`) integrada:** separa `upcoming_captured_valid_numeric_verified` (precio finito `> 1.0` en clave soportada con origen verificado pre-kick) de vacíos verificados, JSON malformado y forma no verificada.
