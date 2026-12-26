// Offline diagnostic & synthetic calibration test suite for Issue #32 (T8).
// Covers requested-cohort filtering, structured keys, horizon tolerance, strict input validation,
// canonical outcome conflicts, per-row fit_cutoff, training baseline known_at < eval_start,
// separate real operational funnel vs comparative calibration cohort (deduped by decision_id/delivery_id),
// and identical temporal/cohort guards on 3-way (1X2) markets.
const assert = require('node:assert/strict')

const EPS = 1e-15
const TERMINAL = new Set(['FT', 'AET', 'PEN'])
const clip = p => Math.min(1 - EPS, Math.max(EPS, p))
const parseIso = v => {
  if (typeof v !== 'string' || !v.trim()) return NaN
  const t = Date.parse(v)
  return Number.isFinite(t) ? t : NaN
}
const sKey = (...parts) => JSON.stringify(parts)

const validProb = p => typeof p === 'number' && Number.isFinite(p) && p >= 0 && p <= 1
const validBinY = y => y === 0 || y === 1
function validThreeWay(probs) {
  if (!probs || typeof probs !== 'object') return false
  let sum = 0
  for (const k of ['1', 'X', '2']) {
    if (!validProb(probs[k])) return false
    sum += probs[k]
  }
  return Math.abs(sum - 1) < 1e-9
}

