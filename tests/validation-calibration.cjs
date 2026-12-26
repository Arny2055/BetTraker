// Offline diagnostic & synthetic calibration test suite for Issue #32 (T8).
// Covers horizon window enforcement, strict input validation, canonical outcome join + conflict detection,
// per-row fit lineage, per-decision funnel (no fixture-level .some() masking), coexisting blocking reasons,
// frozen training baseline vs descriptive in-sample prevalence, and binary/3-way reference metrics.
const assert = require('node:assert/strict')

const EPS = 1e-15
const TERMINAL = new Set(['FT', 'AET', 'PEN'])
const clip = p => Math.min(1 - EPS, Math.max(EPS, p))
const parseIso = v => {
  if (typeof v !== 'string' || !v.trim()) return NaN
  const t = Date.parse(v)
  return Number.isFinite(t) ? t : NaN
}
const unitKey = r => `${r.fid}|${r.calendar_version}|${r.market}|${r.horizon}`
const outcomeKey = r => `${r.fid}|${r.calendar_version}|${r.market}`

function validBinaryProb(p) {
  return typeof p === 'number' && Number.isFinite(p) && p >= 0 && p <= 1
}
function validBinaryOutcome(y) {
  return y === 0 || y === 1
}
function validThreeWay(probs) {
  if (!probs || typeof probs !== 'object') return false
  const keys = ['1', 'X', '2']
  let sum = 0
  for (const k of keys) {
    if (!validBinaryProb(probs[k])) return false
    sum += probs[k]
  }
  return Math.abs(sum - 1) < 1e-9
}

