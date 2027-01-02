// Exercise the real Backtesting scope handlers without accounts, network or production data.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const path = require('node:path')
const html = fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const start = html.indexOf('function btScopePairs(')
const end = html.indexOf('function copilotSeedBacktestStatus(',start)
assert(start>=0 && end>start)
const source = html.slice(start,end)
const range = {first_day:'2026-01-01',last_day:'2026-01-31',house:'Book'}
const base = {id:'test-bot',name:'Example',bookmaker:'Book'}
const series = [
 [1,101,'O',1],[2,101,'O',1],
 [1,101,'Y',-1],[2,101,'Y',-1],
 [3,102,'Y',1],[4,102,'Y',0.5],
 [5,103,'O',2], // insufficient distinct matches
 [6,104,'O',1],[7,104,'O',-0.95], // below yield
 [8,105,'O',0.12],[9,105,'O',0.12] // below profit
]
function build(options={}){
 const report={series,total:series.length,stake:1,unit:'u',house:'Book',
  league_snapshot:'snapshot',league_scope:{signature:'signature'},...options.report}
 const draft={min:2,y:10,profit:0.5,keys:new Set(options.keys||[])}
 let current={permitted:true,revision:4,signature:'signature',selection:{},...options.status}
 const controls=new Map(),calls=[],confirmations=[],saved=[],recovered=[]
 function node(key){
  if(!controls.has(key))controls.set(key,{value:key==='data-scope-min'?String(draft.min):key==='data-scope-yield'?String(draft.y):key==='data-scope-profit'?String(draft.profit):'',disabled:false,checkValidity(){return this.valid!==false},querySelectorAll(){return []}})
  return controls.get(key)
 }
 const root={isConnected:true,innerHTML:'',querySelector(s){return node(s.slice(1,-1))}}
 const ctx={
  markets:['O','Y'],labels:{O:'Over',Y:'BTTS'},leagues:[],esc:String,signed:String,
  btGroups(rows,key){const map=new Map();for(const row of rows){const k=key(row);if(!map.has(k))map.set(k,[]);map.get(k).push(row)}return [...map]},
  confirm(message){confirmations.push(message);return options.cancel!==true},
  async request(endpoint,payload){
   calls.push({endpoint,payload:JSON.parse(JSON.stringify(payload))})
   if(options.fail)throw Error(options.fail===true?'Conflict':options.fail)
   if(options.wait)await options.wait
   const selection={};for(const {lid,market} of payload.selected)(selection[market]??=[]).push(lid)
   return {...current,revision:current.revision+1,selection:options.badResponse?{}:selection,expired_unsent:0}
  }
 }
 vm.createContext(ctx);vm.runInContext(source,ctx)
 ctx.btScopeSelector(root,report,base,range,draft,current,()=>current,s=>{saved.push(s);current=s},args=>{recovered.push(JSON.parse(JSON.stringify(args)))})
 return {node,root,draft,calls,confirmations,saved,recovered,ctx,get status(){return current}}
}
async function run(){
 let h=build({keys:['101|O']})
 assert(h.root.innerHTML.includes('Usar ligas rentables'))
 assert(!h.node('data-scope-use').disabled)
 await h.node('data-scope-use').onclick()
 assert.equal(h.confirmations.length,1)
 assert.match(h.confirmations[0],/todas las combinaciones rentables que cumplen los filtros/)
 assert.match(h.confirmations[0],/2 combinaciones de liga y mercado · 2 ligas/)
 assert.match(h.confirmations[0],/alertas pendientes de envío fuera de la nueva selección quedarán excluidas del envío/)
 assert.equal(h.calls.length,1)
 assert.deepEqual(h.calls[0],{endpoint:'rest/v1/rpc/sc_bt_league_scope',payload:{
  target:'test-bot',operation:'apply',first_day:range.first_day,last_day:range.last_day,
  house:'Book',snapshot:'snapshot',signature:'signature',expected_revision:4,
  selected:[{lid:101,market:'O'},{lid:102,market:'Y'}],min_sample:2,min_yield:10
 }})
 assert.equal(h.saved.length,1)
 assert.deepEqual([...h.draft.keys],['101|O','102|Y'])
 assert.match(h.node('data-scope-msg').textContent,/Selección aplicada/)
 // A second direct save uses the newly acknowledged revision.
 await h.node('data-scope-use').onclick()
 assert.equal(h.calls[1].payload.expected_revision,5)
 // Manual workflow is preserved and never includes other profitable groups implicitly.
 h=build({keys:['101|O']})
 await h.node('data-scope-apply').onclick()
 assert.deepEqual(h.calls[0].payload.selected,[{lid:101,market:'O'}])
 assert.match(h.confirmations[0],/combinaciones seleccionadas manualmente/)
 assert.match(h.confirmations[0],/alertas pendientes de envío fuera de la nueva selección quedarán excluidas del envío/)
 h=build({cancel:true,keys:['101|O']})
 await h.node('data-scope-use').onclick()
 assert.match(h.confirmations[0],/alertas pendientes de envío fuera de la nueva selección quedarán excluidas del envío/)
 assert.equal(h.calls.length,0);assert.deepEqual([...h.draft.keys],['101|O'])
 h=build({status:{signature:'changed'}})
 await h.node('data-scope-use').onclick()
 assert.equal(h.calls.length,0);assert.match(h.node('data-scope-msg').textContent,/Ejecuta de nuevo/)
 h=build({status:{permitted:false}})
 await h.node('data-scope-use').onclick()
 assert.equal(h.calls.length,0)
 h=build({fail:true,keys:['101|O']})
 await h.node('data-scope-use').onclick()
 assert.equal(h.saved.length,0);assert.deepEqual([...h.draft.keys],['101|O'])
 assert.match(h.node('data-scope-msg').textContent,/Conflict/)
 assert(!h.node('data-scope-use').disabled)
 h=build();h.node('data-scope-min').value='';h.node('data-scope-min').oninput()
 assert(h.node('data-scope-use').disabled)
 await h.node('data-scope-use').onclick();assert.equal(h.calls.length,0)
 h=build();h.node('data-scope-min').value='100';h.node('data-scope-min').oninput()
 assert(h.node('data-scope-use').disabled)
 await h.node('data-scope-use').onclick();assert.equal(h.calls.length,0)
 h=build({report:{total:series.length+1}})
 assert(!h.root.innerHTML.includes('data-scope-use'));assert.equal(h.calls.length,0)
 // More than the existing server maximum cannot be applied through the shortcut.
 const many=Array.from({length:702},(_,i)=>[[i*2,i+1000,'O',1],[i*2+1,i+1000,'O',1]]).flat()
 h=build({report:{series:many,total:many.length}})
 assert(h.node('data-scope-use').disabled)
 await h.node('data-scope-use').onclick();assert.equal(h.calls.length,0)
 // Both write paths share the pending request lock.
 let release
 h=build({wait:new Promise(resolve=>{release=resolve}),keys:['101|O']})
 const pending=h.node('data-scope-use').onclick()
 assert(h.node('data-scope-apply').disabled && h.node('data-scope-use').disabled)
 await h.node('data-scope-apply').onclick()
 assert.equal(h.calls.length,1)
 release();await pending;assert.equal(h.saved.length,1)
 // Real snapshot conflict: fetch/review the new report, never retry a write.
 h=build({fail:'Los datos del backtesting cambiaron. Ejecuta de nuevo la simulación.',keys:['101|O']})
 await h.node('data-scope-apply').onclick()
 assert.equal(h.calls.length,1);assert.equal(h.saved.length,0)
 assert.deepEqual(h.recovered,[{min:2,y:10,profit:0.5,keys:['101|O']}])
 assert.match(h.node('data-scope-msg').textContent,/no se guardó/)
 const newReport={series:[[1,101,'O',1],[2,101,'O',-1],[3,102,'Y',1],[4,102,'Y',1]],total:4,stake:1}
 const fresh=h.ctx.btScopeRecoveryDraft(newReport,'fresh',{min:2,y:10,profit:0.5,keys:['101|O','102|Y']})
 assert.deepEqual([...fresh.keys],['102|Y'])
 assert.equal(fresh.key,'fresh')
 const noNew=h.ctx.btScopeRecoveryDraft(newReport,'fresh',{min:2,y:10,profit:0.5,keys:['101|O']})
 assert.equal(noNew.keys.size,0,'must not add a different profitable league by itself')
 const incomplete=h.ctx.btScopeRecoveryDraft({...newReport,total:5},'fresh',{min:2,y:10,profit:0.5,keys:['102|Y']})
 assert.equal(incomplete.keys.size,0)
 h=build({fail:'Conflict',keys:['101|O']})
 await h.node('data-scope-apply').onclick()
 assert.equal(h.recovered.length,0)
 h=build({badResponse:true,keys:['101|O']})
 await h.node('data-scope-apply').onclick()
 assert.equal(h.saved.length,0);assert.match(h.node('data-scope-msg').textContent,/No se pudo confirmar/)
 const host={isConnected:true,innerHTML:''}
 h.ctx.btScopeBotSummary(host,{leagues:[101,102,103],markets:['O','Y']},{permitted:true,selection:{O:[101,101,999],Y:[101,102],N:[103]}})
 assert.match(host.innerHTML,/2 ligas activas por Backtesting/)
 assert.match(host.innerHTML,/3 ligas base/)
 assert(!host.innerHTML.includes('Liga 999'))
 assert(!host.innerHTML.includes('Liga 103'))
 h.ctx.btScopeBotSummary(host,{leagues:[101,102,103],markets:['O']},{permitted:true,selection:null})
 assert.match(host.innerHTML,/3 ligas configuradas/)
 h.ctx.btScopeBotSummary(host,{leagues:[101,102,103],markets:['O']},{permitted:false,selection:{O:[101]}})
 assert.match(host.innerHTML,/permiso no disponible/)
 console.log('Backtesting profitable league scope: OK')
}
run().catch(e=>{console.error(e);process.exitCode=1})
