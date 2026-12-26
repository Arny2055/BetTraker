// Offline regression tests for T4 (#17): skip link, prefers-reduced-motion, and visible error on historical league lookup failure.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8')

// 1. Verify inline script parses cleanly.
const scriptMatch = html.match(/<script[^>]*>([\s\S]*?)<\/script>/)
assert.ok(scriptMatch, 'index.html inline script missing')
new vm.Script(scriptMatch[1], { filename: 'index.html' })

// 2. Verify skip link markup and styles precede header and target existing <main id=app>.
assert.ok(html.includes('.skipLink{'), 'missing .skipLink rule')
assert.ok(html.includes('.skipLink:focus{'), 'missing .skipLink:focus rule')
const skipIdx = html.indexOf('<a class=skipLink href="#app">Saltar al contenido</a>')
const headerIdx = html.indexOf('<header>')
assert.ok(skipIdx > 0 && skipIdx < headerIdx, 'skip link must appear before <header>')
assert.ok(html.includes('<main id=app></main>'), 'skip link target <main id=app> missing')

// 3. Verify prefers-reduced-motion media query exists inside <style>.
const styleMatch = html.match(/<style>([\s\S]*?)<\/style>/)
assert.ok(styleMatch, 'style block missing')
assert.ok(
  /@media\s*\(\s*prefers-reduced-motion\s*:\s*reduce\s*\)/i.test(styleMatch[1]),
  'missing @media (prefers-reduced-motion: reduce)'
)

// 4. Verify silent catch on historical league lookup was replaced with logged warning and inline role=status notice.
assert.ok(
  html.includes("let savedLeagues=[],missingLeaguesErr=false"),
  'missing missingLeaguesErr flag in edit()'
)
assert.ok(
  !html.includes("if(missing.length)try{savedLeagues=await rowsByIds('leagues',missing,'id,name,country,rank,loaded,active,league_cohort,is_european')}catch{}"),
  'silent catch on historical league lookup must be removed'
)
assert.ok(
  html.includes("missingLeaguesErr=true;console.warn('No se pudieron cargar ligas históricas',e)"),
  'historical league lookup failure must log warning and set flag'
)
assert.ok(
  html.includes("missingLeaguesErr?'<p id=leagueLoadWarn role=status>"),
  'bot editor must render accessible warning when historical league lookup fails'
)

console.log('ux-a11y-errors: ok')
