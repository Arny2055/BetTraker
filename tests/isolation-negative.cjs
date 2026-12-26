// Offline negative isolation and authorization tests (Issue #33 / T9).
// Uses ONLY synthetic identities and zero production access. Never alters real permissions or RLS.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

// Synthetic-only UUIDs (never real accounts).
const OWNER_ID = '00000000-0000-4000-8000-000000000001'
const USER_VIP = '00000000-0000-4000-8000-000000000002'
const USER_BASIC = '00000000-0000-4000-8000-000000000003'
const FEATURES = ['vip', 'consensus', 'frequency', 'league_profit', 'comparisons', 'yield_filter', 'league_mutes']

// 1. Static SQL authorization invariants (no real UUIDs asserted).
const vipSql = read('supabase/migrations/20261220154438_betags_vip_account_permissions_v1.sql').toLowerCase()
assert.ok(vipSql.includes('alter table scanner.account_access enable row level security;'))
assert.ok(vipSql.includes('revoke all on scanner.account_access from public,anon,authenticated;'))
assert.ok(vipSql.includes('if target is null or target=who'))
assert.ok(vipSql.includes('if expected_revision is distinct from current_revision then raise exception'))
assert.ok(vipSql.includes('when scanner.has_access(account_id,\'vip\') then 10 else 2'))
assert.ok(vipSql.includes('create trigger zz_vip_bot_guard before insert or update on public.sc_bots'))

const statsSql = read('supabase/migrations/20261219190141_scanner_live_match_statistics.sql').toLowerCase()
for (const tbl of ['scanner.match_stat_jobs', 'scanner.match_stat_calls', 'scanner.match_stat_viewers']) {
  assert.ok(statsSql.includes(`alter table ${tbl} enable row level security;`), `missing RLS on ${tbl}`)
}
assert.ok(statsSql.includes('revoke all on scanner.match_stat_jobs,scanner.match_stat_calls,scanner.match_stat_viewers from public,anon,authenticated;'))
assert.ok(statsSql.includes('revoke all on function public.sc_match_stats_claim(text) from public,anon,authenticated;'))
assert.ok(statsSql.includes('revoke all on function public.sc_match_stats_finish(text,uuid,jsonb,text,integer) from public,anon,authenticated;'))
assert.ok(statsSql.includes('grant execute on function public.sc_match_stats_claim(text) to service_role;'))
assert.ok(statsSql.includes('grant execute on function public.sc_match_stats_finish(text,uuid,jsonb,text,integer) to service_role;'))

// 2. Synthetic permission & cross-account state-isolation model mirroring SQL invariants.
function createAuthModel() {
  const access = new Map()
  const bots = new Map()
  const hasAccess = (uid, feature) => {
    if (!uid || !FEATURES.includes(feature)) return false
    if (uid === OWNER_ID) return true
    return Boolean(access.get(uid)?.[feature])
  }
  const botCap = uid => uid === OWNER_ID ? 50 : hasAccess(uid, 'vip') ? 10 : 2
  const botAccessOk = (uid, bot) =>
    (bot.model !== 'consensus_v1' || hasAccess(uid, 'consensus')) &&
    (!['frequency_pure_v1', 'frequency_bayes_v1'].includes(bot.model) || hasAccess(uid, 'frequency')) &&
    (!bot.auto_mute || hasAccess(uid, 'yield_filter')) &&
    (!bot.muted_leagues?.length || hasAccess(uid, 'league_mutes'))

  return {
    setPermissions(actor, target, expectedRev, perms) {
      if (actor !== OWNER_ID) throw new Error('insufficient_privilege')
      if (!target || target === actor) throw new Error('cannot_modify_target')
      if (!perms || typeof perms !== 'object' || Object.keys(perms).length !== FEATURES.length) {
        throw new Error('invalid_permissions')
      }
      for (const k of FEATURES) {
        if (typeof perms[k] !== 'boolean') throw new Error('invalid_permission_type')
      }
      const cur = access.get(target)?.revision || 0
      if (expectedRev !== cur) throw new Error('stale_revision')
      access.set(target, { ...perms, revision: cur + 1 })
      // Mirror automatic pause on revocation / cap drop.
      const activeIds = [...bots.values()].filter(b => b.owner === target && b.active)
      const overCap = activeIds.length > botCap(target)
      for (const b of activeIds) {
        if (!botAccessOk(target, b) || overCap) b.active = false
      }
    },
    upsertBot(actor, bot) {
      if (!actor) throw new Error('unauthenticated')
      if (bot.owner !== actor) throw new Error('cross_account_denied')
      const existing = bots.get(bot.id)
      if (existing && existing.owner !== actor) throw new Error('cross_account_denied')
      if (bot.active && !botAccessOk(actor, bot)) throw new Error('feature_denied')
      const otherActive = [...bots.values()].filter(b => b.owner === actor && b.active && b.id !== bot.id).length
      if (bot.active && otherActive >= botCap(actor)) throw new Error('cap_exceeded')
      bots.set(bot.id, { ...bot })
    },
    getBot: id => bots.get(id),
    botCap,
    hasAccess,
  }
}

