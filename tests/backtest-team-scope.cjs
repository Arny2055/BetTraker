// Issue #154: Offline synthetic & UI regression tests for Backtesting profitable teams filter.
// Zero accounts, zero network, zero production data.
'use strict'
const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const path = require('node:path')

const html = fs.readFileSync(path.join(__dirname, '../index.html'), 'utf8')
// Verify full inline script parses cleanly.
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])

// 1. Verify Admin individual permission toggle (OFF by default, hidden for owner).
const vipStart = html.indexOf('const vipFeatures=')
const vipEnd = html.indexOf('async function ownerPage', vipStart)
assert(vipStart >= 0 && vipEnd > vipStart, 'Missing vipFeatures block')
const vipCtx = { esc: String }
vm.runInNewContext(html.slice(vipStart, vipEnd) + '\nthis.render=vipPermissionForm;this.read=readVipPermissions;', vipCtx)
assert.match(vipCtx.render({ permissions: { vip: true, league_profit: true, league_mutes: true } }), /name="team_scope"\s*>/)
assert.match(vipCtx.render({ permissions: { team_scope: true } }), /name="team_scope" checked/)
assert.doesNotMatch(vipCtx.render({ is_owner: true }), /name="team_scope"/)

// 2. Load real production scope + team-scope helpers into an isolated VM.
const scopeStart = html.indexOf('function btScopePairs(')
const scopeEnd = html.indexOf('function copilotSeedBacktestStatus(', scopeStart)
const teamStart = html.indexOf('// BEGIN BETAGS TEAM SCOPE')
const teamEnd = html.indexOf('// END BETAGS TEAM SCOPE', teamStart)
assert(scopeStart >= 0 && scopeEnd > scopeStart && teamStart >= 0 && teamEnd > teamStart, 'Missing scope/team-scope blocks')
const combinedSource = html.slice(scopeStart, scopeEnd) + '\n' + html.slice(teamStart, teamEnd)

function makeCtx(overrides = {}) {
  const ctx = {
    markets: ['1', 'X', '2', 'O', 'U', 'Y', 'N'],
    labels: { '1': 'Local', X: 'Empate', '2': 'Visitante', O: 'Over 2.5', U: 'Under 2.5', Y: 'BTTS Sí', N: 'BTTS No' },
    leagues: [
      { id: 101, country: 'ES', name: 'Liga Alfa' },
      { id: 102, country: 'EN', name: 'Liga Beta' }
    ],
    esc: x => String(x ?? ''),
    signed: x => (Number(x) > 0 ? '+' : '') + Number(x).toFixed(2),
    btGroups(rows, key) {
      const m = new Map()
      for (const r of rows) {
        const k = key(r)
        if (!m.has(k)) m.set(k, [])
        m.get(k).push(r)
      }
      return [...m]
    },
    confirm() { return true },
    async request() { throw Error('Unexpected request') },
    ...overrides
  }
  vm.createContext(ctx)
  vm.runInContext(combinedSource, ctx)
  return ctx
}

