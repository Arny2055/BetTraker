const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const src=html.slice(html.indexOf('function possibleCard('),html.indexOf('function muteControl('))
const review=html.slice(html.indexOf('function review('),html.indexOf('async function removeBot('))
const query=fs.readFileSync(path.join(__dirname,'../supabase/migrations/20261228014500_bot_possible_signals.sql'),'utf8')
const zone='America/Mexico_City'
const esc=x=>String(x??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
const date=d=>new Date(d).toLocaleDateString('sv-SE',{timeZone:zone})
const time=d=>new Date(d).toLocaleTimeString('es-MX',{timeZone:zone,hour:'2-digit',minute:'2-digit',hourCycle:'h23'})
const asOf='2026-12-28T05:00:00Z'
const sample=(day,kick,extra={})=>({fid:day+1,lid:1,home:'<Club>',away:'Visitante',market:'O',book:'Casa',price:1.8,prob:.6,ev:8,seen:asOf,day,kick,...extra})
const rows=[
 sample(2,'2026-12-30T05:59:00Z'),
 sample(0,'2026-12-28T05:59:00Z'),
 sample(1,'2026-12-28T06:00:00Z'),
 sample(3,'2026-12-30T06:00:00Z',{home:'Día fuera'}),
 sample(0,'2026-12-28T04:00:00Z',{home:'Ya empezó'})
]
let request,refreshes=0,rendered=''
const button={},root={isConnected:true,get innerHTML(){return rendered},set innerHTML(v){rendered=v},querySelector:()=>button}
const ctx=vm.createContext({zone,esc,date,time,fmt:x=>Number(x).toFixed(2),signed:x=>String(x),leagues:[{id:1,name:'Liga'}],labels:{O:'Over 2.5'},request:(...args)=>request(...args)})
vm.runInContext(src,ctx)
const view=ctx.possibleDays(rows,asOf)
assert.match(view,/Hoy.*?1 posible.*?Mañana.*?1 posible.*?Pasado mañana.*?1 posible/s)
assert.match(view,/&lt;Club&gt;/)
assert.doesNotMatch(view,/Día fuera|Ya empezó/)
assert.equal((ctx.possibleDays([],asOf).match(/0 posibles/g)||[]).length,3)
assert.match(review,/data-view=possible>Posibles/)
assert.match(review,/revision===viewRevision&&reviewing===reviewState&&version===reviewVersion&&session\?\.email===owner&&root\.isConnected/)
assert.match(query,/security definer[\s\S]*set search_path = ''/)
assert.match(query,/x\.owner = uid and x\.deleted_at is null/)
assert.match(query,/revoke all on function public\.sc_bot_possibles\(uuid\) from public, anon, authenticated/)
assert.match(query,/p\.bot=b\.id and p\.fid=r\.id and p\.market=r\.market and p\.entry_kick=r\.kick/)
assert.doesNotMatch(query,/\b(?:insert into|update public\.|delete from|scanner\.scan\(\)|net\.http)\b/i)
;(async()=>{
 let calls=0
 request=async (name,args)=>{calls++;assert.equal(name,'rest/v1/rpc/sc_bot_possibles');assert.equal(args.target,'bot');return {state:'ok',as_of:asOf,rows}}
 await ctx.possiblePanel(root,{id:'bot'},()=>true,()=>refreshes++)
 assert.equal(calls,1);assert.match(rendered,/Pasado mañana/);button.onclick();assert.equal(refreshes,1)
 request=async()=>({state:'paused',as_of:asOf,rows:[]})
 await ctx.possiblePanel(root,{id:'bot'},()=>true,()=>{})
 assert.match(rendered,/está pausado/);assert.equal((rendered.match(/0 posibles/g)||[]).length,3)
 request=async()=>{throw Error('network')}
 await ctx.possiblePanel(root,{id:'bot'},()=>true,()=>{})
 assert.match(rendered,/No se pudieron consultar/)
 let finish,alive=true
 request=()=>new Promise(r=>finish=r)
 const pending=ctx.possiblePanel(root,{id:'bot'},()=>alive,()=>{})
 alive=false;root.innerHTML='Nueva pestaña';finish({state:'ok',as_of:asOf,rows})
 await pending;assert.equal(rendered,'Nueva pestaña')
 console.log('PASS: day buckets at local midnight, counters, escaping, loading/error/paused, refresh, stale navigation and read-only RPC invariants.')
})().catch(e=>{console.error(e);process.exitCode=1})
