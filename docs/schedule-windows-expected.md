# Cobertura de ventanas esperadas y validez numérica (`#28` fase 2)

Diagnóstico **exclusivamente de solo lectura** ([`docs/schedule-windows-expected.sql`](schedule-windows-expected.sql)) complementario a [`docs/schedule-windows-reconciliation.sql`](schedule-windows-reconciliation.sql).

- **Política evaluada:** ventanas centrales `(2880, 1440, 720, 360, 180, 60, 5)` minutos antes del kickoff vigente en `public.sc_games` (excluye `PST`/`SUSP`/`CANC`/`ABD`/`INT`).
- **Exclusión de *superseded*:** el `LEFT JOIN` exige coincidencia exacta en `(fid, kickoff = g.kick, minutes_before)`. Una fila antigua con kickoff distinto **no** oculta la ausencia de fila para el nuevo kickoff y se contabiliza aparte como `superseded_excluded_from_backlog`.
- **Ventanas esperadas sin fila:** distingue `expected_missing_no_row` (antes del kickoff) de `expected_missing_after_kick` (vencida tras el kickoff).
- **Validez numérica:** separa JSON con forma no vacía pero sin precio numérico finito `> 1.0` (`present_shape_only_no_valid_numeric_quote`) de cuotas numéricas válidas (`present_valid_numeric_quote_verified` / `present_valid_numeric_quote_unverified`).
- **Límites:** no valida márgenes/vig, libros específicos ni ausencia de cobertura del proveedor en ligas sin cuotas; solo lectura, cero llamadas extra a la API y cero mutaciones históricas.
