-- Executable read-only prospective evidence readiness diagnostic for Issue #32 (T8).
-- Reads actual rows from a normalized read-only view/table contract (supplied privately or by
-- disposable synthetic fixtures in CI) — NEVER manual summary counts:
--   1. validation_policy(market, horizon, calendar_version, eval_start, max_age_minutes,
--                        required_models text[], min_prospective_sample integer, min_train_baseline integer)
--   2. validation_snapshots(id text, fid integer, calendar_version text, market text, horizon integer,
--                           model text, origin text, eval_state text, fit_cutoff timestamptz,
--                           entry_kick timestamptz, current_kick timestamptz, observed_at timestamptz,
--                           prob numeric, row_outcome integer)
--   3. validation_outcomes(fid integer, calendar_version text, market text, status text,
--                          canonical_outcome integer, known_at timestamptz)
--   4. validation_operations(decision_id text, delivery_id text, market text, horizon integer,
--                            calendar_version text, origin text, decided boolean, blocked boolean,
--                            authorized boolean, delivered boolean)
-- Strictly read-only. NEVER lowers min_prospective_sample (< 50 clamped up to 50),
-- NEVER enables gates (gates_enabled is always false), and separates no_eligible_opportunities,
-- delivery_gap, outcome_conflict, and insufficient_prospective_sample.
-- Do NOT commit live query outputs into the public repository.

