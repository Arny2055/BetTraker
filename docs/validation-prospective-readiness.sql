-- Read-only prospective evidence readiness template for Issue #32 (T8).
-- Evaluates whether a prospective cohort has reached the UNCHANGED minimum sample required
-- before running a private statistical model contrast.
-- NEVER enables gates, NEVER lowers min_sample, NEVER treats reconstructed data as prospective,
-- and keeps operational delivery counts separate from calibration exclusions.
-- Do NOT commit live query outputs into the public repository.

with params as (
  select
    '2026-12-21T00:00:00Z'::timestamptz as eval_start,
    50::integer as min_prospective_sample
),
-- Expected input shape (read-only CTEs/views supplied by private contrast runner):
--   prospective_units(fid, calendar_version, market, horizon, model, observed_at, fit_cutoff,
--                     entry_kick, current_kick, origin, eval_state, outcome_status, known_at)
--   operational_events(decision_id, delivery_id, origin, decided, blocked, authorized, delivered)
readiness_contract as (
  select
    p.eval_start,
    p.min_prospective_sample,
    'prospective_only'::text as allowed_origin,
    'known_at < eval_start'::text as baseline_rule,
    'gates_disabled_until_private_contrast'::text as gate_policy
  from params p
)
select * from readiness_contract;
