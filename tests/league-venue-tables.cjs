// Issue #125: Offline contract, UI rendering, and Chromium viewport tests for League Home/Away tables.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const vm = require('node:vm')
const { execFileSync } = require('node:child_process')
const { pathToFileURL } = require('node:url')

const root = path.resolve(__dirname, '..')
const html = fs.readFileSync(path.join(root, 'index.html'), 'utf8')
const fwd = fs.readFileSync(path.join(root, 'docs/proposals/league-venue-tables.sql'), 'utf8')
const rbk = fs.readFileSync(path.join(root, 'docs/proposals/league-venue-tables-rollback.sql'), 'utf8')

// 1. Validate inline script syntax & SQL proposal hygiene
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])
for (const [name, sql] of [['forward', fwd], ['rollback', rbk]]) {
  assert.match(sql, /\bbegin;/i, `${name}: missing begin`)
  assert.match(sql, /\bcommit;/i, `${name}: missing commit`)
  assert.match(sql, /set local lock_timeout\s*=\s*'3s'/i, `${name}: missing lock_timeout`)
  assert.match(sql, /notify pgrst,\s*'reload schema'/i, `${name}: missing pgrst reload`)
}
assert.match(fwd, /revoke all on function public\.sc_league_tables\(integer\) from public, anon;/i)
assert.match(fwd, /grant execute on function public\.sc_league_tables\(integer\) to authenticated;/i)
assert.match(rbk, /drop function if exists public\.sc_league_tables\(integer\);/i)

// Ensure League Tables CSS remains strictly before BOT VISUAL THEME
assert.ok(html.indexOf('#scores .lgTabs') > 0 && html.indexOf('#scores .lgTabs') < html.indexOf('/* BOT VISUAL THEME'), 'League tables CSS must precede BOT VISUAL THEME')

