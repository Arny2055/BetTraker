# BETAGS Live Intelligence (private research)
 
Enabled prospectively in production. The existing Dixon–Robinson paper bots and the independent owner phone push remain the only live signal path. This change does not activate an additional model or market, send test notifications, or alter pre-match models.
 
## Collection and limits
- Eight pilot leagues; frozen positive pre-kick lambdas, current season, fresh scoreboard.
- For each active bot window, odds at start/middle/end (integer midpoint); stats also target the two previous 5-minute checkpoints, clamped to the period. If the provider skips a checkpoint, the following minute may qualify, but never outside the bot's end. An exactly configured minute is respected.
- One batched statistics request for at most 20 eligible fixtures, and one global live-odds request per cycle as needed. Existing results take priority, then odds, then stats. Confirmed provider rate-limit / reserve guards apply, including other scanner/statistics paths.
- Rolling 24-hour research maximum 500 across live feed and historical research; odds/catalog max 200, stats max 250, non-results max 450, leaving at least 50 slots for settlement. The global scanner caps (5,100 logged requests/24h and 45/minute) and low-quota/rate-limit guards are unchanged. No calls during inactivity. Heavy days may omit checkpoints if quota or coverage is exhausted.
- Each raw feed and its exact timestamp remains in `scanner.live_research_feed`; separate `scanner.live_intelligence_samples` contain only matching fixture/team/league/season/score/phase/minute values. Missing xG/cards/etc. are NULL. Stats snapshots are cumulative; 5/10/15-minute differences require a genuine earlier capture in the same period; negative revisions are NULL. Quote observations are not bets, and their price is not substituted for the original paper pick. No historic reconstruction from FT statistics.
- Official terminal captures settle observations (HT or FT) independently of paper picks. Result event timing is retained for later survival analysis; no estimated stoppage labels are invented.
- Audit the collector via `scanner.live_intelligence_ingestions` (idempotent; retries bounded). No raw research tables or functions accessible to ordinary users. Only the verified owner can see the aggregate status.
- Phone delivery stays on existing unique device/period/fixture queue; exact price, probability, EV, capture time and expiration appear in the notice. Acceptance by push infrastructure is not proof that the handset displayed it.

## Model review (offline, no production activation)
`live-intelligence.mjs` prepares an integrated-hazard candidate with complementary-log-log link using the existing baseline probability as the offset. It is Cox-inspired rather than a fit by Cox partial likelihood. It estimates coefficients only from training matches. Missing features are represented separately, and quotes are joined only with prior stats (same score, phase, lag retained). Consensus blends with the old model using only the validation slice. Test data are held out by fixture chronology; match-level bootstrap and Brier/log-loss are reported. It never changes bots or emits alerts.
 
Export private real data as a JSON array using this SQL (no permissions added for export; trusted operator only):
```sql
select coalesce(jsonb_agg(to_jsonb(z)), '[]'::jsonb)
from (
 select q.*, f.xg_h,f.xg_a,f.shots_h,f.shots_a,f.sot_h,f.sot_a,
 f.red_h,f.red_a,f.corners_h,f.corners_a,f.possession_h,
 f.delta_xg_h,f.delta_xg_a,f.delta_sot_h,f.delta_sot_a
 from scanner.live_intelligence_quote_features q
 join scanner.live_intelligence_features f on f.feed_id=q.stats_feed and f.fid=q.fid
 where q.result_state in ('won','lost')
) z;
```
Run `node research/live-intelligence.mjs < data.json`. Initial minimum is 300 distinct fixtures per half, with a 60/20/20 chronological split and embargo on results confirmed after the next split begins. If coverage/labels are insufficient, script reports that explicitly. This threshold is a pilot guard, not mathematical proof of advantage. Even a favorable test does not authorize activation. Need further validation across leagues, calibration, latency and price execution feasibility; source does not identify a live bookmaker.
 
Tests: `tests/live-intelligence.sql` exercises synthetic rows in a rolled-back transaction (no paper picks or alerts). `tests/live-intelligence.mjs` checks model behavior using artificial data only for code tests; never store artificial data in production. Existing SQL and JS regressions remain applicable.