const model = createAuthModel()
const fullFalse = Object.fromEntries(FEATURES.map(k => [k, false]))
// Non-owner and anon denied from admin RPC.
assert.throws(() => model.setPermissions(null, USER_BASIC, 0, fullFalse), /insufficient_privilege/)
assert.throws(() => model.setPermissions(USER_VIP, USER_BASIC, 0, fullFalse), /insufficient_privilege/)
// Owner cannot target self or pass invalid shape/types.
assert.throws(() => model.setPermissions(OWNER_ID, OWNER_ID, 0, fullFalse), /cannot_modify_target/)
assert.throws(() => model.setPermissions(OWNER_ID, null, 0, fullFalse), /cannot_modify_target/)
assert.throws(() => model.setPermissions(OWNER_ID, USER_BASIC, 0, { vip: true }), /invalid_permissions/)
assert.throws(() => model.setPermissions(OWNER_ID, USER_BASIC, 0, { ...fullFalse, vip: 'yes' }), /invalid_permission_type/)
// Grant VIP only (does NOT leak consensus, frequency, yield_filter, or league_mutes).
model.setPermissions(OWNER_ID, USER_VIP, 0, { ...fullFalse, vip: true })
assert.equal(model.botCap(USER_VIP), 10)
assert.equal(model.hasAccess(USER_VIP, 'consensus'), false)
assert.equal(model.hasAccess(USER_VIP, 'frequency'), false)
assert.equal(model.hasAccess(USER_VIP, 'unknown_feature'), false)
// Stale revision rejected atomically.
assert.throws(() => model.setPermissions(OWNER_ID, USER_VIP, 0, fullFalse), /stale_revision/)
// Cross-account and feature-gate isolation.
model.upsertBot(USER_VIP, { id: 'b1', owner: USER_VIP, model: 'geo_poisson_v1', active: true })
assert.throws(() => model.upsertBot(USER_BASIC, { id: 'b1', owner: USER_BASIC, model: 'geo_poisson_v1', active: true }), /cross_account_denied/)
assert.throws(() => model.upsertBot(USER_BASIC, { id: 'b2', owner: USER_VIP, model: 'geo_poisson_v1', active: true }), /cross_account_denied/)
assert.throws(() => model.upsertBot(USER_VIP, { id: 'b3', owner: USER_VIP, model: 'consensus_v1', active: true }), /feature_denied/)
assert.throws(() => model.upsertBot(USER_BASIC, { id: 'b4', owner: USER_BASIC, model: 'frequency_pure_v1', active: true }), /feature_denied/)
// Basic cap = 2.
model.upsertBot(USER_BASIC, { id: 'c1', owner: USER_BASIC, model: 'geo_poisson_v1', active: true })
model.upsertBot(USER_BASIC, { id: 'c2', owner: USER_BASIC, model: 'geo_poisson_v1', active: true })
assert.throws(() => model.upsertBot(USER_BASIC, { id: 'c3', owner: USER_BASIC, model: 'geo_poisson_v1', active: true }), /cap_exceeded/)
// Revocation pauses previously authorized active bot without deleting it.
model.setPermissions(OWNER_ID, USER_VIP, 1, { ...fullFalse, consensus: true })
model.upsertBot(USER_VIP, { id: 'b_cons', owner: USER_VIP, model: 'consensus_v1', active: true })
model.setPermissions(OWNER_ID, USER_VIP, 2, fullFalse)
assert.equal(model.getBot('b_cons').active, false, 'revoking feature must pause active bot without deleting it')

