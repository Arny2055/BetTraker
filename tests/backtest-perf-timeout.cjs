const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.resolve(__dirname, '..')
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261227015000_backtest_perf_and_timeout.sql'),
  'utf8',
)
const rollback = fs.readFileSync(
  path.join(root, 'docs/proposals/backtest-perf-and-timeout-rollback.sql'),
  'utf8',
)

// Zero storage impact: no new tables, columns, or indexes
assert.ok(!/create\s+table|alter\s+table|create\s+(unique\s+)?index/i.test(migration), 'Must not add tables, columns, or indexes')

// Internal helpers must revoke execution from public/anon/authenticated
assert.ok(
  migration.includes('revoke all on function scanner.archive_start_for(text, text) from public, anon, authenticated;'),
  'archive_start_for must revoke public/anon/authenticated',
)
assert.ok(
  migration.includes('revoke all on function scanner.r2_history_for_kicks(text, text[], timestamptz[], boolean) from public, anon, authenticated;'),
  'r2_history_for_kicks must revoke public/anon/authenticated',
)

// Fast archive_start uses earliest r2_blocks bucket (min(t)), not full r2_blocks scan
assert.ok(migration.includes('and b.t = (select min(t) from scanner.r2_blocks where model = $1)'))
assert.ok(migration.includes('scanner.archive_start_for(b.model,house)'))

// Deduplicated r2_blocks unpack via game_kicks + lazy frequency_snapshot
assert.ok(migration.includes('game_kicks as materialized'))
assert.ok(migration.includes('scanner.r2_history_for_kicks('))
assert.ok(migration.includes('when can_frequency and p.frequency_snapshot is null'))

// Scoped 25s statement_timeout on all 3 backtest/comparison RPCs
for (const sig of [
  'public.sc_backtest_prices(uuid,date,date,text,integer)',
  'public.sc_compare_six(uuid,date,date,text)',
  'public.sc_compare_frequency(uuid,date,date,text)',
]) {
  assert.ok(migration.includes(`'${sig}'`), `Migration must set timeout on ${sig}`)
  assert.ok(rollback.includes(`'${sig}'`), `Rollback must reset timeout on ${sig}`)
}
assert.ok(migration.includes("'25s'"))
assert.ok(migration.includes("notify pgrst, 'reload schema';"))

console.log('PASS: backtest-perf-timeout (0 storage impact, revokes, fast archive_start, deduplicated r2 unpack, 25s scoped timeout).')
