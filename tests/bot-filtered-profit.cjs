const assert=require('node:assert/strict'),vm=require('node:vm'),fs=require('node:fs')
const html=fs.readFileSync('index.html','utf8')
const ctx={labels:{O:'Over'},esc:String,signed:n=>(n>0?'+':'')+n.toFixed(2)}
vm.runInNewContext(html.slice(html.indexOf('function botFilteredProfit('),html.indexOf('function profitPanel(')),ctx)
const render=ctx.botFilteredProfit,load=ctx.loadBotFilteredProfit
const row={market:'O',mask:7,subset:7,total:5,approved:3,settled:2,muted_pass:1,profit:2.5}
for(let mask=1;mask<=7;mask++){
 const rows=[]
 for(let subset=0;subset<=mask;subset++)if((subset&mask)===subset)
  rows.push({...row,mask,subset,profit:subset===mask?2.5:999})
 const out=render(rows)
 assert.match(out,/3 de 5 aprobadas · 2 liquidadas/)
 assert.match(out,/1 aprobadas en silencio/)
 assert.match(out,/\+2\.50/)
 assert.ok(!out.includes('999'))
}
assert.match(render([row,{...row,market:'Y',profit:-3}]),/-0\.50/)
assert.match(render([row,{...row,mask:1,subset:1,profit:-2.5}]),/0\.00/)
assert.match(render([{...row,settled:0,profit:null}]),/Sin señales aprobadas con resultado confirmado/)
assert.match(render([]),/Aún no hay decisiones/)
assert.throws(()=>render([row,row]))
assert.throws(()=>render([{...row,profit:null}]))
assert.throws(()=>render([{...row,settled:4}]))
assert.ok(html.includes("if(b.canEvFilter)loadBotFilteredProfit(b,$('botFilteredProfit'))"))
;(async()=>{
 const b={id:'test',canEvFilter:true},node={isConnected:true}
 let calls=0
 ctx.request=async(path,args)=>{
  calls++
  assert.equal(path,'rest/v1/rpc/sc_bot_bands')
  assert.equal(args.target,b.id)
  assert.equal(args.op,'get')
  return {stats:[row]}
 }
 await load({...b,canEvFilter:false},node)
 assert.equal(calls,0)
 await load(b,node)
 assert.match(node.innerHTML,/EV \+ Probabilidad \+ Cuota/)
 node.innerHTML=''
 const run=load(b,node)
 node.isConnected=false
 await run
 assert.equal(node.innerHTML,'')
 node.isConnected=true
 ctx.request=async()=>{throw Error('unavailable')}
 await load(b,node)
 assert.match(node.textContent,/No se pudo consultar/)
})().catch(e=>{console.error(e);process.exitCode=1})
