// Offline diagnostic & synthetic calibration test suite for Issue #32 (T8).
// Implements the 5-point protocol: explicit phases, common cohort, prospective vs reconstructed separation,
// temporal split, binary vs 3-way mutually exclusive metrics, baseline reference, and comparability gate.
// Zero production data, zero private metrics, zero relaxation of thresholds.
const assert = require('node:assert/strict')

const EPS = 1e-15
const TERMINAL = new Set(['FT', 'AET', 'PEN'])
const clip = p => Math.min(1 - EPS, Math.max(EPS, p))
const unitKey = r => `${r.fid}|${r.market}|${r.horizon}`

function buildDiagnostic({ records, models, fitCutoffIso, evalStartIso, minSample }) {
  const fitCutoff = Date.parse(fitCutoffIso)
  const evalStart = Date.parse(evalStartIso)
  assert.ok(fitCutoff < evalStart, 'temporal leakage guard: fit_cutoff must be strictly before eval_start')

  const exclusions = {
    reconstructed_excluded: 0,
    rescheduled: 0,
    post_cutoff: 0,
    before_eval_window: 0,
    unconfirmed_result: 0,
    duplicate_superseded: 0,
    missing_model_in_unit: 0,
  }

  const phase1 = records.length
  const preCutoff = []
  for (const r of records) {
    if (r.origin !== 'prospective') { exclusions.reconstructed_excluded++; continue }
    if (r.eval_state === 'rescheduled' || (r.entry_kick && r.entry_kick !== r.current_kick)) { exclusions.rescheduled++; continue }
    const obs = Date.parse(r.observed_at)
    const kick = Date.parse(r.current_kick)
    if (obs >= kick) { exclusions.post_cutoff++; continue }
    if (obs < evalStart) { exclusions.before_eval_window++; continue }
    preCutoff.push(r)
  }

  const confirmed = []
  for (const r of preCutoff) {
    if (!TERMINAL.has(r.status) || r.outcome === null || r.outcome === undefined) {
      exclusions.unconfirmed_result++
      continue
    }
    confirmed.push(r)
  }

  // Deterministic tie-break per (model, fid, market, horizon): earliest observed_at, then lexicographic id.
  const deduped = new Map()
  for (const r of confirmed) {
    const k = `${r.model}|${unitKey(r)}`
    const prev = deduped.get(k)
    if (!prev) {
      deduped.set(k, r)
      continue
    }
    const curT = Date.parse(r.observed_at)
    const prevT = Date.parse(prev.observed_at)
    const keepNew = curT < prevT || (curT === prevT && String(r.id) < String(prev.id))
    exclusions.duplicate_superseded++
    if (keepNew) deduped.set(k, r)
  }

  // Group by evaluation unit and keep ONLY units where ALL requested models are present (common cohort).
  const byUnit = new Map()
  for (const r of deduped.values()) {
    const uk = unitKey(r)
    if (!byUnit.has(uk)) byUnit.set(uk, new Map())
    byUnit.get(uk).set(r.model, r)
  }
  const commonUnits = []
  for (const [uk, modelMap] of [...byUnit.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    if (models.every(m => modelMap.has(m))) {
      commonUnits.push({ unit: uk, modelMap })
    } else {
      exclusions.missing_model_in_unit++
    }
  }

  const authorizedN = commonUnits.filter(u => models.some(m => u.modelMap.get(m).authorized === true)).length
  const decidedN = commonUnits.filter(u => models.some(m => u.modelMap.get(m).decided === true)).length
  const deliveredN = commonUnits.filter(u => models.some(m => u.modelMap.get(m).delivered === true)).length

  const phases = {
    universe: phase1,
    pre_cutoff: preCutoff.length,
    confirmed: confirmed.length,
    deduped_entries: deduped.size,
    common_cohort: commonUnits.length,
    authorized: authorizedN,
    decided: decidedN,
    delivered: deliveredN,
    missing_prerequisite: commonUnits.length < minSample ? 'insufficient_sample' : authorizedN === 0 ? 'zero_authorizations' : decidedN > deliveredN ? 'decided_not_delivered' : null,
  }

  const comparable = commonUnits.length >= minSample
  const metrics = {}
  const baseline = {}
  if (commonUnits.length > 0) {
    // Simple binary baseline: cohort prevalence.
    const ySum = commonUnits.reduce((s, u) => s + u.modelMap.get(models[0]).outcome, 0)
    const prev = ySum / commonUnits.length
    baseline.prevalence = prev
    baseline.brier = commonUnits.reduce((s, u) => s + (prev - u.modelMap.get(models[0]).outcome) ** 2, 0) / commonUnits.length
    baseline.logloss = -commonUnits.reduce((s, u) => {
      const y = u.modelMap.get(models[0]).outcome
      return s + (y ? Math.log(clip(prev)) : Math.log(clip(1 - prev)))
    }, 0) / commonUnits.length

    for (const m of models) {
      let brierSum = 0
      let llSum = 0
      const bins = [
        { range: '[0,0.25)', n: 0, pSum: 0, ySum: 0 },
        { range: '[0.25,0.5)', n: 0, pSum: 0, ySum: 0 },
        { range: '[0.5,0.75)', n: 0, pSum: 0, ySum: 0 },
        { range: '[0.75,1]', n: 0, pSum: 0, ySum: 0 },
      ]
      for (const u of commonUnits) {
        const row = u.modelMap.get(m)
        const p = row.prob
        const y = row.outcome
        brierSum += (p - y) ** 2
        llSum += -(y ? Math.log(clip(p)) : Math.log(clip(1 - p)))
        const idx = p < 0.25 ? 0 : p < 0.5 ? 1 : p < 0.75 ? 2 : 3
        bins[idx].n++
        bins[idx].pSum += p
        bins[idx].ySum += y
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
    reason: comparable ? null : 'insufficient_sample',
    phases,
    exclusions,
    baseline,
    metrics,
  }
}

function evalThreeWay(rows) {
  const n = rows.length
  assert.ok(n > 0)
  const keys = ['1', 'X', '2']
  let brierSum = 0
  let llSum = 0
  let refBrierSum = 0
  let refLlSum = 0
  for (const r of rows) {
    const pSum = keys.reduce((s, k) => s + r.probs[k], 0)
    assert.ok(Math.abs(pSum - 1) < 1e-9, '3-way probabilities must sum to 1')
    for (const k of keys) {
      const yk = r.outcome === k ? 1 : 0
      brierSum += (r.probs[k] - yk) ** 2
      refBrierSum += (1 / 3 - yk) ** 2
    }
    llSum += -Math.log(clip(r.probs[r.outcome]))
    refLlSum += -Math.log(1 / 3)
  }
  return {
    n,
    brier: brierSum / n,
    logloss: llSum / n,
    baseline_uniform_brier: refBrierSum / n,
    baseline_uniform_logloss: refLlSum / n,
  }
}

const close = (a, b, tol = 1e-12) => assert.ok(Math.abs(a - b) <= tol, `expected ${a} ≈ ${b}`)

// 1. Temporal split guard: fit_cutoff >= eval_start must throw.
assert.throws(() => buildDiagnostic({
  records: [],
  models: ['mA', 'mB'],
  fitCutoffIso: '2026-12-20T00:00:00Z',
  evalStartIso: '2026-12-20T00:00:00Z',
  minSample: 2,
}), /temporal leakage guard/)

// 2. Full synthetic funnel exercising ALL 9 edge cases + reconstructed exclusion.
const base = {
  market: 'O',
  horizon: 360,
  origin: 'prospective',
  eval_state: 'eligible',
  status: 'FT',
  entry_kick: '2026-12-22T20:00:00Z',
  current_kick: '2026-12-22T20:00:00Z',
  observed_at: '2026-12-22T14:00:00Z',
  authorized: false,
  decided: false,
  delivered: false,
}

const records = [
  // Common unit 1 (with duplicate for mA; deterministic tie-break keeps id='a1' at 13:50 over 'a2' at 14:00)
  { ...base, id: 'a2', fid: 1, model: 'mA', observed_at: '2026-12-22T14:00:00Z', prob: 0.9, outcome: 1, decided: true, delivered: false },
  { ...base, id: 'a1', fid: 1, model: 'mA', observed_at: '2026-12-22T13:50:00Z', prob: 0.8, outcome: 1, decided: true, delivered: false },
  { ...base, id: 'b1', fid: 1, model: 'mB', observed_at: '2026-12-22T13:55:00Z', prob: 0.6, outcome: 1, decided: true, delivered: false },
  // Common unit 2 (extreme probability 0.0 for mA on outcome=0; 1.0 for mB on outcome=0 -> clipped finite log-loss!)
  { ...base, id: 'a3', fid: 2, model: 'mA', prob: 0.0, outcome: 0, decided: true, delivered: false },
  { ...base, id: 'b2', fid: 2, model: 'mB', prob: 1.0, outcome: 0, decided: true, delivered: false },
  // Edge: missing model (only mA present -> excluded from common cohort, never scored as 0)
  { ...base, id: 'a4', fid: 3, model: 'mA', prob: 0.7, outcome: 1 },
  // Edge: unconfirmed result (status NS / null outcome)
  { ...base, id: 'a5', fid: 4, model: 'mA', status: 'NS', outcome: null, prob: 0.5 },
  // Edge: post-cutoff prediction (observed_at >= kick)
  { ...base, id: 'a6', fid: 5, model: 'mA', observed_at: '2026-12-22T20:05:00Z', prob: 0.5, outcome: 1 },
  // Edge: rescheduled match
  { ...base, id: 'a7', fid: 6, model: 'mA', entry_kick: '2026-12-22T18:00:00Z', current_kick: '2026-12-22T20:00:00Z', prob: 0.5, outcome: 1 },
  // Edge: reconstructed historical record (must NOT mix into prospective cohort)
  { ...base, id: 'a8', fid: 7, model: 'mA', origin: 'reconstructed', prob: 0.5, outcome: 1 },
]

// 2a. Small cohort gate (minSample=5, common_cohort=2) -> comparable=false, ranking=null!
const small = buildDiagnostic({
  records,
  models: ['mA', 'mB'],
  fitCutoffIso: '2026-12-20T00:00:00Z',
  evalStartIso: '2026-12-21T00:00:00Z',
  minSample: 5,
})
assert.equal(small.comparable, false)
assert.equal(small.ranking, null)
assert.equal(small.reason, 'insufficient_sample')
assert.equal(small.phases.universe, 10)
assert.equal(small.phases.common_cohort, 2)
assert.equal(small.phases.authorized, 0, 'zero authorizations must remain distinct from hit rate')
assert.equal(small.phases.decided, 2)
assert.equal(small.phases.delivered, 0, 'decisions without delivery must remain distinct from zero decisions')
assert.deepEqual(small.exclusions, {
  reconstructed_excluded: 1,
  rescheduled: 1,
  post_cutoff: 1,
  before_eval_window: 0,
  unconfirmed_result: 1,
  duplicate_superseded: 1,
  missing_model_in_unit: 1,
})

// 2b. Verify exact hand-computed metrics (binary Brier, clipped log-loss, calibration bins, prevalence baseline).
const cmp = buildDiagnostic({
  records,
  models: ['mA', 'mB'],
  fitCutoffIso: '2026-12-20T00:00:00Z',
  evalStartIso: '2026-12-21T00:00:00Z',
  minSample: 2,
})
assert.equal(cmp.comparable, true)
assert.deepEqual(cmp.ranking, ['mA', 'mB'])
assert.equal(cmp.phases.missing_prerequisite, 'zero_authorizations')
// mA used id='a1' (p=0.8, y=1) and id='a3' (p=0.0, y=0) => Brier = (0.04 + 0.0)/2 = 0.02
close(cmp.metrics.mA.brier, 0.02)
close(cmp.metrics.mA.logloss, (-Math.log(0.8) - Math.log(1 - EPS)) / 2)
assert.ok(Number.isFinite(cmp.metrics.mB.logloss), 'extreme probability log-loss must be finite via clipping')
// mB used p=0.6 (y=1) and p=1.0 (y=0) => Brier = (0.16 + 1.0)/2 = 0.58
close(cmp.metrics.mB.brier, 0.58)
// Prevalence = 0.5 => baseline Brier = 0.25, log-loss = ln(2)
close(cmp.baseline.prevalence, 0.5)
close(cmp.baseline.brier, 0.25)
close(cmp.baseline.logloss, Math.log(2))
// Empty calibration bins must return null (NEVER 0!).
assert.equal(cmp.metrics.mA.calibration[1].obs_rate, null)
assert.equal(cmp.metrics.mA.calibration[0].n, 1)
assert.equal(cmp.metrics.mA.calibration[3].n, 1)

// 3. Mutually exclusive 3-way market (1/X/2) math vs uniform baseline.
const three = evalThreeWay([
  { probs: { '1': 0.7, X: 0.2, '2': 0.1 }, outcome: '1' },
  { probs: { '1': 0.2, X: 0.5, '2': 0.3 }, outcome: 'X' },
])
close(three.brier, (((0.7 - 1) ** 2 + 0.04 + 0.01) + (0.04 + (0.5 - 1) ** 2 + 0.09)) / 2)
close(three.logloss, (-Math.log(0.7) - Math.log(0.5)) / 2)
close(three.baseline_uniform_brier, 2 / 3)
close(three.baseline_uniform_logloss, Math.log(3))

console.log('validation-calibration: ok (9-phase funnel, 9 edge cases, binary & 3-way Brier/log-loss/calibration/baseline)')
