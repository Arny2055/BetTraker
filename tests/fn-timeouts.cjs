// Offline regression tests for T3 (#17): explicit AbortSignal.timeout on scanner-register and scanner-owner-reset.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const { stripTypeScriptTypes } = require('node:module')

const root = path.join(__dirname, '..')
const read = rel => fs.readFileSync(path.join(root, rel), 'utf8')

function loadFunction(rel, { fetchImpl, rpcImpl, authAdmin = {} }) {
  let handler = null
  let clientOpts = null
  const js = stripTypeScriptTypes(read(rel).replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
  const fakeDb = {
    rpc: rpcImpl || (async () => ({ data: true, error: null })),
    auth: {
      admin: {
        createUser: async () => ({ data: { user: { email_confirmed_at: '2026-12-26T00:00:00Z' } }, error: null }),
        updateUserById: async id => ({ data: { user: { id } }, error: null }),
        ...authAdmin,
      },
    },
  }
  const ctx = vm.createContext({
    Deno: {
      env: { get: k => ({ SUPABASE_URL: 'https://example.supabase.co', SUPABASE_SERVICE_ROLE_KEY: 'test-key' }[k] || '') },
      serve: fn => { handler = fn },
    },
    createClient: (_u, _k, opts) => { clientOpts = opts; return fakeDb },
    Request, Response, Headers, URL, TextEncoder, AbortSignal, Error, crypto,
    fetch: fetchImpl || (async () => new Response('{}', { status: 200 })),
  })
  vm.runInContext(js, ctx, { filename: rel })
  assert.equal(typeof handler, 'function', `${rel} did not register Deno.serve handler`)
  assert.equal(typeof clientOpts?.global?.fetch, 'function', `${rel} must pass global.fetch wrapper to createClient`)
  return { handler, timedFetch: clientOpts.global.fetch }
}

async function run() {
  for (const [rel, body, expectedRetryCode] of [
    ['supabase/functions/scanner-register/index.ts', { email: 'test@example.com', password: 'strong-password-1' }, 'failed'],
    ['supabase/functions/scanner-owner-reset/index.ts', { proof: 'a'.repeat(32), password: 'strong-password-1' }, 'retry'],
  ]) {
    const calls = []
    const { timedFetch } = loadFunction(rel, {
      fetchImpl: async (url, init) => { calls.push({ url, init }); return new Response('{}', { status: 200 }) },
    })

    // Attaches default AbortSignal.timeout when caller does not supply one.
    await timedFetch('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST' })
    assert.equal(calls.length, 1)
    assert.ok(calls[0].init?.signal instanceof AbortSignal, `${rel} must attach AbortSignal when omitted`)

    // Preserves caller-provided AbortSignal.
    const explicit = AbortSignal.timeout(500)
    await timedFetch('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST', signal: explicit })
    assert.equal(calls[1].init.signal, explicit, `${rel} must preserve explicit caller signal`)

    // TimeoutError thrown by underlying RPC maps to HTTP 503 with retryable code (not 400 invalid).
    const { handler } = loadFunction(rel, {
      rpcImpl: async () => {
        const err = new Error('The operation timed out')
        err.name = 'TimeoutError'
        throw err
      },
    })
    const res = await handler(new Request('https://fn.test/', {
      method: 'POST',
      headers: { origin: 'https://betagspro.com', 'content-type': 'application/json' },
      body: JSON.stringify(body),
    }))
    assert.equal(res.status, 503, `${rel} must return 503 on TimeoutError`)
    assert.equal((await res.json()).code, expectedRetryCode, `${rel} unexpected retry code on TimeoutError`)
    assert.equal(res.headers.get('access-control-allow-origin'), 'https://betagspro.com')

    // Origin check still rejects untrusted origins with 403.
    const bad = await handler(new Request('https://fn.test/', {
      method: 'POST',
      headers: { origin: 'https://evil.example', 'content-type': 'application/json' },
      body: JSON.stringify(body),
    }))
    assert.equal(bad.status, 403, `${rel} must still reject untrusted origins`)
  }

  console.log('fn-timeouts: ok')
}

run().catch(err => { console.error(err); process.exit(1) })