function buildDiagnostic({ records, trainingRecords = [], outcomesByKey, models, market, horizon, maxAgeMinutes = 60, evalStartIso, minSample }) {
  const evalStart = parseIso(evalStartIso)
  assert.ok(Number.isFinite(evalStart), 'evalStartIso must be a valid timestamp')
  assert.ok(Number.isFinite(horizon) && horizon > 0, 'horizon must be positive minutes')
  assert.ok(Number.isFinite(maxAgeMinutes) && maxAgeMinutes >= 0, 'maxAgeMinutes must be >= 0')

  const exclusions = {
    reconstructed_excluded: 0,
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
    const obs = parseIso(r.observed_at)
    const kick = parseIso(r.current_kick)
    const fit = parseIso(r.fit_cutoff)
    if (!Number.isFinite(obs) || !Number.isFinite(kick) || !Number.isFinite(fit)) { exclusions.invalid_date++; continue }
    if (r.eval_state === 'rescheduled' || (r.entry_kick && r.entry_kick !== r.current_kick)) { exclusions.rescheduled++; continue }
    if (!validBinaryProb(r.prob)) { exclusions.invalid_probability++; continue }
    if (r.outcome !== null && r.outcome !== undefined && !validBinaryOutcome(r.outcome)) { exclusions.invalid_outcome++; continue }
    if (fit >= obs || fit >= evalStart) { exclusions.fit_after_observation++; continue }
    validInputs.push(r)

    if (obs < evalStart) { exclusions.before_eval_window++; continue }
    const targetCutoff = kick - r.horizon * 60_000
    if (obs > targetCutoff) { exclusions.outside_horizon++; continue }
    if (obs < targetCutoff - maxAgeMinutes * 60_000) { exclusions.stale_snapshot++; continue }
    horizonEligible.push(r)
  }

  // Canonical outcome join + conflict detection across rows of the same unit.
  const unitSeenOutcomes = new Map()
  for (const r of horizonEligible) {
    if (r.outcome !== null && r.outcome !== undefined) {
      const ok = outcomeKey(r)
      if (!unitSeenOutcomes.has(ok)) unitSeenOutcomes.set(ok, new Set())
      unitSeenOutcomes.get(ok).add(r.outcome)
    }
  }

  const confirmed = []
  for (const r of horizonEligible) {
    const ok = outcomeKey(r)
    const seen = unitSeenOutcomes.get(ok)
    const canonical = outcomesByKey.get(ok)
    if (seen && seen.size > 1) { exclusions.outcome_conflict++; continue }
    if (!canonical || !TERMINAL.has(canonical.status) || !validBinaryOutcome(canonical.outcome)) {
      exclusions.unconfirmed_result++
      continue
    }
    if (seen && !seen.has(canonical.outcome)) { exclusions.outcome_conflict++; continue }
    confirmed.push({ ...r, canonical_outcome: canonical.outcome })
  }

  // Deterministic tie-break: LATEST eligible snapshot (max observed_at, then highest lexical id).
  const deduped = new Map()
  for (const r of confirmed) {
    const k = `${r.model}|${unitKey(r)}`
    const prev = deduped.get(k)
    if (!prev) { deduped.set(k, r); continue }
    const curT = parseIso(r.observed_at)
    const prevT = parseIso(prev.observed_at)
    const keepNew = curT > prevT || (curT === prevT && String(r.id) > String(prev.id))
    exclusions.duplicate_superseded++
    if (keepNew) deduped.set(k, r)
  }

  const byUnit = new Map()
  for (const r of deduped.values()) {
    const uk = unitKey(r)
    if (!byUnit.has(uk)) byUnit.set(uk, new Map())
    byUnit.get(uk).set(r.model, r)
  }
  const commonUnits = []
  for (const [uk, modelMap] of [...byUnit.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (models.every(m => modelMap.has(m))) commonUnits.push({ unit: uk, modelMap })
    else exclusions.missing_model_in_unit++
  }

  // Count simulations, decisions, authorizations, and deliveries PER (model, unit) — never .some() per fixture!
  let simulations = 0, decisions = 0, authorizations = 0, deliveries = 0
  for (const u of commonUnits) {
    for (const m of models) {
      const row = u.modelMap.get(m)
      if (row.simulated === true) simulations++
      if (row.decided === true) decisions++
      if (row.authorized === true) authorizations++
      if (row.delivered === true) deliveries++
    }
  }

  const blockingReasons = []
  if (commonUnits.length < minSample) blockingReasons.push('insufficient_sample')
  if (authorizations === 0) blockingReasons.push('zero_authorizations')
  if (decisions > deliveries) blockingReasons.push('decided_not_delivered')
  if (exclusions.outcome_conflict > 0) blockingReasons.push('outcome_conflict_detected')

  // Frozen training baseline strictly before eval_start, same market & horizon.
  const trainRows = trainingRecords.filter(r =>
    r.market === market &&
    r.horizon === horizon &&
    validBinaryOutcome(r.outcome) &&
    Number.isFinite(parseIso(r.observed_at)) &&
    parseIso(r.observed_at) < evalStart
  )
  const frozenTrainPrev = trainRows.length
    ? trainRows.reduce((s, r) => s + r.outcome, 0) / trainRows.length
    : null

  const comparable = commonUnits.length >= minSample
  const metrics = {}
  const baseline = { frozen_train_prevalence: frozenTrainPrev, frozen_train_n: trainRows.length, descriptive_in_sample_prevalence: null }
  if (commonUnits.length > 0) {
    const descPrev = commonUnits.reduce((s, u) => s + u.modelMap.get(models[0]).canonical_outcome, 0) / commonUnits.length
    baseline.descriptive_in_sample_prevalence = descPrev
    if (frozenTrainPrev !== null) {
      baseline.frozen_train_brier = commonUnits.reduce((s, u) => s + (frozenTrainPrev - u.modelMap.get(models[0]).canonical_outcome) ** 2, 0) / commonUnits.length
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
      simulations,
      decisions,
      authorizations,
      deliveries,
    },
    exclusions,
    baseline,
    metrics,
  }
}

function evalThreeWay(rows) {
  let validN = 0, rejectedN = 0, brierSum = 0, llSum = 0
  for (const r of rows) {
    if (!validThreeWay(r.probs) || !['1', 'X', '2'].includes(r.outcome)) { rejectedN++; continue }
    validN++
    for (const k of ['1', 'X', '2']) {
      brierSum += (r.probs[k] - (r.outcome === k ? 1 : 0)) ** 2
    }
    llSum += -Math.log(clip(r.probs[r.outcome]))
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
  current_kick: '2026-12-22T20:00:00Z', // 360m target cutoff = 14:00:00Z; maxAge=60 => [13:00Z, 14:00Z]
  observed_at: '2026-12-22T13:55:00Z',
  simulated: true,
  authorized: false,
  decided: false,
  delivered: false,
}

const outcomesByKey = new Map([
  ['1|v1|O', { status: 'FT', outcome: 1 }],
  ['2|v1|O', { status: 'FT', outcome: 0 }],
  ['3|v1|O', { status: 'FT', outcome: 1 }],
  ['4|v1|O', { status: 'NS', outcome: null }],
  ['5|v1|O', { status: 'FT', outcome: 1 }],
])

const trainingRecords = [
  { market: 'O', horizon: 360, observed_at: '2026-12-18T12:00:00Z', outcome: 1 },
  { market: 'O', horizon: 360, observed_at: '2026-12-19T12:00:00Z', outcome: 0 },
  { market: 'O', horizon: 360, observed_at: '2026-12-20T12:00:00Z', outcome: 0 },
  { market: 'O', horizon: 360, observed_at: '2026-12-22T12:00:00Z', outcome: 1 }, // after evalStart -> ignored!
]

const records = [
  // Unit 1: TWO decisions on same fixture — mA delivered, mB NOT delivered!
  // Plus mA has stale (12:30), eligible earlier (13:30), eligible latest (13:55 -> KEPT!), and late 1m-before-kick (19:59 -> EXCLUDED!).
  { ...base, id: 'a_stale', fid: 1, model: 'mA', observed_at: '2026-12-22T12:30:00Z', prob: 0.2, outcome: 1 },
  { ...base, id: 'a_early', fid: 1, model: 'mA', observed_at: '2026-12-22T13:30:00Z', prob: 0.5, outcome: 1 },
  { ...base, id: 'a_latest', fid: 1, model: 'mA', observed_at: '2026-12-22T13:55:00Z', prob: 0.8, outcome: 1, decided: true, delivered: true },
  { ...base, id: 'a_late1m', fid: 1, model: 'mA', observed_at: '2026-12-22T19:59:00Z', prob: 0.99, outcome: 1 },
  { ...base, id: 'b1', fid: 1, model: 'mB', observed_at: '2026-12-22T13:50:00Z', prob: 0.6, outcome: 1, decided: true, delivered: false },
  // Unit 2: valid extreme probs (0.0 and 1.0 -> finite clipped log-loss)
  { ...base, id: 'a_u2', fid: 2, model: 'mA', prob: 0.0, outcome: 0 },
  { ...base, id: 'b_u2', fid: 2, model: 'mB', prob: 1.0, outcome: 0 },
  // Counterexample: invalid date ('n/a')
  { ...base, id: 'bad_date', fid: 3, model: 'mA', observed_at: 'n/a', prob: 0.5, outcome: 1 },
  // Counterexample: out-of-range prob (1.2 with y=1 must be REJECTED, never get Brier 0.04!)
  { ...base, id: 'bad_prob', fid: 3, model: 'mA', prob: 1.2, outcome: 1 },
  // Counterexample: invalid binary outcome (2)
  { ...base, id: 'bad_y', fid: 3, model: 'mA', prob: 0.5, outcome: 2 },
  // Counterexample: per-row fit_cutoff after observed_at
  { ...base, id: 'bad_fit', fid: 3, model: 'mA', fit_cutoff: '2026-12-22T15:00:00Z', prob: 0.5, outcome: 1 },
  // Counterexample: unconfirmed result (NS)
  { ...base, id: 'ns_u4', fid: 4, model: 'mA', prob: 0.5, outcome: null },
  // Counterexample: outcome conflict between models on unit 5!
  { ...base, id: 'c_a', fid: 5, model: 'mA', prob: 0.7, outcome: 1 },
  { ...base, id: 'c_b', fid: 5, model: 'mB', prob: 0.4, outcome: 0 },
  // Missing model on unit 3 (only mA valid)
  { ...base, id: 'miss_b', fid: 3, model: 'mA', prob: 0.7, outcome: 1 },
]

const res = buildDiagnostic({
  records,
  trainingRecords,
  outcomesByKey,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  maxAgeMinutes: 60,
  evalStartIso: EVAL_START,
  minSample: 5,
})

// Verify coexisting blocking reasons & per-decision counts (fixture 1 had 2 decisions, only 1 delivered!).
assert.equal(res.comparable, false)
assert.equal(res.ranking, null)
assert.deepEqual(res.blocking_reasons, ['insufficient_sample', 'zero_authorizations', 'decided_not_delivered', 'outcome_conflict_detected'])
assert.equal(res.first_limiting_condition, 'insufficient_sample')
assert.equal(res.phases.evaluated_candidates, 4) // 2 common units * 2 models
assert.equal(res.phases.simulations, 4)
assert.equal(res.phases.decisions, 2)
assert.equal(res.phases.deliveries, 1) // NOT masked by mA's delivery!
assert.equal(res.exclusions.invalid_date, 1)
assert.equal(res.exclusions.invalid_probability, 1)
assert.equal(res.exclusions.invalid_outcome, 1)
assert.equal(res.exclusions.fit_after_observation, 1)
assert.equal(res.exclusions.outside_horizon, 1) // 1m before kick rejected!
assert.equal(res.exclusions.stale_snapshot, 1)  // 12:30 rejected!
assert.equal(res.exclusions.outcome_conflict, 2) // both rows of unit 5 excluded!
assert.equal(res.exclusions.duplicate_superseded, 1) // a_early superseded by a_latest
assert.equal(res.exclusions.unconfirmed_result, 1)
assert.equal(res.exclusions.missing_model_in_unit, 1)

// Verify mA picked latest eligible snapshot (0.8, NOT 0.5 and NOT 0.99!) and baseline frozen strictly on < evalStart (1/3).
close(res.metrics.mA.brier, 0.02)
assert.ok(Number.isFinite(res.metrics.mB.logloss))
close(res.baseline.frozen_train_prevalence, 1 / 3)
assert.equal(res.baseline.frozen_train_n, 3)
close(res.baseline.descriptive_in_sample_prevalence, 0.5)

// 3-way validation rejects invalid vectors (sum != 1, >1, negative).
const three = evalThreeWay([
  { probs: { '1': 0.7, X: 0.2, '2': 0.1 }, outcome: '1' },
  { probs: { '1': 0.8, X: 0.3, '2': 0.1 }, outcome: '1' }, // sum = 1.2 -> rejected
  { probs: { '1': -0.1, X: 0.6, '2': 0.5 }, outcome: 'X' }, // negative -> rejected
])
assert.equal(three.n, 1)
assert.equal(three.rejected, 2)
close(three.brier, (0.3 ** 2 + 0.2 ** 2 + 0.1 ** 2))

console.log('validation-calibration: ok (horizon, strict input checks, canonical outcome conflict, per-row fit, per-decision funnel, frozen baseline)')
