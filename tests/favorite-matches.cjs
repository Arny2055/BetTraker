// Regression tests for favorite matches, no network or account mutations.
const assert = require('node:assert/strict')
const fs = require('node:fs')
const vm = require('node:vm')
const path = require('node:path')
const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8')
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])
const source = html.slice(html.indexOf('const matchPhases='), html.indexOf('async function render(next=tab)'))
const date = d => new Date(d).toLocaleDateString('sv-SE',{timeZone:'America/Mexico_City'})
const today = date(Date.now()), kick = (offset,hour=12) => new Date(Date.parse(today+'T06:00:00Z')+offset*86400000+hour*3600000).toISOString()
const league = {id:1,name:'Liga A',country:'Spain'}
const oldLeague = {id:2,name:'Liga B',country:'Mexico'}
const fixture = (id,status,offset=0,lid=1) => ({id,lid,kick:kick(offset),status,h:id*2,a:id*2+1,home:'Local '+id,away:'Visita '+id,hg:status==='NS'?null:1,ag:status==='NS'?null:0,elapsed:status==='2H'?70:null,added:null})
const fixtures = [fixture(11,'FT'),fixture(12,'2H'),fixture(13,'NS',4),fixture(14,'FT',-1,2),fixture(15,'NS'),fixture(16,'CANC'),fixture(17,'HT'),fixture(18,'TBD',1)]
const watch = {matches:{11:['goal'],12:['goal'],13:[],14:['finish'],16:[],17:[],18:[]}}
const calls = []
let updates = [], timer, intervalCount=0, renderCalls = [], accountCalls = 0
function makeNode(){return {innerHTML:'',textContent:'',classList:{toggle(){}},isConnected:true,querySelectorAll:()=>[],querySelector:()=>null,addEventListener(){},replaceChildren(){},click(){return this.onclick?.()},scrollIntoView(){}}}
const nodes = {}
const $ = k => nodes[k] ||= makeNode()
const view = $('scoreView')
const box = $ ('msg')
const context = vm.createContext({
 $,
 document:{createElement:makeNode,hidden:false,addEventListener(){},removeEventListener(){}},
 app:makeNode(),window:{scrollY:0,scrollTo(){},addEventListener(){},removeEventListener(){}},
 navigator:{onLine:true},localStorage:{getItem:()=>null,setItem(){}},
 date,time:d=>new Date(d).toISOString().slice(11,16),zone:'America/Mexico_City',day:today,version:1,tab:'games',session:{email:'test@example.invalid'},
 leagues:[league],availableModels:()=>'',availableBoardModels:()=>'',boardModel:'geo',tablePoissonModel:'table_poisson_v1',consensusModel:'consensus',
 esc:x=>String(x??''),fmt:x=>Number(x).toFixed(2),nation:x=>({flag:'●',name:x}),card:g=>'Detalles '+g.id,
 pushOptions:[['goal','Goles'],['finish','Final']],defaultEvents:['start','goal','finish'],pushControl:()=>'',togglePhone:async()=>{},jumpGame:null,
 setInterval:f=>{if(intervalCount++%3===0)timer=f;return intervalCount},clearInterval(){},
 render:mode=>{renderCalls.push(mode)},accountPage:()=>{accountCalls++},error:e=>{throw Error(String(e))},
 request:async (url,payload)=>{calls.push({url,payload})},
 api:async url=>{
  calls.push({url})
  const ids=(url.match(/id=in\.\(([^)]*)\)/)?.[1]||'').split(',').map(Number)
  if(url.startsWith('board?'))return fixtures.filter(g=>ids.includes(g.id)&&g.lid===1)
  if(url.startsWith('games?select=id,status'))return url.includes('id=in.')?updates.filter(g=>ids.includes(g.id)):updates
  if(url.startsWith('games?'))return fixtures.filter(g=>ids.includes(g.id))
  throw Error('Unexpected API '+url)
 }
})
vm.runInContext(source+'\nthis.tests={favoriteMatches,groupFavoriteMatches,loadFavoriteMatches,rowsByIds,scoreboard,mode:x=>scoreMode=x,filter:x=>favoriteFilter=x}',context)
const f=context.tests
const norm=x=>JSON.parse(JSON.stringify(x))
const buttons=ds=>({target:{closest:()=>({dataset:ds,disabled:false})}})
;(async()=>{
 assert.deepEqual(norm(f.favoriteMatches(fixtures,watch.matches).map(g=>g.id)),[11,12,13,14,16,17,18])
 assert.deepEqual(norm(f.favoriteMatches(fixtures,watch.matches,'live').map(g=>g.id)),[12,17])
 assert.deepEqual(norm(f.favoriteMatches(fixtures,watch.matches,'pending').map(g=>g.id)),[13,18])
 assert.deepEqual(norm(f.favoriteMatches(fixtures,watch.matches,'done').map(g=>g.id)),[11,14])
 const full=await f.loadFavoriteMatches(watch.matches)
 assert.equal(full.length,7)
 assert.ok(full.some(g=>g.id===14),'missing current-season board data falls back to fixtures')
 assert.ok(!full.some(g=>g.id===15),'non-favorite excluded')
 const batchesBefore=calls.length
 await f.rowsByIds('board',Array.from({length:101},(_,i)=>i+1))
 assert.equal(calls.length-batchesBefore,3,'ID queries are chunked')
 const emptyBefore=calls.length
 assert.equal((await f.loadFavoriteMatches({})).length,0)
 assert.equal(calls.length,emptyBefore,'empty list makes no fixture requests')
 const groups=f.groupFavoriteMatches(full,today)
 assert.deepEqual(norm(groups.map(([k])=>k)),[today,date(kick(1)),date(kick(4)),date(kick(-1))])
 assert.equal(groups[0][1].size,1)
 f.mode('matches')
 f.scoreboard(full,true,[],1,kick(0),kick(1),watch,[oldLeague])
 assert.equal($('followCount').textContent,7)
 assert.match(view.innerHTML,/Liga B/)
 assert.match(view.innerHTML,/Local 13/)
 assert.match(view.innerHTML,/Local 14/)
 assert.doesNotMatch(view.innerHTML,/Local 15/)
 assert.match(view.innerHTML,/data-match-filter="live"[^>]*>En vivo<small>2/)
 await view.onclick(buttons({matchFilter:'live'}))
 assert.match(view.innerHTML,/Local 12/)
 assert.match(view.innerHTML,/Local 17/)
 assert.doesNotMatch(view.innerHTML,/Local 11/)
 // A live fixture finishing disappears from live and appears under finished.
 updates=[{...fixtures[1],status:'FT',elapsed:90,hg:2}]
 await timer()
 assert.doesNotMatch(view.innerHTML,/Local 12/)
 assert.match(view.innerHTML,/data-match-filter="live"[^>]*>En vivo<small>1/)
 await view.onclick(buttons({matchFilter:'done'}))
 assert.match(view.innerHTML,/Local 12/)
 assert.match(view.innerHTML,/Local 11/)
 assert.match(view.innerHTML,/Local 14/)
 await view.onclick(buttons({follow:'12'}))
 assert.equal(watch.matches[12],undefined)
 assert.equal($('followCount').textContent,6)
 assert.doesNotMatch(view.innerHTML,/Local 12/)
 assert.deepEqual(norm(calls.at(-1).payload),{game_id:12,alerts:null})
 assert.ok(watch.matches[11])
 $('allMatches').click()
 assert.equal(renderCalls.at(-1),'games')
 // League favorites remain separate from individual saved games.
 f.mode('fav')
 f.scoreboard(fixtures.filter(g=>date(g.kick)===today),true,[],1,kick(0),kick(1),watch)
 assert.match($('competitionList').innerHTML,/Marca la estrella de una liga/)
 assert.match(view.innerHTML,/Ligas favoritas/)
 // Guest and failed-load states are explicit, rather than claiming zero saved matches.
 f.mode('matches');context.session=null
 f.scoreboard([],false,[],1,kick(0),kick(1),{})
 assert.match(view.innerHTML,/Inicia sesión/)
 await view.onclick(buttons({favoriteLogin:''}))
 assert.equal(accountCalls,1)
 context.session={email:'test@example.invalid'}
 f.scoreboard([],false,[],1,kick(0),kick(1),{unavailable:true})
 assert.match(view.innerHTML,/Reintentar/)
 assert.equal($('followCount').textContent,'—')
 // Main scoreboard: pending-only filtering without extra reads or changes to other modes.
 const schedule=[
  fixture(21,'NS'),fixture(22,'TBD'),fixture(23,'2H'),fixture(24,'FT'),
  fixture(25,'PST'),fixture(26,'SUSP'),fixture(27,'CANC'),fixture(28,'FT',0,2)
 ]
 const counts=makeNode()
 view.querySelector=selector=>selector==='.findLeague .counts'?counts:null
 context.leagues=[league,oldLeague]
 f.mode('all')
 f.scoreboard(schedule,true,[2],1,kick(0),kick(1),{})
 assert.match(view.innerHTML,/data-mode="pending"[^>]*>Pendientes/)
 assert.equal((view.innerHTML.match(/data-mode=/g)||[]).length,5)
 assert.match($('competitionList').innerHTML,/Liga B/)
 const beforePending=calls.length
 await view.onclick(buttons({mode:'pending'}))
 assert.equal(calls.length,beforePending,'switching to pending is local')
 assert.match(view.innerHTML,/data-mode="pending" aria-pressed="true"/)
 assert.match(view.innerHTML,/<span>Pendientes<\/span><span class=counts><strong>2<\/strong>/)
 assert.match($('competitionList').innerHTML,/Liga A/)
 assert.doesNotMatch($('competitionList').innerHTML,/Liga B/)
 assert.match($('competitionList').innerHTML,/<strong>2<\/strong>/)
 $('filterLeague').oninput({target:{value:'Liga B'}})
 assert.match($('competitionList').innerHTML,/Sin competiciones/)
 $('filterLeague').oninput({target:{value:''}})
 await view.onclick(buttons({league:'1'}))
 assert.match(view.innerHTML,/Pendientes · 2/)
 for(const id of [21,22])assert.match(view.innerHTML,new RegExp('Local '+id))
 for(const id of [23,24,25,26,27,28])assert.doesNotMatch(view.innerHTML,new RegExp('Local '+id))
 await view.onclick(buttons({back:''}))
 assert.match(view.innerHTML,/data-mode="pending" aria-pressed="true"/)
 updates=[{...schedule[0],status:'1H',elapsed:1,hg:0,ag:0}]
 await timer()
 assert.match(counts.outerHTML,/<strong>1<\/strong>/)
 assert.match($('competitionList').innerHTML,/<strong>1<\/strong>/)
 assert.equal($('msg').textContent,'','status refresh succeeds')
 await view.onclick(buttons({league:'1'}))
 assert.doesNotMatch(view.innerHTML,/Local 21/)
 assert.match(view.innerHTML,/Local 22/)
 updates=[{...schedule[1],status:'CANC'}]
 await timer()
 assert.match(view.innerHTML,/data-mode="pending" aria-pressed="true"/)
 assert.match(view.innerHTML,/<span>Pendientes<\/span><span class=counts><strong>0<\/strong>/)
 assert.match($('competitionList').innerHTML,/Sin competiciones/)
 await view.onclick(buttons({mode:'live'}))
 assert.match(view.innerHTML,/liveBoardHeading/)
 assert.match(view.innerHTML,/Liga A/)
 assert.doesNotMatch(view.innerHTML,/Liga B/)
 assert.match(view.innerHTML,/Local 21/)
 assert.match(view.innerHTML,/Local 23/)
 assert.doesNotMatch(view.innerHTML,/Local 24/)
 assert.match(view.innerHTML,/LIVE \/ PRE/)
 assert.match(view.innerHTML,/Sin cuotas/)
 // The direct view redraws when a match finishes, without a league-list lookup.
 updates=[{...schedule[2],status:'FT',elapsed:90,hg:2}]
 await timer()
 assert.match(view.innerHTML,/Local 21/)
 assert.doesNotMatch(view.innerHTML,/Local 23/)
 // Restore the synthetic fixture for unchanged all-mode assertions below.
 updates=[{...schedule[2],status:'2H',elapsed:70,hg:1}]
 await timer()
 assert.match(view.innerHTML,/Local 23/)
 await view.onclick(buttons({mode:'fav'}))
 assert.match($('competitionList').innerHTML,/Liga B/)
 assert.doesNotMatch($('competitionList').innerHTML,/Liga A/)
 await view.onclick(buttons({mode:'pick'}))
 assert.match($('competitionList').innerHTML,/Liga A/)
 assert.match($('competitionList').innerHTML,/Liga B/)
 await view.onclick(buttons({mode:'all'}))
 assert.match(view.innerHTML,/<strong>8<\/strong>/)
 await view.onclick(buttons({league:'1'}))
 assert.match(view.innerHTML,/En vivo · 2/)
 assert.match(view.innerHTML,/Finalizados · 1/)
 assert.match(view.innerHTML,/Otros estados · 4/)
 console.log('PASS: pendientes en Partidos, filtro local, búsqueda, detalle, actualización de estado/contadores, vacío y modos existentes.')
 console.log('PASS: favoritos multifecha, filtros, fallback histórico, lotes, cambio en vivo, eliminación, ligas separadas, invitados y errores.')
})().catch(e=>{console.error(e);process.exitCode=1})

