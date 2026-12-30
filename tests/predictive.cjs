'use strict';
// Synthetic fixtures, no production data, calls or service credentials.
const assert=require('node:assert/strict'),fs=require('node:fs'),path=require('node:path'),vm=require('node:vm'),os=require('node:os')
const {execFileSync}=require('node:child_process'),{pathToFileURL}=require('node:url')
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
function block(name){
 const start=html.indexOf('// BEGIN BETAGS '+name+' V1'),end=html.indexOf('// END BETAGS '+name+' V1',start)
 assert.ok(start>=0&&end>start);return html.slice(start,end)
}
const trainer=block('TRAINER'),predictive=block('PREDICTIVE'),code=trainer+'\n'+predictive
const context=vm.createContext({date:d=>new Date(d).toISOString().slice(0,10)})
vm.runInContext(code+'\nthis.api={predictiveConfig,predictivePrepare,predictiveWeighted,predictiveModel,predictiveChoose,predictiveWindows,predictiveRun,predictiveSim,predictiveChange,predictiveRead,predictiveWrite,predictiveRecordValid,predictiveFreeze,predictiveEvaluate,predictiveKey}',context)
const api=context.api,normalize=x=>JSON.parse(JSON.stringify(x)),asOf=1800000000
const config={market:'O',half:14,horizon:100,dims:['odds']},bot={id:'test-bot',model:'test',bookmaker:null,canCopilot:true,markets:['O']}
function fixture(now=asOf,reverseLast=false){
 return Array.from({length:720},(_,i)=>{
  const at=now-(721-i)*21600,good=i%2===0,odds=good?1.8:2.8
  const emerging=i>=480
  // A losing long-run group becomes favorable; a previously favorable group deteriorates.
  const win=good?(emerging?i%20!==0:i%10===0):(emerging?i%20===1:i%10<=5)
  const actual=reverseLast&&i>=620?!win:win
  const p=good?.7:.35
  return [i+1,1,'O',actual?odds-1:-1,p,at+100,at,at+200,'synthetic',[odds,p*odds*100-100,'Synthetic']]
 })
}
const makeReport=series=>({model:'test',house:null,premium_report:true,allow_yield:true,series,total:series.length,stake:1,unit:'u',league_scope:{signature:'verified-test'},league_snapshot:'snapshot'})
const report=makeReport(fixture())
function drain(gen){let x;do{x=gen.next()}while(!x.done);return x.value}
function run(r=report,c=config,now=asOf){return normalize(drain(api.predictiveRun(r,c,now)))}
const original=JSON.stringify(report)
const strong=run()
assert.equal(strong.status,'ok',JSON.stringify(strong))
assert.equal(strong.proposed,true)
assert.ok(strong.selected.actual<0,'The emerging group had negative full-sample historical yield')
assert.ok(strong.selected.mean>0,'Adaptive prediction is forward-looking, not cumulative yield')
assert.ok(strong.selected.rule.some(x=>x.d==='odds'&&x.hi!==null&&x.hi<=2.5),'Emerging low-odds group')
assert.ok(strong.fixed&&JSON.stringify(strong.selected.rule)!==JSON.stringify(strong.fixed.rule))
assert.ok(strong.sim.positive>=0&&strong.sim.positive<=1)
assert.ok(strong.sim.profit[0]<=strong.sim.profit[1]&&strong.sim.profit[1]<=strong.sim.profit[2])
assert.equal(strong.sim.horizon,100)
assert.equal(strong.sim.trials,1500)
assert.equal(strong.windows.length,3)
assert.ok(strong.windows.every((w,i,a)=>!i||w.cut>a[i-1].cut))
assert.equal(JSON.stringify(report),original,'Never mutate the source')
assert.deepEqual(run(),strong,'Seeded simulation and selection reproducible')
const reversed=run(makeReport(fixture(asOf,true)))
assert.deepEqual(reversed.windows.map(w=>[w.cut,w.rule,w.staticRule,w.forecast,w.staticForecast]),strong.windows.map(w=>[w.cut,w.rule,w.staticRule,w.forecast,w.staticForecast]),'Final block outcomes never choose any earlier forecasts')
assert.notEqual(reversed.windows[2].observed.net,strong.windows[2].observed.net,'Final results still evaluated')
assert.equal(run(makeReport(fixture().slice(0,100))).status,'insufficient')
assert.equal(run(report,{...config,horizon:10}).status,'invalid')
assert.equal(run(report,{...config,dims:{}}).status,'invalid')
assert.equal(run({...report,total:report.total+1}).status,'invalid')
assert.equal(run(report,config,asOf+365*86400).status,'insufficient','Stale evidence withheld')
const dirty=fixture()
dirty[0][8]='telegram';dirty[1][7]=asOf+1;dirty[2][9][0]=null;dirty.push(dirty[3].slice())
const d=api.predictivePrepare(makeReport(dirty),config,asOf)
assert.equal(d.approximateExcluded,1)
assert.equal(d.counts.unconfirmed,1)
assert.equal(d.counts.missing,1)
assert.equal(d.counts.duplicates,2)
const prepared=api.predictivePrepare(report,config,asOf).rows
const windows=api.predictiveWindows(prepared,100)
assert.equal(new Set(windows.flatMap(x=>x.check).map(x=>x.id)).size,300,'Disjoint test blocks')
const cut=windows[0].cut
const weighted=api.predictiveWeighted(prepared,cut,14)
assert.ok(weighted.every(x=>x.row.at<cut&&x.row.known<cut))
const late={...prepared[0],known:cut}
assert.equal(api.predictiveWeighted([late],cut,14).length,0,'Equal cutoff settlement excluded')
assert.equal(api.predictiveWeighted([prepared[0]],prepared[0].at,14).length,0,'Equal cutoff observation excluded')
const sorted=fixture()
sorted[620][6]=sorted[619][6]
const ties=api.predictiveWindows(api.predictivePrepare(makeReport(sorted),config,asOf).rows,100)
assert.ok(!ties.some((w,i)=>i&&ties[i-1].check.some(x=>w.check.some(y=>x.at===y.at))),'Keep tied observations together')
assert.ok(api.predictiveChange(prepared))
assert.equal(api.predictiveChange(prepared.slice(0,40)),null)
const fakeStorage=()=>{const data=new Map();return {getItem:k=>data.has(k)?data.get(k):null,setItem:(k,v)=>data.set(k,v),data}}
const storage=fakeStorage(),foreign={...bot,id:'another-bot'}
const rec=normalize(api.predictiveFreeze(strong,report,bot,asOf+1,storage))
assert.equal(api.predictiveRead(storage,bot).length,1)
assert.equal(api.predictiveRead(storage,foreign).length,0)
assert.throws(()=>api.predictiveFreeze(strong,report,bot,asOf+10,storage),/abierto/)
assert.throws(()=>api.predictiveFreeze(strong,report,{...bot,canCopilot:false},asOf+10,storage))
assert.equal(api.predictiveRecordValid({...rec,forecast:{...rec.forecast,horizon:'<img>'}}),false)
const range={first_day:rec.start,last_day:rec.end,house:''},begin=Date.parse(rec.start+'T00:00:00Z')/1000,finish=Date.parse(rec.end+'T00:00:00Z')/1000+4*86400
const future=Array.from({length:120},(_,i)=>{
 const at=begin+i*3600,odds=i%2===0?1.8:2.8
 return [1001+i,1,'O',i%2===0?odds-1:-1,.6,at+100,at,at+200,'synthetic',[odds,5,'Synthetic']]
})
const futureReport=makeReport(future),snapshot=JSON.stringify(rec)
assert.ok(api.predictiveEvaluate(rec,futureReport,bot,{...range,first_day:'2000-01-01'},finish).error)
assert.ok(api.predictiveEvaluate(rec,{...futureReport,league_scope:{signature:'changed'}},bot,range,finish).error)
assert.ok(api.predictiveEvaluate(rec,{...futureReport,stake:2},bot,range,finish).error)
assert.ok(api.predictiveEvaluate(rec,futureReport,bot,range,begin).error)
assert.ok(api.predictiveEvaluate(rec,futureReport,{...bot,canCopilot:false},range,finish).error)
const evaluated=api.predictiveEvaluate(rec,futureReport,bot,range,finish)
assert.equal(evaluated.all,120)
assert.equal(evaluated.n,60)
assert.equal(JSON.stringify(rec),snapshot,'Evaluation must not overwrite the forecast')
assert.ok(api.predictiveRecordValid({...rec,evaluation:evaluated}))
assert.ok(api.predictiveEvaluate({...rec,evaluation:evaluated},futureReport,bot,range,finish).error)
assert.ok(api.predictiveEvaluate({...rec,closedAt:asOf+100},futureReport,bot,range,finish).error)
assert.ok(api.predictiveEvaluate(rec,makeReport(future.slice(0,10)),bot,range,finish).error)
// P0 Jensen regression: strictly losing -7% mixed-odds market must never yield positive estimate or proposal.
const jensenSeries=Array.from({length:240},(_,i)=>{
 const at=asOf-(240-i)*3600,hi=i%2===0
 let odds,win
 if(hi&&i%4===0){odds=4.2;win=(Math.floor(i/4)*13%60)<13}
 else if(hi){odds=9.5;win=(Math.floor(i/4)*6%60)<6}
 else{odds=1.9;win=(Math.floor(i/2)*58%120)<58}
 return [i+1,1,'O',win?odds-1:-1,.93/odds,at+100,at,at+200,'synthetic',[odds,-7,'Synthetic']]
})
const jensenRun=run(makeReport(jensenSeries),{market:'O',half:30,horizon:100,dims:['odds']},asOf)
assert.equal(jensenRun.status,'ok')
assert.equal(jensenRun.proposed,false,'Losing mixed-odds market must never be proposed via Jensen bias')
const jensenHi=api.predictiveModel(api.predictiveWeighted(api.predictivePrepare(makeReport(jensenSeries),{market:'O',half:30,horizon:100,dims:['odds']},asOf).rows,asOf,30),[{d:'odds',lo:3,hi:null}])
assert.ok(jensenHi.actual<0&&jensenHi.mean<0,'High heterogeneous odds band with -7% real yield must have negative estimated mean')
assert.ok(jensenRun.sim.positive<.5,'Losing market simulation must not predict >50% chance of profit')

