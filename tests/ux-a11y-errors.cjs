// Offline regression tests for T4 (#24 / PR #20): skip link focus target, prefers-reduced-motion,
// and real execution of edit() on historical league lookup failure (accessible warning, preserved IDs, sanitized logs).
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8')

// 1. Verify inline script parses cleanly.
const scriptMatch = html.match(/<script[^>]*>([\s\S]*?)<\/script>/)
assert.ok(scriptMatch, 'index.html inline script missing')
new vm.Script(scriptMatch[1], { filename: 'index.html' })

// 2. Verify global a11y/reduced-motion CSS precedes scoped bot theme.
const styleMatch = html.match(/<style>([\s\S]*?)<\/style>/)
assert.ok(styleMatch, 'style block missing')
const themeMarker = styleMatch[1].indexOf('/* BOT VISUAL THEME')
assert.ok(themeMarker > 0, 'BOT VISUAL THEME marker missing')
for (const snippet of ['.skipLink{', '.skipLink:focus{', '#app:focus-visible{']) {
  const idx = styleMatch[1].indexOf(snippet)
  assert.ok(idx > 0 && idx < themeMarker, `${snippet} must appear before /* BOT VISUAL THEME */`)
}
const rmMatch = /@media\s*\(\s*prefers-reduced-motion\s*:\s*reduce\s*\)/i.exec(styleMatch[1])
assert.ok(rmMatch && rmMatch.index < themeMarker, 'prefers-reduced-motion must appear before /* BOT VISUAL THEME */')

// 3. Verify skip link markup precedes <header> and targets focusable <main id=app tabindex="-1">.
const skipIdx = html.indexOf('<a class=skipLink href="#app">Saltar al contenido</a>')
const headerIdx = html.indexOf('<header>')
assert.ok(skipIdx > 0 && skipIdx < headerIdx, 'skip link must appear before <header>')
assert.ok(html.includes('<main id=app tabindex="-1"></main>'), 'skip link target <main id=app tabindex="-1"> missing')

// 4. Verify silent catch on historical league lookup was removed and console.warn does not pass raw error objects.
assert.ok(
  !html.includes("if(missing.length)try{savedLeagues=await rowsByIds('leagues',missing,'id,name,country,rank,loaded,active,league_cohort,is_european')}catch{}"),
  'silent catch on historical league lookup must be removed'
)
assert.ok(
  !html.includes("console.warn('No se pudieron cargar ligas históricas',e)"),
  'console.warn must not log raw error object'
)

// 5. Extract and actually execute edit() verbatim in a VM context.
const startIdx = scriptMatch[1].indexOf('async function edit(')
const endIdx = scriptMatch[1].indexOf("$('games').onclick=")
assert.ok(startIdx > 0 && endIdx > startIdx, 'could not locate edit() boundaries in index.html')
const editSrc = scriptMatch[1].slice(startIdx, endIdx)

const botModelHelper = scriptMatch[1].slice(scriptMatch[1].indexOf('function availableBotModels('), scriptMatch[1].indexOf('let boardModel='))
assert.ok(botModelHelper.startsWith('function availableBotModels('))

async function runEditScenario({ rowsByIds, tableReady = false }) {
  const warnings = []
  const elements = new Map()
  const app = { innerHTML: '' }
  const makeEl = (extra = {}) => ({
    textContent: '',
    value: '',
    checked: false,
    disabled: false,
    style: {},
    dataset: {},
    classList: { toggle() {} },
    setAttribute() {},
    addEventListener() {},
    dispatchEvent() {},
    closest: () => ({ style: {}, textContent: '' }),
    ...extra,
  })
  const form = {
    elements: {
      bookmaker: makeEl(),
      model: makeEl(),
      poisson_window: makeEl({ value: '0' }),
      mode: makeEl(),
    },
    querySelectorAll: sel => {
      if (sel === '[name=leagues]') return []
      return []
    },
    addEventListener() {},
    onsubmit: null,
  }
  elements.set('editor', form)
  elements.set('botHouseHelp', makeEl())
  elements.set('modelHelp', makeEl())
  elements.set('windowHelp', makeEl())
  elements.set('cancel', makeEl())
  elements.set('toggle', makeEl())
  elements.set('leagueSelectionCount', makeEl())
  elements.set('leagueFilter', makeEl())

  const ctx = vm.createContext({
    app,
    tab: '',
    version: 1,
    leagues: [{ id: 39, name: 'Premier League', country: 'England', loaded: true, active: true }],
    rowsByIds,
    esc: s => String(s ?? ''),
    leagueGroupRows: (rows) => rows,
    availableModels: () => '<option value="geo">Geo</option>',
    botStatusBadge: () => '<span>Pausado</span>',
    selectionControls: () => '',
    frequencyPanel: () => '',
    timingControls: () => '',
    yieldPanel: () => '',
    leagueMutePanel: () => '',
    bindTiming: () => {},
    loadBookmakers: () => {},
    bindFrequency: () => ({ mode() {}, read: () => ({}) }),
    bindYield: () => () => ({}),
    bindLeagueMutes: () => () => [],
    geoModel: 'geo',
    consensusModel: 'consensus',
    cmpModel: 'cmp',
    dixonModel: 'dixon',
    maherModel: 'maher',
    forceModel: 'force',
    tablePoissonModel: 'table_poisson_v1',
    pureFrequency: 'frequency_pure_v1',
    bayesFrequency: 'frequency_bayes_v1',
    poissonWindowOf: x => ([0, 5, 10, 15].includes(Number(x?.poisson_window ?? x ?? 0)) ? Number(x?.poisson_window ?? x ?? 0) : 0),
    poissonWindowSubmit: () => undefined,
    $: id => elements.get(id) || makeEl(),
    render: async () => {},
    window: { scrollTo() {} },
    console: { warn: (...args) => warnings.push(args) },
    Error, Set, Number, String, Array, Object, Math, Date, Event: class {}, FormData: class {},
  })

  vm.runInContext(botModelHelper + '\n' + editSrc, ctx, { filename: 'index.html:edit' })
  await ctx.edit({ id: 7, name: 'Bot Hist', model: 'geo', leagues: [39, 999, 888] }, false, false, false, { table_poisson_ready: tableReady })
  return { html: app.innerHTML, warnings }
}

