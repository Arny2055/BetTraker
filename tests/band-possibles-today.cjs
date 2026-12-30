const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const source=html.slice(html.indexOf('let possibleBotFilterPreference='),html.indexOf('async function botList(v)'))
const now=Date.parse('2026-12-30T15:00:00Z'),asOf=new Date(now).toISOString()
const date=x=>new Date(x).toLocaleDateString('sv-SE',{timeZone:'America/Mexico_City'})
const row={fid:1,lid:1,home:'Local',away:'Visita',kick:'2026-12-30T20:00:00Z',day:0,market:'O',prob:.6,ev:8,price:1.8,book:'Casa',seen:asOf}
const pure={...row,prob:null,ev:null}
const page=(id,rows,next=null)=>({as_of:asOf,bot:id?{id,name:'Bot '+id}:null,rows,next})
const calls=[],timers=new Map(),subscriptions=new Map();let timerId=0,release
const events={addEventListener:(k,fn)=>{if(!subscriptions.has(k))subscriptions.set(k,new Set());subscriptions.get(k).add(fn)},removeEventListener:(k,fn)=>subscriptions.get(k)?.delete(fn)}
let lookup=(args)=>Promise.resolve(page(null,[]))
const ctx=vm.createContext({date,time:x=>new Date(x).toISOString().slice(11,16),labels:{O:'Over 2.5'},leagues:[{id:1,name:'Liga'}],evBucketLabels:{},esc:x=>String(x).replaceAll('<','&lt;'),fmt:x=>Number(x).toFixed(2),signed:x=>String(x),Date:class extends Date{static now(){return now}},document:{...events,body:{}},window:events,MutationObserver:class{observe(){}disconnect(){}},setTimeout:(fn,ms)=>{const id=++timerId;timers.set(id,fn);return id},clearTimeout:id=>timers.delete(id),request:(url,args)=>{assert.equal(url,'rest/v1/rpc/sc_band_possibles_today');calls.push({...args});return lookup(args)}})
vm.runInContext(source,ctx)
const {evTodayGroups,evTodayMarkup,bindEvToday}=ctx
const makePanel=()=>{const nodes=Object.fromEntries(['status','rows','refresh','count'].map(k=>[k,{}]));const panel={open:false,querySelector:k=>nodes[k.match(/data-ev-today-(\w+)/)[1]]};return {panel,nodes}}
const drain=async()=>{for(let i=0;i<10;i++)await new Promise(r=>setImmediate(r))}
;(async()=>{
 const mixed=evTodayGroups([page('a',[row,row]),page('b',[pure])],now,'odds')
 assert.equal(mixed.matches.length,1);assert.equal(mixed.matches[0].entries.size,2)
 const oddsMarkup=evTodayMarkup(mixed,'odds');assert.match(oddsMarkup,/<strong>Cuota 1.80<\/strong>/);assert.match(oddsMarkup,/Frecuencias históricas/);assert.doesNotMatch(oddsMarkup,/Prob\. 0\.00|EV null|NaN/)
 assert.throws(()=>evTodayGroups([page('a',[pure])],now,'prob'),/Datos no válidos/)
 assert.throws(()=>evTodayGroups([page('a',[pure])],now,'ev'),/Datos no válidos/)
 assert.throws(()=>evTodayGroups([page('a',[{...pure,ev:8}])],now,'odds'),/Datos no válidos/)
 assert.match(evTodayMarkup(evTodayGroups([page('a',[row])],now,'prob'),'prob'),/<strong>Prob\. 60\.00%<\/strong>/)
 const p=makePanel(),o=makePanel();let alive=true
 bindEvToday(p.panel,()=>alive,3,'prob');bindEvToday(o.panel,()=>alive,3,'odds')
 await drain();assert.equal(calls.length,0,'Closed panels perform no reads')
 lookup=({dimension,after_bot})=>dimension==='prob'&&!after_bot?new Promise(r=>release=r):Promise.resolve(dimension==='prob'?page('b',[row]):page('c',[pure]))
 p.panel.open=true;p.panel.ontoggle();o.panel.open=true;o.panel.ontoggle();await drain()
 assert.deepEqual(calls,[{dimension:'prob',after_bot:null}],'Aggregate requests share one queue')
 release(page('a',[row],'a'));await drain()
 assert.deepEqual(calls,[{dimension:'prob',after_bot:null},{dimension:'prob',after_bot:'a'},{dimension:'odds',after_bot:null}])
 assert.equal(p.nodes.count.textContent,'1 partido');assert.equal(o.nodes.count.textContent,'1 partido')
 assert.match(p.nodes.rows.innerHTML,/Bot a/);assert.match(p.nodes.rows.innerHTML,/Bot b/);assert.doesNotMatch(p.nodes.rows.innerHTML,/Bot c/)
 assert.match(o.nodes.rows.innerHTML,/Bot c/);assert.doesNotMatch(o.nodes.rows.innerHTML,/Bot a/)
 assert.equal(timers.size,2)
 p.panel.open=false;p.panel.ontoggle();assert.equal(timers.size,1)
 assert.equal(subscriptions.get('focus').size,1)
 lookup=async()=>page(null,[]);await o.nodes.refresh.onclick();assert.match(o.nodes.status.textContent,/filtro de cuotas habilitado/)
 lookup=async()=>{throw Error('offline')};await o.nodes.refresh.onclick();assert.match(o.nodes.status.textContent,/No se pudo completar/);assert.equal(o.nodes.rows.innerHTML,'')
 lookup=()=>new Promise(r=>release=r);const pending=o.nodes.refresh.onclick();await drain();alive=false;release(page('c',[pure]));await pending
 assert.equal(o.nodes.rows.innerHTML,'','Discard results after leaving account/view')
 o.panel.open=false;o.panel.ontoggle();assert.equal(timers.size,0)
 assert.match(html,/if\(access\.ev_filter===true\)\{[\s\S]*\['prob','Posibles probabilidad de hoy','probabilidad'\],\['odds','Posibles cuotas de hoy','cuotas'\]/)
 assert.match(html,/bindEvToday\(panel,\(\)=>version===v&&session\?\.email===owner&&panel\.isConnected,bs.length\+1,dimension\)/)
 console.log('PASS: filter-specific today panels, lazy serialized reads, current account, grouped matches, frequency-only odds, errors and cleanup.')
})().catch(e=>{console.error(e);process.exitCode=1})
