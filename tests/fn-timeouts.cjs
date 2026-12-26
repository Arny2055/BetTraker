// Offline regression tests for T3 (#25 / PR #19): per-call timeouts, caller AbortSignal preservation,
// SDK-returned error objects, and non-retryable 503 uncertain responses on mutating/post-consume operations.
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
    rpc: rpcImpl || (async () => ({ data: 'user-1', error: null })),
    auth: {
      admin: {
        createUser: async () => ({ data: { user: { id: 'user-1', email_confirmed_at: '2026-12-26T00:00:00Z' } }, error: null }),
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
    Request, Response, Headers, URL, TextEncoder, AbortSignal, AbortController, Error, crypto,
    fetch: fetchImpl || (async () => new Response('{}', { status: 200 })),
  })
  vm.runInContext(js, ctx, { filename: rel })
  assert.equal(typeof handler, 'function', `${rel} did not register Deno.serve handler`)
  assert.equal(typeof clientOpts?.global?.fetch, 'function', `${rel} must pass global.fetch wrapper to createClient`)
  return { handler, timedFetch: clientOpts.global.fetch }
}

const makeReq = (body, origin = 'https://betagspro.com') =>
  new Request('https://fn.test/', {
    method: 'POST',
    headers: { origin, 'content-type': 'application/json' },
    body: JSON.stringify(body),
  })

async function expectResp(res, status, code, retryable) {
  assert.equal(res.status, status, `expected HTTP ${status}, got ${res.status}`)
  const payload = await res.json()
  assert.equal(payload.code, code, `expected code ${code}, got ${payload.code}`)
  assert.equal(res.headers.get('access-control-allow-origin'), 'https://betagspro.com')
  assert.equal(res.headers.get('access-control-expose-headers'), 'X-Retryable')
  if (retryable === undefined) {
    assert.equal(res.headers.get('x-retryable'), null)
  } else {
    assert.equal(res.headers.get('x-retryable'), String(retryable))
  }
}

