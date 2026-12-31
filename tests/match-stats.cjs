// Regression tests for match-statistics rendering and demand polling (no network).
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8')
new vm.Script(html.match(/<script[^>]*>([\s\S]*?)<\/script>/)[1])
const source=html.slice(html.indexOf('const matchPhases='),html.indexOf('async function render(next=tab)'))
const today='2026-12-19',fixture={id:11,lid:1,h:101,a:202,home:'Local',away:'Visitante',kick:'2026-12-19T17:00:00Z',status:'2H',elapsed:72,hg:1,ag:0}
const league={id:1,name:'Liga A',country:'Mexico'},watch={matches:{11:['goal']}}
const payload={teams:[
 {team:{id:202},statistics:[{type:'expected_goals',value:'0.10'},{type:'Yellow Cards',value:0},{type:'Total Shots',value:null},{type:'Total passes',value:100},{type:'Passes accurate',value:80}],statistics_1h:[{type:'Total Shots',value:2}],statistics_2h:[{type:'Total Shots',value:3}]},
 {team:{id:101},statistics:[{type:'expected_goals',value:'1.70'},{type:'Yellow Cards',value:1},{type:'Total Shots',value:9},{type:'Ball Possession',value:'60%'},{type:'Total passes',value:200},{type:'Passes accurate',value:176}],statistics_1h:[{type:'Total Shots',value:4}],statistics_2h:[{type:'Total Shots',value:5}]}
]}
const fakeData={fid:11,kind:'full',elapsed:72,fetched_at:new Date().toISOString(),provider_status:'2H',state:'ready',final:false,payload}
const nodes={},timers=[],calls=[]
function makeNode(){return {innerHTML:'',textContent:'',classList:{toggle(){}},isConnected:true,querySelectorAll:()=>[],querySelector:()=>null,addEventListener(){},replaceChildren(){},click(){return this.onclick?.()},scrollIntoView(){}}}
const $=k=>nodes[k]||=(makeNode()),view=$('scoreView')
let currentResponse=[fakeData],opened=[],body=makeNode()
const match={dataset:{game:'11'},open:true,querySelector:s=>s==='.matchStatsBody'?body:s==='.matchStatsCard'?{}:null,querySelectorAll:()=>[]}
view.querySelectorAll=s=>s==='.fixture[open]'?opened:[]
view.querySelector=s=>s==='[data-game="11"]'&&opened.length?match:null
const context=vm.createContext({
 $,document:{createElement:makeNode,hidden:false,addEventListener(){},removeEventListener(){}},app:makeNode(),window:{scrollY:0,scrollTo(){},addEventListener(){},removeEventListener(){}},navigator:{onLine:true},localStorage:{getItem:()=>null,setItem(){}},
 date:()=>today,time:()=> '11:00',zone:'America/Mexico_City',day:today,version:1,tab:'games',session:{email:'test@example.invalid'},leagues:[league],availableModels:()=>'',availableBoardModels:()=>'',boardModel:'geo',tablePoissonModel:'table_poisson_v1',consensusModel:'consensus',
 esc:s=>String(s??'').replaceAll('<','&lt;'),fmt:x=>Number(x).toFixed(2),nation:x=>({flag:'●',name:x}),card:()=>'',pushOptions:[],defaultEvents:[],pushControl:()=>'',togglePhone:async()=>{},jumpGame:null,
 setInterval:f=>{timers.push(f);return timers.length},clearInterval(){},queueMicrotask:f=>Promise.resolve().then(f),
 request:async (path,data)=>{calls.push({path,data});return currentResponse},api:async()=>[],render:()=>{},accountPage:()=>{},error:e=>{throw Error(e)}
})
vm.runInContext(source+'\nthis.tests={statsEligible,statNumber,metricData,statsContent,statsCard,statsNeedsQuickPoll,scoreboard,mode:x=>scoreMode=x}',context)
const f=context.tests,norm=x=>JSON.parse(JSON.stringify(x))
;(async()=>{
 assert.equal(f.statsEligible(fixture),true)
 assert.equal(f.statsEligible({...fixture,status:'NS'}),false)
 assert.equal(f.statsEligible({...fixture,status:'CANC'}),false)
 assert.equal(f.statNumber(0),0)
 assert.equal(f.statNumber(null),null)
 assert.equal(f.statNumber('60%'),60)
 assert.equal(f.statNumber(''),null)
 const m=norm(f.metricData(fakeData,fixture,'all'))
 assert.deepEqual(m.find(x=>x.key==='expected_goals'),{key:'expected_goals',label:'Goles esperados (xG)',format:'decimal',a:1.7,b:0.1})
 assert.equal(m.find(x=>x.key==='Total Shots').b,null)
 assert.equal(m.find(x=>x.key==='Passes %').a,88)
 assert.equal(m.find(x=>x.key==='Passes %').b,80)
 assert.equal(m.find(x=>x.key==='Yellow Cards').b,0)
 assert.equal(f.metricData(fakeData,fixture,'1h')[0].a,4)
 assert.equal(f.metricData(fakeData,fixture,'2h')[0].a,5)
 assert.match(f.statsContent(fixture,'all',fakeData),/Datos al min. 72/)
 assert.match(f.statsContent(fixture,'all',fakeData),/1.70/)
 assert.match(f.statsContent(fixture,'all',fakeData),/—/)
 assert.match(f.statsContent(fixture,'all',{...fakeData,fetched_at:new Date(Date.now()-180000).toISOString()}),/Últimos datos disponibles/)
 assert.match(f.statsContent(fixture,'1h',{...fakeData,payload:{teams:[]}}),/no disponibles/)
 assert.match(f.statsCard(fixture,league,'all',fakeData,true),/data-stats-period="2h"/)
 assert.match(f.statsCard({...fixture,status:'1H'},league,'all',fakeData,true),/data-stats-period="2h"[^>]*disabled/)
 assert.match(f.statsCard(fixture,league,'all',null,false),/Entra a tu cuenta/)
 f.mode('matches');f.scoreboard([fixture],true,[],1,'','',watch)
 const poll=timers[1],fast=timers[2]
 const stamp=Date.now()
 assert.equal(f.statsNeedsQuickPoll(null,stamp,stamp+1000),true)
 assert.equal(f.statsNeedsQuickPoll(null,stamp,stamp+20000),false)
 assert.equal(f.statsNeedsQuickPoll(fakeData,stamp,stamp+1000),false)
 assert.equal(f.statsNeedsQuickPoll({state:'retry',next_at:new Date(stamp+60000).toISOString()},stamp,stamp+1000),false)
 await poll();await fast();assert.equal(calls.length,0,'closed details make no stats request')
 opened=[match];currentResponse=[{fid:11,kind:'full',state:'waiting',payload:null,final:false}]
 await poll();assert.match(body.innerHTML,/Consultando estadísticas/)
 currentResponse=[fakeData];await fast()
 assert.equal(calls.length,2,'cold card receives the two-second Supabase poll')
 const freshCalls=calls.length;await fast();assert.equal(calls.length,freshCalls,'fast polling stops after data arrives')
 assert.deepEqual(norm(calls.at(-1).data),{p_requests:[{fid:11,kind:'full'}]})
 assert.match(body.innerHTML,/Datos al min. 72/)
 currentResponse=[{...fakeData,kind:'half'}]
 await view.onclick({target:{closest:()=>({dataset:{statsPeriod:'1h',id:'11'}})}})
 // Handler starts a non-blocking fetch, allow its promise to settle.
 await Promise.resolve();await Promise.resolve()
 assert.deepEqual(norm(calls.at(-1).data),{p_requests:[{fid:11,kind:'half'}]})
 assert.match(body.innerHTML,/Remates totales/)
 currentResponse=[{...fakeData,kind:'half',final:true,provider_status:'FT'}]
 await poll()
 const before=calls.length
 await poll()
 assert.equal(calls.length,before,'final data cached, no repeated requests')
 opened=[];await poll();assert.equal(calls.length,before)
 console.log('PASS: cold 2s polling, stops on data or timeout, no requests when closed, live stats, halves, missing/zero, cache, guest.')
})().catch(e=>{console.error(e);process.exitCode=1})