with policy as (
  select
    market,
    horizon,
    calendar_version,
    eval_start,
    max_age_minutes,
    required_models,
    greatest(min_prospective_sample, 50) as enforced_min_sample,
    greatest(min_train_baseline, 20) as enforced_min_train
  from validation_policy
),
snap_classified as (
  select
    p.market,
    p.horizon,
    p.calendar_version,
    p.eval_start,
    p.enforced_min_sample,
    p.enforced_min_train,
    p.required_models,
    s.id,
    s.fid,
    s.model,
    s.observed_at,
    s.row_outcome,
    o.status as outcome_status,
    o.canonical_outcome,
    o.known_at,
    case
      when s.origin is distinct from 'prospective' then 'reconstructed'
      when s.eval_state = 'rescheduled' or (s.entry_kick is not null and s.entry_kick is distinct from s.current_kick) then 'rescheduled'
      when s.prob is null or s.prob < 0 or s.prob > 1 then 'invalid_prob'
      when s.observed_at is null or s.current_kick is null or s.fit_cutoff is null then 'invalid_date'
      when s.fit_cutoff >= s.observed_at or s.fit_cutoff >= p.eval_start then 'fit_leakage'
      when s.observed_at < p.eval_start then 'train_candidate'
      when s.observed_at > s.current_kick - make_interval(mins => p.horizon)
        or s.observed_at < s.current_kick - make_interval(mins => p.horizon + p.max_age_minutes)
        then 'outside_horizon'
      else 'eval_horizon_eligible'
    end as snap_stage
  from policy p
  left join validation_snapshots s
    on s.market = p.market
   and s.horizon = p.horizon
   and s.calendar_version = p.calendar_version
  left join validation_outcomes o
    on o.fid = s.fid
   and o.calendar_version = s.calendar_version
   and o.market = s.market
),
unit_outcome_conflicts as (
  select
    market, horizon, calendar_version, fid
  from snap_classified
  where snap_stage = 'eval_horizon_eligible'
  group by market, horizon, calendar_version, fid
  having count(distinct row_outcome) filter (where row_outcome is not null) > 1
      or bool_or(row_outcome is not null and canonical_outcome is not null and row_outcome is distinct from canonical_outcome)
),
eval_confirmed as (
  select
    sc.*,
    row_number() over (
      partition by sc.market, sc.horizon, sc.calendar_version, sc.model, sc.fid
      order by sc.observed_at desc, sc.id desc
    ) as rn
  from snap_classified sc
  left join unit_outcome_conflicts uoc
    on uoc.market = sc.market
   and uoc.horizon = sc.horizon
   and uoc.calendar_version = sc.calendar_version
   and uoc.fid = sc.fid
  where sc.snap_stage = 'eval_horizon_eligible'
    and uoc.fid is null
    and sc.outcome_status in ('FT', 'AET', 'PEN')
    and sc.canonical_outcome in (0, 1)
    and sc.model = any(sc.required_models)
),
eval_deduped as (
  select * from eval_confirmed where rn = 1
),
unit_coverage as (
  select
    market,
    horizon,
    calendar_version,
    fid,
    count(distinct model) as models_present,
    cardinality(required_models) as models_required
  from eval_deduped
  group by market, horizon, calendar_version, fid, required_models
),
frozen_train as (
  select
    market,
    horizon,
    calendar_version,
    count(distinct fid) as frozen_train_n
  from snap_classified
  where snap_stage = 'train_candidate'
    and known_at is not null
    and known_at < eval_start
    and outcome_status in ('FT', 'AET', 'PEN')
    and canonical_outcome in (0, 1)
  group by market, horizon, calendar_version
),
ops_audit as (
  select
    p.market,
    p.horizon,
    p.calendar_version,
    count(distinct op.decision_id) filter (where op.origin = 'prospective' and op.decided is true) as decisions_n,
    count(distinct op.decision_id) filter (where op.origin = 'prospective' and op.blocked is true) as blocked_decisions_n,
    count(distinct op.decision_id) filter (where op.origin = 'prospective' and op.authorized is true) as authorizations_n,
    count(distinct op.delivery_id) filter (where op.origin = 'prospective' and op.delivered is true) as deliveries_n
  from policy p
  left join validation_operations op
    on op.market = p.market
   and op.horizon = p.horizon
   and op.calendar_version = p.calendar_version
  group by p.market, p.horizon, p.calendar_version
),
snap_summary as (
  select
    market,
    horizon,
    calendar_version,
    count(*) filter (where snap_stage = 'reconstructed') as reconstructed_n,
    count(*) filter (where snap_stage = 'rescheduled') as rescheduled_n,
    count(*) filter (where snap_stage = 'fit_leakage') as fit_leakage_n,
    count(*) filter (where snap_stage = 'outside_horizon') as outside_horizon_n,
    count(*) filter (where snap_stage = 'eval_horizon_eligible') as eval_horizon_eligible_n,
    count(*) filter (where snap_stage = 'eval_horizon_eligible' and (outcome_status is null or outcome_status not in ('FT','AET','PEN'))) as unconfirmed_n
  from snap_classified
  group by market, horizon, calendar_version
),
cohort_summary as (
  select
    market,
    horizon,
    calendar_version,
    count(*) filter (where models_present = models_required) as common_cohort_n,
    count(*) filter (where models_present < models_required) as missing_model_units_n
  from unit_coverage
  group by market, horizon, calendar_version
),
conflict_summary as (
  select market, horizon, calendar_version, count(*) as outcome_conflicts_n
  from unit_outcome_conflicts
  group by market, horizon, calendar_version
)
select
  p.market,
  p.horizon,
  p.calendar_version,
  p.enforced_min_sample,
  coalesce(cs.common_cohort_n, 0) as common_cohort_n,
  greatest(0, p.enforced_min_sample - coalesce(cs.common_cohort_n, 0)) as remaining_sample_needed,
  coalesce(ft.frozen_train_n, 0) as frozen_train_n,
  coalesce(cf.outcome_conflicts_n, 0) as outcome_conflicts_n,
  coalesce(cs.missing_model_units_n, 0) as missing_model_units_n,
  coalesce(ss.reconstructed_n, 0) as reconstructed_n,
  coalesce(ss.rescheduled_n, 0) as rescheduled_n,
  coalesce(ss.fit_leakage_n, 0) as fit_leakage_n,
  coalesce(ss.outside_horizon_n, 0) as outside_horizon_n,
  coalesce(ss.unconfirmed_n, 0) as unconfirmed_n,
  coalesce(oa.decisions_n, 0) as decisions_n,
  coalesce(oa.blocked_decisions_n, 0) as blocked_decisions_n,
  coalesce(oa.authorizations_n, 0) as authorizations_n,
  coalesce(oa.deliveries_n, 0) as deliveries_n,
  case
    when coalesce(oa.decisions_n, 0) = 0 and coalesce(ss.eval_horizon_eligible_n, 0) = 0 then 'no_eligible_opportunities'
    when coalesce(oa.authorizations_n, 0) > coalesce(oa.deliveries_n, 0) then 'delivery_gap'
    else 'operations_consistent'
  end as operational_diagnosis,
  case
    when coalesce(cf.outcome_conflicts_n, 0) > 0 then 'blocked_outcome_conflict'
    when coalesce(cs.common_cohort_n, 0) >= p.enforced_min_sample
     and coalesce(ft.frozen_train_n, 0) >= p.enforced_min_train
      then 'ready_for_private_contrast'
    else 'waiting_for_prospective_evidence'
  end as readiness_state,
  false as gates_enabled
from policy p
left join snap_summary ss on ss.market = p.market and ss.horizon = p.horizon and ss.calendar_version = p.calendar_version
left join cohort_summary cs on cs.market = p.market and cs.horizon = p.horizon and cs.calendar_version = p.calendar_version
left join conflict_summary cf on cf.market = p.market and cf.horizon = p.horizon and cf.calendar_version = p.calendar_version
left join frozen_train ft on ft.market = p.market and ft.horizon = p.horizon and ft.calendar_version = p.calendar_version
left join ops_audit oa on oa.market = p.market and oa.horizon = p.horizon and oa.calendar_version = p.calendar_version
order by p.market, p.horizon, p.calendar_version;