async function run() {
  const regPath = 'supabase/functions/scanner-register/index.ts'
  const regBody = { email: 'test@example.com', password: 'strong-password-1' }
  const rstPath = 'supabase/functions/scanner-owner-reset/index.ts'
  const rstBody = { proof: 'a'.repeat(32), password: 'strong-password-1' }

  // 1. Signal handling for both functions (default timeout, init.signal, Request.signal).
  for (const rel of [regPath, rstPath]) {
    const calls = []
    const { timedFetch } = loadFunction(rel, {
      fetchImpl: async (input, init) => { calls.push({ input, init }); return new Response('{}', { status: 200 }) },
    })

    // Default AbortSignal.timeout attached when no caller signal provided.
    await timedFetch('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST' })
    assert.ok(calls[0].init?.signal instanceof AbortSignal, `${rel} must attach AbortSignal when omitted`)
    assert.equal(calls[0].init.signal.aborted, false)

    // Explicit init.signal is preserved and aborting the caller aborts the combined signal.
    const c1 = new AbortController()
    await timedFetch('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST', signal: c1.signal })
    assert.equal(calls[1].init.signal.aborted, false)
    c1.abort()
    assert.equal(calls[1].init.signal.aborted, true, `${rel} must propagate init.signal abort`)

    // Request.signal is preserved and combined when input is a Request without init.signal.
    const c2 = new AbortController()
    const reqInput = new Request('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST', signal: c2.signal })
    await timedFetch(reqInput)
    assert.equal(calls[2].init.signal.aborted, false)
    c2.abort()
    assert.equal(calls[2].init.signal.aborted, true, `${rel} must propagate Request.signal abort`)
  }

  // 2. scanner-register: pre-mutation vs mutating createUser (SDK error objects + thrown timeouts + happy path).
  await expectResp(
    await loadFunction(regPath, {}).handler(makeReq(regBody)),
    201, 'created', undefined,
  )
  await expectResp(
    await loadFunction(regPath, {
      rpcImpl: async () => ({ data: null, error: { message: 'connection timeout', code: '57014' } }),
    }).handler(makeReq(regBody)),
    503, 'failed', true,
  )
  await expectResp(
    await loadFunction(regPath, {
      rpcImpl: async () => { const e = new Error('timed out'); e.name = 'TimeoutError'; throw e },
    }).handler(makeReq(regBody)),
    503, 'failed', true,
  )
  await expectResp(
    await loadFunction(regPath, {
      rpcImpl: async () => ({ data: false, error: null }),
    }).handler(makeReq(regBody)),
    429, 'limit', false,
  )
  await expectResp(
    await loadFunction(regPath, {
      authAdmin: { createUser: async () => ({ data: null, error: { name: 'AuthRetryableFetchError', status: 0 } }) },
    }).handler(makeReq(regBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(regPath, {
      authAdmin: { createUser: async () => ({ data: null, error: { status: 503, message: 'down' } }) },
    }).handler(makeReq(regBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(regPath, {
      authAdmin: { createUser: async () => { const e = new Error('aborted'); e.name = 'AbortError'; throw e } },
    }).handler(makeReq(regBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(regPath, {
      authAdmin: { createUser: async () => ({ data: { user: { id: 'u1' } }, error: null }) },
    }).handler(makeReq(regBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(regPath, {
      authAdmin: { createUser: async () => ({ data: null, error: { status: 422, code: 'weak_password' } }) },
    }).handler(makeReq(regBody)),
    400, 'weak', false,
  )
  await expectResp(
    await loadFunction(regPath, {
      authAdmin: { createUser: async () => ({ data: null, error: { status: 429, code: 'over_limit' } }) },
    }).handler(makeReq(regBody)),
    429, 'unavailable', false,
  )

  // 3. scanner-owner-reset: consuming RPC + post-consume updateUserById (never falsely retryable).
  await expectResp(
    await loadFunction(rstPath, {}).handler(makeReq(rstBody)),
    200, 'saved', undefined,
  )
  await expectResp(
    await loadFunction(rstPath, {
      rpcImpl: async () => ({ data: null, error: { message: 'timeout during consume' } }),
    }).handler(makeReq(rstBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      rpcImpl: async () => { const e = new Error('timed out'); e.name = 'TimeoutError'; throw e },
    }).handler(makeReq(rstBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      rpcImpl: async () => ({ data: null, error: null }),
    }).handler(makeReq(rstBody)),
    400, 'invalid', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      authAdmin: { updateUserById: async () => ({ data: null, error: { status: 504, message: 'gateway timeout' } }) },
    }).handler(makeReq(rstBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      authAdmin: { updateUserById: async () => ({ data: null, error: { name: 'AuthRetryableFetchError', status: 0 } }) },
    }).handler(makeReq(rstBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      authAdmin: { updateUserById: async () => { const e = new Error('aborted'); e.name = 'AbortError'; throw e } },
    }).handler(makeReq(rstBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      authAdmin: { updateUserById: async () => ({ data: { user: { id: 'wrong' } }, error: null }) },
    }).handler(makeReq(rstBody)),
    503, 'uncertain', false,
  )
  await expectResp(
    await loadFunction(rstPath, {
      authAdmin: { updateUserById: async () => ({ data: null, error: { status: 400, message: 'rejected' } }) },
    }).handler(makeReq(rstBody)),
    400, 'renew', false,
  )

  // 4. Untrusted origin still rejected with 403 on both handlers.
  for (const [rel, body, rejectCode] of [[regPath, regBody, 'origin'], [rstPath, rstBody, 'denied']]) {
    const res = await loadFunction(rel, {}).handler(makeReq(body, 'https://evil.example'))
    assert.equal(res.status, 403)
    assert.equal((await res.json()).code, rejectCode)
  }

  // 5. Fallback when AbortSignal.any is unavailable: caller cancel AND 15s timeout BOTH still fire, and timers clear.
  for (const rel of [regPath, rstPath]) {
    const timers = []
    let cleared = 0
    let seenSignal = null
    const fakeAbortSignal = { timeout: ms => AbortSignal.timeout(ms) } // no .any
    const js = stripTypeScriptTypes(read(rel).replace(/^import\s+.*$/gm, ''), { mode: 'strip' })
    let opts = null
    const ctx = vm.createContext({
      Deno: { env: { get: () => 'https://example.supabase.co' }, serve: () => {} },
      createClient: (_u, _k, o) => { opts = o; return { rpc: async () => ({}), auth: { admin: {} } } },
      Request, Response, Headers, URL, TextEncoder, AbortController, Error, crypto,
      AbortSignal: fakeAbortSignal,
      setTimeout: (fn, ms) => { const id = timers.length + 1; timers.push({ fn, ms, id }); return id },
      clearTimeout: () => { cleared++ },
      fetch: async (_input, init) => { seenSignal = init.signal; return new Response('{}', { status: 200 }) },
    })
    vm.runInContext(js, ctx, { filename: rel })

    const c = new AbortController()
    await opts.global.fetch('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST', signal: c.signal })
    assert.equal(timers.length, 1, `${rel} fallback must schedule a timeout`)
    assert.equal(timers[0].ms, 15000, `${rel} fallback timeout must be 15000ms`)
    assert.equal(cleared, 1, `${rel} fallback must clear timeout on completion`)
    assert.equal(seenSignal.aborted, false)
    // Simulate timer firing directly.
    timers[0].fn()
    assert.equal(seenSignal.aborted, true, `${rel} fallback timer must abort request signal`)
    assert.equal(seenSignal.reason?.name, 'TimeoutError', `${rel} fallback abort reason must be TimeoutError`)

    // Pre-aborted caller signal propagates immediately in fallback mode.
    const cPre = new AbortController()
    cPre.abort(Object.assign(new Error('caller cancelled'), { name: 'AbortError' }))
    await opts.global.fetch('https://example.supabase.co/rest/v1/rpc/test', { method: 'POST', signal: cPre.signal })
    assert.equal(seenSignal.aborted, true, `${rel} fallback must propagate pre-aborted caller signal`)
  }

  // 6. Client regression (index.html): explicit uncertain messaging without immediate retry + legacy codes preserved.
  const indexHtml = read('index.html')
  const scriptMatch = indexHtml.match(/<script[^>]*>([\s\S]*?)<\/script>/)
  assert.ok(scriptMatch, 'index.html script missing')
  new vm.Script(scriptMatch[1], { filename: 'index.html' })
  assert.ok(
    indexHtml.includes("if(result.code==='renew')throw Error('No se guardó. Pide otro código con /recuperar y elige una contraseña diferente.')"),
    'ownerReset renew message must remain preserved'
  )
  assert.ok(
    indexHtml.includes("if(result.code==='invalid')throw Error('Código incorrecto, usado o vencido. Revisa el último código o envía /recuperar de nuevo.')"),
    'ownerReset invalid message must remain preserved'
  )
  assert.ok(
    indexHtml.includes("if(result.code==='uncertain')throw Error('No se confirmó si la contraseña se guardó. Primero intenta entrar con tu nueva contraseña; si no funciona, pide otro código con /recuperar.')"),
    'ownerReset must explicitly handle uncertain without suggesting immediate blind retry'
  )
  assert.ok(
    indexHtml.includes("if(reason==='weak')throw Error('Elige una contraseña más segura.')"),
    'register weak message must remain preserved'
  )
  assert.ok(
    indexHtml.includes("if(reason==='uncertain')throw Error('No se confirmó si la cuenta se creó. Antes de volver a intentar, prueba Entrar con ese correo.')"),
    'register must explicitly handle uncertain without suggesting immediate blind retry'
  )

  console.log('fn-timeouts: ok (signals + Request.signal + AbortSignal.any fallback + SDK errors + uncertain 503 + client UX)')
}

run().catch(err => { console.error(err); process.exit(1) })