// P1 stale-candidate regressions (PR #100 & PR #102): obsolete winners must not be proposed regardless of ancient batch volume.
const staleOld=[]
for(let i=0;i<80;i++){const at=asOf-(100+i*.25)*86400;staleOld.push([i+1,1,'O',.8,.7,at+100,at,at+200,'synthetic',[1.8,26,'Synthetic']])}
for(let i=0;i<100;i++){const at=asOf-(20-i*.18)*86400;staleOld.push([100+i+1,1,'O',-1,.4,at+100,at,at+200,'synthetic',[2.8,12,'Synthetic']])}
const staleRes=run(makeReport(staleOld),{market:'O',half:30,horizon:50,dims:['odds']},asOf)
assert.equal(staleRes.status,'ok')
assert.equal(staleRes.proposed,false,'Obsolete winning group (>2*half old) must not be proposed as emerging')
// Sneaky 79+1 variant: still rejected.
const sneakyStale=staleOld.slice()
sneakyStale[0]=[1,1,'O',.8,.7,asOf-3600+100,asOf-3600,asOf-3600+200,'synthetic',[1.8,26,'Synthetic']]
assert.equal(run(makeReport(sneakyStale),{market:'O',half:30,horizon:50,dims:['odds']},asOf).proposed,false,'One fresh match must not mask 79 obsolete matches')
// PR #102 counterexample: 400 old winners (100-120d) + 1 winner (1d ago) + 100 recent losers at half=30.
const stale400=[]
for(let i=0;i<400;i++){const at=asOf-(100+i*.05)*86400;stale400.push([i+1,1,'O',.8,.7,at+100,at,at+200,'synthetic',[1.8,26,'Synthetic']])}
stale400.push([401,1,'O',.8,.7,asOf-86400+100,asOf-86400,asOf-86400+200,'synthetic',[1.8,26,'Synthetic']])
for(let i=0;i<100;i++){const at=asOf-(20-i*.18)*86400;stale400.push([500+i+1,1,'O',-1,.4,at+100,at,at+200,'synthetic',[2.8,12,'Synthetic']])}
const stale400Res=run(makeReport(stale400),{market:'O',half:30,horizon:50,dims:['odds']},asOf)
assert.equal(stale400Res.status,'ok')
assert.equal(stale400Res.proposed,false,'400 obsolete winners + 1 recent winner must be rejected by in-window recent count/mass')
assert.ok(stale400Res.fixed&&stale400Res.fixed.rule.length>0,'Static non-decayed reference stays differentiated from adaptive recency gate')
// Walk-forward origin recency check: at earlier cut with 400 old winners + 1 recent winner, adaptive rejects while static still sees old batch.
const wfOrigin=stale400Res.windows.find(w=>w.available)
if(wfOrigin)assert.equal(wfOrigin.proposed,false,'Adaptive walk-forward origin must also reject obsolete candidate')
// Massive ancient batch + 20 recent matches (recentShare < 50%): still dominated by obsolete data, must be rejected.
const stale1000=[]
for(let i=0;i<1000;i++){const at=asOf-(100+i*.02)*86400;stale1000.push([i+1,1,'O',.8,.7,at+100,at,at+200,'synthetic',[1.8,26,'Synthetic']])}
for(let i=0;i<20;i++){const at=asOf-(19-i*.8)*86400;stale1000.push([1100+i+1,1,'O',-1,.7,at+100,at,at+200,'synthetic',[1.8,26,'Synthetic']])}
for(let i=0;i<100;i++){const at=asOf-(20-i*.18)*86400;stale1000.push([1200+i+1,1,'O',-1,.4,at+100,at,at+200,'synthetic',[2.8,12,'Synthetic']])}
assert.equal(run(makeReport(stale1000),{market:'O',half:30,horizon:50,dims:['odds']},asOf).proposed,false,'Ancient volume spike dominating >50% of weight must be rejected even with 20 recent observations')
// Genuine recent winning group (<=30d, sufficient in-window count/mass/share) vs recent losing group IS proposed.
const genuineRecent=[]
for(let i=0;i<80;i++){const at=asOf-(28-i*.3)*86400;genuineRecent.push([i+1,1,'O',i%10===0?-1:.8,.7,at+100,at,at+200,'synthetic',[1.8,26,'Synthetic']])}
for(let i=0;i<100;i++){const at=asOf-(28-i*.25)*86400;genuineRecent.push([100+i+1,1,'O',i%10===0?1.8:-1,.4,at+100,at,at+200,'synthetic',[2.8,12,'Synthetic']])}
const genuineRes=run(makeReport(genuineRecent),{market:'O',half:30,horizon:50,dims:['odds']},asOf)
assert.equal(genuineRes.proposed,true,'Genuine recent winning group must still be detected')
assert.ok(genuineRes.selected.recentKept>=15&&genuineRes.selected.recentFresh>=15&&genuineRes.selected.recentShare>=.5&&genuineRes.selected.ageDays<=60)

