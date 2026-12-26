// Offline tests for isolated historical backfill migrations and betags-backfill Edge Function.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

// 1. Validate isolated migrations: RLS enabled, grants revoked, no mutations on production tables.
const migV1Path = 'supabase/migrations/20261226040851_betags_historical_backfill_v1.sql'
const mig2025Path = 'supabase/migrations/20261226104744_betags_historical_backfill_2025_complete.sql'
const migV1 = read(migV1Path)
const mig2025 = read(mig2025Path)
const migV1Lower = migV1.toLowerCase()
const mig2025Lower = mig2025.toLowerCase()

const isolatedTables = [
  'scanner.historical_odds_backfill_queue',
  'scanner.historical_odds_backfill',
  'scanner.prev_season_fixtures_queue',
  'scanner.prev_season_fixtures',
]
for (const tbl of isolatedTables) {
  assert.ok(migV1Lower.includes(`alter table ${tbl} enable row level security`), `RLS missing for ${tbl}`)
  assert.ok(migV1Lower.includes(tbl), `Table missing in v1 migration: ${tbl}`)
}
assert.ok(
  /revoke all on [\s\S]*from public, anon, authenticated/i.test(migV1),
  'v1 migration must revoke table privileges from public, anon, authenticated'
)
for (const fn of ['public.bf_claim(text,text,integer)', 'public.bf_save_odds(text,integer,text,text,jsonb)', 'public.bf_save_fixtures(text,integer,integer,text,text,jsonb)']) {
  assert.ok(migV1Lower.includes(`revoke all on function`) && migV1Lower.includes(fn), `Missing revoke on ${fn}`)
  assert.ok(migV1Lower.includes(`grant execute on function`) && migV1Lower.includes(fn), `Missing service_role grant on ${fn}`)
}
assert.ok(mig2025Lower.includes('select id, 2025 from public.sc_leagues where active and season > 2026'), '2025 completion migration missing season > 2026 insert')

const prodTables = ['sc_picks', 'market_history', 'odds_checks', 'sc_games', 'sc_bots']
for (const [name, sql] of [[migV1Path, migV1Lower], [mig2025Path, mig2025Lower]]) {
  for (const pt of prodTables) {
    const mutRe = new RegExp(`\\b(alter\\s+table|update|delete\\s+from|insert\\s+into)\\s+(?:public\\.|scanner\\.)?${pt}\\b`, 'i')
    assert.ok(!mutRe.test(sql), `${name} must not mutate production table ${pt}`)
  }
}

// 2. Compile and load supabase/functions/betags-backfill/index.ts.
const fnPath = 'supabase/functions/betags-backfill/index.ts'
const fnJs = stripTypeScriptTypes(read(fnPath).replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
new vm.Script(fnJs, { filename: fnPath })

function loadBackfill({ rpcHandler, fetchHandler }) {
  let handler = null
  const fakeDb = { rpc: rpcHandler }
  const ctx = vm.createContext({
    Deno: {
      env: {
        get: k => ({
          SUPABASE_URL: 'https://example.supabase.co',
          SUPABASE_SERVICE_ROLE_KEY: 'test-service-role',
          API_FOOTBALL_KEY: 'test-api-key',
        }[k] || ''),
      },
      serve: fn => { handler = fn },
    },
    createClient: () => fakeDb,
    Request, Response, Headers, URL, AbortSignal, console,
    fetch: fetchHandler,
    setTimeout: fn => { queueMicrotask(fn); return 0 },
    clearTimeout: () => {},
  })
  vm.runInContext(fnJs, ctx, { filename: fnPath })
  assert.equal(typeof handler, 'function', `${fnPath} did not register Deno.serve handler`)
  return handler
}

function jsonRes(body, status = 200, headers = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json', 'x-ratelimit-requests-remaining': '5000', ...headers },
  })
}

