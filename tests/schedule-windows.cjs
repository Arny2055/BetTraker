// Static parity check for Issue #28 ensuring docs/schedule-windows-reconciliation.sql stays read-only,
// uses real odds_checks columns (never nonexistent provider_at), and matches doc/SQL tests.
// Real SQL execution runs against ephemeral postgres:15-alpine in CI (see .github/workflows/ci.yml).
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

const sql = read('docs/schedule-windows-reconciliation.sql')
const doc = read('docs/schedule-windows-reconciliation.md')
const testSql = read('tests/schedule-windows.sql')

assert.ok(!/\b(insert|update|delete|drop|alter|truncate|create|grant|revoke)\b/i.test(sql), 'SQL must be strictly read-only')
assert.ok(!/\bprovider_at\b/.test(sql), 'SQL must not reference nonexistent column provider_at')
assert.ok(sql.includes('provider_checked') && sql.includes('provider_updated_at'), 'SQL must use provider_checked and provider_updated_at')
assert.ok(/left\s+join\s+public\.sc_games/i.test(sql), 'SQL must use LEFT JOIN so orphan rows are not dropped')

const states = [
  'orphan_no_catalog_game',
  'source_verification_needed',
  'superseded_rescheduled',
  'suspended_or_postponed',
  'overdue_unrequested_after_kick',
  'operational_error_or_unrun',
  'provider_no_coverage',
  'capture_pending',
  'future_not_due',
  'captured_with_verified_origin',
  'captured_unverified_origin',
]
for (const s of states) {
  assert.ok(sql.includes(`'${s}'`), `SQL missing state ${s}`)
  assert.ok(doc.includes(`\`${s}\``), `doc missing state ${s}`)
  assert.ok(testSql.includes(`"${s}"`), `SQL test missing state ${s}`)
}

console.log('schedule-windows: ok (static parity; SQL execution runs in postgres:15-alpine job)')
