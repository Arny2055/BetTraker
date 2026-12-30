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
assert.throws(()=>api.predictiveWrite(storage,bot,[{...rec,rule:[{d:'ev',lo:999,hi:null}]}]))
assert.ok(!/\brequest\s*\(|\bfetch\s*\(|sessionStorage/.test(predictive))
assert.ok(html.includes("bindPredictive($('btPredictive'),result,b,range,predictiveRegistry)"))
console.log('Predictive: adaptive regime reversal, deterministic simulations, future-label isolation, rolling disjoint blocks, sample and local journal guards PASS.')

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
