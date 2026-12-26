// Offline regression tests for Free-tier (500 MB) autonomy migration and Edge Functions.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

// 1. Verify migration SQL invariants and safety guarantees.
const migPath = 'supabase/migrations/20261226150911_betags_free_tier_autonomy_v1.sql'
const mig = read(migPath)
const lower = mig.toLowerCase()

assert.ok(lower.includes('create or replace function scanner.r2_hot_retention()'), 'missing r2_hot_retention()')
assert.ok(lower.includes('>= 380000000 then interval \'8 days\''), 'missing 380 MB -> 8 days pressure valve')
assert.ok(lower.includes("else interval '15 days'"), 'missing 15 days default hot retention')
assert.ok(lower.includes('now()-scanner.r2_hot_retention()'), 'r2_evict_verified must use scanner.r2_hot_retention()')
assert.ok(lower.includes('>=450000000 and not p_probe'), 'r2_restore_market capacity guard must be 450 MB')
assert.ok(lower.includes('greatest(v_last-13,'), 'run_copilot_v2_optimizer must use 14-day default window (v_last-13)')
assert.ok(lower.includes("r.kind in ('odds', 'stats', 'results')"), 'live_research_feed compaction must exclude catalog')
assert.ok(lower.includes('with consensus_winners as materialized'), 'odds_checks slimming must preserve consensus_winners')
assert.ok(lower.includes("'home_n', o.model_snapshot->'home_n', 'away_n', o.model_snapshot->'away_n'"), 'odds_checks slimming must retain home_n/away_n')
assert.ok(lower.includes("schedule := '53 * * * *'"), 'betags-cron-log-retention must run hourly at minute 53')
assert.ok(lower.includes("schedule := '8,23,38,53 * * * *'") && lower.includes('select scanner.r2_pack(10)'), 'betags-r2-pack must run every 15m with batch 10')

// Must NEVER delete rows from core sports/user/research/backfill tables.
for (const tbl of ['sc_games', 'sc_picks', 'sc_bots', 'sc_leagues', 'live_research_feed', 'historical_odds_backfill', 'prev_season_fixtures']) {
  assert.ok(
    !new RegExp(`\\bdelete\\s+from\\s+(?:public\\.|scanner\\.)?${tbl}\\b`, 'i').test(lower),
    `migration must never delete from ${tbl}`
  )
}

// 2. Verify betags-r2-history compiles and uses scanner.r2_hot_retention() with limit 8.
const r2Path = 'supabase/functions/betags-r2-history/index.ts'
const r2Src = read(r2Path)
assert.ok(r2Src.includes('last_kick<now()-scanner.r2_hot_retention()'), 'betags-r2-history must use scanner.r2_hot_retention()')
assert.ok(r2Src.includes('order by hour_utc limit 8'), 'betags-r2-history maintenance must use limit 8')
const r2Js = stripTypeScriptTypes(r2Src.replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
new vm.Script(r2Js, { filename: r2Path })

// 3. Verify scanner-live-research compiles, uses 20s timeout, returns 403 on missing auth and 503 on transient errors.
const lrfPath = 'supabase/functions/scanner-live-research/index.ts'
const lrfSrc = read(lrfPath)
assert.ok(lrfSrc.includes('AbortSignal.timeout(20000)'), 'scanner-live-research RPC timeout must be 20s')
const lrfJs = stripTypeScriptTypes(lrfSrc.replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
new vm.Script(lrfJs, { filename: lrfPath })

function loadLrf(fetchImpl) {
  let handler = null
  const ctx = vm.createContext({
    Deno: {
      env: {
        get: k => ({
          SUPABASE_URL: 'https://example.supabase.co',
          SUPABASE_SERVICE_ROLE_KEY: 'test-key',
          API_FOOTBALL_KEY: 'test-api-key',
        }[k] || ''),
      },
      serve: fn => { handler = fn },
    },
    Request, Response, Headers, URL, AbortSignal, Error, console,
    fetch: fetchImpl,
    setTimeout: fn => { queueMicrotask(fn); return 0 },
    clearTimeout: () => {},
  })
  vm.runInContext(lrfJs, ctx, { filename: lrfPath })
  assert.equal(typeof handler, 'function')
  return handler
}

async function run() {
  // Missing x-scanner -> 403 Denied
  const noAuth = loadLrf(async () => { throw new Error('must not fetch') })
  const rNoAuth = await noAuth(new Request('https://fn.test/', { method: 'POST', body: '{}' }))
  assert.equal(rNoAuth.status, 403)
  assert.equal(await rNoAuth.text(), 'Denied')

  // DB 503 -> 503 Research worker error
  const db503 = loadLrf(async () => new Response('down', { status: 503 }))
  const r503 = await db503(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-scanner': 'tok', 'content-type': 'application/json' },
    body: JSON.stringify({ kind: 'odds' }),
  }))
  assert.equal(r503.status, 503)
  assert.equal(await r503.text(), 'Research worker error')

  // TimeoutError -> 503 Research worker error
  const timedOut = loadLrf(async () => {
    const e = new Error('signal timed out')
    e.name = 'TimeoutError'
    throw e
  })
  const rTimeout = await timedOut(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-scanner': 'tok', 'content-type': 'application/json' },
    body: JSON.stringify({ kind: 'odds' }),
  }))
  assert.equal(rTimeout.status, 503)

  // Non-transient DB 401 -> 403 Research worker error
  const db401 = loadLrf(async () => new Response('denied', { status: 401 }))
  const r401 = await db401(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-scanner': 'tok', 'content-type': 'application/json' },
    body: JSON.stringify({ kind: 'odds' }),
  }))
  assert.equal(r401.status, 403)

  console.log('free-tier-autonomy: ok')
}

run().catch(err => { console.error(err); process.exit(1) })
