// Offline diagnostic & synthetic calibration test suite for Issue #32 (T8).
// Covers requested-cohort filtering, structured keys, horizon tolerance, strict input validation,
// canonical outcome conflicts, per-row fit_cutoff, training baseline known_at < eval_start,
// independent operational audit funnel (deduped by decision_id/delivery_id even outside horizon),
// and calendar/deduplication/cohort guards on 3-way (1X2) markets.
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
const rowKey = (r, idx) => (r.id !== undefined && r.id !== null)
  ? sKey('id', String(r.id))
  : sKey('idx', idx, r.model, r.fid, r.calendar_version, r.market, r.horizon, r.observed_at)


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

function classifyCalibrationEligibility(r, { market, horizon, calendarVersion, maxAgeMinutes, evalStart }) {
  if (r.origin !== 'prospective') return 'reconstructed_excluded'
  if (!Number.isFinite(r.horizon) || r.horizon <= 0) return 'invalid_horizon'
  if (r.market !== market || r.horizon !== horizon || r.calendar_version !== calendarVersion) return 'outside_requested_cohort'
  const obs = parseIso(r.observed_at)
  const kick = parseIso(r.current_kick)
  const fit = parseIso(r.fit_cutoff)
  if (!Number.isFinite(obs) || !Number.isFinite(kick) || !Number.isFinite(fit)) return 'invalid_date'
  if (r.eval_state === 'rescheduled' || (r.entry_kick && r.entry_kick !== r.current_kick)) return 'rescheduled'
  if (!validProb(r.prob)) return 'invalid_probability'
  if (r.outcome !== null && r.outcome !== undefined && !validBinY(r.outcome)) return 'invalid_outcome'
  if (fit >= obs || fit >= evalStart) return 'fit_after_observation'
  if (obs < evalStart) return 'before_eval_window'
  const targetCutoff = kick - r.horizon * 60_000
  if (obs > targetCutoff) return 'outside_horizon'
  if (obs < targetCutoff - maxAgeMinutes * 60_000) return 'stale_snapshot'
  return null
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

  const indexedRecords = records.map((r, idx) => ({ ...r, _rk: rowKey(r, idx) }))
  const horizonEligible = []
  const rowReasonById = new Map()

  for (const r of indexedRecords) {
    const reason = classifyCalibrationEligibility(r, { market, horizon, calendarVersion, maxAgeMinutes, evalStart })
    rowReasonById.set(r._rk, reason)
    if (reason) {
      exclusions[reason]++
      continue
    }
    horizonEligible.push(r)
  }

  // Canonical outcome join + conflict detection across horizonEligible rows.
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
    if (seen && seen.size > 1) { exclusions.outcome_conflict++; rowReasonById.set(r._rk, 'outcome_conflict'); continue }
    if (!canonical || !TERMINAL.has(canonical.status) || !validBinY(canonical.outcome)) {
      exclusions.unconfirmed_result++
      rowReasonById.set(r._rk, 'unconfirmed_result')
      continue
    }
    if (seen && !seen.has(canonical.outcome)) { exclusions.outcome_conflict++; rowReasonById.set(r._rk, 'outcome_conflict'); continue }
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
    if (curT > prevT || (curT === prevT && String(r.id) > String(prev.id))) {
      rowReasonById.set(prev._rk, 'duplicate_superseded')
      deduped.set(k, r)
    } else {
      rowReasonById.set(r._rk, 'duplicate_superseded')
    }
  }

  // Comparative calibration cohort: ONLY units where ALL requested models are present.
  const byUnit = new Map()
  for (const r of deduped.values()) {
    const uk = sKey(r.fid, r.calendar_version, r.market, r.horizon)
    if (!byUnit.has(uk)) byUnit.set(uk, new Map())
    byUnit.get(uk).set(r.model, r)
  }
  const commonUnits = []
  const commonRecordsSet = new Set()
  for (const [uk, modelMap] of [...byUnit.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (models.every(m => modelMap.has(m))) {
      commonUnits.push({ unit: uk, modelMap })
      for (const rec of modelMap.values()) commonRecordsSet.add(rec.id)
    } else {
      exclusions.missing_model_in_unit++
      for (const rec of modelMap.values()) rowReasonById.set(rec._rk, 'missing_model_in_unit')
    }
  }

  // Limit (b) fix: Operational audit funnel runs across ALL raw prospective events by own identity
  // (decision_id / delivery_id), NEVER gated by horizonEligible or common_cohort!
  // Statistical exclusion reasons are attached separately so real deliveries outside horizon are never hidden.
  const seenDecisions = new Set()
  const seenBlocked = new Set()
  const seenAuthorized = new Set()
  const seenDeliveries = new Set()
  const deliveryStatStatus = new Map() // delivery_id -> 'in_common_cohort' | exclusion reason
  let simulations = 0
  for (const r of indexedRecords) {
    if (r.origin !== 'prospective') continue
    if (r.simulated === true) simulations++
    const dId = r.decision_id ?? sKey('dec', r.model, r.fid, r.calendar_version, r.market, r.horizon)
    if (r.decided === true) seenDecisions.add(dId)
    if (r.blocked === true) seenBlocked.add(dId)
    if (r.authorized === true) seenAuthorized.add(dId)
    if (r.delivered === true) {
      const delId = r.delivery_id ?? dId
      seenDeliveries.add(delId)
      const statReason = rowReasonById.get(r._rk) ?? 'in_common_cohort'
      // Keep 'in_common_cohort' if at least one row for the delivery qualified.
      if (deliveryStatStatus.get(delId) !== 'in_common_cohort') {
        deliveryStatStatus.set(delId, statReason)
      }
    }
  }
  const deliveryExclusionsByReason = {}
  let deliveriesExcludedFromCalibration = 0
  for (const st of deliveryStatStatus.values()) {
    if (st !== 'in_common_cohort') {
      deliveriesExcludedFromCalibration++
      deliveryExclusionsByReason[st] = (deliveryExclusionsByReason[st] || 0) + 1
    }
  }
  const operations = {
    simulations,
    decisions: seenDecisions.size,
    blocked_decisions: seenBlocked.size,
    authorizations: seenAuthorized.size,
    deliveries: seenDeliveries.size,
    deliveries_excluded_from_calibration: deliveriesExcludedFromCalibration,
    delivery_exclusions_by_reason: deliveryExclusionsByReason,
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
    const uk = sKey(r.fid, r.calendar_version, r.market, r.horizon)
    if (!trainUnits.has(uk)) trainUnits.set(uk, canonical.outcome)
  }
  const trainN = trainUnits.size
  const frozenTrainPrevalence = trainN ? [...trainUnits.values()].reduce((a, b) => a + b, 0) / trainN : null

  const binLogLoss = (p, y) => -(y * Math.log(clip(p)) + (1 - y) * Math.log(clip(1 - p)))
  const makeBins = (pairs) => {
    const bins = Array.from({ length: 5 }, (_, i) => ({ lo: i * 0.2, hi: (i + 1) * 0.2, n: 0, pSum: 0, ySum: 0 }))
    for (const [p, y] of pairs) {
      const idx = Math.min(4, Math.floor(p * 5))
      bins[idx].n++
      bins[idx].pSum += p
      bins[idx].ySum += y
    }
    return bins.map(b => ({
      range: `${b.lo.toFixed(1)}-${b.hi.toFixed(1)}`,
      n: b.n,
      mean_pred: b.n ? b.pSum / b.n : null,
      observed_rate: b.n ? b.ySum / b.n : null,
    }))
  }

  const metrics = {}
  for (const m of models) {
    let brierSum = 0, llSum = 0
    const pairs = []
    for (const u of commonUnits) {
      const rec = u.modelMap.get(m)
      brierSum += (rec.prob - rec.canonical_outcome) ** 2
      llSum += binLogLoss(rec.prob, rec.canonical_outcome)
      pairs.push([rec.prob, rec.canonical_outcome])
    }
    metrics[m] = {
      n: commonUnits.length,
      brier: commonUnits.length ? brierSum / commonUnits.length : null,
      logloss: commonUnits.length ? llSum / commonUnits.length : null,
      calibration_bins: makeBins(pairs),
    }
  }
  const basePrev = frozenTrainPrevalence ?? 0.5
  let prevBrierSum = 0, prevLlSum = 0, unifBrierSum = 0, unifLlSum = 0
  for (const u of commonUnits) {
    const y = u.modelMap.get(models[0]).canonical_outcome
    prevBrierSum += (basePrev - y) ** 2
    prevLlSum += binLogLoss(basePrev, y)
    unifBrierSum += (0.5 - y) ** 2
    unifLlSum += binLogLoss(0.5, y)
  }

  return {
    comparable: blockingReasons.length === 0,
    blocking_reasons: blockingReasons,
    phases: {
      total_rows: records.length,
      horizon_eligible: horizonEligible.length,
      confirmed: confirmed.length,
      deduped: deduped.size,
      common_cohort: commonUnits.length,
    },
    operations,
    baseline: {
      frozen_train_n: trainN,
      frozen_train_prevalence: frozenTrainPrevalence,
      train_excluded_late_or_unconfirmed: trainExcluded,
      prevalence_brier: commonUnits.length ? prevBrierSum / commonUnits.length : null,
      prevalence_logloss: commonUnits.length ? prevLlSum / commonUnits.length : null,
      uniform_brier: commonUnits.length ? unifBrierSum / commonUnits.length : null,
      uniform_logloss: commonUnits.length ? unifLlSum / commonUnits.length : null,
    },
    exclusions,
    metrics,
  }
}

