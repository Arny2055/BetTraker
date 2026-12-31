// #129: offline regression of league refresh, races, retry and account isolation.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const a=html.indexOf('const leagueTableCache='),b=html.indexOf('function scoreboard(',a)
assert.ok(a>=0&&b>a)
const s=html.slice(a,b)
const setup=`
let clock=1000000,session={email:'one@example.invalid'},requests=[]
const Date={now:()=>clock,parse:s=>Number(s)}
const document={hidden:false},navigator={onLine:true}
const esc=x=>String(x??''),crest=()=>''
const request=(p,b)=>new Promise((resolve,reject)=>requests.push({p,b,resolve,reject}))
const makeRoot=id=>{const box={dataset:{lid:String(id)},isConnected:true,innerHTML:''};return {box,querySelector:()=>box}}
const data=n=>({season:n,tables:{season:{home:{summary:{gp:1},rows:[{id:1,name:'Synthetic '+n,gp:1,ppg:n}]}}}})
const next=async()=>{for(let i=0;i<8;i++)await Promise.resolve()}
`
const run=`
(async()=>{
 const r=makeRoot(1),r2=makeRoot(2)
 const live={status:'2H',hg:0,ag:0,kick:'100'},ft={status:'FT',hg:1,ag:0,kick:'100'}
 assert(!leagueTableResultChanged(live,{...live,hg:1}))
 assert(leagueTableResultChanged(live,ft))
 assert(leagueTableResultChanged(ft,{...ft,hg:2}))
 assert(leagueTableResultChanged(ft,{...ft,kick:'200'}))
 assert(leagueTableResultChanged(ft,live))
 assert(!leagueTableResultChanged(ft,{...ft}))
 let p=loadLeagueTables(r,1),q=loadLeagueTables(r,1)
 assert.equal(requests.length,1,'one concurrent RPC')
 requests[0].resolve(data(1));await Promise.all([p,q])
 assert.match(r.box.innerHTML,/Synthetic 1/)
 p=loadLeagueTables(r2,2);requests[1].resolve(data(2));await p
 invalidateLeagueTables(1)
 refreshOpenLeagueTables(r2);assert.equal(requests.length,2,'no query for unrelated league')
 refreshOpenLeagueTables(r);assert.equal(requests.length,3)
 assert.match(r.box.innerHTML,/Synthetic 1/,'keep previous table during fetch')
 invalidateLeagueTables(1) // another FT happens during the previous request
 refreshOpenLeagueTables(r);assert.equal(requests.length,3,'no simultaneous pending query')
 requests[2].resolve(data(3));await next()
 assert.doesNotMatch(r.box.innerHTML,/Synthetic 3/,'stale response discarded')
 refreshOpenLeagueTables(r);assert.equal(requests.length,4)
 requests[3].resolve(data(4));await next();assert.match(r.box.innerHTML,/Synthetic 4/)
 refreshOpenLeagueTables(r);assert.equal(requests.length,4,'fresh table uses cache')
 clock+=leagueTableTtl
 document.hidden=true;refreshOpenLeagueTables(r);assert.equal(requests.length,4)
 document.hidden=false;navigator.onLine=false;refreshOpenLeagueTables(r);assert.equal(requests.length,4)
 navigator.onLine=true;refreshOpenLeagueTables(r);assert.equal(requests.length,5,'TTL recovery without score change')
 requests[4].reject(Error('offline'));await next()
 assert.match(r.box.innerHTML,/Synthetic 4/);assert.match(r.box.innerHTML,/última consulta/)
 refreshOpenLeagueTables(r);assert.equal(requests.length,5,'failed query backs off')
 clock+=leagueTableRetryMs;refreshOpenLeagueTables(r);assert.equal(requests.length,6)
 const newRoot=makeRoot(1);r.box.isConnected=false;session={email:'two@example.invalid'}
 p=loadLeagueTables(newRoot,1);assert.equal(requests.length,7)
 assert.doesNotMatch(newRoot.box.innerHTML,/Synthetic 4/,'no cross-account stale content')
 requests[5].resolve(data(5));await next();assert.doesNotMatch(newRoot.box.innerHTML,/Synthetic 5/)
 requests[6].resolve(data(6));await p;assert.match(newRoot.box.innerHTML,/Synthetic 6/)
 assert.equal(leagueTableCache.get(1).data.season,6)
 session=null;await loadLeagueTables(newRoot,1)
 assert.equal(leagueTableCache.size,0);assert.match(newRoot.box.innerHTML,/Inicia sesión/)
})()
`
vm.runInNewContext(setup+s+run,{assert}).then(()=>console.log('PASS: league refresh/FT, isolation, request deduplication, stale rejection, TTL and retry')).catch(e=>{console.error(e);process.exitCode=1})