async function run() {
  // 3. Auth checks: missing header and rejected claim return 403.
  const authDenied = loadBackfill({
    rpcHandler: async () => ({ data: null, error: { message: 'denied' } }),
    fetchHandler: async () => { throw new Error('fetch must not run on denied request') },
  })
  const noHdr = await authDenied(new Request('https://fn.test/', { method: 'POST', body: '{}' }))
  assert.equal(noHdr.status, 403, 'missing x-backfill header must return 403')
  const badTok = await authDenied(new Request('https://fn.test/', { method: 'POST', headers: { 'x-backfill': 'wrong' }, body: '{}' }))
  assert.equal(badTok.status, 403, 'bf_claim error must return 403')

  // 4. Odds pagination (2 pages), all 7 markets, per-book max, earliest provider_at, ignores <=1 & wrong fixture, empty response.
  const savedOdds = []
  const oddsUrls = []
  const oddsHandler = loadBackfill({
    rpcHandler: async (name, args) => {
      if (name === 'bf_claim') {
        assert.equal(args.p_kind, 'odds')
        return { data: [{ fid: 1001 }, { fid: 1002 }], error: null }
      }
      if (name === 'bf_save_odds') {
        savedOdds.push(JSON.parse(JSON.stringify(args)))
        return { data: null, error: null }
      }
      throw new Error(`unexpected rpc ${name}`)
    },
    fetchHandler: async url => {
      oddsUrls.push(String(url))
      if (String(url).includes('fixture=1001&page=1')) {
        return jsonRes({
          errors: {},
          paging: { current: 1, total: 2 },
          response: [
            {
              fixture: { id: 9999 }, // mismatched fixture must be ignored
              update: '2026-12-19T01:00:00+00:00',
              bookmakers: [{ name: 'WrongBook', bets: [{ id: 1, values: [{ value: 'Home', odd: '9.99' }] }] }],
            },
            {
              fixture: { id: 1001 },
              update: '2026-12-19T05:00:00+00:00',
              bookmakers: [{
                name: 'BookA',
                bets: [
                  { id: 1, values: [{ value: 'Home', odd: '2.00' }, { value: 'Home', odd: '2.10' }, { value: 'Draw', odd: '3.20' }, { value: 'Away', odd: '0.95' }] },
                  { id: 5, values: [{ value: 'Over 2.5', odd: '1.85' }, { value: 'Under 2.5', odd: '1.00' }] },
                ],
              }],
            },
          ],
        })
      }
      if (String(url).includes('fixture=1001&page=2')) {
        return jsonRes({
          errors: {},
          paging: { current: 2, total: 2 },
          response: [{
            fixture: { id: 1001 },
            update: '2026-12-19T03:30:00Z',
            bookmakers: [
              {
                name: 'BookA',
                bets: [{ id: 1, values: [{ value: 'Away', odd: '3.50' }] }],
              },
              {
                name: 'BookB',
                bets: [
                  { id: 1, values: [{ value: 'Home', odd: '2.15' }] },
                  { id: 5, values: [{ value: 'Under 2.5', odd: '1.98' }] },
                  { id: 8, values: [{ value: 'Yes', odd: '1.77' }, { value: 'No', odd: '2.05' }] },
                ],
              },
            ],
          }],
        })
      }
      if (String(url).includes('fixture=1002&page=1')) {
        return jsonRes({ errors: {}, paging: { current: 1, total: 1 }, response: [] })
      }
      throw new Error(`unexpected url ${url}`)
    },
  })
  const oddsRes = await oddsHandler(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-backfill': 'tok', 'content-type': 'application/json' },
    body: JSON.stringify({ kind: 'odds', n: 2 }),
  }))
  assert.equal(oddsRes.status, 200)
  const oddsOut = await oddsRes.json()
  assert.deepEqual({ done: oddsOut.done, empty: oddsOut.empty, error: oddsOut.error }, { done: 1, empty: 1, error: 0 })
  assert.equal(oddsUrls.length, 3, 'expected 2 pages for fid=1001 and 1 page for fid=1002')
  assert.equal(savedOdds.length, 2)

  const s1 = savedOdds.find(x => x.p_fid === 1001)
  assert.equal(s1.p_state, 'done')
  assert.deepEqual(s1.p_data.markets, { '1': 2.15, X: 3.2, '2': 3.5, O: 1.85, U: 1.98, Y: 1.77, N: 2.05 })
  assert.deepEqual(s1.p_data.books.BookA, { '1': 2.1, X: 3.2, '2': 3.5, O: 1.85 })
  assert.deepEqual(s1.p_data.books.BookB, { '1': 2.15, U: 1.98, Y: 1.77, N: 2.05 })
  assert.equal(s1.p_data.books.WrongBook, undefined)
  assert.equal(s1.p_data.provider_at, '2026-12-19T03:30:00.000Z')

  const s2 = savedOdds.find(x => x.p_fid === 1002)
  assert.equal(s2.p_state, 'empty')
  assert.equal(s2.p_data, null)

  // 5. Fixtures parsing: league filter, dedupe fixture.id, AET/PEN fulltime-null rule, empty league response.
  const savedFx = []
  const fxHandler = loadBackfill({
    rpcHandler: async (name, args) => {
      if (name === 'bf_claim') {
        assert.equal(args.p_kind, 'fixtures')
        return { data: [{ lid: 98, season: 2025 }, { lid: 582, season: 2025 }], error: null }
      }
      if (name === 'bf_save_fixtures') {
        savedFx.push(JSON.parse(JSON.stringify(args)))
        return { data: args.p_rows ? args.p_rows.length : 0, error: null }
      }
      throw new Error(`unexpected rpc ${name}`)
    },
    fetchHandler: async url => {
      if (String(url).includes('fixtures?league=98&season=2025')) {
        return jsonRes({
          errors: {},
          response: [
            {
              fixture: { id: 501, date: '2025-05-01T10:00:00+00:00', status: { short: 'FT' } },
              league: { id: 98 },
              teams: { home: { id: 1, name: 'Team A' }, away: { id: 2, name: 'Team B' } },
              goals: { home: 2, away: 1 },
              score: { fulltime: { home: 2, away: 1 } },
            },
            {
              fixture: { id: 501, date: '2025-05-01T10:00:00+00:00', status: { short: 'FT' } }, // duplicate id
              league: { id: 98 },
              teams: { home: { id: 1, name: 'Team A' }, away: { id: 2, name: 'Team B' } },
              goals: { home: 2, away: 1 },
              score: { fulltime: { home: 2, away: 1 } },
            },
            {
              fixture: { id: 502, date: '2025-06-01T10:00:00+00:00', status: { short: 'PEN' } },
              league: { id: 98 },
              teams: { home: { id: 3, name: 'Team C' }, away: { id: 4, name: 'Team D' } },
              goals: { home: 1, away: 1 },
              score: { fulltime: { home: null, away: null } }, // PEN without fulltime -> null hg/ag
            },
            {
              fixture: { id: 503, date: '2025-06-02T10:00:00+00:00', status: { short: 'AET' } },
              league: { id: 98 },
              teams: { home: { id: 5, name: 'Team E' }, away: { id: 6, name: 'Team F' } },
              goals: { home: 3, away: 2 },
              score: { fulltime: { home: 1, away: 1 } }, // AET with fulltime -> use fulltime
            },
            {
              fixture: { id: 504, date: '2025-06-03T10:00:00+00:00', status: { short: 'FT' } },
              league: { id: 999 }, // wrong league must be skipped
              teams: { home: { id: 7, name: 'X' }, away: { id: 8, name: 'Y' } },
              goals: { home: 0, away: 0 },
              score: { fulltime: { home: 0, away: 0 } },
            },
          ],
        })
      }
      if (String(url).includes('fixtures?league=582&season=2025')) {
        return jsonRes({ errors: {}, response: [] })
      }
      throw new Error(`unexpected url ${url}`)
    },
  })
  const fxRes = await fxHandler(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'x-backfill': 'tok', 'content-type': 'application/json' },
    body: JSON.stringify({ kind: 'fixtures', n: 2 }),
  }))
  assert.equal(fxRes.status, 200)
  const fxOut = await fxRes.json()
  assert.deepEqual({ done: fxOut.done, empty: fxOut.empty, error: fxOut.error, rows: fxOut.rows }, { done: 1, empty: 1, error: 0, rows: 3 })

  const f98 = savedFx.find(x => x.p_lid === 98)
  assert.equal(f98.p_state, 'done')
  assert.equal(f98.p_rows.length, 3)
  assert.deepEqual(f98.p_rows.find(r => r.id === 501), { id: 501, kick: '2025-05-01T10:00:00+00:00', status: 'FT', h: 1, a: 2, home: 'Team A', away: 'Team B', hg: 2, ag: 1 })
  assert.equal(f98.p_rows.find(r => r.id === 502).hg, null)
  assert.equal(f98.p_rows.find(r => r.id === 502).ag, null)
  assert.equal(f98.p_rows.find(r => r.id === 503).hg, 1)
  assert.equal(f98.p_rows.find(r => r.id === 503).ag, 1)

  const f582 = savedFx.find(x => x.p_lid === 582)
  assert.equal(f582.p_state, 'empty')
  assert.equal(f582.p_rows, null)

  console.log('historical-backfill: ok')
}

run().catch(err => { console.error(err); process.exit(1) })
