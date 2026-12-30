const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const source=html.slice(html.indexOf('function evModelProfitMarkup('),html.indexOf('async function botList(v)'))
const asOf='2026-12-30T15:00:00Z'
const ctx=vm.createContext({date:x=>x.slice(0,10),time:x=>x.slice(11,16),esc:x=>String(x).replaceAll('<','&lt;'),signed:x=>(x>0?'+':'')+x.toFixed(2),modelName:x=>'Modelo '+x,geoModel:'geo',forceModel:'force',maherModel:'maher',dixonModel:'dixon',cmpModel:'cmp',consensusModel:'consensus',bayesFrequency:'bayes'})
vm.runInContext(source,ctx)
const {filterCombinationProfitMarkup,bindEvModelProfit}=ctx
const base={model:'geo',sent:1,wins:1,losses:0,voids:0,pending:0,excluded:0,profit:.75}
const rows=Array.from({length:7},(_,i)=>({...base,mask:i+1}));rows.push({...base,mask:3,model:'<new>',wins:0,losses:1,profit:-1})
const result={as_of:asOf,bot_count:2,verified_sent:10,unclassified:2,rows}
const view=filterCombinationProfitMarkup(result)
assert.equal(view.count,8);assert.match(view.html,/Profit \+4\.25 u/);assert.match(view.html,/2 entregas sin evidencia suficiente/)
assert.equal((view.html.match(/data-filter-combination=/g)||[]).length,7)
assert.doesNotMatch(view.html,/data-filter-combination="\d" open/)
assert.match(view.html,/EV \+ Probabilidad \+ Cuotas/);assert.match(view.html,/Probabilidad \+ Cuotas/)
assert.match(view.html,/&lt;new>/);assert.match(view.html,/Modelo geo/)
assert.throws(()=>filterCombinationProfitMarkup({...result,rows:[...rows,rows[0]],verified_sent:11}),/inválida/)
assert.throws(()=>filterCombinationProfitMarkup({...result,rows:[{...rows[0],mask:0}],verified_sent:3}),/inválida/)
assert.throws(()=>filterCombinationProfitMarkup({...result,verified_sent:11}),/inválida/)
assert.throws(()=>filterCombinationProfitMarkup({...result,rows:[{...rows[0],sent:2}],verified_sent:4}),/inválida/)
assert.throws(()=>filterCombinationProfitMarkup({...result,rows:[{...rows[0],profit:null}],verified_sent:3}),/inválida/)
assert.match(filterCombinationProfitMarkup({as_of:asOf,bot_count:1,verified_sent:2,unclassified:2,rows:[]}).html,/Sin alertas clasificadas/)
assert.match(filterCombinationProfitMarkup({as_of:asOf,bot_count:0,verified_sent:0,unclassified:0,rows:[]}).html,/No hay bots activos/)
const nodes=new Map(['status','rows','refresh','count'].map(k=>['[data-ev-model-'+k+']',{}]))
const panel={open:false,querySelector:k=>nodes.get(k)}
let calls=0,alive=true,lookup=async()=>result
const drain=async()=>{for(let i=0;i<5;i++)await new Promise(r=>setImmediate(r))}
;(async()=>{
 bindEvModelProfit(panel,()=>alive,()=>{calls++;return lookup()},true)
 await drain();assert.equal(calls,0,'Panel must not query while collapsed')
 panel.open=true;panel.ontoggle();await drain();assert.equal(calls,1);assert.equal(nodes.get('[data-ev-model-count]').textContent,'8 alertas')
 assert.match(nodes.get('[data-ev-model-rows]').innerHTML,/Profit total clasificado/)
 lookup=async()=>{throw Error('offline')};await nodes.get('[data-ev-model-refresh]').onclick();assert.match(nodes.get('[data-ev-model-status]').textContent,/No se pudo consultar el Profit por combinación/);assert.equal(nodes.get('[data-ev-model-rows]').innerHTML,'')
 let release;lookup=()=>new Promise(r=>release=r);panel.ontoggle();panel.open=false;panel.ontoggle();panel.open=true;panel.ontoggle()
 lookup=async()=>({...result,rows:[],verified_sent:2});release(result);await drain();assert.equal(nodes.get('[data-ev-model-count]').textContent,'0 alertas')
 lookup=()=>new Promise(r=>release=r);panel.ontoggle();alive=false;release(result);await drain();assert.doesNotMatch(nodes.get('[data-ev-model-rows]').innerHTML,/Profit total clasificado/)
 assert.match(html,/id=filterCombinationProfitPanel><summary><strong>Profit por combinación de filtros/)
 assert.match(html,/bindEvModelProfit\(combinationProfit,\(\)=>version===v&&session\?\.email===owner&&combinationProfit\.isConnected,\(\)=>request\('rest\/v1\/rpc\/sc_filter_combination_profit',\{\}\),true\)/)
 console.log('PASS: seven mutually exclusive combinations, model subtotals, coverage, validated totals, lazy disclosure, refresh, errors and stale responses.')
})().catch(e=>{console.error(e);process.exitCode=1})
