# Phase B1: prospectively capture match context (Issue #143)

Depends conceptually on #141/#142, but collector is isolated and does not import or
activate the predictive model. Current source: existing match-stat jobs store
two team-stat blocks; they do not retain pre-kickoff lineups or injury reports.
The existing source format, not private counts or configurations, informed this design.

## Actual artifacts
- SQL proposal: private RLS-enabled configuration, league/season coverage scope,
  provider reservations/observations and cached completed-result observations.
  All defaults OFF, zero external calls. No client table access.
- Independent worker: one claim and at most one provider call per invocation. Uses
  existing scanner server-token pattern and service-only RPC; payload strips names,
  unrelated match data and unused stats. Provider errors, partial/missing coverage,
  score/status/identity mismatch and time changes are rejected or explicitly recorded.
- Separate scheduling proposal: guarded wake, no job installed. Use private verified
  project endpoint and existing Vault credentials; no values stored in public repo.
- Offline fake provider payload tests and disposable PG17/Deno CI suite.

## Capture and coverage
Start cache-only to archive already collected FT results, at their actual new
archive receipt time. Source fetched time is diagnostic, not a claim that current
scores/team identities were known earlier. Do not overwrite or backdate snapshots.
Archive at most 100 previously unarchived source rows per invocation.

For provider capture, approve candidate league AND season; the collector first reserves and requests
season-scoped provider league coverage under the SAME quota and accepts only explicit
boolean coverage fields before fixture claims. Failed/unknown probes authorize no calls; do not assume that all leagues have lineups,
injury reports, shots or xG. Early injury reports: between 4 h and 2h45 before kickoff.
Late confirmed lineups: between 40 and 10 min before kickoff; API-Football warns that
some competitions only publish lineups after kickoff. Both teams must have valid XIs
for the late capture. Finished detail: within 72 h of kickoff and at least 110 min
later, FT only, preserving known lineups and supported bilateral statistics.
Use provider endpoints documented in https://www.api-football.com/documentation_v3
and https://www.api-football.com/news/post/fifa-world-cup-2026-guide-to-using-data-with-api-sports .
No injury data is inferred from an empty unsuccessful response; successful empty
covered response means no reported absences, not proof of full health.

Prioritize pre-match observations over final details, scope all provider calls to
approved competitions/seasons and count even abandoned reservations. One request per
fixture/kickoff/stage/kind and one coverage probe per candidate season; provider errors consume capacity and are not silently retried.
If fixture kickoff changes during capture, mark expired and do not publish its payload.
Re-scheduled fixture generates a different reservation identity, still within budget.
Require recent global quota telemetry, reserve headroom for normal activity, existing
match-stat budget gate, rolling quota, and no concurrent outstanding reservation per
collector; quota exhaustion, unknown response quota or rate limit stops new claims for
the cooldown. Does not alter existing usage accounting, budgets or pipelines.
This is conservative component-level admission control, not a guarantee against global
quota exhaustion from independent callers; observe actual usage and tune pilot privately.

A later consumer uses archivedInput(...) to construct Phase A inputs from trusted
DB records; early injury-only capture never contains later lineup observations.
Before prospective inference, join only observations actually received by the
decision cutoff, preserving fixture/kickoff and scope provenance. Pair with a frozen
base forecast at the same cutoff. The current collector does not train, approve, or
emit probabilities; operational toggle integration remains in Phase C.

## Release checklist (not activated here)
1. Review both PRs. SQL tests and Deno check must pass; inspect data permissions,
   actual indexed query plans, current main and runtime version. Check Supabase
   database advisor and size estimate in isolated environment.
2. Request approval for exact migration, Edge deployment and schedule. Apply the
   proposal transaction with bounded locks; verify all four tables have restrictive
   privileges, correct functions/ACL, and configuration OFF. No data mutations to
   existing records, no bot or scanner change. Verify worker is deployed independently.
3. Enable cache-only first and validate natural capture, no provider traffic.
   Establish private candidate scope, cap and headroom using actual plan/usage; no plan
   upgrade. Enable limited provider collection only after owner approves concrete cap.
   A short polling interval permits the timing windows; no external call on invalid
   quota/disabled/no eligible fixture. Monitor successful/failed capture counts, bytes,
   quota, rate limits and missed windows, without posting private metrics publicly.
4. Freeze observation cohorts and train/evaluate prospectively. Keep research eligibility
   independent of bot activity, and never represent missing coverage as validated.
5. Stop safely: config OFF, unschedule only new job, wait for in-flight request.
   Preserve archives and review the destructive rollback separately; do not drop data
   when disabling the pilot. Never alter existing match-stat worker or cron.

No database objects, worker or cron were deployed by this PR. No live API-Football
requests were executed. Tests validate behavior on synthetic rows and responses only.
