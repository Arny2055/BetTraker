# BETAGS Frequency Intelligence

Prospective pre-match frequency snapshots (v2) are taken in the existing odds download transaction, using only FT results already present at capture. No API-Football queries are added. Old observations are not backfilled.

- League: season frequency. Teams: home/away condition and overall form, season or last 5/10/15 games. 1X2 is oriented to the target fixture.
- Pure frequency requires at least one rule per selected outcome, checks sample and min/max, ignores probability/EV, and stores them as NULL. Price, house, schedule and league rules still apply.
- Bayesian v1: smoothed league distribution with one pseudo-observation per outcome in each market family; each venue-specific team distribution is shrunk towards the league with prior strength 10, then averaged. At least four FT per venue and league. Experimental; no calibrated performance is asserted.
- Hybrid: any original Poisson model plus optional market-specific AND filters.
- Each snapshot is archived independently of bot creation. Backtesting accepts only original captures compatible with current rules; no synthetic historical frequency. Existing six-model comparison is preserved. The premium four-method comparator uses common captures, the bot's Poisson model (or geometric for frequency bots), and requires an explicit filter for pure/hybrid selections.
- New rules default empty; no existing bot or history is altered. User access, multi-market restrictions, Telegram mute, settlement and CLV mechanisms are retained.
- SQL migration tests used scoped rollback; no real test bots or signals were retained. UI tests are offline; production delivery is verified separately.
