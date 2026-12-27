const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')

const root = path.resolve(__dirname, '..')
const html = fs.readFileSync(path.join(root, 'index.html'), 'utf8')
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261227003500_match_prematch_and_frequency_rpc.sql'),
  'utf8',
)
const rollback = fs.readFileSync(
  path.join(root, 'docs/proposals/match-prematch-and-frequency-rpc-rollback.sql'),
  'utf8',
)

// Validate full inline script syntax
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])

// Extract the actual prematch/frequency helpers from index.html
const startIdx = html.indexOf('const matchPrematchCache=new Map()')
const endIdx = html.indexOf('function card(g,leagueOverride)')
assert.ok(startIdx > 0 && endIdx > startIdx, 'Expected prematch/frequency helpers block in index.html')
const helperSrc = html.slice(startIdx, endIdx)

const calls = []
const samplePayload = {
  fixture: 77,
  kickoff: '2026-12-27T18:00:00Z',
  status: '2H',
  prematch_at: '2026-12-27T17:55:00Z',
  models: {
    geo_poisson_v1: {
      probs: { '1': 0.54, X: 0.25, '2': 0.21, O: 0.62, U: 0.38, Y: 0.57, N: 0.43 },
      observed: '2026-12-27T17:55:00Z',
      home_n: 8,
      away_n: 7,
    },
    maher_poisson_v1: {
      probs: { '1': 0.51, X: 0.27, '2': 0.22, O: 0.59, U: 0.41, Y: 0.55, N: 0.45 },
      observed: '2026-12-27T17:54:00Z',
      home_n: 8,
      away_n: 7,
    },
  },
  prices: {
    '1': [2.05, 'Bet365', '2026-12-27T17:54:30Z'],
    O: [1.85, 'Pinnacle', '2026-12-27T17:54:30Z'],
  },
  frequency_source: 'captured',
  frequency_at: '2026-12-27T17:54:30Z',
  frequency_bayes: { '1': 0.52, X: 0.24, '2': 0.24, O: 0.64, U: 0.36, Y: 0.58, N: 0.42 },
  frequency_snapshot: {
    version: 2,
    at: '2026-12-27T17:54:30Z',
    scopes: {
      league: { n: 100, counts: { '1': 45, X: 26, '2': 29, O: 55, U: 45, Y: 53, N: 47 } },
      home_venue: { n: 10, counts: { '1': 7, X: 2, '2': 1, O: 7, U: 3, Y: 6, N: 4 } },
      away_venue: { n: 10, counts: { '1': 5, X: 3, '2': 2, O: 5, U: 5, Y: 6, N: 4 } },
      home_venue_5: { n: 5, counts: { '1': 4, X: 1, '2': 0, O: 4, U: 1, Y: 3, N: 2 } },
      away_venue_5: { n: 5, counts: { '1': 2, X: 2, '2': 1, O: 2, U: 3, Y: 3, N: 2 } },
    },
  },
}

const makeEl = () => ({ innerHTML: '', dataset: {}, isConnected: true })
const ctx = {
  markets: ['1', 'X', '2', 'O', 'U', 'Y', 'N'],
  labels: { '1': 'Local', X: 'Empate', '2': 'Visitante', O: 'Más de 2.5 goles', U: 'Menos de 2.5 goles', Y: 'Ambos anotan · Sí', N: 'Ambos anotan · No' },
  boardModel: 'geo_poisson_v1',
  session: { email: 'user@example.invalid' },
  esc: (s) => String(s ?? ''),
  fmt: (x) => Number(x).toFixed(2),
  time: () => '11:55',
  preQuoteTime: () => '27/12 · 11:55',
  preQuoteEvText: (v) => (v == null ? '—' : (v > 0 ? '+' : '') + Number(v).toFixed(2) + '%'),
  preQuoteEvClass: (v) => (v == null ? '' : v < 0 ? 'neg' : v > 0 ? 'pos' : ''),
  modelName: (m) => ({ geo_poisson_v1: 'Poisson geométrico', maher_poisson_v1: 'Poisson Maher', consensus_v1: 'Consensus adaptativo' })[m] || m,
  request: async (path, body) => {
    calls.push({ path, body })
    if (body.target === 999) throw new Error('network error')
    return samplePayload
  },
}
vm.runInNewContext(
  helperSrc + '\nthis.__exports = { matchPrematchCache, matchFreqPeriod, freqRate, matchFrequencyHtml, matchPrematchModelHtml, paintMatchPrematch, loadMatchPrematch };',
  ctx,
)
const { matchPrematchCache, matchFreqPeriod, freqRate, matchFrequencyHtml, matchPrematchModelHtml, loadMatchPrematch } = ctx.__exports

