-- Disposable-DB synthetic behavioral test for docs/validation-prospective-readiness.sql (Issue #32 revised).
-- Executed ONLY inside a freshly created empty database (NO DROP ... CASCADE).
create table validation_policy (
  market text not null,
  horizon integer not null,
  calendar_version text not null,
  eval_start timestamptz not null,
  eval_end timestamptz,
  max_age_minutes integer not null,
  required_models text[] not null,
  min_prospective_sample integer not null,
  min_train_baseline integer not null
);
create table validation_snapshots (
  id text primary key,
  fid integer not null,
  calendar_version text not null,
  market text not null,
  horizon integer not null,
  model text not null,
  origin text not null,
  eval_state text not null,
  fit_cutoff timestamptz,
  entry_kick timestamptz,
  current_kick timestamptz,
  observed_at timestamptz,
  prob numeric,
  row_outcome integer
);
create table validation_outcomes (
  fid integer not null,
  calendar_version text not null,
  market text not null,
  status text not null,
  canonical_outcome integer,
  known_at timestamptz
);
create table validation_operations (
  decision_id text,
  delivery_id text,
  market text not null,
  horizon integer not null,
  calendar_version text not null,
  origin text not null,
  event_at timestamptz,
  decided boolean not null,
  blocked boolean not null,
  authorized boolean not null,
  delivered boolean not null
);

-- Cohort 1 (U2.5/360): empty snapshots & ops -> MUST have reconstructed_n=0 (no LEFT JOIN null bug!)
--                      and report 'no_events_observed_unverified_opportunities'.
-- Cohort 2 (O2.5/360): d1 authorized with TWO distinct delivery_ids + d2 authorized with ZERO deliveries
--                      -> authorized_decisions_n=2, deliveries_n=2, authorized_without_delivery_n=1,
--                         multi_delivery_decisions_n=1, operational_diagnosis='delivery_gap'!
--                      Also tests out-of-period event_at < eval_start excluded, min sample clamped to 50,
--                      outcome conflict, and late known_at train exclusion.
-- Cohort 3 (BTTS/360): 50 prospective pairs + 20 train -> 'ready_for_private_contrast', gates_enabled=false.
-- Cohort 4 (1X2/360): orphan delivery without authorized decision -> 'orphan_delivery_detected'.
-- Cohort 5 (shared): two authorized decisions cite one delivery identity -> 'delivery_identity_conflict'.
-- Cohort 6 (snapshot-only): eligible snapshot without decision evidence -> no_events_observed_unverified_opportunities.
-- Cohort 7 (same-pair): repeated rows for the same decision/delivery pair are harmless.
insert into validation_policy values
  ('U2.5', 360, 'v1', '2026-12-21T00:00:00Z'::timestamptz, '2026-12-26T23:59:59Z'::timestamptz, 60, array['mA','mB'], 50, 20),
  ('O2.5', 360, 'v1', '2026-12-21T00:00:00Z'::timestamptz, '2026-12-26T23:59:59Z'::timestamptz, 60, array['mA','mB'], 10, 10),
  ('BTTS', 360, 'v1', '2026-12-21T00:00:00Z'::timestamptz, '2026-12-26T23:59:59Z'::timestamptz, 60, array['mA','mB'], 50, 20),
  ('1X2',  360, 'v1', '2026-12-21T00:00:00Z'::timestamptz, '2026-12-26T23:59:59Z'::timestamptz, 60, array['mA','mB'], 50, 20),
  ('shared', 360, 'v1', '2026-12-21T00:00:00Z', '2026-12-26T23:59:59Z', 60, array['mA','mB'], 50, 20),
  ('snapshot-only', 360, 'v1', '2026-12-21T00:00:00Z', '2026-12-26T23:59:59Z', 60, array['mA','mB'], 50, 20),
  ('same-pair', 360, 'v1', '2026-12-21T00:00:00Z', '2026-12-26T23:59:59Z', 60, array['mA','mB'], 50, 20);

insert into validation_outcomes values
  (1, 'v1', 'O2.5', 'FT', 1, '2026-12-22T22:00:00Z'::timestamptz),
  (2, 'v1', 'O2.5', 'FT', 0, '2026-12-22T22:00:00Z'::timestamptz),
  (3, 'v1', 'O2.5', 'FT', 1, '2026-12-20T22:00:00Z'::timestamptz),
  (4, 'v1', 'O2.5', 'FT', 1, '2026-12-21T03:00:00Z'::timestamptz);

insert into validation_snapshots values
  ('s1', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:50:00Z'::timestamptz, 0.62, 1),
  ('s1b', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.65, 1),
  ('s2', 1, 'v1', 'O2.5', 360, 'mB', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.58, 1),
  ('s3', 2, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.70, 1),
  ('s4', 2, 'v1', 'O2.5', 360, 'mB', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.40, 0),
  ('s5', 1, 'v1', 'O2.5', 360, 'mA', 'reconstructed', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.60, 1),
  ('s6', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'rescheduled', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T18:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.60, 1),
  ('s7', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-21T01:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.60, 1),
  ('t1', 3, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-15T00:00:00Z'::timestamptz, '2026-12-20T18:00:00Z'::timestamptz, '2026-12-20T18:00:00Z'::timestamptz, '2026-12-20T12:00:00Z'::timestamptz, 0.55, 1),
  ('t2', 4, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-15T00:00:00Z'::timestamptz, '2026-12-20T23:00:00Z'::timestamptz, '2026-12-20T23:00:00Z'::timestamptz, '2026-12-20T17:00:00Z'::timestamptz, 0.55, 1);

-- ChatGPT exact counterexample: d1 has TWO distinct deliveries (del1a, del1b), d2 has ZERO deliveries!
-- Plus 1 out-of-period event before eval_start!
insert into validation_operations values
  ('d1', 'del1a', 'O2.5', 360, 'v1', 'prospective', '2026-12-22T14:00:00Z'::timestamptz, true, false, true, true),
  ('d1', 'del1b', 'O2.5', 360, 'v1', 'prospective', '2026-12-22T14:01:00Z'::timestamptz, true, false, true, true),
  ('d2', null,    'O2.5', 360, 'v1', 'prospective', '2026-12-22T14:02:00Z'::timestamptz, true, false, true, false),
  ('d_old', 'del_old', 'O2.5', 360, 'v1', 'prospective', '2026-12-19T14:00:00Z'::timestamptz, true, false, true, true);

-- Cohort 4 (1X2): orphan delivery (delivered=true with authorized=false / null decision_id)
insert into validation_operations values
  (null, 'del_orphan', '1X2', 360, 'v1', 'prospective', '2026-12-22T15:00:00Z'::timestamptz, false, false, false, true);

-- Cohort 3 (BTTS/360): 50 valid prospective pairs + 20 valid frozen train units + consistent ops
insert into validation_outcomes
select 1000 + g, 'v1', 'BTTS', 'FT', (g % 2), '2026-12-22T22:00:00Z'::timestamptz from generate_series(1, 50) g
union all
select 2000 + g, 'v1', 'BTTS', 'FT', (g % 2), '2026-12-19T22:00:00Z'::timestamptz from generate_series(1, 20) g;

insert into validation_snapshots
select 'bmA_' || g, 1000 + g, 'v1', 'BTTS', 360, 'mA', 'prospective', 'eligible',
       '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.55, (g % 2)
from generate_series(1, 50) g
union all
select 'bmB_' || g, 1000 + g, 'v1', 'BTTS', 360, 'mB', 'prospective', 'eligible',
       '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.52, (g % 2)
from generate_series(1, 50) g
union all
select 'btr_' || g, 2000 + g, 'v1', 'BTTS', 360, 'mA', 'prospective', 'eligible',
       '2026-12-15T00:00:00Z'::timestamptz, '2026-12-19T18:00:00Z'::timestamptz, '2026-12-19T18:00:00Z'::timestamptz, '2026-12-19T12:00:00Z'::timestamptz, 0.50, (g % 2)
from generate_series(1, 20) g;

insert into validation_operations values
  ('bd1', 'bdel1', 'BTTS', 360, 'v1', 'prospective', '2026-12-22T14:00:00Z'::timestamptz, true, false, true, true);

-- Two decisions must never gain coverage from a single delivery identity.
insert into validation_operations values
  ('d4', 'shared1', 'shared', 360, 'v1', 'prospective', '2026-12-22T14:00:00Z', true, false, true, true),
  ('d5', 'shared1', 'shared', 360, 'v1', 'prospective', '2026-12-22T14:01:00Z', true, false, true, true),
  ('d6', 'repeat1', 'same-pair', 360, 'v1', 'prospective', '2026-12-22T14:00:00Z', true, false, true, true),
  ('d6', 'repeat1', 'same-pair', 360, 'v1', 'prospective', '2026-12-22T14:01:00Z', true, false, true, true),
  -- Same-cohort out-of-window association must not create a false conflict.
  ('d7', 'repeat1', 'same-pair', 360, 'v1', 'prospective', '2026-12-27T14:01:00Z', true, false, true, true);
insert into validation_snapshots values
  ('snap_only', 5000, 'v1', 'snapshot-only', 360, 'mA', 'prospective', 'eligible',
   '2026-12-20T00:00:00Z', '2026-12-22T20:00:00Z', '2026-12-22T20:00:00Z', '2026-12-22T13:55:00Z', 0.65, null);

do $readiness$
declare
  u25 record;
  o25 record;
  btts record;
  x12 record;
  shared_case record;
  snapshot_case record;
  repeat_case record;
begin
  -- Counterexample A: empty snapshots MUST NOT report reconstructed_n=1!
  select * into strict u25 from (__READINESS_SQL__) r where r.market = 'U2.5';
  assert u25.reconstructed_n = 0 and u25.rescheduled_n = 0 and u25.fit_leakage_n = 0, format('U2.5 null-row leak: %s', u25);
  assert u25.operational_diagnosis = 'no_events_observed_unverified_opportunities', format('U2.5 op: %s', u25);
  assert u25.readiness_state = 'waiting_for_prospective_evidence';
  assert u25.gates_enabled is false;

  -- Counterexample B: d1 (2 deliveries) + d2 (0 deliveries) MUST report delivery_gap, NOT operations_consistent!
  select * into strict o25 from (__READINESS_SQL__) r where r.market = 'O2.5';
  assert o25.enforced_min_sample = 50, format('O2.5 min sample must stay >=50: %s', o25);
  assert o25.common_cohort_n = 1;
  assert o25.frozen_train_n = 1;
  assert o25.outcome_conflicts_n = 1;
  assert o25.reconstructed_n = 1 and o25.rescheduled_n = 1 and o25.fit_leakage_n = 1;
  assert o25.authorized_decisions_n = 2 and o25.deliveries_n = 2;
  assert o25.authorized_with_delivery_n = 1 and o25.authorized_without_delivery_n = 1, format('O2.5 per-decision coverage: %s', o25);
  assert o25.multi_delivery_decisions_n = 1, format('O2.5 multi-delivery: %s', o25);
  assert o25.ops_outside_period_or_undated_n = 1, format('O2.5 period filter: %s', o25);
  assert o25.operational_diagnosis = 'delivery_gap', format('O2.5 must detect delivery_gap: %s', o25);
  assert o25.readiness_state = 'blocked_outcome_conflict';
  assert o25.gates_enabled is false;

  -- Orphan delivery check
  select * into strict x12 from (__READINESS_SQL__) r where r.market = '1X2';
  assert x12.orphan_deliveries_n = 1 and x12.operational_diagnosis = 'orphan_delivery_detected', format('1X2 orphan: %s', x12);

  -- Shared confirmation identity cannot cover either decision.
  select * into strict shared_case from (__READINESS_SQL__) r where r.market = 'shared';
  assert shared_case.decisions_n = 2 and shared_case.authorized_decisions_n = 2 and shared_case.deliveries_n = 1;
  assert shared_case.shared_delivery_ids_n = 1 and shared_case.authorized_with_delivery_n = 0 and shared_case.authorized_without_delivery_n = 2;
  assert shared_case.operational_diagnosis = 'delivery_identity_conflict' and shared_case.gates_enabled is false;

  -- Snapshots alone are not evidence of evaluated opportunities.
  select * into strict snapshot_case from (__READINESS_SQL__) r where r.market = 'snapshot-only';
  assert snapshot_case.unconfirmed_n = 1 and snapshot_case.decisions_n = 0 and snapshot_case.deliveries_n = 0;
  assert snapshot_case.operational_diagnosis = 'no_events_observed_unverified_opportunities' and snapshot_case.gates_enabled is false;

  -- Legitimate repeated rows remain deduped; out-of-period events do not poison coverage.
  select * into strict repeat_case from (__READINESS_SQL__) r where r.market = 'same-pair';
  assert repeat_case.authorized_with_delivery_n = 1 and repeat_case.deliveries_n = 1 and repeat_case.shared_delivery_ids_n = 0;
  assert repeat_case.ops_outside_period_or_undated_n = 1 and repeat_case.operational_diagnosis = 'operations_consistent';

  -- Ready cohort still keeps gates_enabled=false
  select * into strict btts from (__READINESS_SQL__) r where r.market = 'BTTS';
  assert btts.common_cohort_n = 50 and btts.remaining_sample_needed = 0;
  assert btts.frozen_train_n = 20;
  assert btts.operational_diagnosis = 'operations_consistent';
  assert btts.readiness_state = 'ready_for_private_contrast';
  assert btts.gates_enabled is false;
end $readiness$;
