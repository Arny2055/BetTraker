// Offline tests for Issue #34 (T10): scanner-match-stats provider doubles, error vs no_coverage vs missing,
// transient DB 503 vs 403, bounded retries, data preservation, and terminal state machine invariants.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')
const src = read('supabase/functions/scanner-match-stats/index.ts')
const js = stripTypeScriptTypes(src.replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
new vm.Script(js, { filename: 'scanner-match-stats/index.ts' })

function loadWorker({ fetchImpl }) {
  let handler = null
  const ctx = vm.createContext({
    Deno: {
      env: {
        get: k => ({
          SUPABASE_URL: 'https://example.supabase.co',
          SUPABASE_SERVICE_ROLE_KEY: 'srv-key',
          API_FOOTBALL_KEY: 'api-key',
        }[k] || ''),
      },
      serve: fn => { handler = fn },
    },
    Request, Response, Headers, URL, AbortSignal, Error, Number, Array, Object, Set,
    setTimeout: fn => { queueMicrotask(fn); return 0 },
    fetch: fetchImpl,
  })
  vm.runInContext(js, ctx, { filename: 'scanner-match-stats/index.ts' })
  assert.equal(typeof handler, 'function')
  return handler
}

const statsPayload = (h, a) => ([
  { team: { id: h }, statistics: [{ type: 'Total Shots', value: 10 }] },
  { team: { id: a }, statistics: [{ type: 'Total Shots', value: 7 }] },
])

// State-machine reference mirroring sc_match_stats_finish (20261219190534) + match_stat_due (20261219190141).
function finishJob(job, { item, error, currentStatus, kickIso, nowIso }) {
  const t = Date.parse(nowIso)
  const kick = Date.parse(kickIso)
  const hasData = !error && Boolean(item && item.payload && typeof item.payload === 'object' && Object.keys(item.payload).length > 0)
  const terminalStatus = new Set(['FT', 'AET', 'PEN'])
  const isFinal = hasData && terminalStatus.has(item.status) && terminalStatus.has(currentStatus) &&
    (kick < t - 150 * 60_000 || (terminalStatus.has(job.provider_status) && job.fetched_at !== null && job.fetched_at <= t - 50_000))
  return {
    ...job,
    payload: hasData ? item.payload : job.payload, // never wipe existing payload
    fetched_at: hasData ? t : job.fetched_at,
    provider_status: hasData ? item.status : job.provider_status,
    final: isFinal,
    state: hasData ? 'ready' : error ? 'retry' : job.payload ? 'retry' : 'unavailable',
    failures: hasData ? 0 : job.failures + 1,
    next_at: isFinal ? Infinity : error ? t + 180_000 : !hasData ? t + (terminalStatus.has(currentStatus) ? 600_000 : 180_000) : t + 60_000,
  }
}

function isAutoRetryEligible(job, game, nowIso) {
  const now = Date.parse(nowIso)
  return !job.final && job.next_at <= now &&
    ['FT', 'AET', 'PEN'].includes(game.status) &&
    Date.parse(game.kick) >= now - 4 * 3600_000 &&
    job.failures < 3
}

async function run() {
  const req = () => new Request('https://fn.test/', { method: 'POST', headers: { 'x-scanner': 'tok' } })

  // 1. Missing token -> 403.
  const hNoAuth = loadWorker({ fetchImpl: async () => { throw new Error('must not fetch') } })
  assert.equal((await hNoAuth(new Request('https://fn.test/', { method: 'POST' }))).status, 403)

  // 2. Transient DB 503, TimeoutError, and fetch transport rejection -> 503 (never ambiguous 403).
  assert.equal((await loadWorker({ fetchImpl: async () => new Response('down', { status: 503 }) })(req())).status, 503)
  assert.equal((await loadWorker({ fetchImpl: async () => { const e = new Error('timed out'); e.name = 'TimeoutError'; throw e } })(req())).status, 503)
  assert.equal((await loadWorker({ fetchImpl: async () => { throw new TypeError('fetch failed: connection reset') } })(req())).status, 503)
  // Non-transient DB 401/403 -> 403.
  assert.equal((await loadWorker({ fetchImpl: async () => new Response('no', { status: 401 }) })(req())).status, 403)
  assert.equal((await loadWorker({ fetchImpl: async () => new Response('no', { status: 403 }) })(req())).status, 403)
  // Internal / malformed claim error -> 500 (never masked as 403 or 503).
  assert.equal((await loadWorker({ fetchImpl: async () => Response.json({ claim: 'bad', kind: 'full', items: [] }) })(req())).status, 500)

  // 3. Distinguishes saved vs no_coverage vs missing in a single batch without erroring.
  let finishBody = null
  let claimed = false
  const hMixed = loadWorker({
    fetchImpl: async (url, init) => {
      if (url.includes('sc_match_stats_claim')) {
        if (claimed) return new Response('null', { status: 200 })
        claimed = true
        return Response.json({
          claim: 'c-1',
          kind: 'full',
          items: [
            { fid: 101, h: 1, a: 2, status: 'FT', elapsed: 90 }, // valid stats
            { fid: 102, h: 3, a: 4, status: 'FT', elapsed: 90 }, // empty statistics -> no_coverage
            { fid: 103, h: 5, a: 6, status: 'FT', elapsed: 90 }, // absent from response -> missing
          ],
        })
      }
      if (url.includes('api-sports.io')) {
        return Response.json({
          errors: {},
          response: [
            { fixture: { id: 101, status: { short: 'FT', elapsed: 90 } }, teams: { home: { id: 1 }, away: { id: 2 } }, statistics: statsPayload(1, 2) },
            { fixture: { id: 102, status: { short: 'FT', elapsed: 90 } }, teams: { home: { id: 3 }, away: { id: 4 } }, statistics: [] },
          ],
        }, { headers: { 'x-ratelimit-requests-remaining': '2500' } })
      }
      if (url.includes('sc_match_stats_finish')) {
        finishBody = JSON.parse(init.body)
        return new Response(String(finishBody.p_items.length), { status: 200 })
      }
      throw new Error('unexpected url: ' + url)
    },
  })
  const mixedRes = await hMixed(req())
  assert.equal(mixedRes.status, 200)
  assert.deepEqual(await mixedRes.json(), { attempted: 1, saved: 1, missing: 1, no_coverage: 1 })
  assert.equal(finishBody.p_error, null)
  assert.equal(finishBody.p_items.length, 1)
  assert.equal(finishBody.p_items[0].fid, 101)
  assert.deepEqual(finishBody.p_missing_fids, [103])
  assert.deepEqual(finishBody.p_no_coverage_fids, [102])

  // 4. Rate limit (429) marks error='rate_limited' and breaks immediately (1 attempt, not 3).
  let rateFinish = null
  let apiCalls = 0
  const h429 = loadWorker({
    fetchImpl: async (url, init) => {
      if (url.includes('sc_match_stats_claim')) {
        return Response.json({ claim: 'c-2', kind: 'full', items: [{ fid: 201, h: 1, a: 2, status: 'FT', elapsed: 90 }] })
      }
      if (url.includes('api-sports.io')) {
        apiCalls++
        return new Response('limit', { status: 429, headers: { 'x-ratelimit-requests-remaining': '0' } })
      }
      if (url.includes('sc_match_stats_finish')) {
        rateFinish = JSON.parse(init.body)
        return new Response('0', { status: 200 })
      }
      throw new Error('unexpected url')
    },
  })
  const res429 = await h429(req())
  assert.equal(res429.status, 200)
  assert.equal(apiCalls, 1, '429 must stop loop immediately')
  assert.equal(rateFinish.p_error, 'rate_limited')
  assert.equal(rateFinish.p_remaining, 0)
  assert.equal(rateFinish.p_missing_fids, null)
  assert.equal(rateFinish.p_no_coverage_fids, null)

  // 5. Half-time empty response records no_coverage=1 without error.
  let halfClaimed = false
  let halfFinish = null
  const hHalf = loadWorker({
    fetchImpl: async (url, init) => {
      if (url.includes('sc_match_stats_claim')) {
        if (halfClaimed) return new Response('null', { status: 200 })
        halfClaimed = true
        return Response.json({ claim: 'c-3', kind: 'half', items: [{ fid: 301, h: 7, a: 8, status: 'FT', elapsed: 90 }] })
      }
      if (url.includes('api-sports.io')) {
        assert.ok(url.includes('half=true'))
        return Response.json({ errors: {}, response: [] }, { headers: { 'x-ratelimit-requests-remaining': '2000' } })
      }
      if (url.includes('sc_match_stats_finish')) {
        halfFinish = JSON.parse(init.body)
        return new Response('0', { status: 200 })
      }
      throw new Error('unexpected url')
    },
  })
  assert.deepEqual(await (await hHalf(req())).json(), { attempted: 1, saved: 0, missing: 0, no_coverage: 1 })
  assert.equal(halfFinish.p_error, null)
  assert.equal(halfFinish.p_missing_fids, null)
  assert.deepEqual(halfFinish.p_no_coverage_fids, [301])

  // 6. State-machine invariants: recovery resets failures, error preserves payload, failures>=3 halts auto-retry, FT freezes final=true.
  const kick = '2026-12-26T14:00:00Z'
  let job = { payload: null, fetched_at: null, provider_status: null, final: false, state: 'waiting', failures: 0, next_at: 0 }
  job = finishJob(job, { item: null, error: null, currentStatus: 'FT', kickIso: kick, nowIso: '2026-12-26T16:00:00Z' })
  assert.equal(job.state, 'unavailable')
  assert.equal(job.failures, 1)
  job = finishJob(job, { item: null, error: 'provider_error', currentStatus: 'FT', kickIso: kick, nowIso: '2026-12-26T16:10:00Z' })
  assert.equal(job.state, 'retry')
  assert.equal(job.failures, 2)
  job = finishJob(job, { item: null, error: 'rate_limited', currentStatus: 'FT', kickIso: kick, nowIso: '2026-12-26T16:13:00Z' })
  assert.equal(job.failures, 3)
  assert.equal(isAutoRetryEligible(job, { status: 'FT', kick }, '2026-12-26T16:20:00Z'), false, 'failures>=3 must halt auto-retries')

  // Delayed recovery succeeds and resets failures to 0; second confirmation >150m after kick freezes final=true.
  const savedPayload = { teams: statsPayload(1, 2) }
  job = finishJob(job, { item: { status: 'FT', payload: savedPayload }, error: null, currentStatus: 'FT', kickIso: kick, nowIso: '2026-12-26T16:40:00Z' })
  assert.equal(job.state, 'ready')
  assert.equal(job.failures, 0)
  assert.equal(job.final, true)
  assert.equal(job.next_at, Infinity)
  // Follow-up error must NEVER wipe existing saved payload.
  const afterErr = finishJob(job, { item: null, error: 'provider_error', currentStatus: 'FT', kickIso: kick, nowIso: '2026-12-26T17:00:00Z' })
  assert.deepEqual(afterErr.payload, savedPayload)

  console.log('match-stats-worker: ok (503 vs 403, mixed saved/no_coverage/missing, 429 stop, half, bounded retries, final freeze)')
}

run().catch(err => { console.error(err); process.exit(1) })
