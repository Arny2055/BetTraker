// Offline behavioral tests for Issue #31 (T7): R2 archive/restore round-trip, idempotency,
// SHA-256 / size / path / UTF-8 integrity rejection, capacity guard, maintenance error tracking,
// and synthetic capacity/age alerting classification. Zero production access.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

const VALID_TOKEN = 't'.repeat(72)
const VALID_ENDPOINT = 'https://' + 'a'.repeat(32) + '.r2.cloudflarestorage.com'
const VALID_BUCKET = 'betags-historicos'
const VALID_UUID = '11111111-2222-3333-4444-555555555555'

function createMockDb(state) {
  const db = async (strings, ...vals) => {
    const q = strings.join('?').replace(/\s+/g, ' ').trim().toLowerCase()
    state.queries.push(q)
    if (q.includes('from vault.decrypted_secrets')) {
      return vals[0] === VALID_TOKEN ? [{ '?column?': 1 }] : []
    }
    if (q.includes('from scanner.r2_next_unarchived_hour()')) {
      return state.nextHour ? [{ t: new Date(state.nextHour) }] : []
    }
    if (q.includes('from scanner.market_history h where observed>=')) {
      const payload = JSON.stringify(state.sourceRows)
      return [{ n: state.sourceRows.length, payload }]
    }
    if (q.includes('insert into scanner.r2_registry')) {
      const [hour_utc, object_path, row_count, raw_bytes, gzip_bytes, sha256] = vals
      if (!state.registry.has(hour_utc)) {
        state.registry.set(hour_utc, { hour_utc, object_path, row_count, raw_bytes, gzip_bytes, sha256, packed_at: new Date(), evicted_at: null })
      }
      return []
    }
    if (q.includes('select hour_utc,object_path,row_count,raw_bytes,gzip_bytes,sha256 from scanner.r2_registry')) {
      const hour = vals[0]
      const probe = vals[1]
      const evict = vals[2]
      const row = state.registry.get(hour)
      if (!row || !row.packed_at) return []
      if (!probe && !evict && !row.evicted_at) return []
      return [row]
    }
    if (q.includes('select scanner.r2_evict_verified(')) {
      state.evictCalls.push({ hour: vals[0], payload: vals[1] })
      const row = state.registry.get(vals[0])
      if (row) row.evicted_at = new Date()
      return [{ n: row ? row.row_count : 0 }]
    }
    if (q.includes('select scanner.r2_restore_market(')) {
      if (state.throwCapacityGuard) throw new Error('capacity guard exceeded')
      state.restoreCalls.push({ hour: vals[0], payload: vals[1], probe: vals[2] })
      return [{ n: state.registry.get(vals[0])?.row_count || 0 }]
    }
    if (q.includes('update scanner.r2_maintenance_health set last_attempt=')) {
      state.health.last_attempt = new Date()
      return []
    }
    if (q.includes('update scanner.r2_maintenance_health set last_success=')) {
      state.health.last_success = new Date()
      state.health.last_error = null
      state.health.evicted_rows += vals[0]
      state.health.successful_runs += 1
      return []
    }
    if (q.includes('update scanner.r2_maintenance_health set last_failure=')) {
      state.health.last_failure = new Date()
      state.health.last_error = vals[0]
      return []
    }
    if (q.includes('from scanner.r2_registry where packed_at is not null and evicted_at is null and last_kick<')) {
      return [...state.registry.values()]
        .filter(r => r.packed_at && !r.evicted_at)
        .map(r => ({ hour_utc: new Date(r.hour_utc) }))
    }
    if (q.includes('from scanner.r2_registry where packed_at is not null and evicted_at is null order by')) {
      const first = [...state.registry.values()].find(r => r.packed_at && !r.evicted_at)
      return first ? [{ hour_utc: new Date(first.hour_utc) }] : []
    }
    throw new Error('Unhandled mock SQL: ' + q)
  }
  return db
}