// 3. Synthetic dataset covering ALL Issue #154 Deliverable 2 edge cases:
// - Same team (team_id=501) in TWO leagues (101, 102), TWO seasons (2025, 2026), BOTH sides (home, away), TWO markets (O, Y),
//   plus later league change (501 moves from 101 -> 102).
// - Positive, negative, and zero profit (void).
// - Insufficient unique matches vs sufficient unique matches.
// - Two matching teams in the SAME fixture (fid=1001: 501 home AND 502 away both selected) -> deduplicated by (fid, market)!
// - Duplicate input rows in signals array -> deduplicated by (fid, market)!
// - More than 1 page (> 50 signals) to verify full report aggregation.
// - Missing fixture IDs reflected in coverage.
const baseTs = 1767225600 // 2026-01-01T00:00:00Z
const syntheticSignals = [
  // League 101, Market O:
  // fid 1001: 501 (home) vs 502 (away), profit +1.20 (BOTH 501-home and 502-away!)
  [1001, 101, 'O', 501, 502, 1.2, baseTs + 1 * 86400],
  // Intentional duplicate key (fid 1001, O) to prove deduplication never double-counts!
  [1001, 101, 'O', 501, 502, 1.2, baseTs + 1 * 86400],
  // fid 1002: 501 (home) vs 503 (away), profit +0.80
  [1002, 101, 'O', 501, 503, 0.8, baseTs + 2 * 86400],
  // fid 1003: 501 (home) vs 502 (away), profit -1.00 (BOTH 501-home and 502-away!)
  [1003, 101, 'O', 501, 502, -1.0, baseTs + 3 * 86400],
  // fid 1004: 504 (home) vs 502 (away), profit +1.50 (502-away matches!)
  [1004, 101, 'O', 504, 502, 1.5, baseTs + 4 * 86400],
  // fid 1005: 503 (home) vs 501 (away), profit -1.00 (501 is AWAY here, NOT home -> must NEVER invert side!)
  [1005, 101, 'O', 503, 501, -1.0, baseTs + 5 * 86400],
  // fid 1006: 505 (home) vs 506 (away), profit 0 (void!)
  [1006, 101, 'O', 505, 506, 0.0, baseTs + 6 * 86400],
  // League 101, Market Y (same fixture 1001, different market -> distinct key 1001|Y):
  [1001, 101, 'Y', 501, 502, 0.9, baseTs + 1 * 86400],
  [1002, 101, 'Y', 501, 503, 0.9, baseTs + 2 * 86400],
  // League 102, Market O (same team 501 moved to league 102 in later season -> separate group!):
  [2001, 102, 'O', 501, 601, -1.0, baseTs + 10 * 86400],
  [2002, 102, 'O', 501, 602, -1.0, baseTs + 11 * 86400]
]

const ctx = makeCtx()

// Manual exact reference check for deduplicated preview (stake = 2 u):
// Select 501-home in (101, O) AND 502-away in (101, O):
const selBothTeams = new Set([
  ctx.btTeamKey(101, 'O', 501, 'home'),
  ctx.btTeamKey(101, 'O', 502, 'away')
])

// Mode missing -> must refuse preview & report modeMissing=true
const noMode = ctx.btTeamDeduplicatedPreview(syntheticSignals, selBothTeams, '', 2)
assert.equal(noMode.modeMissing, true)
assert.equal(noMode.signals, 0)

// Mode ANY (OR):
// Matches:
//  - fid 1001|O: home=501 (ok), away=502 (ok) -> counted ONCE! (+1.2, bothMatched++)
//  - fid 1002|O: home=501 (ok), away=503 (no) -> counted (+0.8)
//  - fid 1003|O: home=501 (ok), away=502 (ok) -> counted ONCE! (-1.0, bothMatched++)
//  - fid 1004|O: home=504 (no), away=502 (ok) -> counted (+1.5)
//  - fid 1005|O: home=503 (no), away=501 (NOT in away list! side not inverted!) -> EXCLUDED
//  - fid 1001|Y, 1002|Y: market Y not selected -> EXCLUDED
//  - fid 2001|O, 2002|O: league 102 not selected -> EXCLUDED
// Manual totals: matches=4, signals=4, bothMatched=2, wins=3, losses=1, voids=0,
// net = 1.2 + 0.8 - 1.0 + 1.5 = +2.5, profit (stake=2) = +5.0, yield = 100 * 2.5 / 4 = 62.5%, hitRate = 75%
const anyPreview = ctx.btTeamDeduplicatedPreview(syntheticSignals, selBothTeams, 'any', 2)
assert.equal(anyPreview.modeMissing, false)
assert.equal(anyPreview.matches, 4)
assert.equal(anyPreview.signals, 4)
assert.equal(anyPreview.bothMatched, 2)
assert.equal(anyPreview.wins, 3)
assert.equal(anyPreview.losses, 1)
assert.equal(anyPreview.voids, 0)
assert(Math.abs(anyPreview.net - 2.5) < 1e-9)
assert(Math.abs(anyPreview.profit - 5.0) < 1e-9)
assert(Math.abs(anyPreview.yield - 62.5) < 1e-9)
assert(Math.abs(anyPreview.hitRate - 75.0) < 1e-9)

