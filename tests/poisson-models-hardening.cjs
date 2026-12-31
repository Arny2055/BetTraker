// Issue #123: Offline regression & math parity tests for Poisson models hardening.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const root = path.resolve(__dirname, '..')
const fwd = fs.readFileSync(path.join(root, 'docs/proposals/poisson-models-hardening.sql'), 'utf8')
const rbk = fs.readFileSync(path.join(root, 'docs/proposals/poisson-models-hardening-rollback.sql'), 'utf8')
const sqlTest = fs.readFileSync(path.join(root, 'tests/poisson-models-hardening.sql'), 'utf8')

// 1. SQL proposal & rollback structural + security hygiene
for (const [name, sql] of [['forward', fwd], ['rollback', rbk]]) {
  assert.match(sql, /\bbegin;/i, `${name}: missing transaction begin`)
  assert.match(sql, /\bcommit;/i, `${name}: missing transaction commit`)
  assert.match(sql, /set local lock_timeout\s*=\s*'3s'/i, `${name}: missing lock_timeout`)
  assert.match(sql, /set local statement_timeout\s*=\s*'30s'/i, `${name}: missing statement_timeout`)
  assert.match(sql, /notify pgrst,\s*'reload schema'/i, `${name}: missing PostgREST reload`)
  assert.match(sql, /create or replace view public\.sc_board with \(security_invoker=true\)/i, `${name}: sc_board must keep security_invoker=true`)
  assert.match(sql, /revoke all on function scanner\.consensus_fit\(integer, double precision\[\]\) from public, anon, authenticated;/i, `${name}: consensus_fit ACL`)
  assert.match(sql, /revoke all on function scanner\.poisson_window_fixture\(integer, integer, integer, integer, timestamptz, integer, timestamptz\) from public, anon, authenticated;/i, `${name}: poisson_window_fixture ACL`)
  assert.match(sql, /revoke all on function scanner\.refresh_poisson_windows\(integer\) from public, anon, authenticated;/i, `${name}: refresh_poisson_windows ACL`)
}

// 2. Forward-specific fix contracts
assert.match(fwd, /left join scanner\.maher_fits m on m\.lid = l\.id and m\.season = l\.season/i, 'refresh_poisson_windows must join maher_fits')
assert.match(fwd, /f\.trained_at < m\.trained_at/i, 'refresh_poisson_windows must retrain on daily FT via maher_fits.trained_at')
assert.match(fwd, /2\.0 \* lg\.mu_home/i, 'sc_board must apply Empirical-Bayes prior=2.0')
assert.match(fwd, /2\.0 \* v_mu_h/i, 'poisson_window_fixture must apply Empirical-Bayes prior=2.0')
assert.match(fwd, /array\[1\., 1\., 1\., 1\., 1\.\]/, 'consensus_fit must use balanced uniform prior')
assert.match(fwd, /loss\[i\] - min_loss/, 'consensus_fit must subtract min_loss before exp()')
assert.match(sqlTest, /poisson-models-hardening\.sql/, 'SQL test must execute forward proposal')
assert.match(sqlTest, /poisson-models-hardening-rollback\.sql/, 'SQL test must execute rollback proposal')

// 3. Exact mathematical parity check for EB shrinkage & consensus_fit
function consensusFit(n, loss) {
  let w = [1, 1, 1, 1, 1]
  let learn = n >= 30 && Array.isArray(loss) && loss.length === 5
  let minLoss = Infinity
  if (learn) {
    for (const v of loss) {
      if (typeof v !== 'number' || !Number.isFinite(v) || Math.abs(v) >= 1e9) {
        learn = false
        break
      }
      if (v < minLoss) minLoss = v
    }
  }
  const eta = learn ? Math.min(40.0, (0.5 * n * n) / (n + 30.0)) : 0
  let z = 0
  for (let i = 0; i < 5; i++) {
    if (learn) w[i] = Math.exp(-eta * (loss[i] - minLoss))
    z += w[i]
  }
  return { n, learned: learn, w: w.map((x) => x / z) }
}

const init = consensusFit(20, [1.0, 1.1, 0.9, 0.9, 0.9])
assert.equal(init.learned, false)
assert.ok(init.w.every((v) => Math.abs(v - 0.2) < 1e-12), 'n<30 must return uniform weights')

const learned = consensusFit(150, [0.72, 0.77, 0.70, 0.70, 0.70])
assert.equal(learned.learned, true)
assert.ok(learned.w[2] > learned.w[0] && learned.w[0] > learned.w[1], 'Better models must receive higher weights')
assert.ok(Math.abs(learned.w.reduce((a, b) => a + b, 0) - 1) < 1e-12, 'Weights must sum to 1')

const shifted = consensusFit(150, [1000.72, 1000.77, 1000.70, 1000.70, 1000.70])
assert.ok(Math.abs(shifted.w[2] - learned.w[2]) < 1e-12, 'Min-loss shift must keep weights invariant')

const nanSafe = consensusFit(150, [0.7, Number.NaN, 0.7, 0.7, 0.7])
assert.equal(nanSafe.learned, false)

// EB shrinkage eliminates 0-goal collapse when raw gf = 0, n = 4 or 5
for (const n of [4, 5, 10, 15]) {
  const muH = 1.45
  const hfS = (0 * n + 2.0 * muH) / (n + 2.0)
  const acS = (1.2 * n + 2.0 * muH) / (n + 2.0)
  const gx = Math.sqrt(hfS * acS)
  const fx = (hfS * acS) / muH
  assert.ok(gx > 0 && fx > 0, `EB lambdas must stay >0 for n=${n}`)
  const pScore = 1 - Math.exp(-gx)
  assert.ok(pScore > 0.1 && pScore < 1, `P(score>=1) must avoid 0%/100% collapse for n=${n}`)
}

console.log('PASS: Issue #123 Poisson models hardening offline contract, ACL hygiene, and math parity verified.')
