const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
const src=html.slice(html.indexOf('let possibleBotFilterPreference='),html.indexOf('async function botList(v)'))
const list=html.slice(html.indexOf('async function botList(v)'),html.indexOf('const scanHours='))
const asOf='2026-12-28T05:00:00Z'
const reply=(days=[],state='ok')=>({state,as_of:asOf,rows:days.map((day,i)=>({day,kick:['2026-12-28T05:59:00Z','2026-12-28T06:00:00Z','2026-12-29T06:00:00Z'][day],fid:i+1}))})
let query=async()=>{throw Error('Unexpected query')}
const ctx=vm.createContext({request:(path,args)=>{assert.equal(path,'rest/v1/rpc/sc_bot_possibles');return query(args.target)}})
vm.runInContext(src,ctx)
const {possibleBotResponse,checkBotPossibles,bindPossibleBotFilter}=ctx
const card=(id,active=true)=>({bot:{id,active},node:{style:{},hidden:false}})
const button=()=>({classList:{toggle(){}},setAttribute(k,v){this[k]=v},disabled:false,textContent:''})
const settle=()=>new Promise(resolve=>setImmediate(resolve))
async function drain(){for(let i=0;i<30;i++)await settle()}
;(async()=>{
 for(const days of [[0],[1],[2],[0,1],[1,2],[0,1,2]])assert.equal(possibleBotResponse(reply(days)),'some')
 assert.equal(possibleBotResponse(reply()),'none')
 assert.equal(possibleBotResponse(reply([],'paused')),'none')
 assert.equal(possibleBotResponse(null),'unknown')
 assert.equal(possibleBotResponse(reply([3])),'unknown')
 assert.equal(possibleBotResponse({...reply([0]),as_of:'invalid'}),'unknown')
 assert.equal(possibleBotResponse(reply([0],'paused')),'unknown')
 assert.equal(possibleBotResponse({state:'ok',as_of:asOf,rows:[null]}),'unknown')
 const calls=[],results={},cards=[card('today'),card('tomorrow'),card('later'),card('none'),card('paused',false),card('error')]
 let inflight=0,peak=0
 query=async id=>{calls.push(id);inflight++;peak=Math.max(peak,inflight);await settle();inflight--;if(id==='error')throw Error('offline');return reply(({today:[0],tomorrow:[1],later:[2],none:[]})[id])}
 await checkBotPossibles(cards,()=>true,(c,r)=>{results[c.bot.id]=r})
 assert.equal(peak,2);assert.equal(calls.length,5);assert.ok(!calls.includes('paused'))
 assert.deepEqual(results,{today:'some',tomorrow:'some',later:'some',none:'none',paused:'none',error:'unknown'})
 // The real binder: inactive by default and no reads; any one day keeps the entire bot.
 const b=button(),status={}
 calls.length=0
 bindPossibleBotFilter(b,status,cards,()=>true,'owner-a')
 assert.equal(calls.length,0);assert.equal(b['aria-pressed'],'false');assert.equal(b.disabled,false)
 await b.onclick()
 assert.deepEqual(cards.map(c=>c.node.hidden),[false,false,false,true,true,false])
 assert.match(status.textContent,/4 de 6 bots visibles.*2 sin posibles.*1 sin confirmar/)
 assert.equal(b.textContent,'Mostrar todos los bots')
 assert.deepEqual(cards.map(c=>c.bot.active),[true,true,true,true,false,true])
 await b.onclick();assert.ok(cards.every(c=>!c.node.hidden&&c.node.style.display===''))
 assert.equal(b['aria-pressed'],'false')
 // An abandoned result cannot hide cards or schedule more requests.
 let live=true,release=[]
 query=id=>new Promise(resolve=>release.push(()=>resolve(reply())))
 const oldCards=[card('a'),card('b'),card('c')],oldBtn=button(),oldStatus={}
 bindPossibleBotFilter(oldBtn,oldStatus,oldCards,()=>live,'owner-a')
 const old=oldBtn.onclick();await settle();assert.equal(release.length,2)
 await oldBtn.onclick();assert.equal(oldBtn.disabled,true);assert.ok(oldCards.every(c=>!c.node.hidden))
 live=false
 const newCards=[card('new')],newBtn=button(),newStatus={}
 bindPossibleBotFilter(newBtn,newStatus,newCards,()=>true,'owner-b')
 assert.equal(newBtn['aria-pressed'],'false','account change must reset filter preference')
 const newer=newBtn.onclick();await settle();assert.equal(release.length,2,'second view waits for two in-flight reads')
 const existing=release.splice(0);existing.forEach(fn=>fn())
 await old;await settle();assert.equal(release.length,1,'abandoned view did not schedule additional bot')
 assert.ok(oldCards.every(c=>!c.node.hidden),'late response must not hide a card')
 release.splice(0).forEach(fn=>fn());await newer
 assert.equal(newCards[0].node.hidden,true)
 assert.match(newStatus.textContent,/Ningún bot con posibles/)
 // New render of the same account with an active filter reevaluates instead of using stale results.
 query=async()=>reply([1])
 const refreshed=[card('new')],refreshBtn=button(),refreshStatus={}
 bindPossibleBotFilter(refreshBtn,refreshStatus,refreshed,()=>true,'owner-b')
 await drain();assert.equal(refreshed[0].node.hidden,false);assert.equal(refreshBtn['aria-pressed'],'true')
 await refreshBtn.onclick()
 assert.match(list,/id=botPossibleFilter/)
 assert.match(list,/if\(capacity\.manage_accounts===true&&botSection==='live'\)[\s\S]*?return[\s\S]*?id=botPossibleFilter/)
 assert.match(list,/version===v&&session\?\.email===owner&&button\.isConnected/)
 assert.match(list,/setPossibleBotHidden\(card,card\.possibleHidden===true\)/)
 console.log('PASS: three-day OR, paused and error states, reversible UI, no default calls, two concurrent reads, stale response isolation, account reset and refresh.')
})().catch(e=>{console.error(e);process.exitCode=1})
