# Match context — isolated research phase (Issue #141)

## Contract

Optional per-bot **Usar contexto del partido**, OFF by default. Existing pre-match Poisson
models, model windows, signals, histories, filters and rules remain unchanged when OFF.
ON uses a separately estimated contextual probability vector:
`p = (1-w) * p_base + w * p_context`. Both inputs and the blend are normalized within
1X2, Over/Under 2.5 and BTTS Yes/No. Compute fair odds and EV from the blended probability
*before* all bot rules, not by modifying a signal after selection. The contextual weight w is supplied by trusted private configuration in basis points.
Weights are experimental, not findings of superiority. Live and frequency-only models are
not included. No new production button or activation is in this isolated phase.

## Phase A — pure research engine (this change)

`supabase/functions/_shared/match-context.mjs` has no API, DB, worker or UI side effects.
It accepts fixture-shaped observations, preserves the actual reception time, deduplicates
history, refuses conflicts and missing required bilateral statistics, requires five,
ten or fifteen completed matches per venue in the same league, and builds predictors:

- xG for/against, shots on target for/against (strength and quality);
- fixture rest, only from a verified complete calendar;
- reported missing/questionable players, with their historical starting-XI share;
- confirmed lineup continuity, formation and coach change where known.

Unknown is not zero. Missing conditions are explicit indicators; no team or player
importance is assigned invented adjustment points. Both teams require contextual
information beyond the xG and shots. Regularized log-link Poisson regression estimates
the contextual goal rates independently of the base forecast; score distributions map
them to all seven markets. The initial model is deliberately simple and auditable.
A fitted artifact is always a research candidate, never automatically approved.
A paired evaluation helper computes out-of-sample Brier score, binary log loss and
mean calibration per market, at the same decision timestamp. It is not an automatic
approval gate or a guarantee of performance. Tests are synthetic; there is no
claim of real-data accuracy.

The proposed server blending function requires fresh matching pre-match base and context,
a trusted artifact approval, and rejects missing/stale/unsupported data. The ON strategy
has a distinct versioned key containing its base, base window, blend version, weight, context
window and artifact. No fallback from ON to base-only; blocked means no eligible signal.
OFF returns the original probability vector unchanged. Registry approval is an internal
server contract, never a browser-supplied flag.

## Phase B — collect and validate (not in this PR)

API-Football source contracts: https://www.api-football.com/documentation-v3 .
Reuse cached fixture results and historical statistics already collected by the
match-stat pipeline where temporal provenance is adequate. Verify provider coverage
per competition/season rather than assuming all fixtures have xG, shots or lineups.
Use the existing fixtures batch path (`fixtures?ids`, respecting current provider limits)
for fixture details, stats and available lineups; consider fixture-scoped `injuries`
and `fixtures/lineups` only for covered target fixtures and with a bounded scheduler.
Player/team/coach endpoints are optional enrichment, not necessary to count the same
information twice. Current research module does not call any provider endpoint.

Persist immutable observations: provider, fixture/team IDs, kickoff known at capture,
scope/coverage, receipt timestamp, successful response, actual features, coverage flags
and version. Failed or unsupported response != empty reported absence list.
Do not infer what was known before kickoff from a later fetch. Historical final-match
statistics can be used for future fixtures only if their availability is evidenced.
For early decisions (e.g. 3 h pre-match), no confirmed lineup is assumed. Later lineup
observations must not overwrite earlier features or contaminate their backtests.
Use existing collection budgets and deduplication. Estimate batch load as the number
of distinct targeted fixtures divided by the provider batch limit, rounded up, per
scheduled capture; scope injury and lineup calls separately, cache across bots.
No extra paid calls, new schedules or DB changes authorized by this research PR.

Start with covered leagues, not all leagues. Freeze chronological feature snapshots,
pair with subsequently known outcomes. Train at least 300 distinct fixtures for a
research candidate (more for heterogeneous coverage and sufficient injury variation).
Keep a later independent holdout of at least 100 distinct fixtures per proposed
validation cohort, with counts/coverage by market, time-to-kickoff, league and missingness.
The minima merely start evaluation; sample size and uncertainty must support conclusions.
Compare original Poisson and the proposed private blend on exactly identical matches and market probabilities;
include margin-free bookmaker probabilities where timestamp-matched prices exist.
Measure paired differences in Brier and log loss, calibration/reliability by bins,
confidence intervals for improvement, coverage/abstention and prospective stability.
Use a locked final test, separate from tuning; do not optimize weights on it.
No selection for positive profit alone. If contextual probabilities fail to improve
or calibrate reliably, keep the feature experimental. A vetted private artifact registry
must scope approval by version, coverage, market and decision window, and enforce
revocation. New artifacts create new strategy identities.

## Phase C — operational integration (not in this PR)

- Add owner/account-scoped persisted per-bot configuration (default OFF, backward
  compatible), authorized database migration and server-side capability/readiness.
  Show a switch in create/edit bot only for supported pre-match models; expose readiness
  and underlying forecast/coverage, not a misleading enabled-but-ineffective switch.
- Connect contextual inference before the rule evaluation in `scanner.scan` and
  `scan_poisson_windows`; confirm runtime and database market/model keys. Check all
  candidate generation, Posibles and next-alert paths use the same authoritative
  decision. Assess the cost of per-fixture caching and cross-account isolation.
- Use versioned strategy identity throughout backtesting, filter signatures, EV/probability/
  odds ranges, settlement, history and profit. Never relabel old alerts. Record original,
  context and blended probability, timestamp, data quality, strategy artifact and reason.
  Match cards and Telegram can show the breakdown only for context-enabled strategies.
- Backtest only against timestamp-proven features; unsupported periods are unavailable,
  not backfilled with future knowledge. UI/Telegram and server share the same final vector.
  Restrict context configuration and approval to intended permissions; client cannot
  fabricate approval or other accounts' context settings.
- Regression tests: OFF unchanged, ON only on that bot, both model/venue windows,
  false/true transitions, missing/unapproved context, capture windows, all filter
  combinations, history isolation, settlement, duplicate handling, account boundaries,
  API count and failure recovery.
- Explicit approval required for operational changes, migration, provider calls and deploy;
  CI and independent review must pass. No production import of Phase A module.