async function run() {
  // 5a. Generic rejection with sensitive detail inside message — must NEVER leak into console.warn.
  const secret = 'SECRET_TOKEN_XYZ_987'
  const errFail = await runEditScenario({
    rowsByIds: async () => { throw new Error(`HTTP 500 internal detail ${secret}`) },
  })
  assert.ok(
    errFail.html.includes('<p id=leagueLoadWarn role=status aria-live="polite">No se pudieron cargar nombres de algunas ligas históricas; se muestran por identificador.</p>'),
    'missing accessible #leagueLoadWarn on rowsByIds failure'
  )
  assert.ok(
    /<input type=checkbox name=leagues value="999" checked>Histórica · Liga 999 \(histórica\/inactiva\)/.test(errFail.html),
    'historical league 999 must stay checked by ID when lookup fails'
  )
  assert.ok(
    /<input type=checkbox name=leagues value="888" checked>Histórica · Liga 888 \(histórica\/inactiva\)/.test(errFail.html),
    'historical league 888 must stay checked by ID when lookup fails'
  )
  assert.ok(
    /<input type=checkbox name=leagues value="39" checked>England · Premier League/.test(errFail.html),
    'active league 39 must remain checked'
  )
  assert.equal(errFail.warnings.length, 1, 'expected exactly one sanitized warning')
  assert.deepEqual(
    JSON.parse(JSON.stringify(errFail.warnings[0])),
    ['No se pudieron cargar ligas históricas', 'fetch_error']
  )
  assert.ok(!JSON.stringify(errFail.warnings).includes(secret), 'sensitive error detail leaked into console.warn')

  // 5b. TimeoutError logs sanitized reason 'timeout'.
  const timeoutFail = await runEditScenario({
    rowsByIds: async () => { const e = new Error('timeout ' + secret); e.name = 'TimeoutError'; throw e },
  })
  assert.deepEqual(
    JSON.parse(JSON.stringify(timeoutFail.warnings[0])),
    ['No se pudieron cargar ligas históricas', 'timeout']
  )
  assert.ok(!JSON.stringify(timeoutFail.warnings).includes(secret))

  // 5c. Successful lookup renders NO warning and emits NO console.warn.
  const okRun = await runEditScenario({
    rowsByIds: async () => [
      { id: 999, name: 'Cup Old', country: 'Spain', loaded: true, active: false },
      { id: 888, name: 'Cup Legacy', country: 'Italy', loaded: true, active: false },
    ],
  })
  assert.ok(!okRun.html.includes('id=leagueLoadWarn'), 'should not show #leagueLoadWarn when lookup succeeds')
  assert.ok(okRun.html.includes('value="999" checked>Spain · Cup Old (histórica/inactiva)'))
  assert.equal(okRun.warnings.length, 0, 'should not warn when lookup succeeds')
  assert.ok(!okRun.html.includes('value="table_poisson_v1"'), 'Unavailable table engine must not appear')
  const readyRun=await runEditScenario({rowsByIds: async()=>[],tableReady:true})
  assert.ok(readyRun.html.includes('value="table_poisson_v1">Poisson de tablas'), 'Ready engine must appear')

  console.log('ux-a11y-errors: ok (focus target, reduced motion, executed edit() error/timeout/success, sanitized logs)')
}

run().catch(err => { console.error(err); process.exit(1) })