// 2. Unit & real Chromium 320 / 390 / 1280px interaction tests
const slice = (a, b) => {
  const x = html.indexOf(a), y = html.indexOf(b, x)
  assert.ok(x >= 0 && y > x, a)
  return html.slice(x, y)
}
const source = slice('const geoModel=', 'async function render(next=tab)') + slice('function nextOdds(', 'function validClose(')
const setup = `
const $=id=>document.getElementById(id),app=typeof document==='undefined'?null:$('app')
const zone='America/Mexico_City',date=d=>new Date(d).toISOString().slice(0,10),time=d=>new Date(d).toISOString().slice(11,16)
const fmt=x=>Number(x).toFixed(2),signed=x=>fmt(x),esc=x=>String(x??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;')
const markets=['1','X','2','O','U','Y','N'],labels={'1':'Local',X:'Empate','2':'Visitante',O:'Over 2.5',U:'Under 2.5',Y:'BTTS Sí',N:'BTTS No'}
const day=date(Date.now()),version=1,tab='games',leagues=[{id:140,name:'La Liga',country:'Spain',season:2026}],pushOptions=[['goal','Goles']],defaultEvents=['goal'],pushControl=()=>'',togglePhone=async()=>{},jumpGame=null
let session={email:'synthetic@example.invalid'},calls=[]
const syncAccount=()=>true,render=()=>{},accountPage=()=>{},error=e=>{throw e}
let scoreUpdates=[]
const api=async path=>path.startsWith('games?')?scoreUpdates:[]
const scoreIntervals=[]
const setInterval=(fn,ms)=>{scoreIntervals.push({fn,ms});return scoreIntervals.length},clearInterval=()=>{}
const future=new Date(Date.now()+3600000).toISOString(),past=new Date(Date.now()-3600000).toISOString()
const g={id:7,lid:140,h:529,a:541,home:'FC Barcelona',away:'Real Madrid',kick:future,status:'NS',hg:null,ag:null,hn:10,an:10,x:1.8,y:1.2,probs:{'1':.5,X:.25,'2':.25,O:.55,U:.45,Y:.52,N:.48},prices:{}}
const sampleTables={
  lid:140,season:2026,name:'La Liga',country:'Spain',as_of:past,
  tables:{
    season:{
      home:{summary:{teams:2,gp:18,gf:61,ga:17,avg_gf:3.389,avg_ga:0.944},rows:[
        {id:529,name:'FC Barcelona',gp:10,w:9,d:0,l:1,gf:36,ga:11,gd:25,pts:27,ppg:2.7},
        {id:541,name:'Real Madrid',gp:8,w:7,d:0,l:1,gf:25,ga:6,gd:19,pts:21,ppg:2.63}
      ]},
      away:{summary:{teams:2,gp:18,gf:57,ga:15,avg_gf:3.167,avg_ga:0.833},rows:[
        {id:529,name:'FC Barcelona',gp:8,w:8,d:0,l:0,gf:35,ga:7,gd:28,pts:24,ppg:3.0},
        {id:541,name:'Real Madrid',gp:10,w:7,d:1,l:2,gf:22,ga:8,gd:14,pts:22,ppg:2.2}
      ]}
    },
    '5':{
      model_pool:{games:12,mu_home:2.1,mu_away:1.3},
      home:{summary:{teams:2,gp:10,gf:28,ga:8,avg_gf:2.8,avg_ga:0.8},rows:[
        {id:529,name:'FC Barcelona',gp:5,w:5,d:0,l:0,gf:16,ga:4,gd:12,pts:15,ppg:3.0},
        {id:541,name:'Real Madrid',gp:5,w:4,d:0,l:1,gf:12,ga:4,gd:8,pts:12,ppg:2.4}
      ]},
      away:{summary:{teams:3,gp:8,gf:22,ga:7,avg_gf:2.75,avg_ga:0.875},rows:[
        {id:529,name:'FC Barcelona',gp:5,w:4,d:1,l:0,gf:13,ga:3,gd:10,pts:13,ppg:2.6},
        {id:541,name:'Real Madrid',gp:3,w:2,d:1,l:0,gf:9,ga:4,gd:5,pts:7,ppg:2.33},
        {id:542,name:'Equipo sin muestra',gp:0,w:0,d:0,l:0,gf:0,ga:0,gd:0,pts:0,ppg:null}
      ]}
    },
    '10':{home:{summary:{teams:2,gp:18,gf:61,ga:17,avg_gf:3.389,avg_ga:0.944},rows:[]},away:{summary:{teams:2,gp:18,gf:57,ga:15,avg_gf:3.167,avg_ga:0.833},rows:[]}},
    '15':{home:{summary:{teams:2,gp:18,gf:61,ga:17,avg_gf:3.389,avg_ga:0.944},rows:[]},away:{summary:{teams:2,gp:18,gf:57,ga:15,avg_gf:3.167,avg_ga:0.833},rows:[]}}
  }
}
const request=async(p,b)=>{calls.push({p,b});if(p.endsWith('sc_league_tables'))return sampleTables;return []}
`
const unitHtml = vm.runInNewContext(setup + source + `leagueTableHtml(sampleTables,'home','season')`, { document: { getElementById: () => null } })
assert.match(unitHtml, /Tabla Local · Temporada 2026/)
assert.match(unitHtml, /FC Barcelona/)
assert.match(unitHtml, /\+25/)
assert.match(unitHtml, /2\.70/)
assert.match(unitHtml, /Media por partido/)
const partial = vm.runInNewContext(setup + source + `leagueTableHtml(sampleTables,'away','5')`, { document: { getElementById: () => null } })
assert.match(partial, /Muestra completa: 1\/3/)
assert.match(partial, /Muestra incompleta de 5 partidos/)
assert.match(partial, /Equipo sin muestra/)
assert.match(partial, /12 partidos únicos/)
assert.match(partial, /Media goles local <b>2\.10/)
assert.match(partial, /class=lgPpg>—/)
assert.match(partial, /<tfoot>[\s\S]*<td>—<\/td><\/tr><\/tfoot>/)
const empty = vm.runInNewContext(setup + source + `leagueTableHtml({tables:{'5':{home:{rows:[{id:1,name:'A',gp:0,ppg:0}],summary:{gp:0}}}}},'home','5')`, { document: { getElementById: () => null } })
assert.match(empty, /Sin resultados FT elegibles/)
assert.doesNotMatch(empty, /lgStandings/)
const parity = fs.readFileSync(path.join(root, 'docs/proposals/league-venue-parity.sql'), 'utf8')
const parityRollback = fs.readFileSync(path.join(root, 'docs/proposals/league-venue-parity-rollback.sql'), 'utf8')
for(const sql of [parity, parityRollback]){
  assert.match(sql, /create or replace function public\.sc_league_tables/)
  assert.match(sql, /security definer/i)
  assert.match(sql, /set search_path = ''/)
  assert.doesNotMatch(sql, /\b(?:grant execute|revoke all|drop function)\b/i)
}
assert.match(parity, /scanner\.window_training_games\(p_lid, v_as_of\)/)
assert.match(parity, /select distinct wkey, id, hg, ag/)
assert.ok(parityRollback.includes(fwd.slice(fwd.indexOf('create or replace function'), fwd.indexOf('revoke all on function'))))


