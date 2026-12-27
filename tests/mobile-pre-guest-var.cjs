const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm')
const html=fs.readFileSync(require('node:path').join(__dirname,'..','index.html'),'utf8')
const script=html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1]
new vm.Script(script)
const extract=(a,b)=>script.slice(script.indexOf(a),script.indexOf(b,script.indexOf(a)))
const t=Date.parse('2025-01-01T12:00:00Z'),kick='2025-01-01T11:00:00Z'
const g={id:1,lid:10,season:2025,status:'2H',elapsed:70,kick,h:4,a:5,prices:{'1':[1.8,'Test','2025-01-01T10:40:00Z'],'X':[3.2,'Test','2025-01-01T10:50:00Z'],'2':[5,'Test','2025-01-01T11:01:00Z']}}
let calls=[],failPrice=false
const ctx=vm.createContext({Date,console,esc:x=>String(x),fmt:x=>Number(x).toFixed(2),time:x=>x,api:async url=>{
 calls.push(url)
 if(url.startsWith('games?'))return [{...g,prices:undefined},{...g,id:2,season:2024}]
 if(url.startsWith('prices?')){if(failPrice)throw Error('price read failed');return [
 {fid:1,market:'1',price:1.7,book:'Test',seen:'2025-01-01T10:35:00Z'},
 {fid:1,market:'1',price:1.8,book:'Test',seen:'2025-01-01T10:40:00Z'},
 {fid:1,market:'1',price:9,book:'Test',seen:'2025-01-01T11:01:00Z'},
 {fid:2,market:'X',price:3,book:'Test',seen:'2025-01-01T10:35:00Z'}]}
 throw Error('Unexpected query '+url)
}})
vm.runInContext(extract('const isPlaying=','const localFavKey=')+extract('async function loadPublicPrePrices(','async function loadFavoriteMatches(')+extract('function liveQuoteDisplay(','function fixtureLine(')+'\nthis.test={preQuoteDisplay,liveQuoteMarkup,reportedVarMarkup,loadGuestBoard,loadPublicPrePrices};',ctx)
const f=ctx.test
assert.equal(f.preQuoteDisplay(g,t)[0].price,1.8)
assert.equal(f.preQuoteDisplay(g,t)[2],null,'post-kick price rejected')
assert.match(f.liveQuoteMarkup(g,null),/PRE/)
assert.match(f.liveQuoteMarkup(g,null),/1.80/)
assert.doesNotMatch(f.liveQuoteMarkup(g,null),/5.00/)
const q={fid:1,kick,state:'suspended',expires_at:new Date(Date.now()+60000).toISOString()}
assert.match(f.liveQuoteMarkup(g,q),/SUSP\./)
assert.match(f.liveQuoteMarkup(g,q),/PRE/)
assert.match(f.liveQuoteMarkup(g,{...q,state:'available',prices:[1.9,3.1,5]}),/LIVE/)
const v={fid:1,kick,var_event:{detail:'Goal cancelled',minute:69,team:4,expires_at:'2025-01-01T12:01:00Z'}}
assert.match(f.reportedVarMarkup(g,v,t),/VAR Gol anulado 69/)
for(const e of [{...v.var_event,detail:'Big Chance'},{...v.var_event,detail:'Review'},{...v.var_event,minute:60},{...v.var_event,team:99},{...v.var_event,expires_at:'2025-01-01T11:59:00Z'}])assert.equal(f.reportedVarMarkup(g,{...v,var_event:e},t),'')
;(async()=>{
const rows=await f.loadGuestBoard('start','end',[{id:10,season:2025}])
assert.equal(rows.length,1)
assert.equal(rows[0].prices['1'][0],1.8)
assert.equal(rows[0].prices.X,undefined)
assert.ok(calls.every(x=>x.startsWith('games?')||x.startsWith('prices?')))
const changed=await f.loadPublicPrePrices([{...g,preScheduleChangedAt:Date.parse('2025-01-01T10:45:00Z')}])
assert.equal(changed.size,0,'do not restore quote predating observed reprogramming')
failPrice=true
assert.equal((await f.loadGuestBoard('start','end',[{id:10,season:2025}])).length,1)
console.log('PASS guest restricted read, pre provenance and suspension, verified VAR outcome without inference')
})().catch(e=>{console.error(e);process.exitCode=1})
