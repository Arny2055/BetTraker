# Cohorte exigible real y alertas accionables de ventanas (`#28` fase 3)

Consulta **exclusivamente de solo lectura** ([`docs/schedule-windows-actionable-alerts.sql`](schedule-windows-actionable-alerts.sql)) diseñada como base de SLA operativo y alertas sin falsas recapturas.

### Reglas clave
1. **Habilitación basada en evidencia real por ventana:** calcula `effective_from = greatest('2026-12-17T00:00:00Z', min(scanner.odds_checks.target))` por cada una de las 7 ventanas centrales `(2880, 1440, 720, 360, 180, 60, 5)` y acota por defecto las ligas elegibles a las que tienen evidencia de captura (`observed_lids`, sobreescribible vía `explicit_lids`).
2. **Solo las ventanas futuras vencidas son accionables (`recapture_allowed = true`):**
   - `actionable_upcoming_missing`: partido aún no inicia (`kick > as_of`), venció hace más de `10 min` y no existe fila para el kickoff vigente.
   - `actionable_upcoming_overdue`: existe fila sin `finished`, sin `retry_at` futuro y pasada la tolerancia de `10 min`.
   - `actionable_upcoming_error`: fallo operativo en partido aún por disputarse.
3. **Prohibición estricta de recaptura post-inicio (`recapture_allowed = false`):**
   - `historical_unrecoverable_missing_after_kick`, `historical_unrecoverable_unfinished_after_kick` y `historical_unrecoverable_error_after_kick` tienen `alert_level = 'postmortem_only'` y nunca disparan recaptura ni inventan cuotas.
   - `source_verification_needed_post_kick` conserva íntegra la guarda temporal de `#36`.
4. **Exclusión explícita del denominador:** `excluded_pre_activation`, `excluded_ineligible_league`, `excluded_suspended_or_postponed` y `superseded_excluded_from_backlog`.
