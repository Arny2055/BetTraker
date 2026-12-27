-- Executable read-only prospective evidence readiness diagnostic for Issue #32 (T8).
-- Reads actual rows from a normalized read-only view/table contract (supplied privately or by
-- disposable synthetic fixtures in CI) — NEVER manual summary counts:
--   1. validation_policy(market, horizon, calendar_version, eval_start, eval_end, max_age_minutes,
--                        required_models text[], min_prospective_sample integer, min_train_baseline integer)
--   2. validation_snapshots(id text, fid integer, calendar_version text, market text, horizon integer,
--                           model text, origin text, eval_state text, fit_cutoff timestamptz,
--                           entry_kick timestamptz, current_kick timestamptz, observed_at timestamptz,
--                           prob numeric, row_outcome integer)
--   3. validation_outcomes(fid integer, calendar_version text, market text, status text,
--                          canonical_outcome integer, known_at timestamptz)
--   4. validation_operations(decision_id text, delivery_id text, market text, horizon integer,
--                            calendar_version text, origin text, event_at timestamptz,
--                            decided boolean, blocked boolean, authorized boolean, delivered boolean)
-- Delivery identity contract: one normalized delivery_id belongs to one decision within a policy
-- cohort. Repeated rows for the same pair are harmless; grouped sends must supply a distinct
-- per-decision confirmation identity. A shared identity cannot establish coverage.
-- Fixes vs previous draft:
--   - Excludes null LEFT JOIN snapshot rows so empty snapshots NEVER inflate reconstructed_n.
--   - Computes delivery coverage strictly per decision_id (authorized_without_delivery_n catches
--     un-delivered d2 even when d1 has multiple deliveries), separating multi_delivery_decisions_n
--     and orphan_deliveries_n.
--   - Delimits operational events to [eval_start, eval_end] using event_at (undated/out-of-period
--     rows tracked separately in ops_outside_period_or_undated_n).
--   - Reports no_events_observed_unverified_opportunities whenever no decisions were observed,
--     including snapshot-only cohorts; a snapshot is not evidence of evaluation.
--   - Excludes shared delivery identities from authorized coverage and flags identity conflicts.
-- Strictly read-only. NEVER lowers min_prospective_sample (< 50 clamped up to 50) and NEVER enables gates.
-- Do NOT commit live query outputs into the public repository.