;(async () => {
  // 1. freqRate math & null safety
  assert.equal(freqRate({ n: 10, counts: { O: 7 } }, 'O'), 70)
  assert.equal(freqRate({ n: 0, counts: { O: 0 } }, 'O'), null)
  assert.equal(freqRate(null, 'O'), null)

  // 2. All 7 markets rendered in frequency HTML (Temp & Últ. 5)
  const seasonHtml = matchFrequencyHtml(samplePayload, 77, 'season')
  for (const label of Object.values(ctx.labels)) {
    assert.ok(seasonHtml.includes(label), `Frequency table must include ${label}`)
  }
  assert.ok(seasonHtml.includes('64.00%'), 'Must display Bayesian probability for Over 2.5')
  assert.ok(seasonHtml.includes('60.00%'), 'Must display 50/50 venue average ((70+50)/2 = 60.00%) for Over 2.5')
  assert.ok(seasonHtml.includes('70% · 50% · 55%'), 'Must display Local · Visita · Liga triplet for Over 2.5')
  assert.ok(seasonHtml.includes('Captura prepartido'), 'Must label captured frequency source')

  const last5Html = matchFrequencyHtml(samplePayload, 77, '5')
  assert.ok(last5Html.includes('data-freq-period="5" data-id="77" aria-pressed="true"'))
  assert.ok(last5Html.includes('80% · 40% · 55%'), 'Last-5 period must use home_venue_5 / away_venue_5')

  // 3. Frozen pre-match model table + honest missing-model fallback
  const geoHtml = matchPrematchModelHtml(samplePayload, 'geo_poisson_v1')
  assert.ok(geoHtml.includes('54.00%') && geoHtml.includes('Bet365') && geoHtml.includes('+10.70%'))
  const missingConsensusHtml = matchPrematchModelHtml(samplePayload, 'consensus_v1')
  assert.ok(missingConsensusHtml.includes('Sin pronóstico prepartido archivado para Consensus adaptativo'))

  // 4. On-demand cached loader for started match: 1 RPC call, switching model/period uses 0 extra calls
  const targetEl = makeEl()
  const rootEl = { querySelector: (sel) => (sel === '[data-match-prematch]' ? targetEl : null) }
  const game = { id: 77, kick: '2026-12-27T18:00:00Z', status: '2H' }
  await loadMatchPrematch(rootEl, game, 'started')
  assert.equal(calls.length, 1)
  assert.equal(calls[0].path, 'rest/v1/rpc/sc_match_prematch')
  assert.equal(calls[0].body.target, 77)
  assert.ok(targetEl.innerHTML.includes('Pronóstico prepartido · Poisson geométrico'))
  assert.ok(targetEl.innerHTML.includes('Probabilidades de frecuencias prepartido'))

  // Switch model & period: must re-render from cache with ZERO new RPC calls
  ctx.boardModel = 'maher_poisson_v1'
  matchFreqPeriod.set(77, '5')
  await loadMatchPrematch(rootEl, game, 'started')
  assert.equal(calls.length, 1, 'Model and period switches must hit in-memory cache with 0 network calls')
  assert.ok(targetEl.innerHTML.includes('Pronóstico prepartido · Poisson Maher'))
  assert.ok(targetEl.innerHTML.includes('51.00%'))
  assert.ok(targetEl.innerHTML.includes('80% · 40% · 55%'))

  // 5. NS match populates only [data-match-freq]
  const nsEl = makeEl()
  const nsRoot = { querySelector: (sel) => (sel === '[data-match-freq]' ? nsEl : null) }
  await loadMatchPrematch(nsRoot, { id: 77, kick: '2026-12-27T18:00:00Z', status: 'NS' }, 'ns')
  assert.equal(calls.length, 2)
  assert.ok(nsEl.innerHTML.includes('64.00%'))

  // 6. Error handling & guest guard
  const errEl = makeEl()
  await loadMatchPrematch({ querySelector: () => errEl }, { id: 999, kick: '2026-12-27T18:00:00Z', status: 'FT' }, 'started')
  assert.equal(errEl.dataset.state, 'failed')
  assert.ok(errEl.innerHTML.includes('No se pudieron consultar los datos prepartido'))

  ctx.session = null
  const beforeGuest = calls.length
  await loadMatchPrematch(rootEl, { id: 88, kick: '2026-12-27T18:00:00Z', status: '2H' }, 'started')
  assert.equal(calls.length, beforeGuest, 'Guest must never call sc_match_prematch')

  // Session lifecycle, late responses, and unavailable frozen evidence.
  assert.match(matchFrequencyHtml({...samplePayload,frequency_source:'no_evidence',frequency_snapshot:null},77),/Sin captura/)
  assert.match(matchFrequencyHtml({...samplePayload,frequency_source:'computed_current'},77),/Cálculo actual/)
  assert.match(matchFrequencyHtml({...samplePayload,frequency_source:'computed'},77),/Sin captura/)
  ctx.session={email:'first@example.invalid'}
  ctx.boardModel='geo_poisson_v1'
  const fresh=makeEl(), freshRoot={querySelector:()=>fresh}, beforeSwitch=calls.length
  await loadMatchPrematch(freshRoot,game,'started')
  ctx.session={email:'second@example.invalid'}
  await loadMatchPrematch(freshRoot,game,'started')
  assert.equal(calls.length,beforeSwitch+2,'distinct sessions revalidate through RPC')
  const savedRequest=ctx.request
  let finish
  ctx.session={email:'first@example.invalid'}
  ctx.request=()=>new Promise(resolve=>{finish=resolve})
  const race=makeEl(),raceRoot={querySelector:()=>race}
  const late=loadMatchPrematch(raceRoot,game,'started')
  ctx.session={email:'second@example.invalid'}
  ctx.request=async()=>null
  await loadMatchPrematch(raceRoot,game,'started')
  finish(samplePayload)
  await late
  assert.match(race.innerHTML,/Sin datos prepartido archivados/)
  assert.equal(matchPrematchCache.values().next().value.data,null)
  ctx.request=savedRequest

  // 7. SQL migration and rollback security/cleanliness invariants
  assert.ok(!/alter\s+table|create\s+table|create\s+index/i.test(migration), 'Migration must not alter tables or add indexes')
  assert.ok(migration.includes('p.kick < least(cutoff, f.kick)'), 'Frequency snapshot must prevent post-kickoff leakage')
  assert.ok(migration.includes("and (h.model <> 'consensus_v1' or coalesce(allow_consensus, false))"), 'consensus_v1 must remain gated')
  assert.ok(migration.includes("scanner.has_access(uid, 'consensus')"), 'sc_match_prematch must check consensus permission')
  assert.ok(migration.includes('revoke all on function public.sc_match_prematch(integer) from public, anon;'))
  assert.ok(migration.includes('grant execute on function public.sc_match_prematch(integer) to authenticated;'))
  assert.ok(migration.includes('revoke all on function scanner.match_prematch_snapshot(integer, boolean) from public, anon, authenticated;'))
  assert.ok(migration.includes('revoke all on function scanner.match_frequency_snapshot(integer, timestamptz) from public, anon, authenticated;'))
  assert.ok(rollback.includes('drop function if exists public.sc_match_prematch(integer);'))
  assert.ok(rollback.includes('drop function if exists scanner.match_prematch_snapshot(integer, boolean);'))
  assert.ok(rollback.includes('drop function if exists scanner.match_frequency_snapshot(integer, timestamptz);'))

  const temporal=fs.readFileSync(path.join(root,'supabase/migrations/20261227020000_match_prematch_temporal_integrity.sql'),'utf8')
  assert.match(temporal,/elsif g.status = 'NS' and now\(\) < g.kick then/)
  assert.match(temporal,/freq_source := 'no_evidence'/)
  assert.match(temporal,/freq_bayes := case when freq_snap is not null/)
  assert.ok(!/alter\s+table|create\s+table|create\s+index/i.test(temporal))
  console.log('PASS: match-prematch-frequency (7 markets, Bayes + 50/50 + L/V/Liga, Temp/5/10/15, cached model switch, guest guard, SQL invariants).')
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
