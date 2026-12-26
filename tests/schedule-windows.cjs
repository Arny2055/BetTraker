// Offline synthetic tests for Issue #28: mutually exclusive schedule-window reconciliation,
// idempotency, history preservation, and anti-temporal-leakage guards. Zero production access.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

const SUSPENDED = new Set(['PST', 'SUSP', 'CANC', 'ABD', 'INT'])
const STATES = [
  'active_valid',
  'capture_pending',
  'missing_coverage',
  'source_verification_needed',
  'superseded_rescheduled',
  'suspended_or_postponed',
]

function isEmptyQuotes(q) {
  if (q === null || q === undefined) return true
  if (Array.isArray(q)) return q.length === 0
  if (typeof q === 'object') return Object.keys(q).length === 0
  return false
}

// Reference classifier mirroring docs/schedule-windows-reconciliation.sql verbatim.
function classifyWindow(row, game, nowIso) {
  const now = Date.parse(nowIso)
  const kick = Date.parse(game.kick)
  const slotKick = Date.parse(row.kickoff)
  const finished = row.finished ? Date.parse(row.finished) : null
  const providerAt = row.provider_at ? Date.parse(row.provider_at) : null
  const target = Date.parse(row.target)
  const retryAt = row.retry_at ? Date.parse(row.retry_at) : null

  if (
    slotKick === kick &&
    finished !== null &&
    row.error === null &&
    (finished >= kick || (providerAt !== null && providerAt >= kick))
  ) {
    return 'source_verification_needed'
  }
  if (slotKick !== kick) return 'superseded_rescheduled'
  if (SUSPENDED.has(game.status)) return 'suspended_or_postponed'
  if (finished !== null && (row.error !== null || isEmptyQuotes(row.quotes))) return 'missing_coverage'
  if (finished === null && (target <= now || (retryAt !== null && retryAt <= now))) return 'capture_pending'
  return 'active_valid'
}

function reconcile(windows, gamesById, nowIso) {
  const cloned = windows.map(w => ({ ...w })) // never mutate original evidence
  const rows = cloned.map(w => ({
    fid: w.fid,
    minutes_before: w.minutes_before,
    kickoff: w.kickoff,
    state: classifyWindow(w, gamesById.get(w.fid), nowIso),
  }))
  const counts = Object.fromEntries(STATES.map(s => [s, 0]))
  for (const r of rows) counts[r.state]++
  return { rows, counts, preservedCount: windows.length }
}

// 1. SQL file must be strictly read-only and cover all 6 canonical states.
const sql = read('docs/schedule-windows-reconciliation.sql')
assert.ok(!/\b(insert|update|delete|drop|alter|truncate|create|grant|revoke)\b/i.test(sql), 'SQL must be strictly read-only')
for (const s of STATES) assert.ok(sql.includes(`'${s}'`), `SQL missing canonical state ${s}`)

// 2. Synthetic fixture matrix covering all states + forward/backward reschedules.
const NOW = '2026-12-26T18:00:00Z'
const games = new Map([
  [1, { id: 1, kick: '2026-12-26T20:00:00Z', status: 'NS' }],   // normal valid & pending
  [2, { id: 2, kick: '2026-12-27T17:00:00Z', status: 'NS' }],   // rescheduled +21h
  [3, { id: 3, kick: '2026-12-26T16:00:00Z', status: 'FT' }],   // rescheduled -4h
  [4, { id: 4, kick: '2026-12-26T19:30:00Z', status: 'NS' }],   // rescheduled -30m
  [5, { id: 5, kick: '2026-12-26T21:00:00Z', status: 'PST' }],  // postponed
  [6, { id: 6, kick: '2026-12-26T21:00:00Z', status: 'SUSP' }], // suspended
  [7, { id: 7, kick: '2026-12-26T20:00:00Z', status: 'NS' }],   // missing coverage
  [8, { id: 8, kick: '2026-12-26T17:00:00Z', status: 'FT' }],   // temporal leakage candidate
  [9, { id: 9, kick: '2026-12-26T17:00:00Z', status: 'FT' }],   // provider_at after kick
])