// Limit (a) fix: 1X2 evaluator applies IDENTICAL calendar exclusion, per-model/unit deduplication,
// and cohort filtering as the binary evaluator.
function evalThreeWay({ records, outcomesByKey, models = null, market = '1X2', horizon, calendarVersion = 'v1', maxAgeMinutes = 60, evalStartIso }) {
  const evalStart = parseIso(evalStartIso)
  let rejectedN = 0, rescheduledN = 0, duplicateSupersededN = 0
  const eligible = []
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
    if (r.eval_state === 'rescheduled' || (r.entry_kick && r.entry_kick !== r.current_kick)) {
      rescheduledN++
      rejectedN++
      continue
    }
    eligible.push({ ...r, canonical_outcome: canonical.outcome })
  }

  // Deterministic deduplication per (model, fid, calendar_version, market, horizon)
  const deduped = new Map()
  for (const r of eligible) {
    const model = r.model ?? 'default'
    const k = sKey(model, r.fid, r.calendar_version, r.market, r.horizon)
    const prev = deduped.get(k)
    if (!prev) { deduped.set(k, r); continue }
    const curT = parseIso(r.observed_at), prevT = parseIso(prev.observed_at)
    duplicateSupersededN++
    rejectedN++
    if (curT > prevT || (curT === prevT && String(r.id ?? '') > String(prev.id ?? ''))) deduped.set(k, r)
  }

  // Optional common-cohort filter when multiple models are requested.
  let scored = [...deduped.values()]
  let missingModelInUnit = 0
  if (Array.isArray(models) && models.length > 0) {
    const byUnit = new Map()
    for (const r of scored) {
      const uk = sKey(r.fid, r.calendar_version, r.market, r.horizon)
      if (!byUnit.has(uk)) byUnit.set(uk, new Map())
      byUnit.get(uk).set(r.model ?? 'default', r)
    }
    scored = []
    for (const modelMap of byUnit.values()) {
      if (models.every(m => modelMap.has(m))) scored.push(...modelMap.values())
      else missingModelInUnit++
    }
  }

  let brierSum = 0, llSum = 0
  for (const r of scored) {
    for (const k of ['1', 'X', '2']) brierSum += (r.probs[k] - (r.canonical_outcome === k ? 1 : 0)) ** 2
    llSum += -Math.log(clip(r.probs[r.canonical_outcome]))
  }
  const n = scored.length
  return {
    n,
    rejected: rejectedN,
    rescheduled: rescheduledN,
    duplicate_superseded: duplicateSupersededN,
    missing_model_in_unit: missingModelInUnit,
    brier: n ? brierSum / n : null,
    logloss: n ? llSum / n : null,
  }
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

