-- Disposable-DB synthetic behavioral test for docs/validation-prospective-readiness.sql (Issue #32).
-- Executed ONLY inside a freshly created empty database (NO DROP ... CASCADE).
create table validation_policy (
  market text not null,
  horizon integer not null,
  calendar_version text not null,
  eval_start timestamptz not null,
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
  decision_id text not null,
  delivery_id text,
  market text not null,
  horizon integer not null,
  calendar_version text not null,
  origin text not null,
  decided boolean not null,
  blocked boolean not null,
  authorized boolean not null,
  delivered boolean not null
);

-- Cohort 1 (U2.5/360): zero eligible opportunities -> must report 'no_eligible_opportunities', NOT delivery_gap!
-- Cohort 2 (O2.5/360): attempts to lower min_prospective_sample to 10 -> clamped back to 50!;
--                      includes conflict, rescheduled, reconstructed, fit_leakage, late known_at train, and delivery_gap!
-- Cohort 3 (BTTS/360): full 50 prospective units + 20 valid frozen train units -> 'ready_for_private_contrast' with gates_enabled = false!
insert into validation_policy values
  ('U2.5', 360, 'v1', '2026-12-21T00:00:00Z', 60, array['mA','mB'], 50, 20),
  ('O2.5', 360, 'v1', '2026-12-21T00:00:00Z', 60, array['mA','mB'], 10, 10),
  ('BTTS', 360, 'v1', '2026-12-21T00:00:00Z', 60, array['mA','mB'], 50, 20);

-- Cohort 2 outcomes & edge-case snapshots
insert into validation_outcomes values
  (1, 'v1', 'O2.5', 'FT', 1, '2026-12-22T22:00:00Z'::timestamptz),
  (2, 'v1', 'O2.5', 'FT', 0, '2026-12-22T22:00:00Z'::timestamptz), -- conflict row_outcome 1 vs 0
  (3, 'v1', 'O2.5', 'FT', 1, '2026-12-20T22:00:00Z'), -- valid train known_at < eval_start
  (4, 'v1', 'O2.5', 'FT', 1, '2026-12-21T03:00:00Z'); -- train observed before eval_start, known_at AFTER -> EXCLUDED!

insert into validation_snapshots values
  -- fid 1: valid pair mA + mB (+ duplicate mA deduped)
  ('s1', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:50:00Z', 0.62, 1),
  ('s1b', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.65, 1),
  ('s2', 1, 'v1', 'O2.5', 360, 'mB', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.58, 1),
  -- fid 2: canonical outcome conflict -> blocks readiness!
  ('s3', 2, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.70, 1),
  ('s4', 2, 'v1', 'O2.5', 360, 'mB', 'prospective', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.40, 0),
  -- reconstructed, rescheduled, fit_leakage
  ('s5', 1, 'v1', 'O2.5', 360, 'mA', 'reconstructed', 'eligible', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.60, 1),
  ('s6', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'rescheduled', '2026-12-20T00:00:00Z'::timestamptz, '2026-12-22T18:00:00Z', '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.60, 1),
  ('s7', 1, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-21T01:00:00Z', '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T20:00:00Z'::timestamptz, '2026-12-22T13:55:00Z'::timestamptz, 0.60, 1),
  -- training rows (fid 3 valid known_at < eval_start; fid 4 late known_at excluded)
  ('t1', 3, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-15T00:00:00Z'::timestamptz, '2026-12-20T18:00:00Z', '2026-12-20T18:00:00Z', '2026-12-20T12:00:00Z', 0.55, 1),
  ('t2', 4, 'v1', 'O2.5', 360, 'mA', 'prospective', 'eligible', '2026-12-15T00:00:00Z'::timestamptz, '2026-12-20T23:00:00Z', '2026-12-20T23:00:00Z', '2026-12-20T17:00:00Z', 0.55, 1);

insert into validation_operations values
  ('d1', 'del1', 'O2.5', 360, 'v1', 'prospective', true, false, true, true),
  ('d1', 'del1', 'O2.5', 360, 'v1', 'prospective', true, false, true, true), -- retry duplicate deduped!
  ('d2', null,   'O2.5', 360, 'v1', 'prospective', true, false, true, false); -- authorized but NOT delivered -> delivery_gap!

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
  ('bd1', 'bdel1', 'BTTS', 360, 'v1', 'prospective', true, false, true, true);

do $$
declare
  u25 record;
  o25 record;
  btts record;
begin
  select * into strict u25 from (__READINESS_SQL__) r where r.market = 'U2.5';
  assert u25.operational_diagnosis = 'no_eligible_opportunities', format('U2.5 op: %s', u25);
  assert u25.readiness_state = 'waiting_for_prospective_evidence';
  assert u25.gates_enabled is false;

  select * into strict o25 from (__READINESS_SQL__) r where r.market = 'O2.5';
  assert o25.enforced_min_sample = 50, format('O2.5 min sample must stay >=50: %s', o25);
  assert o25.common_cohort_n = 1, format('O2.5 common_cohort_n: %s', o25);
  assert o25.frozen_train_n = 1, format('O2.5 frozen_train_n (late known_at excluded): %s', o25);
  assert o25.outcome_conflicts_n = 1;
  assert o25.reconstructed_n = 1 and o25.rescheduled_n = 1 and o25.fit_leakage_n = 1;
  assert o25.decisions_n = 2 and o25.authorizations_n = 2 and o25.deliveries_n = 1;
  assert o25.operational_diagnosis = 'delivery_gap';
  assert o25.readiness_state = 'blocked_outcome_conflict';
  assert o25.gates_enabled is false;

  select * into strict btts from (__READINESS_SQL__) r where r.market = 'BTTS';
  assert btts.common_cohort_n = 50 and btts.remaining_sample_needed = 0;
  assert btts.frozen_train_n = 20;
  assert btts.operational_diagnosis = 'operations_consistent';
  assert btts.readiness_state = 'ready_for_private_contrast';
  assert btts.gates_enabled is false, 'gates MUST remain false even when ready_for_private_contrast';
end $$;