function buildDiagnostic({
  records,
  trainingRecords = [],
  outcomesByKey,
  models,
  market,
  horizon,
  calendarVersion = 'v1',
  maxAgeMinutes = 60,
  evalStartIso,
  minSample,
}) {
  const evalStart = parseIso(evalStartIso)
  assert.ok(Number.isFinite(evalStart), 'evalStartIso must be a valid timestamp')
  assert.ok(Number.isFinite(horizon) && horizon > 0, 'horizon must be positive minutes')
  assert.ok(Number.isFinite(maxAgeMinutes) && maxAgeMinutes >= 0, 'maxAgeMinutes must be >= 0')

  const exclusions = {
    reconstructed_excluded: 0,
    outside_requested_cohort: 0,
    rescheduled: 0,
    invalid_date: 0,
    invalid_horizon: 0,
    invalid_probability: 0,
    invalid_outcome: 0,
    fit_after_observation: 0,
    before_eval_window: 0,
    outside_horizon: 0,
    stale_snapshot: 0,
    unconfirmed_result: 0,
    outcome_conflict: 0,
    duplicate_superseded: 0,
    missing_model_in_unit: 0,
  }

  const validInputs = []
  const horizonEligible = []

  for (const r of records) {
    if (r.origin !== 'prospective') { exclusions.reconstructed_excluded++; continue }
    if (!Number.isFinite(r.horizon) || r.horizon <= 0) { exclusions.invalid_horizon++; continue }
    if (r.market !== market || r.horizon !== horizon || r.calendar_version !== calendarVersion) {
      exclusions.outside_requested_cohort++
      continue
    }
    const obs = parseIso(r.observed_at)
    const kick = parseIso(r.current_kick)
    const fit = parseIso(r.fit_cutoff)
    if (!Number.isFinite(obs) || !Number.isFinite(kick) || !Number.isFinite(fit)) { exclusions.invalid_date++; continue }
    if (r.eval_state === 'rescheduled' || (r.entry_kick && r.entry_kick !== r.current_kick)) { exclusions.rescheduled++; continue }
    if (!validProb(r.prob)) { exclusions.invalid_probability++; continue }
    if (r.outcome !== null && r.outcome !== undefined && !validBinY(r.outcome)) { exclusions.invalid_outcome++; continue }
    if (fit >= obs || fit >= evalStart) { exclusions.fit_after_observation++; continue }
    validInputs.push(r)

    if (obs < evalStart) { exclusions.before_eval_window++; continue }
    const targetCutoff = kick - r.horizon * 60_000
    if (obs > targetCutoff) { exclusions.outside_horizon++; continue }
    if (obs < targetCutoff - maxAgeMinutes * 60_000) { exclusions.stale_snapshot++; continue }
    horizonEligible.push(r)
  }

  // Operational funnel: tracks ALL valid prospective decisions/authorizations/deliveries
  // independent of whether other models have snapshots (deduped by decision_id / delivery_id).
  const seenDecisions = new Set()
  const seenBlocked = new Set()
  const seenAuthorized = new Set()
  const seenDeliveries = new Set()
  let simulations = 0
  for (const r of horizonEligible) {
    if (r.simulated === true) simulations++
    const dId = r.decision_id ?? sKey('dec', r.model, r.fid, r.calendar_version, r.market, r.horizon)
    if (r.decided === true) seenDecisions.add(dId)
    if (r.blocked === true) seenBlocked.add(dId)
    if (r.authorized === true) seenAuthorized.add(dId)
    if (r.delivered === true) {
      const delId = r.delivery_id ?? dId
      seenDeliveries.add(delId)
    }
  }
  const operations = {
    simulations,
    decisions: seenDecisions.size,
    blocked_decisions: seenBlocked.size,
    authorizations: seenAuthorized.size,
    deliveries: seenDeliveries.size,
  }

  // Canonical outcome join + conflict detection across rows of the same unit.
  const unitSeenOutcomes = new Map()
  for (const r of horizonEligible) {
    if (r.outcome !== null && r.outcome !== undefined) {
      const ok = sKey(r.fid, r.calendar_version, r.market)
      if (!unitSeenOutcomes.has(ok)) unitSeenOutcomes.set(ok, new Set())
      unitSeenOutcomes.get(ok).add(r.outcome)
    }
  }
  const confirmed = []
  for (const r of horizonEligible) {
    const ok = sKey(r.fid, r.calendar_version, r.market)
    const seen = unitSeenOutcomes.get(ok)
    const canonical = outcomesByKey.get(ok)
    if (seen && seen.size > 1) { exclusions.outcome_conflict++; continue }
    if (!canonical || !TERMINAL.has(canonical.status) || !validBinY(canonical.outcome)) {
      exclusions.unconfirmed_result++
      continue
    }
    if (seen && !seen.has(canonical.outcome)) { exclusions.outcome_conflict++; continue }
    confirmed.push({ ...r, canonical_outcome: canonical.outcome })
  }

  // Deterministic tie-break: latest eligible snapshot (max observed_at, then highest lexical id).
  const deduped = new Map()
  for (const r of confirmed) {
    const k = sKey(r.model, r.fid, r.calendar_version, r.market, r.horizon)
    const prev = deduped.get(k)
    if (!prev) { deduped.set(k, r); continue }
    const curT = parseIso(r.observed_at), prevT = parseIso(prev.observed_at)
    exclusions.duplicate_superseded++
    if (curT > prevT || (curT === prevT && String(r.id) > String(prev.id))) deduped.set(k, r)
  }

  // Comparative calibration cohort: ONLY units where ALL requested models are present.
  const byUnit = new Map()
  for (const r of deduped.values()) {
    const uk = sKey(r.fid, r.calendar_version, r.market, r.horizon)
    if (!byUnit.has(uk)) byUnit.set(uk, new Map())
    byUnit.get(uk).set(r.model, r)
  }
  const commonUnits = []
  for (const [uk, modelMap] of [...byUnit.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (models.every(m => modelMap.has(m))) commonUnits.push({ unit: uk, modelMap })
    else exclusions.missing_model_in_unit++
  }

  const blockingReasons = []
  if (commonUnits.length < minSample) blockingReasons.push('insufficient_sample')
  if (operations.authorizations === 0) blockingReasons.push('zero_authorizations')
  if (operations.decisions > operations.deliveries) blockingReasons.push('decided_not_delivered')
  if (exclusions.outcome_conflict > 0) blockingReasons.push('outcome_conflict_detected')

  // Frozen training baseline: requires origin='prospective', matching cohort, known_at < eval_start,
  // observed_at < eval_start, canonical outcome, deduplicated per unit.
  const trainUnits = new Map()
  let trainExcluded = 0
  for (const r of trainingRecords) {
    const obs = parseIso(r.observed_at)
    const known = parseIso(r.known_at)
    const ok = sKey(r.fid, r.calendar_version, r.market)
    const canonical = outcomesByKey.get(ok)
    if (
      r.origin !== 'prospective' ||
      r.market !== market ||
      r.horizon !== horizon ||
      r.calendar_version !== calendarVersion ||
      !Number.isFinite(obs) || obs >= evalStart ||
      !Number.isFinite(known) || known >= evalStart ||
      !canonical || !TERMINAL.has(canonical.status) || !validBinY(canonical.outcome)
    ) {
      trainExcluded++
      continue
    }
    const tk = sKey(r.fid, r.calendar_version, r.market, r.horizon, r.origin)
    if (!trainUnits.has(tk)) trainUnits.set(tk, canonical.outcome)
  }
  const frozenTrainVals = [...trainUnits.values()]
  const frozenTrainPrev = frozenTrainVals.length
    ? frozenTrainVals.reduce((s, y) => s + y, 0) / frozenTrainVals.length
    : null

  const comparable = commonUnits.length >= minSample
  const metrics = {}
  const baseline = {
    frozen_train_prevalence: frozenTrainPrev,
    frozen_train_n: frozenTrainVals.length,
    train_excluded_late_or_unconfirmed: trainExcluded,
    descriptive_in_sample_prevalence: null,
  }
  if (commonUnits.length > 0) {
    baseline.descriptive_in_sample_prevalence =
      commonUnits.reduce((s, u) => s + u.modelMap.get(models[0]).canonical_outcome, 0) / commonUnits.length
    if (frozenTrainPrev !== null) {
      baseline.frozen_train_brier =
        commonUnits.reduce((s, u) => s + (frozenTrainPrev - u.modelMap.get(models[0]).canonical_outcome) ** 2, 0) / commonUnits.length
    }
    for (const m of models) {
      let brierSum = 0, llSum = 0
      const bins = [
        { range: '[0,0.25)', n: 0, pSum: 0, ySum: 0 },
        { range: '[0.25,0.5)', n: 0, pSum: 0, ySum: 0 },
        { range: '[0.5,0.75)', n: 0, pSum: 0, ySum: 0 },
        { range: '[0.75,1]', n: 0, pSum: 0, ySum: 0 },
      ]
      for (const u of commonUnits) {
        const row = u.modelMap.get(m)
        const p = row.prob, y = row.canonical_outcome
        brierSum += (p - y) ** 2
        llSum += -(y ? Math.log(clip(p)) : Math.log(clip(1 - p)))
        const idx = p < 0.25 ? 0 : p < 0.5 ? 1 : p < 0.75 ? 2 : 3
        bins[idx].n++; bins[idx].pSum += p; bins[idx].ySum += y
      }
      metrics[m] = {
        n: commonUnits.length,
        brier: brierSum / commonUnits.length,
        logloss: llSum / commonUnits.length,
        calibration: bins.map(b => ({
          range: b.range,
          n: b.n,
          mean_pred: b.n ? b.pSum / b.n : null,
          obs_rate: b.n ? b.ySum / b.n : null,
          gap: b.n ? (b.pSum / b.n) - (b.ySum / b.n) : null,
        })),
      }
    }
  }

  return {
    comparable,
    ranking: comparable ? [...models].sort((a, b) => metrics[a].brier - metrics[b].brier) : null,
    first_limiting_condition: blockingReasons[0] ?? null,
    blocking_reasons: blockingReasons,
    phases: {
      universe: records.length,
      valid_inputs: validInputs.length,
      horizon_eligible: horizonEligible.length,
      confirmed: confirmed.length,
      deduped_entries: deduped.size,
      common_cohort: commonUnits.length,
      evaluated_candidates: commonUnits.length * models.length,
    },
    operations,
    exclusions,
    baseline,
    metrics,
  }
}

// 3-way (1X2) evaluator with the EXACT SAME cohort, temporal, fit_cutoff, and canonical outcome guards.
function evalThreeWay({ records, outcomesByKey, market = '1X2', horizon, calendarVersion = 'v1', maxAgeMinutes = 60, evalStartIso }) {
  const evalStart = parseIso(evalStartIso)
  let validN = 0, rejectedN = 0, brierSum = 0, llSum = 0
  for (const r of records) {
    const obs = parseIso(r.observed_at), kick = parseIso(r.current_kick), fit = parseIso(r.fit_cutoff)
    const canonical = outcomesByKey.get(sKey(r.fid, r.calendar_version, market))
    if (
      r.origin !== 'prospective' ||
      r.market !== market || r.horizon !== horizon || r.calendar_version !== calendarVersion ||
      !Number.isFinite(obs) || !Number.isFinite(kick) || !Number.isFinite(fit) ||
      fit >= obs || fit >= evalStart || obs < evalStart ||
      obs > kick - horizon * 60_000 || obs < kick - (horizon + maxAgeMinutes) * 60_000 ||
      !validThreeWay(r.probs) ||
      !canonical || !TERMINAL.has(canonical.status) || !['1', 'X', '2'].includes(canonical.outcome)
    ) {
      rejectedN++
      continue
    }
    validN++
    for (const k of ['1', 'X', '2']) brierSum += (r.probs[k] - (canonical.outcome === k ? 1 : 0)) ** 2
    llSum += -Math.log(clip(r.probs[canonical.outcome]))
  }
  return { n: validN, rejected: rejectedN, brier: validN ? brierSum / validN : null, logloss: validN ? llSum / validN : null }
}

const close = (a, b, tol = 1e-12) => assert.ok(Math.abs(a - b) <= tol, `expected ${a} ≈ ${b}`)

const EVAL_START = '2026-12-21T00:00:00Z'
const base = {
  market: 'O',
  horizon: 360,
  calendar_version: 'v1',
  origin: 'prospective',
  eval_state: 'eligible',
  fit_cutoff: '2026-12-20T00:00:00Z',
  entry_kick: '2026-12-22T20:00:00Z',
  current_kick: '2026-12-22T20:00:00Z',
  observed_at: '2026-12-22T13:55:00Z',
  simulated: true,
  authorized: false,
  decided: false,
  delivered: false,
  blocked: false,
}

const outcomes = new Map([
  [sKey(1, 'v1', 'O'), { status: 'FT', outcome: 1 }],
  [sKey(2, 'v1', 'O'), { status: 'FT', outcome: 0 }],
  [sKey(5, 'v1', 'O'), { status: 'FT', outcome: 1 }],
  [sKey(10, 'v1', 'O'), { status: 'FT', outcome: 1 }],
  [sKey(11, 'v1', 'O'), { status: 'FT', outcome: 0 }],
  [sKey(12, 'v1', 'O'), { status: 'FT', outcome: 1 }],
  [sKey(20, 'v1', 'X'), { status: 'FT', outcome: 1 }],
  [sKey(30, 'v1', '1X2'), { status: 'FT', outcome: '1' }],
])

// Regression 1: Requesting O/360 while supplying ONLY X/60 MUST yield common_cohort=0, comparable=false!
const wrongCohort = buildDiagnostic({
  records: [
    { ...base, id: 'x1', fid: 20, market: 'X', horizon: 60, observed_at: '2026-12-22T18:55:00Z', model: 'mA', prob: 0.7, outcome: 1 },
    { ...base, id: 'x2', fid: 20, market: 'X', horizon: 60, observed_at: '2026-12-22T18:55:00Z', model: 'mB', prob: 0.6, outcome: 1 },
  ],
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 1,
})
assert.equal(wrongCohort.phases.common_cohort, 0)
assert.equal(wrongCohort.comparable, false)
assert.equal(wrongCohort.exclusions.outside_requested_cohort, 2)

// Regression 2: Training row observed BEFORE evalStart whose outcome is known AFTER evalStart MUST be excluded!
// Also deduplicate repeated training entries for same unit.
const trainingRecords = [
  { fid: 10, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-18T12:00:00Z', known_at: '2026-12-18T22:00:00Z' }, // valid (y=1)
  { fid: 10, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-18T13:00:00Z', known_at: '2026-12-18T22:00:00Z' }, // duplicate -> deduped
  { fid: 11, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-19T12:00:00Z', known_at: '2026-12-19T22:00:00Z' }, // valid (y=0)
  { fid: 12, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-20T12:00:00Z', known_at: '2026-12-21T02:00:00Z' }, // known AFTER evalStart -> EXCLUDED!
  { fid: 12, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-20T12:00:00Z' }, // missing known_at -> EXCLUDED!
]

// Regression 3: mA authorized & delivered with NO mB snapshot MUST STILL appear in operations funnel (NOT zero!),
// and duplicate delivery retry with same delivery_id MUST NOT inflate deliveries!
const soloOp = buildDiagnostic({
  records: [
    { ...base, id: 'solo1', decision_id: 'd1', delivery_id: 'del1', fid: 1, model: 'mA', prob: 0.8, outcome: 1, decided: true, authorized: true, delivered: true },
    { ...base, id: 'solo1_retry', decision_id: 'd1', delivery_id: 'del1', fid: 1, model: 'mA', prob: 0.8, outcome: 1, decided: true, authorized: true, delivered: true },
    { ...base, id: 'blk1', decision_id: 'd2', fid: 2, model: 'mA', prob: 0.7, outcome: 0, decided: true, blocked: true, authorized: false, delivered: false },
  ],
  trainingRecords,
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 2,
})
assert.equal(soloOp.phases.common_cohort, 0, 'mB missing keeps calibration cohort at 0')
assert.equal(soloOp.operations.decisions, 2, 'decisions must count outside common cohort')
assert.equal(soloOp.operations.blocked_decisions, 1)
assert.equal(soloOp.operations.authorizations, 1, 'authorizations must NOT be conflated with decisions')
assert.equal(soloOp.operations.deliveries, 1, 'retry with same delivery_id must NOT inflate deliveries')
assert.equal(soloOp.baseline.frozen_train_n, 2, 'only fid 10 & 11 valid (known_at < evalStart, deduped)')
close(soloOp.baseline.frozen_train_prevalence, 0.5)
assert.equal(soloOp.baseline.train_excluded_late_or_unconfirmed, 2)

// Regression 4: 1X2 applies identical cohort, horizon, fit_cutoff, and canonical outcome guards.
const three = evalThreeWay({
  records: [
    { origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-20T00:00:00Z', observed_at: '2026-12-22T13:55:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.7, X: 0.2, '2': 0.1 } },
    { origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-20T00:00:00Z', observed_at: '2026-12-22T19:59:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.9, X: 0.05, '2': 0.05 } }, // late 1m -> rejected!
    { origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-22T15:00:00Z', observed_at: '2026-12-22T13:55:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.7, X: 0.2, '2': 0.1 } }, // late fit -> rejected!
    { origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-20T00:00:00Z', observed_at: '2026-12-22T13:55:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.8, X: 0.3, '2': 0.1 } }, // sum != 1 -> rejected!
  ],
  outcomesByKey: outcomes,
  horizon: 360,
  evalStartIso: EVAL_START,
})
assert.equal(three.n, 1)
assert.equal(three.rejected, 3)
close(three.brier, 0.3 ** 2 + 0.2 ** 2 + 0.1 ** 2)

// Full comparable happy-path check (exact hand-computed Brier, log-loss, extreme valid probability).
const full = buildDiagnostic({
  records: [
    { ...base, id: 'a1', fid: 1, model: 'mA', prob: 0.8, outcome: 1 },
    { ...base, id: 'b1', fid: 1, model: 'mB', prob: 0.6, outcome: 1 },
    { ...base, id: 'a2', fid: 2, model: 'mA', prob: 0.0, outcome: 0 },
    { ...base, id: 'b2', fid: 2, model: 'mB', prob: 1.0, outcome: 0 },
    // Conflict unit 5 must be excluded completely.
    { ...base, id: 'c1', fid: 5, model: 'mA', prob: 0.7, outcome: 1 },
    { ...base, id: 'c2', fid: 5, model: 'mB', prob: 0.4, outcome: 0 },
    // Invalid prob 1.2 rejected.
    { ...base, id: 'badp', fid: 2, model: 'mA', prob: 1.2, outcome: 0 },
  ],
  trainingRecords,
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 2,
})
assert.equal(full.comparable, true)
assert.equal(full.phases.common_cohort, 2)
assert.equal(full.exclusions.outcome_conflict, 2)
assert.equal(full.exclusions.invalid_probability, 1)
close(full.metrics.mA.brier, 0.02)
close(full.metrics.mB.brier, 0.58)
assert.ok(Number.isFinite(full.metrics.mB.logloss))

console.log('validation-calibration: ok (cohort filter, known_at baseline, separate ops funnel w/ dedup, 1X2 temporal guards)')
