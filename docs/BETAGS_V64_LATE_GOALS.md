# BETAGS V64 — One More Goal + BTTS Yes (70–80)
## Rules
- Observe only second-half minute 70 through 80 inclusive; a verified calendar score must be at most 60 seconds old. Do not estimate the minute from kickoff wall time. Exclude extra time, stoppage, conflicting identity/score, missing prospective GEO anchor, and unsupported lines. The existing provider refresh cadence can leave minute windows without fresh scores; this is expected until live collection is authorized.
- One More Goal = full-time Over (current home goals + away goals + 0.5), only 0.5–6.5 supported. Exactly one more goal would settle the selection positively, subject to official settlement.
- BTTS Yes = exactly one side has scored, the other has zero. Exclude 0–0 and scores where both scored.
- Model: unchanged independent remaining-time Poisson from pre-match GEO. Fair price 1/p. No calibrated confidence or guaranteed returns.
- Shadow scan and deduplicated history use the existing V63 minute cron. Previous history remains untouched.
- Staged live-odds adapter only: `evaluateLateGoals` applies 70–80, score identity, market/selection, <=60s score age, <=30s odds age, matching minute, provider timestamp proximity, and V63 suspended/incomplete/error guards. EV=p*decimal_odds−1, display positive or nonpositive as exploratory only; no recommendation.
- No external calls, no live transport, no changes to Telegram or existing bot rules. Control remains false/zero, enforced by existing database CHECKs. Activating requires owner-approved additional quota, server transport and real provider contract validation. No future price is inferred.
## Tests
The migration verifies all 11 admitted minute values, minute 69/81 rejection, exact goals line, missing-side probability, 0–0 and BTTS exclusions, unsupported lines. The staged JS tests validate EV signs, matching line, boundary, stale quote, stale score and duplicate context using synthetic data; no external calls. 