// Mode BOTH (AND):
// Matches ONLY fid 1001|O (+1.2) and fid 1003|O (-1.0):
// Manual totals: matches=2, signals=2, bothMatched=2, wins=1, losses=1, net=+0.2, profit=+0.4, yield=10%, hitRate=50%
const bothPreview = ctx.btTeamDeduplicatedPreview(syntheticSignals, selBothTeams, 'both', 2)
assert.equal(bothPreview.matches, 2)
assert.equal(bothPreview.signals, 2)
assert.equal(bothPreview.bothMatched, 2)
assert.equal(bothPreview.wins, 1)
assert.equal(bothPreview.losses, 1)
assert(Math.abs(bothPreview.net - 0.2) < 1e-9)
assert(Math.abs(bothPreview.profit - 0.4) < 1e-9)
assert(Math.abs(bothPreview.yield - 10.0) < 1e-9)
assert(Math.abs(bothPreview.hitRate - 50.0) < 1e-9)

// 4. Verify eligibility thresholds & reasons (Profit > 0 strictly required, unique matches denominator).
assert.equal(ctx.btTeamEligibilityReason({ matches: 5, signals: 5, net: 1.5, profit: 3, yield: 30 }, 5, 2, 10, 'u'), '')
assert.match(ctx.btTeamEligibilityReason({ matches: 5, signals: 5, net: 0, profit: 0, yield: 0 }, 5, 0, 0, 'u'), /Profit ≤ 0/)
assert.match(ctx.btTeamEligibilityReason({ matches: 4, signals: 6, net: 2, profit: 2, yield: 33.3 }, 5, 0, 0, 'u'), /Muestra 4 < 5 partidos únicos/)
assert.match(ctx.btTeamEligibilityReason({ matches: 6, signals: 6, net: 0.4, profit: 0.4, yield: 6.7 }, 5, 1, 10, 'u'), /Profit < 1\.00 u/)
assert.match(ctx.btTeamEligibilityReason({ matches: 6, signals: 6, net: 0.4, profit: 0.4, yield: 6.7 }, 5, 1, 10, 'u'), /Yield < 10\.0%/)

// 5. Temporal out-of-sample separation (zero leakage + insufficient sample handling).
// Small sample -> MUST report sufficient=false ("Sin evidencia suficiente").
const smallSplit = ctx.btTeamTemporalSplit(syntheticSignals, 2, 0, 0, 'any', 1)
assert.equal(smallSplit.sufficient, false)
assert.match(smallSplit.reason, /Sin evidencia suficiente/)

// Larger >1-page (>50 rows) temporal dataset where team 701 is profitable in 1st half and evaluated cleanly on 2nd half,
// while team 702 is ONLY profitable in 2nd half (must NOT leak into 1st-half selection!).
const multiPageSignals = []
for (let i = 0; i < 60; i++) {
  const day = baseTs + (i + 1) * 86400
  const firstHalf = i < 30
  // Team 701 (home) wins 80% in 1st half and 60% in 2nd half -> selected in 1st half, evaluated on 2nd half!
  const p701 = firstHalf ? (i % 5 === 0 ? -1 : 1) : (i % 5 < 2 ? -1 : 1)
  multiPageSignals.push([3000 + i, 101, 'O', 701, 800 + (i % 6), p701, day])
  // Team 702 (home) loses in 1st half (-1) and wins in 2nd half (+2) -> MUST NOT be selected by 1st half!
  const p702 = firstHalf ? -1 : 2
  multiPageSignals.push([4000 + i, 101, 'O', 702, 900 + (i % 6), p702, day])
}
const bigSplit = ctx.btTeamTemporalSplit(multiPageSignals, 5, 0, 0, 'any', 1)
assert.equal(bigSplit.sufficient, true)
// Verify team 702's future +2 profits did NOT leak into evalSet (evalSet must only match 1st-half eligible groups).
// In 2nd half (30 fixtures of 701), all 30 have 701 as home (p701 = 18 wins * +1 + 12 losses * -1 = +6).
// Away teams 800..805 each have 5 games in 1st half (4 wins, 1 loss = +3 -> eligible!), so all 30 of 701's 2nd-half matches
// match both, counted ONCE (30 matches, net = +6, zero matches from 702!).
assert.equal(bigSplit.stats.matches, 30)
assert.equal(bigSplit.stats.signals, 30)
assert(Math.abs(bigSplit.stats.net - 6) < 1e-9, 'No future leakage from 2nd-half-only team 702')