with policy as (
  select
    market,
    horizon,
    calendar_version,
    eval_start,
    eval_end,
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
    p.eval_end,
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
      when s.id is null then 'no_snapshot_row'
      when s.origin is distinct from 'prospective' then 'reconstructed'
      when s.eval_state = 'rescheduled' or (s.entry_kick is not null and s.entry_kick is distinct from s.current_kick) then 'rescheduled'
      when s.prob is null or s.prob < 0 or s.prob > 1 then 'invalid_prob'
      when s.observed_at is null or s.current_kick is null or s.fit_cutoff is null then 'invalid_date'
      when s.fit_cutoff >= s.observed_at or s.fit_cutoff >= p.eval_start then 'fit_leakage'
      when s.observed_at < p.eval_start then 'train_candidate'
      when p.eval_end is not null and s.observed_at > p.eval_end then 'after_eval_window'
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
ops_scoped as (
  select
    p.market,
    p.horizon,
    p.calendar_version,
    op.decision_id,
    op.delivery_id,
    op.origin,
    op.event_at,
    op.decided,
    op.blocked,
    op.authorized,
    op.delivered,
    (
      op.origin = 'prospective'
      and op.event_at is not null
      and op.event_at >= p.eval_start
      and (p.eval_end is null or op.event_at <= p.eval_end)
    ) as in_eval_period
  from policy p
  join validation_operations op
    on op.market = p.market
   and op.horizon = p.horizon
   and op.calendar_version = p.calendar_version
),
ops_shared_delivery_ids as (
  select market, horizon, calendar_version, delivery_id
  from ops_scoped
  where in_eval_period and delivered is true
    and delivery_id is not null and decision_id is not null
  group by market, horizon, calendar_version, delivery_id
  having count(distinct decision_id) > 1
),
ops_shared_delivery_agg as (
  select market, horizon, calendar_version, count(*) as shared_delivery_ids_n
  from ops_shared_delivery_ids
  group by market, horizon, calendar_version
),
ops_by_decision as (
  select
    os.market,
    os.horizon,
    os.calendar_version,
    os.decision_id,
    bool_or(os.decided is true) as was_decided,
    bool_or(os.blocked is true) as was_blocked,
    bool_or(os.authorized is true) as was_authorized,
    count(distinct os.delivery_id) filter (
      where os.delivered is true and os.delivery_id is not null and sd.delivery_id is null
    ) as distinct_deliveries_n
  from ops_scoped os
  left join ops_shared_delivery_ids sd
    on sd.market = os.market
   and sd.horizon = os.horizon
   and sd.calendar_version = os.calendar_version
   and sd.delivery_id = os.delivery_id
  where os.in_eval_period
    and os.decision_id is not null
  group by os.market, os.horizon, os.calendar_version, os.decision_id
),
ops_decision_agg as (
  select
    market,
    horizon,
    calendar_version,
    count(*) filter (where was_decided) as decisions_n,
    count(*) filter (where was_blocked) as blocked_decisions_n,
    count(*) filter (where was_authorized) as authorized_decisions_n,
    count(*) filter (where was_authorized and distinct_deliveries_n >= 1) as authorized_with_delivery_n,
    count(*) filter (where was_authorized and distinct_deliveries_n = 0) as authorized_without_delivery_n,
    count(*) filter (where was_authorized and distinct_deliveries_n > 1) as multi_delivery_decisions_n
  from ops_by_decision
  group by market, horizon, calendar_version
),
ops_delivery_agg as (
  select
    os.market,
    os.horizon,
    os.calendar_version,
    count(distinct os.delivery_id) filter (where os.in_eval_period and os.delivered is true and os.delivery_id is not null) as deliveries_n,
    count(distinct os.delivery_id) filter (
      where os.in_eval_period
        and os.delivered is true
        and os.delivery_id is not null
        and (os.decision_id is null or coalesce(obd.was_authorized, false) is not true)
    ) as orphan_deliveries_n,
    count(*) filter (where os.origin = 'prospective' and not os.in_eval_period) as ops_outside_period_or_undated_n
  from ops_scoped os
  left join ops_by_decision obd
    on obd.market = os.market
   and obd.horizon = os.horizon
   and obd.calendar_version = os.calendar_version
   and obd.decision_id = os.decision_id
  group by os.market, os.horizon, os.calendar_version
),
snap_summary as (
  select
    market,
    horizon,
    calendar_version,
    count(*) filter (where id is not null and snap_stage = 'reconstructed') as reconstructed_n,
    count(*) filter (where id is not null and snap_stage = 'rescheduled') as rescheduled_n,
    count(*) filter (where id is not null and snap_stage = 'fit_leakage') as fit_leakage_n,
    count(*) filter (where id is not null and snap_stage = 'outside_horizon') as outside_horizon_n,
    count(*) filter (where id is not null and snap_stage = 'eval_horizon_eligible') as eval_horizon_eligible_n,
    count(*) filter (where id is not null and snap_stage = 'eval_horizon_eligible' and (outcome_status is null or outcome_status not in ('FT','AET','PEN'))) as unconfirmed_n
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
  coalesce(oda.decisions_n, 0) as decisions_n,
  coalesce(oda.blocked_decisions_n, 0) as blocked_decisions_n,
  coalesce(oda.authorized_decisions_n, 0) as authorized_decisions_n,
  coalesce(oda.authorized_with_delivery_n, 0) as authorized_with_delivery_n,
  coalesce(oda.authorized_without_delivery_n, 0) as authorized_without_delivery_n,
  coalesce(oda.multi_delivery_decisions_n, 0) as multi_delivery_decisions_n,
  coalesce(odl.deliveries_n, 0) as deliveries_n,
  coalesce(odl.orphan_deliveries_n, 0) as orphan_deliveries_n,
  coalesce(osd.shared_delivery_ids_n, 0) as shared_delivery_ids_n,
  coalesce(odl.ops_outside_period_or_undated_n, 0) as ops_outside_period_or_undated_n,
  case
    when coalesce(osd.shared_delivery_ids_n, 0) > 0 then 'delivery_identity_conflict'
    when coalesce(oda.authorized_without_delivery_n, 0) > 0 then 'delivery_gap'
    when coalesce(odl.orphan_deliveries_n, 0) > 0 then 'orphan_delivery_detected'
    when coalesce(oda.decisions_n, 0) = 0 then 'no_events_observed_unverified_opportunities'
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
left join ops_decision_agg oda on oda.market = p.market and oda.horizon = p.horizon and oda.calendar_version = p.calendar_version
left join ops_delivery_agg odl on odl.market = p.market and odl.horizon = p.horizon and odl.calendar_version = p.calendar_version
left join ops_shared_delivery_agg osd on osd.market = p.market and osd.horizon = p.horizon and osd.calendar_version = p.calendar_version
order by p.market, p.horizon, p.calendar_version;