// 3. Real Edge Function negative auth & origin rejection checks (zero network calls).
function loadEdgeHandler(rel) {
  let handler = null
  const js = stripTypeScriptTypes(read(rel).replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
  const fakeDb = async () => []
  fakeDb.rpc = async () => ({ data: null, error: null })
  fakeDb.auth = { admin: { createUser: async () => ({ data: {}, error: null }), updateUserById: async () => ({ data: {}, error: null }) } }
  const ctx = vm.createContext({
    Deno: {
      env: { get: k => ({ SUPABASE_URL: 'https://example.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'test-key', API_FOOTBALL_KEY: 'api-key', SUPABASE_DB_URL: 'postgres://unused' }[k] || '') },
      serve: fn => { handler = fn },
    },
    createClient: () => fakeDb,
    postgres: () => fakeDb,
    AwsClient: class {},
    Request, Response, Headers, URL, TextEncoder, TextDecoder, Blob, ReadableStream, CompressionStream, DecompressionStream,
    AbortSignal, Error, Date, crypto, console: { warn: () => {} },
    fetch: async () => { throw new Error('network must not be called on denied request') },
  })
  vm.runInContext(js, ctx, { filename: rel })
  assert.equal(typeof handler, 'function')
  return handler
}

async function run() {
  // Internal workers reject missing/wrong tokens with 403 and never touch upstream fetch.
  for (const rel of [
    'supabase/functions/scanner-live-research/index.ts',
    'supabase/functions/scanner-match-stats/index.ts',
    'supabase/functions/betags-r2-archive/index.ts',
  ]) {
    const h = loadEdgeHandler(rel)
    const r = await h(new Request('https://fn.test/', { method: 'POST', headers: { 'content-type': 'application/json' }, body: '{}' }))
    assert.equal(r.status, 403, `${rel} must deny unauthenticated POST with 403`)
  }
  // Browser-facing auth endpoints reject evil/missing Origin without reflecting it.
  for (const rel of ['supabase/functions/scanner-register/index.ts', 'supabase/functions/scanner-owner-reset/index.ts']) {
    const h = loadEdgeHandler(rel)
    const r = await h(new Request('https://fn.test/', { method: 'POST', headers: { origin: 'https://attacker.invalid', 'content-type': 'application/json' }, body: '{}' }))
    assert.equal(r.status, 403, `${rel} must deny untrusted origin`)
    assert.equal(r.headers.get('access-control-allow-origin'), 'https://betagspro.com')
  }
  // R2 history denies missing Bearer on user restore (401), bad x-worker on maintenance (403), and GET (405).
  const r2h = loadEdgeHandler('supabase/functions/betags-r2-history/index.ts')
  assert.equal((await r2h(new Request('https://fn.test/', { method: 'GET' }))).status, 405)
  assert.equal((await r2h(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-worker': 'wrong' },
    body: JSON.stringify({ mode: 'maintenance' }),
  }))).status, 403)
  assert.equal((await r2h(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ target: USER_BASIC, first_day: '2026-12-01', last_day: '2026-12-02' }),
  }))).status, 401)

  // 3b. Post-entry handler rejections (valid header shape, failing authorization lookup -> zero side effects / zero R2 calls).
  // Archive: 72-char wrong x-worker passes length guard, fails Vault lookup -> 403, must NOT query export or R2.
  const archiveQueries = []
  let archiveFetchCalled = false
  const archiveDb = async (strings, ...vals) => {
    const q = strings.join('?').replace(/\s+/g, ' ').trim().toLowerCase()
    archiveQueries.push({ q, valLen: vals[0]?.length })
    if (q.includes('from vault.decrypted_secrets')) return [] // wrong token rejected
    throw new Error('Unexpected query after failed worker auth: ' + q)
  }
  const archH = loadEdgeHandler('supabase/functions/betags-r2-archive/index.ts')
  {
    let handler = null
    const js = stripTypeScriptTypes(read('supabase/functions/betags-r2-archive/index.ts').replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
    const ctx = vm.createContext({
      Deno: { env: { get: () => 'unused' }, serve: fn => { handler = fn } },
      postgres: () => archiveDb,
      AwsClient: class { async fetch() { archiveFetchCalled = true; throw new Error('R2 must not be called') } },
      Request, Response, Headers, URL, TextEncoder, TextDecoder, Blob, ReadableStream, CompressionStream, DecompressionStream,
      AbortSignal, Error, Date, crypto, console: { warn: () => {} },
    })
    vm.runInContext(js, ctx)
    const r = await handler(new Request('https://fn.test/', {
      method: 'POST',
      headers: { 'content-type': 'application/json', 'x-worker': 'z'.repeat(72) },
      body: JSON.stringify({ test: false }),
    }))
    assert.equal(r.status, 403)
    assert.equal(archiveQueries.length, 1)
    assert.ok(archiveQueries[0].q.includes('from vault.decrypted_secrets'))
    assert.equal(archiveFetchCalled, false)
  }

  // R2 history maintenance: 72-char wrong x-worker fails Vault lookup -> 403, must NOT update maintenance health.
  const loadR2Hist = ({ dbImpl, fetchImpl }) => {
    let handler = null
    const js = stripTypeScriptTypes(read('supabase/functions/betags-r2-history/index.ts').replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
    const ctx = vm.createContext({
      Deno: { env: { get: k => ({ SUPABASE_URL: 'https://example.supabase.co', SUPABASE_ANON_KEY: 'anon' }[k] || '') }, serve: fn => { handler = fn } },
      postgres: () => dbImpl,
      AwsClient: class { async fetch() { throw new Error('R2 must not be called on denied request') } },
      Request, Response, Headers, URL, TextEncoder, TextDecoder, Blob, ReadableStream, CompressionStream, DecompressionStream,
      AbortSignal, Error, Date, crypto, console: { warn: () => {} },
      fetch: fetchImpl,
    })
    vm.runInContext(js, ctx)
    return handler
  }
  const maintQueries = []
  const r2MaintDenied = loadR2Hist({
    dbImpl: async strings => {
      const q = strings.join('?').replace(/\s+/g, ' ').trim().toLowerCase()
      maintQueries.push(q)
      if (q.includes('from vault.decrypted_secrets')) return []
      throw new Error('Unexpected DB write after denied maintenance auth: ' + q)
    },
    fetchImpl: async () => { throw new Error('fetch must not run') },
  })
  assert.equal((await r2MaintDenied(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'x-worker': 'w'.repeat(72) },
    body: JSON.stringify({ mode: 'maintenance' }),
  }))).status, 403)
  assert.equal(maintQueries.length, 1)

  // R2 history user restore: valid Bearer shape reaching sc_archive_plan -> 403 (foreign bot) and 401 (expired token), zero DB/R2 effects.
  for (const status of [401, 403]) {
    let planCalled = 0
    const r2UserDenied = loadR2Hist({
      dbImpl: async () => { throw new Error('DB must not run after sc_archive_plan denial') },
      fetchImpl: async url => {
        assert.ok(url.includes('sc_archive_plan'))
        planCalled++
        return new Response('denied', { status })
      },
    })
    const res = await r2UserDenied(new Request('https://fn.test/', {
      method: 'POST',
      headers: { 'content-type': 'application/json', authorization: 'Bearer ' + 'a'.repeat(32) },
      body: JSON.stringify({ target: USER_VIP, first_day: '2026-12-01', last_day: '2026-12-02' }),
    }))
    assert.equal(res.status, status, `sc_archive_plan ${status} must propagate cleanly`)
    assert.equal(planCalled, 1)
  }

  // R2 history malformed UUID rejected with 400 before contacting sc_archive_plan or R2.
  const r2BadReq = loadR2Hist({
    dbImpl: async () => { throw new Error('DB must not run on bad UUID') },
    fetchImpl: async () => { throw new Error('fetch must not run on bad UUID') },
  })
  assert.equal((await r2BadReq(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'content-type': 'application/json', authorization: 'Bearer ' + 'a'.repeat(32) },
    body: JSON.stringify({ target: 'not-a-uuid', first_day: '2026-12-01', last_day: '2026-12-02' }),
  }))).status, 400)

  // Note: real multi-user PostgreSQL/PostgREST RLS behavioral isolation remains BLOCKED on #21/#22 baseline.
  console.log('isolation-negative: ok (static SQL + JS reference spec + early & post-entry Edge handler denials; real PG RLS pending #21)')
}

run().catch(err => { console.error(err); process.exit(1) })