// 6. Full UI handler workflow:
// - Hidden if not permitted
// - Explains missing league scope if no leagues confirmed
// - Prompts refresh if league_revision changed
// - Requires explicit mode (any/both) before applying
// - Confirmation dialog + server RPC payload + response verification
// - Stale snapshot / concurrent league revision -> recovery without auto-retry
// - Invalidated states (league reset, rules changed, permission revoked) rendered clearly
function makeHarness(opts = {}) {
  const groups = opts.groups || [
    { lid: 101, market: 'O', team_id: 501, side: 'home', team_name: 'Alfa FC', seasons: [2025, 2026], matches: 3, signals: 3, wins: 2, losses: 1, voids: 0, net: 1.0, profit: 2.0, yield: 33.3333 },
    { lid: 101, market: 'O', team_id: 502, side: 'away', team_name: 'Beta SC', seasons: [2026], matches: 3, signals: 3, wins: 2, losses: 1, voids: 0, net: 1.7, profit: 3.4, yield: 56.6667 },
    { lid: 101, market: 'O', team_id: 503, side: 'home', team_name: 'Gamma CF', seasons: [2026], matches: 2, signals: 2, wins: 0, losses: 2, voids: 0, net: -2.0, profit: -4.0, yield: -100 }
  ]
  const report = {
    series: [[1001, 101, 'O', 1.2], [1002, 101, 'O', 0.8], [1003, 101, 'O', -1.0], [1004, 101, 'O', 1.5]],
    total: 4,
    stake: 2,
    unit: 'u',
    house: 'Book',
    league_snapshot: 'snap-lg',
    league_scope: { signature: 'sig-1', revision: 3 },
    team_report: {
      has_league_scope: true,
      league_revision: 3,
      coverage: { total_in_league_scope: 5, resolved_signals: 4, excluded_missing_id: 1, seasons: [2025, 2026] },
      groups,
      signals: syntheticSignals.slice(0, 5),
      team_snapshot: 'snap-tm'
    },
    ...opts.report
  }
  const range = { first_day: '2026-01-01', last_day: '2026-01-31', house: 'Book' }
  const bot = { id: 'bot-1', name: 'Bot Demo', bookmaker: 'Book', stake_unit: 'u' }
  let leagueScope = { permitted: true, revision: 3, signature: 'sig-1', selection: { O: [101] }, ...opts.leagueScope }
  let teamScope = { permitted: true, enabled: false, effective_state: 'off', match_mode: null, revision: 0, league_revision: null, current_league_revision: 3, has_league_scope: true, signature: 'sig-1', selection: null, ...opts.teamScope }
  const draft = { key: 'k', min: 2, profit: 0, y: 10, mode: '', keys: new Set(opts.keys || []), open: true, fLeague: '', fMarket: '', fSide: '', fSearch: '', ...opts.draft }
  const controls = new Map()
  const radioNodes = [
    { value: 'any', checked: draft.mode === 'any', onchange: null },
    { value: 'both', checked: draft.mode === 'both', onchange: null }
  ]
  const detailsNode = { open: true, ontoggle: null }
  const calls = [], confirms = [], saved = [], stale = [], refreshed = []
  function node(key) {
    if (!controls.has(key)) {
      const val = key === 'data-tscope-min' ? String(draft.min)
        : key === 'data-tscope-profit' ? String(draft.profit)
        : key === 'data-tscope-yield' ? String(draft.y)
        : ''
      controls.set(key, { value: val, disabled: false, textContent: '', innerHTML: '', checkValidity() { return this.valid !== false }, querySelectorAll() { return [] } })
    }
    return controls.get(key)
  }
  const root = {
    isConnected: true,
    innerHTML: '',
    querySelector(s) {
      if (s === 'details') return detailsNode
      if (s.startsWith('[') && s.endsWith(']')) return node(s.slice(1, -1))
      return null
    },
    querySelectorAll(s) {
      if (s === '[data-tscope-mode]') return radioNodes
      return []
    }
  }
  const c = makeCtx({
    confirm(m) { confirms.push(m); return opts.cancel !== true },
    async request(endpoint, payload) {
      calls.push({ endpoint, payload: JSON.parse(JSON.stringify(payload)) })
      if (opts.fail) throw Error(opts.fail)
      const sel = {}
      for (const item of payload.selected) {
        sel[item.market] ??= {}
        sel[item.market][String(item.lid)] ??= { home: [], away: [] }
        sel[item.market][String(item.lid)][item.side].push(item.team_id)
      }
      return {
        ...teamScope,
        enabled: true,
        effective_state: 'active',
        match_mode: payload.match_mode,
        revision: teamScope.revision + 1,
        league_revision: payload.expected_league_revision,
        selection: opts.badResponse ? {} : sel,
        expired_unsent: 1
      }
    }
  })
  c.btTeamScopeSelector(root, report, bot, range, draft, () => leagueScope, () => teamScope, s => { saved.push(s); teamScope = s }, a => stale.push(a), () => refreshed.push(true))
  return { root, node, radioNodes, draft, calls, confirms, saved, stale, refreshed, c, get teamScope() { return teamScope } }
}