// P1 sign-inversion regression: stronger broad rule must strictly outscore weaker narrow rule even when lower < 0.
const mkRow=(id,odds,win)=>({id,at:asOf-2*86400,kick:asOf-2*86400+100,known:asOf-2*86400+200,net:win?odds-1:-1,p:.5,values:{odds,prob:50,ev:5}})
const invW=api.predictiveWeighted([...Array.from({length:32},(_,i)=>mkRow(i+1,2.2,i<15)),...Array.from({length:100},(_,i)=>mkRow(101+i,1.8,i<59))],asOf,30)
const weakSmall=api.predictiveModel(invW,[{d:'odds',lo:2,hi:2.5}]),strongBroad=api.predictiveModel(invW,[{d:'odds',lo:1.75,hi:2}])
assert.ok(strongBroad.score>weakSmall.score,'Stronger broad candidate must outscore weaker narrow candidate')

// Synthetic null false-positive check (heuristic screening under -4% vig noise, not formal FWER/FDR proof).
let seed=24681
const prng=()=>{seed^=seed<<13;seed^=seed>>>17;seed^=seed<<5;return ((seed>>>0)+.5)/4294967296}
let falsePos=0
for(let t=0;t<30;t++){
 const noise=Array.from({length:300},(_,i)=>{
  const at=asOf-(300-i)*21600,odds=1.5+prng()*2,trueP=.96/odds,noisyP=Math.min(.95,Math.max(.05,trueP+(prng()-.5)*.12))
  return [i+1,1,'O',prng()<trueP?odds-1:-1,noisyP,at+100,at,at+200,'synthetic',[odds,(noisyP*odds-1)*100,'Synthetic']]
 })
 const ch=drain(api.predictiveChoose(api.predictivePrepare(makeReport(noise),{market:'O',half:30,horizon:100,dims:['odds','prob','ev']},asOf).rows,{market:'O',half:30,horizon:100,dims:['odds','prob','ev']},asOf,30,'null-screen'))
 if(ch&&ch.proposed)falsePos++
}
assert.ok(falsePos<=3,'Heuristic search screening must keep synthetic null false positives low (got '+falsePos+'/30)')

