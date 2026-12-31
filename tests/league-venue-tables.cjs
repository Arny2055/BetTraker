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
const syncAccount=()=>true,render=()=>{},accountPage=()=>{},error=e=>{throw e},api=async()=>[]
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
      home:{summary:{teams:2,gp:10,gf:28,ga:8,avg_gf:2.8,avg_ga:0.8},rows:[
        {id:529,name:'FC Barcelona',gp:5,w:5,d:0,l:0,gf:16,ga:4,gd:12,pts:15,ppg:3.0},
        {id:541,name:'Real Madrid',gp:5,w:4,d:0,l:1,gf:12,ga:4,gd:8,pts:12,ppg:2.4}
      ]},
      away:{summary:{teams:2,gp:10,gf:22,ga:7,avg_gf:2.2,avg_ga:0.7},rows:[
        {id:529,name:'FC Barcelona',gp:5,w:4,d:1,l:0,gf:13,ga:3,gd:10,pts:13,ppg:2.6},
        {id:541,name:'Real Madrid',gp:5,w:3,d:1,l:1,gf:9,ga:4,gd:5,pts:10,ppg:2.0}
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
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===1,'tables should be cached without duplicate RPC calls')
 check(noOverflow(),'body overflow on away last 5')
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
    const out = execFileSync(chrome, ['--headless=new', '--no-sandbox', '--disable-gpu', '--disable-dev-shm-usage', '--window-size=1400,1000', '--virtual-time-budget=1200', '--dump-dom', pathToFileURL(outer).href], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024, timeout: 30000, stdio: ['ignore', 'pipe', 'ignore'] })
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