async function runUi() {
  // Hidden when not permitted
  let h = makeHarness({ teamScope: { permitted: false } })
  assert.equal(h.root.innerHTML, '')

  // Missing confirmed league scope -> explains what is missing, never uses all leagues
  h = makeHarness({ leagueScope: { selection: null } })
  assert.match(h.root.innerHTML, /Aún no hay una selección confirmada de ligas/)
  assert.match(h.root.innerHTML, /nunca utiliza todas las ligas por defecto/)

  // League scope revision drift -> shows refresh button, never auto-writes
  h = makeHarness({ leagueScope: { revision: 4, selection: { O: [101] } } })
  assert.match(h.root.innerHTML, /La selección de ligas confirmada cambió/)
  h.node('data-tscope-refresh').onclick()
  assert.equal(h.refreshed.length, 1)
  assert.equal(h.calls.length, 0)

  // Normal flow: coverage shown, ineligible team shown with reason, mode required before apply!
  h = makeHarness()
  assert.match(h.root.innerHTML, /4 de 5 señales simuladas con ID histórico verificable · 1 excluidas/)
  assert.match(h.node('data-tscope-list').innerHTML, /Alfa FC · Local en casa/)
  assert.match(h.node('data-tscope-list').innerHTML, /Acierto 2\/3 \(66\.7%\)/)
  assert.match(h.node('data-tscope-list').innerHTML, /No elegible: Profit ≤ 0/)

  // Click "Seleccionar equipos rentables" -> selects ONLY the 2 eligible groups, NOT Gamma CF!
  h.node('data-tscope-all').onclick()
  assert.deepEqual([...h.draft.keys].sort(), ['101|O|501|home', '101|O|502|away'])
  // Apply MUST still be disabled because mode has not been explicitly chosen!
  assert.equal(h.node('data-tscope-apply').disabled, true)
  assert.match(h.node('data-tscope-preview').innerHTML, /Elige un modo de coincidencia/)
  await h.node('data-tscope-apply').onclick()
  assert.equal(h.calls.length, 0)

  // Choose explicit mode 'both' (AND) -> preview updates and apply becomes enabled!
  h.radioNodes[1].checked = true
  h.radioNodes[1].onchange()
  assert.equal(h.draft.mode, 'both')
  assert.equal(h.node('data-tscope-apply').disabled, false)
  assert.match(h.node('data-tscope-preview').innerHTML, /Ambos equipos cumplen \(AND\)/)
  assert.match(h.node('data-tscope-preview').innerHTML, /contaron una sola vez/)

  // Apply -> prompts confirmation, calls sc_bt_team_scope with exact server contract!
  await h.node('data-tscope-apply').onclick()
  assert.equal(h.confirms.length, 1)
  assert.match(h.confirms[0], /Ambos equipos cumplen \(AND\)/)
  assert.match(h.confirms[0], /reglas base del bot AND ligas confirmadas AND equipos seleccionados/)
  assert.equal(h.calls.length, 1)
  assert.deepEqual(h.calls[0], {
    endpoint: 'rest/v1/rpc/sc_bt_team_scope',
    payload: {
      target: 'bot-1',
      operation: 'apply',
      first_day: '2026-01-01',
      last_day: '2026-01-31',
      house: 'Book',
      snapshot: 'snap-lg',
      team_snapshot: 'snap-tm',
      signature: 'sig-1',
      expected_revision: 0,
      expected_league_revision: 3,
      match_mode: 'both',
      selected: [
        { lid: 101, market: 'O', team_id: 501, side: 'home' },
        { lid: 101, market: 'O', team_id: 502, side: 'away' }
      ],
      min_sample: 2,
      min_profit: 0,
      min_yield: 10
    }
  })
  assert.equal(h.saved.length, 1)
  assert.match(h.node('data-tscope-msg').textContent, /Filtro de equipos aplicado/)
  assert.match(h.node('data-tscope-msg').textContent, /1 alertas pendientes excluidas/)

  // Cancel confirmation -> 0 RPC calls
  h = makeHarness({ cancel: true, draft: { mode: 'any' }, keys: ['101|O|501|home'] })
  await h.node('data-tscope-apply').onclick()
  assert.equal(h.calls.length, 0)

  // Stale snapshot / concurrent league change -> triggers preview recovery, NEVER retries write
  h = makeHarness({ fail: 'La selección de ligas cambió. Actualiza el backtesting antes de guardar equipos.', draft: { mode: 'any' }, keys: ['101|O|501|home'] })
  await h.node('data-tscope-apply').onclick()
  assert.equal(h.calls.length, 1)
  assert.equal(h.saved.length, 0)
  assert.equal(h.stale.length, 1)
  assert.deepEqual(h.stale[0].keys, ['101|O|501|home'])
  assert.match(h.node('data-tscope-msg').textContent, /no se guardó/)

  // Recovery draft must NEVER auto-add a new eligible team!
  const recDraft = h.c.btTeamRecoveryDraft({
    team_report: {
      groups: [
        { lid: 101, market: 'O', team_id: 501, side: 'home', matches: 3, signals: 3, net: -1, profit: -2, yield: -33 },
        { lid: 101, market: 'O', team_id: 502, side: 'away', matches: 3, signals: 3, net: 2, profit: 4, yield: 66 }
      ]
    }
  }, 'fresh', { min: 2, profit: 0, y: 10, mode: 'any', keys: ['101|O|501|home'] })
  assert.equal(recDraft.keys.size, 0, 'Recovery must never auto-add different eligible teams')

  // Bad / mismatched server response -> rejected, never calls onSaved
  h = makeHarness({ badResponse: true, draft: { mode: 'any' }, keys: ['101|O|501|home'] })
  await h.node('data-tscope-apply').onclick()
  assert.equal(h.saved.length, 0)
  assert.match(h.node('data-tscope-msg').textContent, /No se pudo confirmar/)

  // Invalidated & revoked states displayed clearly in Bot Summary
  const host = { isConnected: true, html: '', querySelector() { return null }, insertAdjacentHTML(_, s) { this.html += s } }
  h.c.btTeamScopeBotSummary(host, { enabled: true, effective_state: 'invalidated_league_reset', selection: { O: { '101': { home: [501], away: [] } } }, source: { groups: [{ lid: 101, market: 'O', team_id: 501, side: 'home', team_name: 'Alfa FC' }] } })
  assert.match(host.html, /se restauraron las ligas originales/)
  assert.match(host.html, /No se amplía silenciosamente/)
  assert.match(host.html, /Alfa FC/)

  console.log('PASS #154 Backtesting profitable teams filter (synthetic + UI + deduplication + temporal split)')
}

runUi().catch(e => { console.error(e); process.exitCode = 1 })
