const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')

const root = path.resolve(__dirname, '..')
const html = fs.readFileSync(path.join(root, 'index.html'), 'utf8')
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261227050000_bot_ev_range_profit_filter.sql'),
  'utf8',
)
const rollback = fs.readFileSync(
  path.join(root, 'docs/proposals/bot-ev-range-profit-filter-rollback.sql'),
  'utf8',
)

// Validate inline script syntax
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])

// Extract EV filter UI helpers
const startIdx = html.indexOf('const evBucketLabels={')
const endIdx = html.indexOf('function backtestPanel(b){')
assert.ok(startIdx > 0 && endIdx > startIdx, 'Expected EV filter UI helpers in index.html')
const src = html.slice(startIdx, endIdx)

const calls = []
const ctx = {
  pureFrequency: 'frequency_pure_v1',
  esc: (s) => String(s ?? ''),
  signed: (n) => (Number(n) > 0 ? '+' : '') + Number(n).toFixed(2),
  confirm: () => true,
  request: async (p, body) => {
    calls.push({ p, body })
    return {
      enabled: body.operation === 'toggle' ? body.enabled : true,
      min_sample: body.min_sample || 30,
      revision: 2,
      seed_valid: body.operation === 'seed_and_enable',
      seed_first_day: body.first_day || null,
      seed_last_day: body.last_day || null,
      buckets: [
        { key: '5_10', seed_n: 30, live_n: 2, total_n: 32, profit: 450, yield_pct: 14.06, active: true },
        { key: '0_3', seed_n: 20, live_n: 0, total_n: 20, profit: 100, yield_pct: 5.0, active: false },
      ],
    }
  },
}
vm.runInNewContext(src + '\nthis.__exports = { evBucketLabels, renderEvFilterPanel, renderEvFilterBacktestAction };', ctx)
const { evBucketLabels, renderEvFilterPanel, renderEvFilterBacktestAction } = ctx.__exports

assert.equal(Object.keys(evBucketLabels).length, 14, 'Must define all 14 canonical EV intervals')

;(async () => {
  // 1. Render panel with active & muted EV buckets
  const elements = {
    '[data-ev-min]': { value: '1' },
    '[data-ev-toggle]': { disabled: false, onclick: null },
    '[data-ev-clear]': { disabled: false, onclick: null },
    '[data-ev-note]': { textContent: '' },
  }
  const rootEl = {
    isConnected: true,
    innerHTML: '',
    querySelector: (sel) => elements[sel] || null,
  }
  let updated = null
  const bot = { id: 'b1', model: 'geo_poisson_v1', stake_unit: 'MXN' }
  renderEvFilterPanel(
    rootEl,
    bot,
    {
      enabled: true,
      min_sample: 30,
      revision: 1,
      seed_valid: true,
      seed_first_day: '2026-12-01',
      seed_last_day: '2026-12-26',
      buckets: [
        { key: '5_10', seed_n: 30, live_n: 2, total_n: 32, profit: 450, yield_pct: 14.06, active: true },
        { key: '0_3', seed_n: 20, live_n: 0, total_n: 20, profit: 100, yield_pct: 5.0, active: false },
      ],
    },
    (s) => {
      updated = s
    },
  )
  assert.ok(rootEl.innerHTML.includes('5% a < 10%'))
  assert.ok(rootEl.innerHTML.includes('Enviando alertas'))
  assert.ok(rootEl.innerHTML.includes('32 señales (30 BT + 2 reales)'))
  assert.ok(rootEl.innerHTML.includes('Silenciado'))

  // Toggle calls RPC
  await elements['[data-ev-toggle]'].onclick()
  assert.equal(calls.length, 1)
  assert.equal(calls[0].p, 'rest/v1/rpc/sc_bot_ev_filter')
  assert.equal(calls[0].body.operation, 'toggle')
  assert.equal(calls[0].body.enabled, false)
  assert.equal(calls[0].body.min_profit, 5)
  assert.equal(calls[0].body.min_sample, 30)
  assert.ok(rootEl.innerHTML.includes('data-ev-min min=30'))
  assert.ok(updated)

  // 2. Backtest seed action calls seed_and_enable with server-verified range
  const seedEls = {
    '[data-ev-seed-apply]': { disabled: false, onclick: null },
    '[data-ev-seed-min]': { value: '1' },
    '[data-ev-seed-profit]': { value: '5' },
    '[data-ev-seed-note]': { textContent: '' },
  }
  const seedRoot = {
    isConnected: true,
    innerHTML: '',
    querySelector: (sel) => seedEls[sel] || null,
  }
  renderEvFilterBacktestAction(
    seedRoot,
    bot,
    { model: bot.model, house: null, total: 1, series: [[1, 39, 'O', 0.9, 0.6, 100, 50, 150, 'ok', [1.9, 7.5, 'Bet365']]] },
    { first_day: '2026-12-01', last_day: '2026-12-26', house: '' },
    () => ({ min_sample: 30, min_profit: 5, revision: 1 }),
    () => {},
  )
  await seedEls['[data-ev-seed-apply]'].onclick()
  assert.equal(calls.length, 2)
  assert.ok(seedRoot.innerHTML.includes('data-ev-seed-min min=30'))
  assert.equal(calls[1].body.operation, 'seed_and_enable')
  assert.equal(calls[1].body.min_sample, 30)
  assert.equal(calls[1].body.min_profit, 5)
  assert.ok(seedEls['[data-ev-seed-note]'].textContent.includes('Profit ≥ 5'))

  // 3. SQL migration and rollback invariants
  assert.ok(!/alter\s+table\s+public\.sc_bots/i.test(migration), 'Must NOT add columns to public.sc_bots')
  assert.ok(migration.includes('alter table scanner.bot_ev_filter enable row level security;'))
  assert.ok(migration.includes('revoke all on scanner.bot_ev_filter from public, anon, authenticated;'))
  assert.ok(migration.includes('revoke all on function public.sc_bot_ev_filter(uuid, text, boolean, integer, date, date, text, bigint) from public, anon;'))
  assert.ok(migration.includes('grant execute on function public.sc_bot_ev_filter(uuid, text, boolean, integer, date, date, text, bigint) to authenticated;'))
  assert.ok(migration.includes('scanner.ev_range_silent(b,a.model,a.ev)'))
  assert.ok(rollback.includes('drop table if exists scanner.bot_ev_filter;'))

  console.log('PASS: bot-ev-profit-filter (14 EV buckets, UI toggle & backtest seed, SQL security & rollback invariants).')
})().catch((e) => {
  console.error(e)
  process.exitCode = 1
})
