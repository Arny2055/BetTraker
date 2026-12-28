const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const source=html.slice(html.indexOf('function evModelProfitMarkup('),html.indexOf('async function botList(v)'))
const asOf='2026-12-28T19:00:00Z'
const ctx=vm.createContext({date:x=>x.slice(0,10),time:x=>x.slice(11,16),esc:x=>String(x).replaceAll('<','&lt;'),signed:x=>(x>0?'+':'')+x.toFixed(2),modelName:x=>'Label '+x,
 geoModel:'geo',forceModel:'force',maherModel:'maher',dixonModel:'dixon',cmpModel:'cmp',consensusModel:'consensus',bayesFrequency:'bayes'})
vm.runInContext(source,ctx)
const {evModelProfitMarkup,bindEvModelProfit}=ctx
const row={model:'geo',sent:5,wins:2,losses:1,voids:1,pending:1,excluded:0,profit:1.2}
const other={model:'<new>',sent:2,wins:0,losses:1,voids:0,pending:0,excluded:1,profit:-1}
const result={as_of:asOf,bot_count:2,rows:[other,row]}
const view=evModelProfitMarkup(result)
assert.equal(view.count,7);assert.match(view.html,/Profit \+0.20 u/);assert.match(view.html,/Yield \+5.00%/);assert.match(view.html,/Yield \+40.00%/);assert.match(view.html,/Yield -100.00%/);assert.match(view.html,/&lt;new>/)
assert.ok(view.html.indexOf('Label geo')<view.html.indexOf('&lt;new>'))
assert.match(evModelProfitMarkup({as_of:asOf,bot_count:0,rows:[]}).html,/No hay bots activos/)
assert.match(evModelProfitMarkup({as_of:asOf,bot_count:1,rows:[]}).html,/Sin alertas enviadas/)
assert.match(evModelProfitMarkup({as_of:asOf,bot_count:1,rows:[{...row,sent:1,wins:0,losses:0,voids:0,pending:1,profit:0}]}).html,/Yield —/)
assert.throws(()=>evModelProfitMarkup({...result,rows:[row,row]}),/inválida/)
assert.throws(()=>evModelProfitMarkup({...result,rows:[{...row,sent:33}]}),/inválida/)
assert.throws(()=>evModelProfitMarkup({...result,rows:[{...row,profit:null}]}),/inválida/)
const nodes=new Map(['status','rows','refresh','count'].map(k=>['[data-ev-model-'+k+']',{}]))
const panel={open:false,querySelector:k=>nodes.get(k)}
let calls=0,alive=true,lookup=async()=>result
const drain=async()=>{for(let i=0;i<5;i++)await new Promise(r=>setImmediate(r))}
;(async()=>{
 bindEvModelProfit(panel,()=>alive,()=>{calls++;return lookup()})
 await drain();assert.equal(calls,0)
 panel.open=true;panel.ontoggle();await drain()
 assert.equal(calls,1);assert.equal(nodes.get('[data-ev-model-count]').textContent,'7 alertas')
 assert.match(nodes.get('[data-ev-model-rows]').innerHTML,/Profit total EV/)
 lookup=async()=>{throw Error('offline')};await nodes.get('[data-ev-model-refresh]').onclick()
 assert.match(nodes.get('[data-ev-model-status]').textContent,/No se pudo consultar/);assert.equal(nodes.get('[data-ev-model-rows]').innerHTML,'')
 let release;lookup=()=>new Promise(r=>release=r)
 panel.ontoggle();panel.open=false;panel.ontoggle();panel.open=true;panel.ontoggle()
 lookup=async()=>({...result,rows:[]});release(result);await drain()
 assert.match(nodes.get('[data-ev-model-rows]').innerHTML,/Sin alertas enviadas/);assert.equal(nodes.get('[data-ev-model-count]').textContent,'0 alertas')
 lookup=()=>new Promise(r=>release=r);panel.ontoggle();alive=false;release(result);await drain()
 assert.doesNotMatch(nodes.get('[data-ev-model-rows]').innerHTML,/Profit total EV/)
 assert.match(html,/if\(access\.ev_filter===true\)\{[\s\S]*?id=evModelProfitPanel/)
 assert.match(html,/bindEvModelProfit\(evModelProfit,\(\)=>version===v&&session\?\.email===owner&&evModelProfit\.isConnected\)/)
 console.log('PASS: verified EV Profit rendering, sums, yield, empty/error state, safe labels, lazy read, late response/account guard.')
})().catch(e=>{console.error(e);process.exitCode=1})
