// Offline contract verification for Issue #32 prospective evidence readiness & E2E closure criteria.
// Ensures unchanged minimum sample thresholds, strict separation of readiness vs gate activation,
// and verifies the E2E autonomous closure checklist covers all 5 operational stages.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.join(__dirname, '..')
const checklist = fs.readFileSync(path.join(root, 'docs/autonomous-e2e-closure-checklist.md'), 'utf8')
const sql = fs.readFileSync(path.join(root, 'docs/validation-prospective-readiness.sql'), 'utf8')

for (const stage of ['Captura', 'Decisión', 'Entrega', 'Liquidación', 'Vigilancia']) {
  assert.ok(checklist.includes(stage), `Missing E2E stage: ${stage}`)
}
assert.ok(checklist.includes('NO** certifica autonomía productiva'), 'Must state merge != production certification')
assert.ok(checklist.includes('ciclo diario') && checklist.includes('actualización de ligas'))
assert.ok(sql.includes('known_at < eval_start'))
assert.ok(sql.includes('gates_disabled_until_private_contrast'))
assert.ok(!/\b(insert|update|delete|drop|alter|create)\b/i.test(sql), 'Readiness SQL must remain strictly read-only')

function evaluateProspectiveReadiness({
  commonCohortN,
  minSample = 50,
  outcomeConflicts = 0,
  frozenTrainN = 0,
  minTrainBaseline = 20,
  realDeliveries = 0,
  authorizations = 0,
}) {
  assert.ok(minSample >= 50, 'Minimum prospective sample MUST NOT be lowered below 50')
  const blockers = []
  if (commonCohortN < minSample) blockers.push('insufficient_prospective_sample')
  if (outcomeConflicts > 0) blockers.push('outcome_conflict_detected')
  if (frozenTrainN < minTrainBaseline) blockers.push('insufficient_frozen_baseline')
  if (authorizations === 0) blockers.push('zero_authorizations')
  return {
    readiness_state: blockers.length === 0 ? 'ready_for_private_contrast' : 'waiting_for_prospective_evidence',
    enable_gates: false, // NEVER auto-enables gates
    remaining_sample_needed: Math.max(0, minSample - commonCohortN),
    real_deliveries_observed: realDeliveries,
    blockers,
  }
}

// Waiting autonomously for data != having sufficient evidence
const waiting = evaluateProspectiveReadiness({ commonCohortN: 12, frozenTrainN: 30, realDeliveries: 5, authorizations: 5 })
assert.equal(waiting.readiness_state, 'waiting_for_prospective_evidence')
assert.equal(waiting.enable_gates, false)
assert.equal(waiting.remaining_sample_needed, 38)
assert.equal(waiting.real_deliveries_observed, 5)
assert.deepEqual(waiting.blockers, ['insufficient_prospective_sample'])

// Ready for private contrast STILL keeps enable_gates = false
const ready = evaluateProspectiveReadiness({ commonCohortN: 55, frozenTrainN: 40, realDeliveries: 10, authorizations: 10 })
assert.equal(ready.readiness_state, 'ready_for_private_contrast')
assert.equal(ready.enable_gates, false)
assert.equal(ready.remaining_sample_needed, 0)

// Rejects any attempt to lower minSample below 50
assert.throws(() => evaluateProspectiveReadiness({ commonCohortN: 10, minSample: 10 }))

console.log('validation-prospective-readiness: ok (minSample>=50 enforced, gates_disabled, 5 E2E stages verified)')