const trainingRecords = [
  { fid: 10, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-18T12:00:00Z', known_at: '2026-12-18T22:00:00Z' },
  { fid: 10, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-18T13:00:00Z', known_at: '2026-12-18T22:00:00Z' },
  { fid: 11, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-19T12:00:00Z', known_at: '2026-12-19T22:00:00Z' },
  { fid: 12, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-20T12:00:00Z', known_at: '2026-12-21T02:00:00Z' },
  { fid: 12, calendar_version: 'v1', market: 'O', horizon: 360, origin: 'prospective', observed_at: '2026-12-20T12:00:00Z' },
]

// Limit (b) regression: real delivery with snapshot OUTSIDE horizon MUST appear in operations audit funnel,
// tagged with statistical exclusion reason 'outside_horizon', and excluded from common_cohort!
const outsideHorizonDelivery = buildDiagnostic({
  records: [
    { ...base, id: 'late1', decision_id: 'd_late', delivery_id: 'del_late', fid: 1, model: 'mA', prob: 0.8, outcome: 1, observed_at: '2026-12-22T19:00:00Z', decided: true, authorized: true, delivered: true },
    { ...base, id: 'late1_dup', decision_id: 'd_late', delivery_id: 'del_late', fid: 1, model: 'mA', prob: 0.8, outcome: 1, observed_at: '2026-12-22T19:00:00Z', decided: true, authorized: true, delivered: true },
    { ...base, id: 'blk_late', decision_id: 'd_blk', fid: 2, model: 'mA', prob: 0.6, outcome: 0, observed_at: '2026-12-22T19:00:00Z', decided: true, blocked: true, authorized: false, delivered: false },
  ],
  trainingRecords,
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 1,
})
assert.equal(outsideHorizonDelivery.phases.horizon_eligible, 0)
assert.equal(outsideHorizonDelivery.phases.common_cohort, 0)
assert.equal(outsideHorizonDelivery.operations.decisions, 2, 'outside-horizon decisions must remain visible in ops audit')
assert.equal(outsideHorizonDelivery.operations.blocked_decisions, 1)
assert.equal(outsideHorizonDelivery.operations.authorizations, 1)
assert.equal(outsideHorizonDelivery.operations.deliveries, 1, 'outside-horizon delivery must remain visible and deduped')
assert.equal(outsideHorizonDelivery.operations.deliveries_excluded_from_calibration, 1)
assert.equal(outsideHorizonDelivery.operations.delivery_exclusions_by_reason.outside_horizon, 1)

// Limit (a) regression: two identical 1X2 rows + one rescheduled row of the same unit MUST yield n=1, rejected=2!
const threeDupResched = evalThreeWay({
  records: [
    { id: 't1', model: 'mA', origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-20T00:00:00Z', observed_at: '2026-12-22T13:55:00Z', entry_kick: '2026-12-22T20:00:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.7, X: 0.2, '2': 0.1 } },
    { id: 't2', model: 'mA', origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-20T00:00:00Z', observed_at: '2026-12-22T13:55:00Z', entry_kick: '2026-12-22T20:00:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.7, X: 0.2, '2': 0.1 } },
    { id: 't3', model: 'mA', origin: 'prospective', fid: 30, calendar_version: 'v1', market: '1X2', horizon: 360, fit_cutoff: '2026-12-20T00:00:00Z', observed_at: '2026-12-22T13:55:00Z', entry_kick: '2026-12-22T18:00:00Z', current_kick: '2026-12-22T20:00:00Z', probs: { '1': 0.7, X: 0.2, '2': 0.1 } },
  ],
  outcomesByKey: outcomes,
  models: ['mA'],
  horizon: 360,
  evalStartIso: EVAL_START,
})
assert.equal(threeDupResched.n, 1, 'identical + rescheduled 1X2 rows must yield n=1')
assert.equal(threeDupResched.rescheduled, 1)
assert.equal(threeDupResched.duplicate_superseded, 1)
assert.equal(threeDupResched.rejected, 2)
close(threeDupResched.brier, 0.3 ** 2 + 0.2 ** 2 + 0.1 ** 2)

// Regression 1: Requesting O/360 while supplying ONLY X/60 yields common_cohort=0, comparable=false.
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

// Happy-path comparable cohort + conflict + invalid prob + frozen baseline.
const full = buildDiagnostic({
  records: [
    { ...base, id: 'a1', fid: 1, model: 'mA', prob: 0.8, outcome: 1 },
    { ...base, id: 'b1', fid: 1, model: 'mB', prob: 0.6, outcome: 1 },
    { ...base, id: 'a2', fid: 2, model: 'mA', prob: 0.0, outcome: 0 },
    { ...base, id: 'b2', fid: 2, model: 'mB', prob: 1.0, outcome: 0 },
    { ...base, id: 'c1', fid: 5, model: 'mA', prob: 0.7, outcome: 1 },
    { ...base, id: 'c2', fid: 5, model: 'mB', prob: 0.4, outcome: 0 },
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
assert.equal(full.comparable, false, 'outcome conflict and zero authorizations must block comparability')
assert.ok(full.blocking_reasons.includes('outcome_conflict_detected'))
assert.ok(full.blocking_reasons.includes('zero_authorizations'))
const happy = buildDiagnostic({
  records: [
    { ...base, id: 'ha1', decision_id: 'hd1', delivery_id: 'hdel1', fid: 1, model: 'mA', prob: 0.8, outcome: 1, decided: true, authorized: true, delivered: true },
    { ...base, id: 'hb1', decision_id: 'hd1', delivery_id: 'hdel1', fid: 1, model: 'mB', prob: 0.6, outcome: 1, decided: true, authorized: true, delivered: true },
    { ...base, id: 'ha2', decision_id: 'hd2', delivery_id: 'hdel2', fid: 2, model: 'mA', prob: 0.0, outcome: 0, decided: true, authorized: true, delivered: true },
    { ...base, id: 'hb2', decision_id: 'hd2', delivery_id: 'hdel2', fid: 2, model: 'mB', prob: 1.0, outcome: 0, decided: true, authorized: true, delivered: true },
  ],
  trainingRecords,
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 2,
})
assert.equal(happy.comparable, true)
assert.equal(full.phases.common_cohort, 2)
assert.equal(full.exclusions.outcome_conflict, 2)
assert.equal(full.exclusions.invalid_probability, 1)
assert.equal(full.baseline.frozen_train_n, 2)
close(full.baseline.frozen_train_prevalence, 0.5)
assert.equal(full.baseline.train_excluded_late_or_unconfirmed, 2)
close(full.metrics.mA.brier, 0.02)
close(full.metrics.mB.brier, 0.58)
assert.ok(Number.isFinite(full.metrics.mB.logloss))


// Counterexample 1 (Bernoulli log-loss exact values for y=0 & y=1, incl. extremes 0/1):
const llCheckGood = buildDiagnostic({
  records: [
    { ...base, id: 'g1', fid: 2, model: 'mA', prob: 0.05, outcome: 0, decided: true, authorized: true, delivered: true },
    { ...base, id: 'g2', fid: 2, model: 'mB', prob: 0.95, outcome: 0, decided: true, authorized: true, delivered: true },
  ],
  trainingRecords,
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 1,
})
close(llCheckGood.metrics.mA.logloss, -Math.log(0.95), 1e-12) // ~0.051293 (strong hit!)
close(llCheckGood.metrics.mB.logloss, -Math.log(0.05), 1e-12) // ~2.995732 (strong miss!)
assert.ok(llCheckGood.metrics.mA.logloss < llCheckGood.metrics.mB.logloss)
assert.equal(llCheckGood.metrics.mA.calibration_bins.filter(b => b.n === 0).every(b => b.observed_rate === null), true)

// Exact extreme checks: y=0/p=0 -> ~0, y=0/p=1 -> -log(EPS), y=1/p=1 -> ~0, y=1/p=0 -> -log(EPS)
close(full.metrics.mA.logloss, (-Math.log(0.8) + -Math.log(1 - EPS)) / 2, 1e-12)
close(full.metrics.mB.logloss, (-Math.log(0.6) + -Math.log(EPS)) / 2, 1e-12)
close(full.baseline.uniform_logloss, -Math.log(0.5), 1e-12)
close(full.baseline.prevalence_brier, 0.25, 1e-12)

// Counterexample 2 (missing_model_in_unit delivery MUST be reported as excluded from calibration!):
const missingPartner = buildDiagnostic({
  records: [
    { ...base, id: 'mp1', decision_id: 'd_mp1', delivery_id: 'del_mp1', fid: 1, model: 'mA', prob: 0.7, outcome: 1, decided: true, authorized: true, delivered: true },
    { ...base, id: 'mp1_dup', decision_id: 'd_mp1', delivery_id: 'del_mp1', fid: 1, model: 'mA', prob: 0.75, outcome: 1, observed_at: '2026-12-22T13:56:00Z', decided: true, authorized: true, delivered: true },
    { ...base, id: 'cf1', decision_id: 'd_cf1', delivery_id: 'del_cf1', fid: 5, model: 'mA', prob: 0.7, outcome: 0, decided: true, authorized: true, delivered: true },
  ],
  trainingRecords,
  outcomesByKey: outcomes,
  models: ['mA', 'mB'],
  market: 'O',
  horizon: 360,
  evalStartIso: EVAL_START,
  minSample: 1,
})
assert.equal(missingPartner.phases.common_cohort, 0)
assert.equal(missingPartner.exclusions.missing_model_in_unit, 1)
assert.equal(missingPartner.exclusions.duplicate_superseded, 1)
assert.equal(missingPartner.operations.deliveries, 2, 'missing partner and conflict deliveries stay visible and deduped')
assert.equal(missingPartner.operations.deliveries_excluded_from_calibration, 2)
assert.equal(missingPartner.operations.delivery_exclusions_by_reason.missing_model_in_unit, 1)
assert.equal(missingPartner.operations.delivery_exclusions_by_reason.outcome_conflict, 1)

console.log('validation-calibration: ok (Bernoulli log-loss exact y=0/1 & p=0/1, bins, baselines, stable row-id exclusions, 1X2 dedup/resched, ops audit funnel)')
