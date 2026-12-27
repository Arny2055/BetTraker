// Offline contract verification for Issue #32 executable readiness SQL & instrumented E2E closure checklist.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.join(__dirname, '..')
const checklist = fs.readFileSync(path.join(root, 'docs/autonomous-e2e-closure-checklist.md'), 'utf8')
const sql = fs.readFileSync(path.join(root, 'docs/validation-prospective-readiness.sql'), 'utf8')

for (const stage of ['Captura', 'Decisión', 'Entrega', 'Liquidación', 'Vigilancia']) {
  assert.ok(checklist.includes(stage), `Missing E2E stage: ${stage}`)
}
for (const status of ['PASS', 'FAIL', 'NO_EVIDENCE']) {
  assert.ok(checklist.includes(status), `Missing checklist status vocabulary: ${status}`)
}
assert.ok(checklist.includes('NO** certifica autonomía productiva'), 'Must state merge != production certification')
assert.ok(checklist.includes('ciclo diario') && checklist.includes('actualización de ligas'))

// Verify SQL is executable row-based read-only logic (NOT static constants!)
assert.ok(!/\b(insert|update|delete|drop|alter|create)\b/i.test(sql), 'Readiness SQL must remain strictly read-only')
for (const rel of ['validation_policy', 'validation_snapshots', 'validation_outcomes', 'validation_operations']) {
  assert.ok(sql.includes(rel), `Readiness SQL must read actual rows from ${rel}`)
}
assert.ok(sql.includes('known_at < eval_start'), 'Must enforce known_at < eval_start in frozen baseline')
assert.ok(sql.includes('greatest(min_prospective_sample, 50)'), 'Must never lower min_prospective_sample below 50')
assert.ok(sql.includes('no_events_observed_unverified_opportunities') && sql.includes('authorized_without_delivery_n') && sql.includes('orphan_deliveries_n') && sql.includes('delivery_gap'), 'Must check per-decision delivery coverage, orphans, and unverified opportunities')
assert.ok(sql.includes('shared_delivery_ids_n') && sql.includes('delivery_identity_conflict'), 'Must reject a confirmation identity shared across decisions')
assert.ok(sql.includes("when coalesce(oda.decisions_n, 0) = 0 then 'no_events_observed_unverified_opportunities'"), 'Snapshots alone must not certify evaluation')
assert.ok(sql.includes('false as gates_enabled'), 'Must never auto-enable gates')

console.log('validation-prospective-readiness: ok (row-based executable SQL contract, PASS/FAIL/NO_EVIDENCE E2E checklist verified)')
