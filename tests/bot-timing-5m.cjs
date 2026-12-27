const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')

const root = path.resolve(__dirname, '..')
const html = fs.readFileSync(path.join(root, 'index.html'), 'utf8')
const migration = fs.readFileSync(
  path.join(root, 'supabase/migrations/20261226234500_bot_specific_hours_5m.sql'),
  'utf8',
)
const rollback = fs.readFileSync(
  path.join(root, 'docs/proposals/bot-specific-hours-5m-rollback.sql'),
  'utf8',
)

// 1. Extract and execute the actual frontend timing helpers from index.html
const startIdx = html.indexOf('const scanHours=')
const endIdx = html.indexOf('function loadBookmakers(')
assert.ok(startIdx > 0 && endIdx > startIdx, 'Expected timing helpers block in index.html')
const timingSrc = html.slice(startIdx, endIdx)

const elements = {
  hourOptions: { hidden: false },
  timingHelp: { textContent: '' },
}
const ctx = {
  $: (id) => elements[id],
  esc: (s) => String(s),
}
vm.runInNewContext(timingSrc + '\nthis.__exports = { scanHours, formatScanSlot, formatScanSlots, timing, timingControls, bindTiming };', ctx)
const { scanHours, formatScanSlot, formatScanSlots, timing, timingControls, bindTiming } = ctx.__exports

assert.deepEqual([...scanHours], [48, 24, 12, 6, 3, 1, 0], 'scanHours must preserve existing hours and append 0 (5 min)')
assert.equal(formatScanSlot(48), '48 h')
assert.equal(formatScanSlot(1), '1 h')
assert.equal(formatScanSlot(0), '5 min')

assert.equal(formatScanSlots([24, 6]), '24 h, 6 h')
assert.equal(formatScanSlots([0, 3]), '3 h, 5 min', 'Slots must render in descending canonical order')
assert.equal(formatScanSlots([0]), '5 min')
assert.equal(formatScanSlots(['0', '1']), '1 h, 5 min', 'Stringified JSON numbers must format cleanly')
assert.equal(formatScanSlots([]), '')

assert.equal(timing({ scan_mode: 'hours', scan_hours: [0] }), 'Revisión a 5 min del inicio')
assert.equal(timing({ scan_mode: 'hours', scan_hours: [12, 1, 0] }), 'Revisión a 12 h, 1 h, 5 min del inicio')
assert.equal(timing({ scan_mode: 'hours', scan_hours: [24, 6] }), 'Revisión a 24 h, 6 h del inicio')
assert.equal(timing({ scan_mode: 'hours', scan_hours: [] }), 'Horas específicas')
assert.equal(timing({ scan_mode: 'window24', scan_hours: [] }), 'Cada minuto · De 24 h a 5 min antes')
assert.equal(timing({ scan_mode: 'continuous48', scan_hours: [] }), 'Cada minuto · De 48 h al inicio')

// 2. Verify checkbox rendering with real checks() logic (including falsy value 0)
const makeChecks = (b) => (k, arr) =>
  '<div class=grid>' +
  arr
    .map(
      ([id, n]) =>
        '<label><input type=checkbox name=' +
        k +
        ' value="' +
        id +
        '" ' +
        (b[k]?.includes(id) ? 'checked' : '') +
        '>' +
        n +
        '</label>',
    )
    .join('') +
  '</div>'

const htmlWith5m = timingControls({ scan_mode: 'hours', scan_hours: [3, 0] }, makeChecks({ scan_hours: [3, 0] }))
assert.ok(htmlWith5m.includes('value="0" checked>5 min antes</label>'), '5 min checkbox must render checked when 0 is saved')
assert.ok(htmlWith5m.includes('value="3" checked>3 h antes</label>'), '3 h checkbox must render checked')
assert.ok(htmlWith5m.includes('value="1" >1 h antes</label>'), 'Unselected 1 h checkbox must not be checked')

const htmlWithout5m = timingControls({ scan_mode: 'hours', scan_hours: [6] }, makeChecks({ scan_hours: [6] }))
assert.ok(htmlWithout5m.includes('value="0" >5 min antes</label>'), '5 min checkbox must be unchecked when omitted')

// 3. Verify bindTiming toggles #hourOptions and updates help copy
const fakeForm = { elements: { scan_mode: { value: '', onchange: null } } }
bindTiming(fakeForm, { scan_mode: 'hours', scan_hours: [0] })
assert.equal(fakeForm.elements.scan_mode.value, 'hours')
assert.equal(elements.hourOptions.hidden, false)
assert.ok(elements.timingHelp.textContent.includes('5 min antes'), 'Fixed-schedule help text must explain 5 min pre-kickoff rule')

fakeForm.elements.scan_mode.value = 'window24'
fakeForm.elements.scan_mode.onchange()
assert.equal(elements.hourOptions.hidden, true)

// 4. Verify backtest card and Copilot V2 frozen rules handle slot 5 / scan_hours 0 cleanly
assert.ok(
  html.includes("x.slot===5?'5 min antes':(x.slot/60)+' h antes'"),
  'Backtest card must format slot 5 as 5 min antes instead of 0.0833 h',
)
assert.ok(
  html.includes("x.rules?.scan_mode==='hours'?esc(formatScanSlots(x.rules.scan_hours))"),
  'Copilot V2 frozen rules must format scan_hours with formatScanSlots',
)

// 5. Verify SQL migration and rollback invariants (no new sc_bots columns, strict grants, exact patches)
assert.ok(!/add\s+column/i.test(migration), 'Migration must NOT add columns to sc_bots (preserves to_jsonb signatures)')
assert.ok(migration.includes('select pg_advisory_xact_lock(712092);'), 'Migration must serialize with scanner.scan()')
assert.ok(migration.includes('cardinality(scan_hours) <= 7'), 'Constraint must allow all 7 slots')
assert.ok(migration.includes('array[48, 24, 12, 6, 3, 1, 0]'), 'Constraint must allow 0 alongside 48,24,12,6,3,1')
assert.ok(
  migration.includes('revoke all on function scanner.scan_hours_slots(integer[]) from public, anon, authenticated;'),
  'Internal scan_hours_slots helper must revoke public/anon/authenticated',
)
assert.ok(
  migration.includes(
    'revoke all on function scanner.history_slot_match(integer[], integer, integer, timestamptz, timestamptz, timestamptz) from public, anon, authenticated;',
  ),
  'Internal history_slot_match helper must revoke public/anon/authenticated',
)
assert.ok(migration.includes('and c.minutes_before in (2880,1440,720,360,180,60,5)'), 'scanner.scan() fresh_checks must include 5')
assert.ok(
  migration.includes('c.minutes_before=any(scanner.scan_hours_slots(b.scan_hours))'),
  'scanner.scan() must match slots via scanner.scan_hours_slots',
)
for (const fnName of [
  'sc_backtest_prices',
  'sc_compare_six',
  'sc_compare_frequency',
  'copilot_lab_backtest',
  'copilot_v2_rows',
]) {
  assert.ok(migration.includes(`'${fnName}'`), `Migration must patch ${fnName}`)
  assert.ok(rollback.includes(`'${fnName}'`), `Rollback must restore ${fnName}`)
}
assert.ok(rollback.includes('0 = any(scan_hours)'), 'Rollback must fail closed if bots still use 0 in scan_hours')
assert.ok(migration.includes("notify pgrst, 'reload schema';"), 'Migration must reload PostgREST schema')

console.log('PASS: bot-timing-5m (UI helpers, checkboxes, backtest/copilot display, SQL migration & rollback invariants).')
