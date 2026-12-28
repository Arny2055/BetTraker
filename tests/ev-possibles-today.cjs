const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const source=html.slice(html.indexOf('let possibleBotFilterPreference='),html.indexOf('async function botList(v)'))
let now=Date.parse('2026-12-28T15:00:00Z');const asOf=new Date(now).toISOString()
const timers=new Map(),listeners=new Map();let timerId=0,observerCallback=null
const target={addEventListener:(k,fn)=>listeners.set(k,fn),removeEventListener:(k,fn)=>{if(listeners.get(k)===fn)listeners.delete(k)}}
const advance=t=>{now=Date.parse(t);for(const [id,job] of [...timers])if(job.at<=now){timers.delete(id);job.fn()}}
const date=x=>new Date(x).toLocaleDateString('sv-SE',{timeZone:'America/Mexico_City'})
const ctx=vm.createContext({date,time:x=>new Date(x).toISOString().slice(11,16),labels:{O:'Over 2.5',Y:'BTTS Sí'},leagues:[{id:1,name:'Liga'}],evBucketLabels:{'5_10':'5–10%'},esc:x=>String(x).replaceAll('<','&lt;'),fmt:x=>Number(x).toFixed(2),signed:x=>String(x),Date:class extends Date{static now(){return now}},document:{...target,body:{}},window:target,MutationObserver:class{constructor(fn){observerCallback=fn}observe(){}disconnect(){observerCallback=null}},setTimeout:(fn,ms)=>{const id=++timerId;timers.set(id,{fn,at:now+ms});return id},clearTimeout:id=>timers.delete(id),request:(path,args)=>{assert.equal(path,'rest/v1/rpc/sc_ev_possibles_today');return query(args.after_bot)}})
vm.runInContext(source,ctx)
const {evTodayGroups,loadEvToday,evTodayMarkup,bindEvToday}=ctx
const row={fid:1,lid:1,home:'<Local>',away:'Visita',kick:'2026-12-28T20:00:00Z',day:0,market:'O',prob:.6,ev:8,price:1.8,book:'Casa',seen:asOf,bucket:'5_10'}
const page=(id,rows,next=null)=>({as_of:asOf,bot:id?{id,name:'Bot '+id}:null,rows,next})
let query=async()=>{throw Error('unexpected call')}
const drain=async()=>{for(let i=0;i<10;i++)await new Promise(r=>setImmediate(r))}
;(async()=>{
 const a=page('a',[row,row,{...row,market:'Y'},{...row,fid:2,kick:'2026-12-28T11:00:00Z'},{...row,fid:3,day:1,kick:'2026-12-29T20:00:00Z'}],'a')
 const b=page('b',[row,{...row,fid:4,kick:'2026-12-28T17:00:00Z'}])
 const grouped=evTodayGroups([a,b],now)
 assert.equal(grouped.matches.length,2);assert.equal(grouped.matches[0].fid,4)
 assert.equal(grouped.matches[1].entries.size,3)
 const markup=evTodayMarkup(grouped);assert.match(markup,/&lt;Local>/);assert.match(markup,/Bot a/);assert.match(markup,/Bot b/);assert.match(markup,/5–10%/)
 assert.equal(evTodayGroups([a,page('b',[{...row,kick:'2026-12-28T21:00:00Z'}])],now).conflicts,1)
 assert.equal(evTodayGroups([page(null,[])],now).matches.length,0)
 assert.throws(()=>evTodayGroups([{...a,as_of:'2026-12-27T15:00:00Z'}],now),/fecha/)
 const calls=[];query=async(after)=>{calls.push(after);return after?b:a}
 const result=await loadEvToday(()=>true,3,()=>{})
 assert.equal(result.length,2);assert.deepEqual(calls,[null,'a'])
 await assert.rejects(loadEvToday(()=>true,1,()=>{}),/incompleta/)
 await assert.rejects(loadEvToday(()=>true,5,()=>{},async()=>a),/no válida/)
 let alive=true,release
 const discarded=loadEvToday(()=>alive,5,()=>{throw Error('late result')},()=>new Promise(r=>release=r))
 alive=false;release(a);assert.equal(await discarded,null)
 const nodes=new Map(['status','rows','refresh','count'].map(k=>['[data-ev-today-'+k+']',{}]))
 const panel={open:false,querySelector:k=>nodes.get(k)}
 calls.length=0;alive=true;bindEvToday(panel,()=>alive,3)
 await drain();assert.equal(calls.length,0)
 panel.open=true;panel.ontoggle();await drain()
 assert.deepEqual(calls,[null,'a']);assert.equal(nodes.get('[data-ev-today-count]').textContent,'2 partidos')
 assert.match(nodes.get('[data-ev-today-rows]').innerHTML,/Bot b/)
 panel.ontoggle();await drain();assert.equal(calls.length,2)
 assert.equal(timers.size,1)
 advance('2026-12-28T17:00:00Z')
 assert.equal(nodes.get('[data-ev-today-count]').textContent,'1 partido');assert.equal(calls.length,2)
 // Background timer delayed: focus must prune without a request.
 now=Date.parse('2026-12-28T20:00:00Z');listeners.get('focus')()
 assert.equal(nodes.get('[data-ev-today-count]').textContent,'0 partidos');assert.equal(calls.length,2)
 assert.equal(timers.size,1);assert.equal([...timers.values()][0].at,Date.parse('2026-12-29T06:00:00Z'))
 advance('2026-12-29T06:00:00Z')
 assert.match(nodes.get('[data-ev-today-status]').textContent,/Consulta vencida/)
 assert.equal(nodes.get('[data-ev-today-rows]').innerHTML,'');assert.equal(calls.length,2);assert.equal(timers.size,0)
 now=Date.parse(asOf)
 // A conflict is not silently resolved when its earlier kickoff expires.
 const conflict=page('b',[{...row,kick:'2026-12-28T21:00:00Z'}])
 query=async after=>after?conflict:a
 await nodes.get('[data-ev-today-refresh]').onclick()
 assert.match(nodes.get('[data-ev-today-status]').textContent,/cambiaron de horario/)
 assert.equal(nodes.get('[data-ev-today-count]').textContent,'0 partidos')
 now=Date.parse('2026-12-28T20:30:00Z');listeners.get('visibilitychange')()
 assert.equal(nodes.get('[data-ev-today-count]').textContent,'0 partidos')
 now=Date.parse(asOf)
 query=async()=>{throw Error('offline')};await nodes.get('[data-ev-today-refresh]').onclick()
 assert.match(nodes.get('[data-ev-today-status]').textContent,/No se pudo completar/)
 assert.equal(nodes.get('[data-ev-today-rows]').innerHTML,'')
 query=async()=>page(null,[]);await nodes.get('[data-ev-today-refresh]').onclick()
 assert.match(nodes.get('[data-ev-today-status]').textContent,/No hay bots activos/)
 assert.equal(timers.size,1)
 panel.open=false;panel.ontoggle();assert.equal(timers.size,0);assert.equal(listeners.size,0);assert.equal(observerCallback,null)
 panel.open=true;panel.ontoggle();assert.equal(timers.size,1)
 alive=false;observerCallback();assert.equal(timers.size,0);assert.equal(listeners.size,0)
 assert.match(html,/if\(access\.ev_filter===true\)\{\s*app\.querySelector\('section'\)\.insertAdjacentHTML\('afterend','<details class="league dayGroup" id=evTodayPanel/)
 assert.match(html,/bindEvToday\(evToday,\(\)=>version===v&&session\?\.email===owner&&evToday\.isConnected/)
 console.log('PASS: EV today, lazy/cursor reads, local date, deduped fixtures retaining bot identities, errors, account/navigation guard.')
})().catch(e=>{console.error(e);process.exitCode=1})
