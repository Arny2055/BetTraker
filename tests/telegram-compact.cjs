// Offline regression: exercise the actual Edge Function with isolated RPC/Telegram doubles.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')
const {stripTypeScriptTypes} = require('node:module')
const source = fs.readFileSync(path.join(__dirname,'../supabase/functions/scanner-telegram/index.ts'),'utf8')
const code = stripTypeScriptTypes(source.replace(/^import \{createClient\} from "npm:@supabase\/supabase-js@2";\s*/,''),{mode:'strip'})
const freeze = obj => { for(const value of Object.values(obj)) if(value && typeof value==='object') freeze(value); return Object.freeze(obj) }
const pick = freeze({id:1,kick:'2026-12-28T12:00:00Z',league:'Liga de prueba',country:'País',home:'Local & <A>',away:'Visitante',market:'1',prob:0.525,price:1.6,book:'Casa de prueba',bot:'Bot de prueba',ev:-16,model:'cmp_poisson_v1',league_profit:{market:{n:40,profit:5,yield:12.5}},recipient:'123'})
const {message,finalMessage,agendaMessage,run,rpcs,requests} = (() => {
 const rpcs=[], requests=[]
 let handler
 const queues = new Map()
 const db = {rpc:async(name,args)=>{
  rpcs.push({name,args})
  const values=queues.get(name+':'+args.action)
  return {data:values?.shift()??null,error:null}
 }}
 const ctx = {createClient:()=>db,Deno:{env:{get:()=> 'synthetic'},serve:fn=>{handler=fn}},Response,AbortSignal,console,setTimeout:fn=>fn(),
  fetch:async(url,opts)=>{requests.push({method:url.split('/').pop(),body:JSON.parse(opts.body)});return {json:async()=>({ok:true,result:{message_id:77}})}}}
 vm.runInNewContext(code+'\n;globalThis.renderers={message,finalMessage,agendaMessage}',ctx)
 async function run(items,method='POST',token='synthetic'){
  rpcs.length=0;requests.length=0;queues.clear()
  for(const [key,values] of Object.entries(items)) queues.set(key,[...values])
  return handler({method,headers:{get:()=>token}})
 }
 return {...ctx.renderers,run,rpcs,requests}
})()
const msg=message(pick)
const day=new Intl.DateTimeFormat('es-MX',{timeZone:'America/Mexico_City',weekday:'short',day:'numeric',month:'short',year:'numeric'}).format(new Date(pick.kick))
assert.equal(msg,[
 '🏆 Liga de prueba, País','🆚 <b>Local &amp; &lt;A&gt; – Visitante</b>',
 '📅 '+day+' · <b>06:00</b>','','🎯 Mercado · <b>Victoria local</b>',
 '📊 Probabilidad · <b>52.50%</b>','','💰 Cuota justa BETAGS · <b>1.90</b>',
 '🏦 Casa de prueba · <b>1.60</b>','🔴 Valor esperado (EV) · <b>-16.00%</b>','','📐 Modelo · <b>Poisson Conway-Maxwell</b>','🤖 <b>BETAGS</b> · Bot de prueba'
].join('\n'))
assert.equal(message({...pick,league_profit:null}),msg)
assert.match(message({...pick,ev:99,model:'maher_poisson_v1'}),/🟢 Valor esperado \(EV\) · <b>\+99\.00%<\/b>/)
assert.match(message({...pick,ev:0}),/⚪ Valor esperado \(EV\) · <b>0\.00%<\/b>/)
assert.match(message({...pick,ev:'-12.345'}),/<b>-12\.35%<\/b>/)
for(const ev of [null,undefined,'', ' ', 'NaN',Infinity,false]){
 assert.match(message({...pick,ev}),/EV\) · No disponible/)
}
for(const [model,label] of Object.entries({geo_poisson_v1:'Poisson geométrico',force_poisson_v1:'Poisson de fuerzas',table_poisson_v1:'Poisson de tablas',maher_poisson_v1:'Poisson Maher',dixon_coles_poisson_v1:'Poisson Dixon-Coles',cmp_poisson_v1:'Poisson Conway-Maxwell',consensus_v1:'Consensus adaptativo',frequency_bayes_v1:'Frecuencia bayesiana',frequency_pure_v1:'Frecuencia pura'})){
 assert.ok(message({...pick,model}).includes('Modelo · <b>'+label+'</b>'))
}
assert.ok(message({...pick,model:'new<&>'}).includes('Modelo · <b>new&lt;&amp;&gt;</b>'))
assert.ok(message({...pick,model:null}).includes('Modelo · <b>No disponible</b>'))
assert.ok(message({...pick,model:'constructor'}).includes('Modelo · <b>constructor</b>'))
for (const [market,label] of Object.entries({'1':'Victoria local','X':'Empate','2':'Victoria visitante',O:'Over 2.5',U:'Under 2.5',Y:'Ambos anotan · Sí',N:'Ambos anotan · No'})) {
 assert.ok(message({...pick,market}).includes('Mercado · <b>'+label+'</b>'))
}
for(const pure of [{...pick,prob:null},{...pick,model:'frequency_pure_v1'}]){
 const text=message(pure)
 assert.match(text,/Frecuencias históricas · Reglas cumplidas/)
 assert.doesNotMatch(text,/Probabilidad|Cuota justa|Profit|EV/)
 assert.match(text,/Modelo · <b>/)
 assert.match(text,/1\.60/)
}
assert.match(message({...pick,kick:'2026-12-29T04:00:00Z'}),/28.*22:00/)
for(const [outcome,headline] of [['won','✅ SEÑAL GANADORA'],['lost','❌ SEÑAL PERDIDA'],['void','⚪ SEÑAL ANULADA']]){
 assert.equal(finalMessage({...pick,outcome,hg:2,ag:1}),msg+'\n\n<b>'+headline+'</b>\n'+(outcome==='void'?'Sin ganancia ni pérdida':'🏁 Marcador final · <b>Local &amp; &lt;A&gt; 2 – 1 Visitante</b>'))
}
const agenda=freeze({id:8,day:'2026-12-28',page:2,hash:'synthetic',mid:12,recipient:'123',rows:[
 {...pick,outcome:'won',score:'2-1'},
 {...pick,home:'Equipo B',prob:null,outcome:'live',score:'0-0'},
 {...pick,outcome:'lost',score:'0-1'},
 {...pick,outcome:'void'},
 {...pick,outcome:'pending'}
]})
const agendaText=agendaMessage(agenda)
for(const fragment of ['Parte 2','5 señales','06:00 | Local & <A> – Visitante','Victoria local · 1.60 · 52.5%','Frecuencia pura','✅ Ganada (2-1)','🔴 En vivo (0-0)','❌ Perdida (0-1)','⚪ Anulada','⏳ Pendiente','Bot de prueba · Casa de prueba']) assert.ok(agendaText.includes(fragment),fragment)
assert.doesNotMatch(agendaText,/ · EV |Profit|Modelo/)
assert.equal(agendaMessage({...agenda,rows:agenda.rows.map(r=>({...r,ev:999}))}),agendaText)
const longest={...pick,home:'<'.repeat(100),away:'A'.repeat(100),bot:'B'.repeat(100),book:'C'.repeat(100)}
assert.ok(agendaMessage({...agenda,rows:Array.from({length:15},()=>longest)}).length<=4096)
;(async()=>{
 const future=freeze({...pick,kick:'2099-12-28T12:00:00Z'})
 const finished=freeze({...pick,id:2,mid:45,outcome:'won',hg:2,ag:1})
 const freshAgenda=freeze({...agenda,id:9,mid:null,thread:4})
 const result=await run({'sc_telegram:claim':[future],'sc_telegram:claim_result':[finished],'sc_telegram_agenda:claim':[agenda,freshAgenda]})
 assert.equal(result.status,200)
 assert.deepEqual(await result.json(),{ready:true,sent:1,edited:1,agendas:2})
 assert.deepEqual(requests.map(x=>x.method),['sendMessage','editMessageText','editMessageText','sendMessage'])
 assert.equal(requests[0].body.text,message(future));assert.equal(requests[0].body.parse_mode,'HTML')
 assert.equal(requests[1].body.text,finalMessage(finished));assert.equal(requests[1].body.message_id,45)
 assert.equal(requests[2].body.text,agendaText);assert.equal(requests[2].body.message_id,12)
 assert.equal(requests[3].body.text,agendaText);assert.equal(requests[3].body.message_thread_id,4);assert.equal(requests[3].body.disable_notification,true)
 assert.ok(rpcs.some(x=>x.args.action==='sent'&&x.args.item===1&&x.args.mid===77))
 assert.ok(rpcs.some(x=>x.args.action==='edited'&&x.args.item===2&&x.args.mid===45))
 assert.ok(rpcs.some(x=>x.args.action==='done'&&x.args.item===8&&x.args.claim_hash==='synthetic'))
 const forbidden=await run({},'POST',null)
 assert.equal(forbidden.status,403);assert.equal(rpcs.length,0);assert.equal(requests.length,0)
 console.log('telegram-compact: rendering, agenda, outcome edits and mocked delivery OK')
})().catch(e=>{console.error(e);process.exitCode=1})