const probe = `
const check=(v,m)=>{if(!v)throw Error(m)}
const wait=()=>new Promise(r=>setTimeout(r,40))
async function run(){
 openedLeague=140;scoreboard([g],false,[],version,past,future,{matches:{}})
 const noOverflow=()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth
 check(!!document.querySelector('[data-league-tab="tables"]'),'missing Tablas button')
 document.querySelector('[data-league-tab="tables"]').click();await wait()
 check(document.querySelector('[data-league-tab="tables"]').getAttribute('aria-selected')==='true','Tablas active')
 check(document.querySelector('.lgStandings tbody').textContent.includes('FC Barcelona')&&document.querySelector('.lgStandings tbody').textContent.includes('2.70'),'home season rows rendered')
 check(noOverflow(),'body overflow on home season')
 document.querySelector('[data-lg-side="away"]').click();await wait()
 check(document.querySelector('.lgTableHead').textContent.includes('Tabla Visitante')&&document.querySelector('.lgStandings tbody').textContent.includes('3.00'),'away switch works')
 document.querySelector('[data-lg-win="5"]').click();await wait()
 check(document.querySelector('.lgTableHead').textContent.includes('Últimos 5')&&document.querySelector('.lgStandings tbody').textContent.includes('2.60'),'window 5 switch works')
 check(document.querySelector('.lgTableCard').textContent.includes('Muestra completa: 1/3'),'partial coverage')
 check(document.querySelector('.lgTableCard').textContent.includes('12 partidos únicos'),'deduplicated reference')
 check(document.querySelector('.lgStandings tbody tr:last-child .lgPpg').textContent==='—','missing PPP is not zero')
 check(document.querySelector('.lgStandings tfoot td:last-child').textContent==='—','PPP column has no goal means')
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===1,'tables should be cached without duplicate RPC calls')
 check(noOverflow(),'body overflow on away last 5')
 document.querySelector('[data-league-tab="poisson"]').click();await wait()
 check(document.querySelector('[data-league-tab="poisson"]').getAttribute('aria-selected')==='true','Poisson tab active')
 check(document.querySelector('.tpBody').textContent.includes('Muestra insuficiente')&&!document.querySelector('.tpMatrix'),'5 window rejects incomplete sample')
 document.querySelector('[data-lg-win="season"]').click();await wait()
 check(document.querySelector('.tpMatrix tbody').rows.length===9,'matrix has 9 rows')
 check(document.querySelector('.tpMatrix tbody tr').cells.length===10,'matrix has 9 score columns')
 check(document.querySelector('.tpBody').textContent.includes('Cuota justa')&&document.querySelector('.tpBody').textContent.includes('Más de 1.5'),'full markets')
 check(noOverflow(),'body overflow on Poisson season')
 const pick=(key,val)=>{const el=document.querySelector('[data-tp-field="'+key+'"]');el.value=val;el.dispatchEvent(new Event('change',{bubbles:true}))}
 pick('fixture','simulation');await wait()
 pick('home','541');await wait();pick('away','529');await wait()
 check(document.querySelector('.tpBody').textContent.includes('Simulación hipotética')&&document.querySelector('.tpMatrix'),'hypothetical matchup')
 document.querySelector('[data-lg-win="5"]').click();await wait()
 check(document.querySelector('.tpMatrix'),'complete rolling sample')
 pick('smooth','pure');await wait()
 check(document.querySelector('[data-tp-field="smooth"]').value==='pure','pure selection retained')
 check(noOverflow(),'body overflow on Poisson simulation')
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===1,'Poisson reuses tables RPC')
 pick('fixture',String(g.id));await wait()
 document.querySelector('[data-league-tab="tables"]').click();await wait()
 check(document.querySelector('.lgStandings tbody').textContent.includes('2.60'),'return to prior tables')

 const tick=scoreIntervals.find(x=>x.ms===15000).fn
 g.status='2H';g.hg=0;g.ag=0
 scoreUpdates=[{id:g.id,kick:g.kick,status:'2H',hg:1,ag:0}]
 await tick();await wait()
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===1,'live score should not invalidate FT tables')
 sampleTables.tables['5'].away.rows[0].ppg=2.80
 scoreUpdates=[{id:g.id,kick:g.kick,status:'FT',hg:1,ag:0}]
 await tick();await wait()
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===2,'FT triggers one query')
 check(document.querySelector('.lgStandings tbody').textContent.includes('2.80'),'table refreshed without switching view')
 document.querySelector('[data-league-tab="poisson"]').click();await wait()
 check(!document.querySelector('.tpMatrix')&&document.querySelector('.tpBody').textContent.includes('El partido ya comenzó'),'FT cannot be recomputed using current tables')
 document.querySelector('[data-league-tab="tables"]').click();await wait()

 sampleTables.tables['5'].away.rows[0].ppg=2.90
 scoreUpdates=[{id:g.id,kick:g.kick,status:'FT',hg:2,ag:0}]
 await tick();await wait()
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===3,'FT correction triggers one query')
 check(document.querySelector('.lgStandings tbody').textContent.includes('2.90'),'correction rendered')
 await tick();await wait()
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===3,'unchanged result no extra query')
 check(noOverflow(),'body overflow after automatic refresh')
 stopScores();return {width:window.innerWidth,ok:true}
}
run().then(r=>parent.document.body.dataset.probe=JSON.stringify(r)).catch(e=>parent.document.body.dataset.probe=JSON.stringify({ok:false,error:e.stack}))
`
const chrome = ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser'].find((p) => fs.existsSync(p))
assert.ok(chrome, 'Chromium required')
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'betags-lgtbl-')), outer = path.join(dir, 'viewport.html')
const css = html.match(/<style>([\s\S]*?)<\/style>/)[1]
try {
  const frame = '<!doctype html><html><head><meta charset=utf-8><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; img-src data:"><style>' + css + '</style></head><body><div id=msg></div><main id=app></main><script>' + setup + source + probe + '</script></body></html>'
  for (const width of [320, 390, 1280]) {
    fs.writeFileSync(outer, '<!doctype html><html><body><iframe style="border:0" width="' + width + '" height="850" srcdoc="' + frame.replaceAll('&', '&amp;').replaceAll('"', '&quot;') + '"></iframe></body></html>')
    const out = execFileSync(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu', '--disable-dev-shm-usage', '--window-size=1400,1000', '--virtual-time-budget=3500', '--dump-dom', pathToFileURL(outer).href], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024, timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] })
    const match = out.match(/<body[^>]*data-probe="([^"]+)"/)
    assert.ok(match, 'Missing Chromium probe at ' + width)
    const result = JSON.parse(match[1].replaceAll('&quot;', '"').replaceAll('&amp;', '&'))
    assert.equal(result.ok, true, result.error)
    assert.equal(result.width, width)
    console.log('PASS: League venue tables Chromium ' + width + 'px')
  }
} finally {
  fs.rmSync(dir, { recursive: true, force: true })
}
console.log('PASS: Issue #125 league venue tables contract, SQL hygiene, and Chromium tests passed.')