function loadEdge(rel, { db, r2Store, fetchOverride }) {
  let handler = null
  const js = stripTypeScriptTypes(read(rel).replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
  class FakeAwsClient {
    async fetch(url, init = {}) {
      if (fetchOverride) return fetchOverride(url, init)
      const prefix = `${VALID_ENDPOINT}/${VALID_BUCKET}/`
      assert.ok(url.startsWith(prefix), `Unexpected R2 URL: ${url}`)
      const key = url.slice(prefix.length)
      if (init.method === 'PUT') {
        r2Store.set(key, new Uint8Array(init.body))
        return new Response('', { status: 200 })
      }
      if (init.method === 'GET') {
        if (!r2Store.has(key)) return new Response('<Error><Code>NoSuchKey</Code></Error>', { status: 404 })
        return new Response(r2Store.get(key), { status: 200, headers: { 'content-type': 'application/gzip' } })
      }
      throw new Error('Unexpected method: ' + init.method)
    }
  }
  const envMap = {
    SUPABASE_URL: 'https://example.supabase.co',
    SUPABASE_ANON_KEY: 'anon-test',
    SUPABASE_DB_URL: 'postgres://unused',
    R2_BUCKET: VALID_BUCKET,
    R2_ENDPOINT: VALID_ENDPOINT,
    R2_ACCESS_KEY_ID: 'key-id',
    R2_SECRET_ACCESS_KEY: 'secret-key',
  }
  const ctx = vm.createContext({
    Deno: { env: { get: k => envMap[k] || '' }, serve: fn => { handler = fn } },
    postgres: () => db,
    AwsClient: FakeAwsClient,
    Request, Response, Headers, URL, TextEncoder, TextDecoder, Blob, ReadableStream, CompressionStream, DecompressionStream,
    AbortSignal, Error, Date, crypto, console: { warn: () => {} },
    fetch: fetchOverride || (async () => new Response(JSON.stringify({ pending: 0, hours: [] }), { status: 200 })),
  })
  vm.runInContext(js, ctx, { filename: rel })
  assert.equal(typeof handler, 'function')
  return handler
}

function classifyCapacity({ dbBytes, oldestEligibleEvictAgeH, hoursSinceMaintOk, maintErrorPresent }) {
  let band = 'healthy'
  if (dbBytes >= 450000000) band = 'guard_block_restore'
  else if (dbBytes >= 430000000) band = 'emergency_trim_book_prices'
  else if (dbBytes >= 380000000) band = 'pressure_hot_8d'
  else if (dbBytes >= 320000000) band = 'warn_monitor_proposed'
  const alerts = []
  if (oldestEligibleEvictAgeH > 24) alerts.push('eviction_backlog_stale')
  if (hoursSinceMaintOk > 6 || maintErrorPresent) alerts.push('maintenance_unhealthy')
  return { band, alerts }
}

async function run() {
  // 1. Validate diagnostic SQL file exists and is strictly read-only.
  const diagSql = read('docs/capacity-and-recovery.sql')
  assert.ok(!/\b(insert|update|delete|drop|alter|truncate|create|grant|revoke)\b/i.test(diagSql), 'capacity-and-recovery.sql must be read-only')
  assert.ok(diagSql.includes('pg_indexes_size') && diagSql.includes('reltoastrelid'), 'SQL must separate heap, TOAST, and indexes')

  const hour = '2026-12-01T12:00:00.000Z'
  const state = {
    queries: [],
    nextHour: hour,
    sourceRows: [
      { observed: hour, fid: 1001, kick: '2026-12-01T15:00:00Z', market: '1', model: 'geo', price: 2.15 },
      { observed: hour, fid: 1002, kick: '2026-12-01T15:00:00Z', market: 'O', model: 'geo', price: 1.92 },
    ],
    registry: new Map(),
    evictCalls: [],
    restoreCalls: [],
    throwCapacityGuard: false,
    health: { last_attempt: null, last_success: null, last_failure: null, last_error: null, evicted_rows: 0, successful_runs: 0 },
  }
  const r2Store = new Map()
  const db = createMockDb(state)
  const archive = loadEdge('supabase/functions/betags-r2-archive/index.ts', { db, r2Store })

  // 2. Unauthorized archive call -> 403.
  const badAuth = await archive(new Request('https://fn.test/', { method: 'POST', body: JSON.stringify({ test: false }) }))
  assert.equal(badAuth.status, 403)

  // 3. Archive round-trip (real gzip + SHA-256 + PUT + GET verify + registry).
  const res1 = await archive(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ test: false }),
  }))
  assert.equal(res1.status, 200)
  // Loop runs 6x in archive handler; idempotent on same hour -> 1 registry entry and 1 R2 object.
  assert.equal(state.registry.size, 1, 'archiving same hour repeatedly must be idempotent in registry')
  assert.equal(r2Store.size, 1, 'archiving same hour repeatedly must keep a single deterministic object path')
  const reg = state.registry.get(hour)
  assert.ok(/^market\/v1\/2026-12-01T12-[a-f0-9]{64}\.json\.gz$/.test(reg.object_path))
  assert.equal(reg.row_count, 2)

  // 4. Probe restore succeeds before eviction and calls r2_restore_market(probe=true).
  const history = loadEdge('supabase/functions/betags-r2-history/index.ts', { db, r2Store })
  const probeRes = await history(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'probe' }),
  }))
  assert.equal(probeRes.status, 200)
  assert.equal((await probeRes.json()).restored, 2)
  assert.equal(state.restoreCalls.length, 1)
  assert.equal(state.restoreCalls[0].probe, true)

  // 5. Maintenance eviction verifies SHA-256 & gzip before calling r2_evict_verified.
  const maintRes = await history(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'maintenance' }),
  }))
  assert.equal(maintRes.status, 200)
  const maintJson = await maintRes.json()
  assert.equal(maintJson.verified, true)
  assert.equal(maintJson.evictedRows, 2)
  assert.equal(state.evictCalls.length, 1)
  assert.equal(state.health.successful_runs, 1)
  assert.equal(state.health.last_error, null)

  // 6. User restore after eviction (valid plan + Bearer) succeeds and is idempotent across repeats.
  const planFetch = async () => new Response(JSON.stringify({ pending: 1, hours: [hour] }), { status: 200 })
  let planCallCount = 0
  const historyUser = loadEdge('supabase/functions/betags-r2-history/index.ts', {
    db,
    r2Store,
    fetchOverride: async (url, init) => {
      if (url.includes('sc_archive_plan')) {
        planCallCount++
        return planCallCount === 1
          ? new Response(JSON.stringify({ pending: 1, hours: [hour] }), { status: 200 })
          : new Response(JSON.stringify({ pending: 0, hours: [] }), { status: 200 })
      }
      return new Response(r2Store.get(reg.object_path), { status: 200 })
    },
  })
  // Missing Bearer -> 401.
  const unauthUser = await historyUser(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ target: VALID_UUID, first_day: '2026-12-01', last_day: '2026-12-02' }),
  }))
  assert.equal(unauthUser.status, 401)
  const userRes = await historyUser(new Request('https://fn.test/', {
    method: 'POST',
    headers: { authorization: 'Bearer ' + 'x'.repeat(24), 'content-type': 'application/json' },
    body: JSON.stringify({ target: VALID_UUID, first_day: '2026-12-01', last_day: '2026-12-02' }),
  }))
  assert.equal(userRes.status, 200)
  assert.equal((await userRes.json()).ready, true)

  // 7. Capacity guard returns 503 with clear non-partial message.
  state.throwCapacityGuard = true
  const guardHistory = loadEdge('supabase/functions/betags-r2-history/index.ts', {
    db,
    r2Store,
    fetchOverride: async url => url.includes('sc_archive_plan')
      ? planFetch()
      : new Response(r2Store.get(reg.object_path), { status: 200 }),
  })
  const guardRes = await guardHistory(new Request('https://fn.test/', {
    method: 'POST',
    headers: { authorization: 'Bearer ' + 'x'.repeat(24), 'content-type': 'application/json' },
    body: JSON.stringify({ target: VALID_UUID, first_day: '2026-12-01', last_day: '2026-12-02' }),
  }))
  assert.equal(guardRes.status, 503)
  assert.ok((await guardRes.json()).message.includes('espacio temporal'))
  state.throwCapacityGuard = false

  // 8. Integrity negative tests: tampered SHA-256, truncated gzip, invalid manifest path, invalid UTF-8.
  const origBytes = new Uint8Array(r2Store.get(reg.object_path))
  // 8a. Corrupt last byte of gzip (fails gzip/size/sha256).
  const evictBefore = state.evictCalls.length
  const restoreBefore = state.restoreCalls.length
  const badStore = new Map([[reg.object_path, origBytes.slice(0, origBytes.length - 2)]])
  const badHist = loadEdge('supabase/functions/betags-r2-history/index.ts', { db, r2Store: badStore })
  reg.evicted_at = null // make eligible again for maintenance
  const badMaint = await badHist(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'maintenance' }),
  }))
  assert.equal(badMaint.status, 503)
  assert.equal(state.evictCalls.length, evictBefore, 'corrupt archive must NEVER trigger r2_evict_verified')
  assert.equal(state.health.last_error, 'maintenance', 'maintenance failure stage must be recorded')

  // 8b. SHA-256 mismatch with valid gzip of exact same raw_bytes length.
  const origPayload = JSON.stringify(state.sourceRows)
  const tamperedPayload = origPayload.replace('2.15', '9.99')
  assert.equal(tamperedPayload.length, origPayload.length)
  const tamperedGzip = new Uint8Array(await new Response(
    new Blob([new TextEncoder().encode(tamperedPayload)]).stream().pipeThrough(new CompressionStream('gzip'))
  ).arrayBuffer())
  const regTamper = { ...reg, gzip_bytes: tamperedGzip.byteLength }
  const dbTamper = createMockDb({ ...state, registry: new Map([[hour, regTamper]]) })
  const tamperHist = loadEdge('supabase/functions/betags-r2-history/index.ts', {
    db: dbTamper,
    r2Store: new Map([[reg.object_path, tamperedGzip]]),
  })
  const tamperRes = await tamperHist(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'probe' }),
  }))
  assert.equal(tamperRes.status, 503)
  assert.equal(state.restoreCalls.length, restoreBefore, 'SHA-256 mismatch must NEVER call r2_restore_market')

  // 8c. Path traversal / manifest path mismatch rejected before GET.
  let getCalled = false
  const regBadPath = { ...reg, object_path: 'market/v1/../../../etc/passwd' }
  const badPathHist = loadEdge('supabase/functions/betags-r2-history/index.ts', {
    db: createMockDb({ ...state, registry: new Map([[hour, regBadPath]]) }),
    r2Store,
    fetchOverride: async () => { getCalled = true; return new Response('', { status: 200 }) },
  })
  const badPathRes = await badPathHist(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'probe' }),
  }))
  assert.equal(badPathRes.status, 503)
  assert.equal(getCalled, false, 'invalid manifest path must fail before R2 GET')

  // 8d. Invalid UTF-8 byte sequence (with matching SHA-256 and exact sizes) rejected by fatal TextDecoder.
  const badUtf8Raw = new Uint8Array([0xff, 0xfe, 0xfd])
  const badUtf8Hash = Array.from(new Uint8Array(await crypto.subtle.digest('SHA-256', badUtf8Raw)), x => x.toString(16).padStart(2, '0')).join('')
  const badUtf8Gzip = new Uint8Array(await new Response(
    new Blob([badUtf8Raw]).stream().pipeThrough(new CompressionStream('gzip'))
  ).arrayBuffer())
  const badUtf8Reg = {
    ...reg,
    object_path: `market/v1/2026-12-01T12-${badUtf8Hash}.json.gz`,
    raw_bytes: badUtf8Raw.byteLength,
    gzip_bytes: badUtf8Gzip.byteLength,
    sha256: badUtf8Hash,
  }
  const restoreBeforeUtf8 = state.restoreCalls.length
  const badUtf8Hist = loadEdge('supabase/functions/betags-r2-history/index.ts', {
    db: createMockDb({ ...state, registry: new Map([[hour, badUtf8Reg]]) }),
    r2Store: new Map([[badUtf8Reg.object_path, badUtf8Gzip]]),
  })
  const badUtf8Res = await badUtf8Hist(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-worker': VALID_TOKEN, 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'probe' }),
  }))
  assert.equal(badUtf8Res.status, 503)
  assert.equal(state.restoreCalls.length, restoreBeforeUtf8, 'invalid UTF-8 must NEVER call r2_restore_market')

  // 9. Synthetic capacity & age alert classification checks.
  assert.deepEqual(classifyCapacity({ dbBytes: 260000000, oldestEligibleEvictAgeH: 0, hoursSinceMaintOk: 1, maintErrorPresent: false }), { band: 'healthy', alerts: [] })
  assert.deepEqual(classifyCapacity({ dbBytes: 390000000, oldestEligibleEvictAgeH: 30, hoursSinceMaintOk: 2, maintErrorPresent: false }), { band: 'pressure_hot_8d', alerts: ['eviction_backlog_stale'] })
  assert.deepEqual(classifyCapacity({ dbBytes: 455000000, oldestEligibleEvictAgeH: 2, hoursSinceMaintOk: 8, maintErrorPresent: true }), { band: 'guard_block_restore', alerts: ['maintenance_unhealthy'] })

  console.log('capacity-recovery: ok (round-trip, idempotency, SHA-256/size/path rejection, guard, health tracking, alerts)')
}

run().catch(err => { console.error(err); process.exit(1) })
