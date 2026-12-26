# Cobertura de ventanas esperadas y validez numérica (`#28` fase 2)

Diagnóstico **exclusivamente de solo lectura** ([`docs/schedule-windows-expected.sql`](schedule-windows-expected.sql)).

- **Cohorte temporal y alcance parametrizado (`params`):** delimita `cohort_start`, `cohort_end`, `retention_cutoff`, `eligible_lids` y `effective_from` por ventana. Los partidos previos a captura se excluyen explícitamente como `excluded_historical_pre_cohort` (y los suspendidos/archivados aparte) para no contaminar el denominador de `expected_missing_after_kick`.
- **7 ventanas centrales explícitas:** `(2880, 1440, 720, 360, 180, 60, 5)`. No declara cobertura de ventanas intermedias adicionales.
- **Protección temporal de `#36` preservada:** una captura finalizada tras el kickoff (`finished >= kick` o `provider_updated_at >= kick`) se marca `source_verification_needed_post_kick` y **nunca** cuenta como cobertura prospectiva válida, aunque `provider_updated_at < kick`. Separa `present_overdue_unfinished_after_kick` de `present_future_not_due`.
- **Validez numérica por mercado soportado:** distingue `present_valid_supported_market_verified`/`unverified` (sanity bounds diagnósticos `> 1.0` y `< 1000.0` sobre claves soportadas) de `present_numeric_unsupported_key_only`, `present_shape_only_no_valid_numeric_quote` e `invalid_quotes_payload`. No sustituye validación contractual de vig/casa.