const fixtures = [
  // Active valid (captured cleanly before kick)
  { fid: 1, minutes_before: 360, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T14:00:00Z', finished: '2026-12-26T14:02:00Z', provider_at: '2026-12-26T14:01:00Z', error: null, quotes: [{ m: '1', p: 2.1 }] },
  // Capture pending (target reached, not finished)
  { fid: 1, minutes_before: 180, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T17:00:00Z', finished: null, provider_at: null, error: null, quotes: null },
  // Active valid future window (target not reached yet)
  { fid: 1, minutes_before: 60, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T19:00:00Z', finished: null, provider_at: null, error: null, quotes: null },
  // Rescheduled +21h (old window preserved as superseded)
  { fid: 2, minutes_before: 360, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T14:00:00Z', finished: '2026-12-26T14:05:00Z', provider_at: '2026-12-26T14:04:00Z', error: null, quotes: [{ m: '1', p: 1.9 }] },
  // Rescheduled -4h (old window preserved as superseded)
  { fid: 3, minutes_before: 360, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T14:00:00Z', finished: '2026-12-26T14:05:00Z', provider_at: '2026-12-26T14:04:00Z', error: null, quotes: [{ m: 'O', p: 2.0 }] },
  // Rescheduled -30m (old window preserved as superseded)
  { fid: 4, minutes_before: 60, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T19:00:00Z', finished: null, provider_at: null, error: null, quotes: null },
  // Postponed & suspended
  { fid: 5, minutes_before: 360, kickoff: '2026-12-26T21:00:00Z', target: '2026-12-26T15:00:00Z', finished: '2026-12-26T15:03:00Z', provider_at: null, error: 'empty', quotes: [] },
  { fid: 6, minutes_before: 180, kickoff: '2026-12-26T21:00:00Z', target: '2026-12-26T18:00:00Z', finished: null, provider_at: null, error: null, quotes: null },
  // Missing coverage (empty quotes / error)
  { fid: 7, minutes_before: 360, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T14:00:00Z', finished: '2026-12-26T14:15:00Z', provider_at: null, error: null, quotes: [] },
  { fid: 7, minutes_before: 180, kickoff: '2026-12-26T20:00:00Z', target: '2026-12-26T17:00:00Z', finished: '2026-12-26T17:10:00Z', provider_at: null, error: 'Provider timeout', quotes: null },
  // Temporal leakage guards (finished >= kick AND provider_at >= kick)
  { fid: 8, minutes_before: 5, kickoff: '2026-12-26T17:00:00Z', target: '2026-12-26T16:55:00Z', finished: '2026-12-26T17:00:00Z', provider_at: '2026-12-26T16:59:00Z', error: null, quotes: [{ m: '1', p: 1.8 }] },
  { fid: 9, minutes_before: 5, kickoff: '2026-12-26T17:00:00Z', target: '2026-12-26T16:55:00Z', finished: '2026-12-26T16:58:00Z', provider_at: '2026-12-26T17:01:00Z', error: null, quotes: [{ m: '1', p: 1.8 }] },
]

const snapshot = JSON.stringify(fixtures)
const run1 = reconcile(fixtures, games, NOW)
const run2 = reconcile(fixtures, games, NOW)

// 3. Verify exact classification counts.
assert.deepEqual(run1.counts, {
  active_valid: 2,
  capture_pending: 1,
  missing_coverage: 2,
  source_verification_needed: 2,
  superseded_rescheduled: 3,
  suspended_or_postponed: 2,
})

// 4. Verify idempotency and zero mutation of original history.
assert.deepEqual(run1, run2, 'reconciliation must be strictly idempotent')
assert.equal(JSON.stringify(fixtures), snapshot, 'original historical windows must never be mutated')
assert.equal(run1.preservedCount, fixtures.length, 'no windows may be dropped')

// 5. Verify temporal leakage windows are never classified as active_valid.
for (const r of run1.rows.filter(x => x.fid === 8 || x.fid === 9)) {
  assert.equal(r.state, 'source_verification_needed', `fixture ${r.fid} must be flagged against temporal leakage`)
}

console.log('schedule-windows: ok (6 states, reschedules, suspensions, leakage guard, idempotency)')
