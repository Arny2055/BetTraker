// Offline tests for betagspro.com canonical URLs and Edge Function CORS guards.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

// 1. index.html compiles cleanly and uses https://betagspro.com/ for redirect_to.
const html = read('index.html')
const scriptMatch = html.match(/<script[^>]*>([\s\S]*?)<\/script>/)
assert.ok(scriptMatch, 'index.html inline script missing')
new vm.Script(scriptMatch[1], { filename: 'index.html' })
assert.ok(!html.includes('arny2055.github.io'), 'index.html still references arny2055.github.io')
assert.equal((html.match(/https:\/\/betagspro\.com\//g) || []).length, 2, 'expected 2 betagspro.com redirect_to URLs in index.html')

// 2. Non-CORS Edge Functions use https://betagspro.com/ with no arny2055.github.io left.
for (const [rel, expected] of [
  ['supabase/functions/scanner-link/index.ts', "url:'https://betagspro.com/?clave=1'"],
  ['supabase/functions/betags-match-push/index.ts', 'subject:"https://betagspro.com/"'],
  ['supabase/functions/betags-live-paper-push/index.ts', 'subject:"https://betagspro.com/"'],
]) {
  const src = read(rel)
  assert.ok(!src.includes('arny2055.github.io'), `${rel} still references arny2055.github.io`)
  assert.ok(src.includes(expected), `${rel} missing ${expected}`)
}

// 3. Syntax-check all 6 modified Edge Functions with Node TS stripping.
const modifiedFunctions = [
  'supabase/functions/scanner-register/index.ts',
  'supabase/functions/scanner-owner-reset/index.ts',
  'supabase/functions/betags-r2-archive/index.ts',
  'supabase/functions/betags-r2-history/index.ts',
  'supabase/functions/scanner-link/index.ts',
  'supabase/functions/betags-match-push/index.ts',
  'supabase/functions/betags-live-paper-push/index.ts',
]
function toRunnableJs(tsSource) {
  const withoutImports = tsSource.replace(/^import\s+.*$/gm, '')
  return stripTypeScriptTypes(withoutImports, { mode: 'strip' })
}
for (const rel of modifiedFunctions) {
  new vm.Script(toRunnableJs(read(rel)), { filename: rel })
}

// 4. Execute CORS/Origin handler logic for the 3 browser-facing Edge Functions.
function loadHandler(rel) {
  let handler = null
  const js = toRunnableJs(read(rel))
  const fakeDb = () => Promise.resolve([])
  fakeDb.rpc = async () => ({ data: null, error: null })
  fakeDb.auth = { admin: { createUser: async () => ({ data: {}, error: null }), updateUserById: async () => ({ data: {}, error: null }) } }
  const ctx = vm.createContext({
    Deno: {
      env: { get: k => ({ SUPABASE_URL: 'https://example.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'test-key', SUPABASE_DB_URL: 'postgres://test' }[k] || '') },
      serve: fn => { handler = fn },
    },
    createClient: () => fakeDb,
    postgres: () => fakeDb,
    AwsClient: class {},
    Request, Response, Headers, URL, TextEncoder, TextDecoder, Blob, ReadableStream, CompressionStream, DecompressionStream,
    AbortSignal, crypto, console, fetch: async () => new Response('{}', { status: 401 }),
    setTimeout, clearTimeout,
  })
  vm.runInContext(js, ctx, { filename: rel })
  assert.equal(typeof handler, 'function', `${rel} did not register Deno.serve handler`)
  return handler
}

async function run() {
  const allowed = ['https://betagspro.com', 'https://www.betagspro.com', 'https://arny2055.github.io']
  const strictFns = [
    ['supabase/functions/scanner-register/index.ts', 'origin'],
    ['supabase/functions/scanner-owner-reset/index.ts', 'denied'],
  ]

  for (const [rel, rejectCode] of strictFns) {
    const handler = loadHandler(rel)
    for (const o of allowed) {
      const res = await handler(new Request('https://fn.test/', { method: 'OPTIONS', headers: { origin: o } }))
      assert.equal(res.status, 204, `${rel} OPTIONS failed for ${o}`)
      assert.equal(res.headers.get('access-control-allow-origin'), o, `${rel} wrong ACAO for ${o}`)
      assert.equal(res.headers.get('vary'), 'Origin', `${rel} missing Vary: Origin`)
    }
    for (const badOrigin of ['https://evil.example', '']) {
      const headers = badOrigin ? { origin: badOrigin } : {}
      const res = await handler(new Request('https://fn.test/', { method: 'POST', headers }))
      assert.equal(res.status, 403, `${rel} should reject origin=${badOrigin || '<empty>'}`)
      const body = await res.json()
      assert.equal(body.code, rejectCode, `${rel} unexpected reject code`)
      assert.equal(res.headers.get('access-control-allow-origin'), 'https://betagspro.com', `${rel} must not reflect ${badOrigin}`)
      assert.equal(res.headers.get('vary'), 'Origin', `${rel} missing Vary: Origin on 403`)
    }
  }

  const r2Handler = loadHandler('supabase/functions/betags-r2-history/index.ts')
  for (const o of allowed) {
    const res = await r2Handler(new Request('https://fn.test/', { method: 'OPTIONS', headers: { origin: o } }))
    assert.equal(res.status, 204, `betags-r2-history OPTIONS failed for ${o}`)
    assert.equal(res.headers.get('access-control-allow-origin'), o, `betags-r2-history wrong ACAO for ${o}`)
    assert.equal(res.headers.get('vary'), 'Origin', 'betags-r2-history missing Vary: Origin')
  }
  // Evil origin must never be reflected in ACAO.
  const evilRes = await r2Handler(new Request('https://fn.test/', { method: 'OPTIONS', headers: { origin: 'https://evil.example' } }))
  assert.equal(evilRes.headers.get('access-control-allow-origin'), 'https://betagspro.com', 'betags-r2-history must not reflect evil origin')
  assert.equal(evilRes.headers.get('vary'), 'Origin')
  // Origin-less pg_cron probe/maintenance must bypass Origin checks and reach request handling.
  const cronRes = await r2Handler(new Request('https://fn.test/', {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ mode: 'probe' }),
  }))
  assert.equal(cronRes.status, 403, 'betags-r2-history probe without worker token should fail at probe_auth')
  assert.equal((await cronRes.json()).message, 'Acceso denegado.')
  assert.equal(cronRes.headers.get('access-control-allow-origin'), 'https://betagspro.com')

  const getRes = await r2Handler(new Request('https://fn.test/', { method: 'GET' }))
  assert.equal(getRes.status, 405, 'betags-r2-history GET without Origin should reach method check')

  console.log('PASS: betagspro.com canonical URLs, TS syntax (7 functions), CORS allowlist, evil origin blocking, and Origin-less pg_cron flow.')
}

run().catch(err => {
  console.error(err)
  process.exit(1)
})