// P2 evaluation window guard: unconfirmed match BEFORE issuedAt does not block closing; unconfirmed match INSIDE window DOES block.
const beforeUnconfirmed=[...future,[9001,1,'O',.8,.6,begin+100,rec.issuedAt-60,null,'synthetic',[1.8,5,'Synthetic']]]
const evalOk=api.predictiveEvaluate(rec,makeReport(beforeUnconfirmed),bot,range,finish)
assert.ok(!evalOk.error&&evalOk.all===120,'Unconfirmed row before issuedAt must not block window evaluation')
const insideUnconfirmed=[...future,[9002,1,'O',.8,.6,begin+100,begin+50,null,'synthetic',[1.8,5,'Synthetic']]]
assert.ok(api.predictiveEvaluate(rec,makeReport(insideUnconfirmed),bot,range,finish).error,'Unconfirmed row inside window must still block evaluation')

assert.throws(()=>api.predictiveWrite(storage,bot,[{...rec,rule:[{d:'ev',lo:999,hi:null}]}]))
assert.ok(!/\brequest\s*\(|\bfetch\s*\(|sessionStorage/.test(predictive))
assert.ok(html.includes("bindPredictive($('btPredictive'),result,b,range,predictiveRegistry)"))
console.log('Predictive: adaptive regime reversal, zero-Jensen, in-window recency, sign-consistency, synthetic null screening, future-label isolation, rolling disjoint blocks, and local journal guards PASS.')

if(process.argv.includes('--unit-only'))process.exit(0)
const css=html.match(/<style>([\s\S]*?)<\/style>/)[1]
const table=html.slice(html.indexOf('function btTable('),html.indexOf('function btCurve('))
const globals=`
const labels={O:'Over 2.5',Y:'BTTS Sí'},pureFrequency='frequency_pure_v1';
const esc=x=>String(x??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
const date=d=>new Date(d).toISOString().slice(0,10),time=d=>new Date(d).toISOString().slice(11,16),fmt=x=>Number(x).toFixed(2),signed=x=>'<span class="'+(x<0?'neg':'pos')+'">'+(x>0?'+':'')+fmt(x)+'</span>';
const $=id=>document.getElementById(id);
const fixture=${fixture.toString()},makeReport=${makeReport.toString()},bot=${JSON.stringify(bot)},asOf=Date.now()/1000;
const report=makeReport(fixture(asOf)),range={first_day:'2024-01-01',last_day:'2025-01-01',house:''};
window.fetch=()=>{throw Error('network forbidden')};
`
async function check(width){
 const verify=(v,m)=>{if(!v)throw Error(m)},root=$('btPredictive'),registry=new Map(),b={...bot,id:'predictive-visual-'+width}
 bindPredictive(root,report,{...b,canCopilot:false},range,registry)
 verify(!root.textContent,'Restricted view')
 bindPredictive(root,report,b,range,registry);root.querySelector('summary').click()
 const run=root.querySelector('[data-predict-run]'),freeze=root.querySelector('[data-predict-freeze]')
 verify(freeze.disabled,'Freeze before computation')
 for(const el of root.querySelectorAll('[data-predict-dim]'))if(el.dataset.predictDim!=='odds')el.click()
 const half=root.querySelector('[data-predict-half]');half.value=14;half.dispatchEvent(new Event('input'))
 const horizon=root.querySelector('[data-predict-horizon]');horizon.value=50;horizon.dispatchEvent(new Event('input'))
 run.click()
 for(let i=0;i<1000&&!registry.size;i++)await new Promise(r=>setTimeout(r,10))
 verify(registry.size===1,'Forecast did not finish')
 verify(root.textContent.includes('Pronóstico experimental')&&root.textContent.includes('Walk Forward retrospectivo'),'Missing report')
 verify(!freeze.disabled,'Freeze not available after successful run')
 // Test write using an isolated fake storage; file: srcdoc storage can be unavailable in Chromium.
 const store={v:null,getItem(){return this.v},setItem(k,v){this.v=v}}
 const result=[...registry.values()][0]
 verify(predictiveFreeze(result,report,b,Date.now()/1000,store).market==='O','Freeze contract')
 verify(document.documentElement.clientWidth===width,'Viewport mismatch')
 verify(document.documentElement.scrollWidth<=width+1,'Page overflow '+document.documentElement.scrollWidth)
 for(const el of root.querySelectorAll('button,input,select,.btScroll')){
  const rect=el.getBoundingClientRect()
  verify(rect.width>0&&rect.left>=0&&rect.right<=width+1,'Control overflow '+el.outerHTML.slice(0,100))
 }
 return {width,status:'PASS'}
}
const widths=[320,390,1280]
const child=w=>'<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>'+css+'</style></head><body><nav id="tabs"><button id="bots" class="on">Bots</button></nav><main id="app"><section id="detail"><section id="btPredictive"></section></section></main><script>'+globals+table+code+'\n('+check.toString()+')('+w+').then(r=>parent.reportResult('+w+',r),e=>parent.reportResult('+w+',{error:e.message}));</script></body></html>'
const packed=JSON.stringify(widths.map(w=>({w,src:child(w)}))).replace(/</g,'\\u003c')
const doc='<!doctype html><html><body><pre id="result" data-status="PENDING"></pre><script>const fixtures='+packed+',done=new Map(),out=document.getElementById("result");window.reportResult=(w,r)=>{done.set(w,r);out.textContent=JSON.stringify([...done.values()]);if(done.size===fixtures.length)out.dataset.status=[...done.values()].every(r=>r.status==="PASS")?"PASS":"FAIL"};for(const f of fixtures){const el=document.createElement("iframe");el.style.cssText="width:"+f.w+"px;height:3500px;border:0;display:block";el.srcdoc=f.src;document.body.append(el)}</script></body></html>'
assert.ok(!doc.includes('supabase.co'))
const browser=['google-chrome','google-chrome-stable','chromium','chromium-browser'].find(x=>{try{execFileSync(x,['--version'],{timeout:5000,stdio:'ignore'});return true}catch{return false}})
assert.ok(browser,'Chromium required for predictive visual test')
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags-predictive-'))
try{
 const file=path.join(dir,'fixture.html');fs.writeFileSync(file,doc)
 const dom=execFileSync(browser,['--headless','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--disable-background-networking','--no-first-run','--no-default-browser-check','--user-data-dir='+path.join(dir,'profile'),'--window-size=1400,900','--virtual-time-budget=25000','--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:90000,maxBuffer:8*1024*1024,stdio:['ignore','pipe','ignore']})
 const match=dom.match(/<pre id="result" data-status="(PASS|FAIL|PENDING)">([\s\S]*?)<\/pre>/)
 assert.ok(match,'Visual fixture absent');assert.equal(match[1],'PASS',match[2])
 console.log('Predictive visual regression '+match[2])
}finally{fs.rmSync(dir,{recursive:true,force:true})}
