const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm')
const html=fs.readFileSync('index.html','utf8'),ctx=vm.createContext({})
const a=html.indexOf('// BEGIN BETAGS PRECISION LAB'),z=html.indexOf('// END BETAGS WINDOW LAB')
assert(a>=0&&z>a);vm.runInContext(html.slice(a,z)+'\nthis.api={windowPrecisionReplay,windowSelect,windowDixon,windowCMPMass,windowJoint,windowFitRates,windowCalibrate,windowPrecisionSelection,mountWindowPrecision};',ctx)
const api=ctx.api,close=(a,b,t=1e-8)=>assert(Math.abs(a-b)<t,a+' != '+b)
const rows=[];let id=0
for(let season=2022;season<=2025;season++)for(let i=0;i<60;i++){const kick=new Date(Date.UTC(season,0,1)+i*3*86400000);rows.push({id:++id,season,kick:kick.toISOString(),known_at:new Date(+kick+4*3600000).toISOString(),status:'FT',h:i%6===0?2:1,a:i%6===0?1:2,hg:i%4,ag:i%3})}
const now=Date.UTC(2026,0,1),trace=[],r=api.windowPrecisionReplay(rows,2025,now,v=>trace.push(v))
const models=['geo','force','maher','dixon','cmp','consensus'],windows=[5,10,15,'season'],keys=['O','U','Y','N','1','X','2']
assert(r.covered[2025].evaluated>0);const count=r.groups.total[5].geo.O.common.n;assert(count>0)
for(const w of windows)for(const m of models)for(const k of keys){const v=r.groups.total[w][m][k];assert.equal(v.common.n,count);assert(v.raw.n>=count);assert(v.common.brier>=0&&v.common.logloss>=0);assert.equal(v.raw.bins.reduce((s,b)=>s+b.n,0),v.raw.n)}
const input=new Map(rows.map(x=>[x.id,x]))
for(const t of trace){const target=input.get(t.id),cutoff=Date.parse(target.kick)-3*3600000
 if(t.window!=='season'){assert.equal(t.home.length,t.window);assert.equal(t.away.length,t.window)}
 const eligible=rows.filter(x=>Date.parse(x.known_at)<cutoff)
 const expected=(side,id)=>eligible.filter(x=>x[side]===id&&(t.window!=='season'||x.season===target.season)).sort((a,b)=>Date.parse(a.kick)-Date.parse(b.kick)||a.id-b.id).slice(t.window==='season'?0:-t.window).map(x=>x.id)
 assert.deepEqual(Array.from(t.home),expected('h',target.h));assert.deepEqual(Array.from(t.away),expected('a',target.a))
 for(const p of Object.values(t.forecasts)){close(p.O+p.U,1);close(p.Y+p.N,1);close(p['1']+p.X+p['2'],1);for(const k of keys)assert(p[k]>=0&&p[k]<=1)}
}
const changed=rows.map(x=>({...x,hg:x.season===2025?Math.min(30,x.hg+10):x.hg}))
const after=api.windowPrecisionReplay(changed,2025,now)
assert.deepEqual(after.groups[2024],r.groups[2024]);const sel=api.windowPrecisionSelection(r,2025,'O'),sel2=api.windowPrecisionSelection(after,2025,'O');assert(sel&&sel2);assert.deepEqual(sel.best,sel2.best)
const delayed=rows.map(x=>x.season===2022?{...x,known_at:new Date(Date.UTC(2025,11,31)).toISOString()}:x)
const tr=[];api.windowPrecisionReplay(delayed,2025,now,v=>tr.push(v));assert(tr.length>0);assert(tr.every(t=>t.home.every(id=>input.get(id).season!==2022)&&t.away.every(id=>input.get(id).season!==2022)))
assert.deepEqual(api.windowPrecisionReplay([...rows].reverse(),2025,now).groups,r.groups)
const dc=api.windowDixon(1.3,1.1,-.1);close(dc.O+dc.U,1);close(dc['1']+dc.X+dc['2'],1)
for(const nu of [.6,1,1.8]){const p=api.windowCMPMass(3.3,nu);close(p.reduce((s,v)=>s+v,0),1);close(p.reduce((s,v,k)=>s+v*k,0),3.3,1e-4)}
const none=api.windowPrecisionReplay(rows.filter(x=>x.season===2025).slice(0,10),2025,now);assert.equal(none.groups.total[15].consensus.O.common.n,0);assert.equal(none.groups.total[15].consensus.O.common.brier,null)
assert.doesNotThrow(()=>api.mountWindowPrecision(null,{canCopilot:false}))
assert.match(html,/mountWindowPrecision\(out,b\)/)
console.log('Window lab: 24 variants, venue limits, delayed results, common cohort, probability normalization PASS')

if(process.argv.includes('--unit-only'))process.exit(0)
const {execFileSync}=require('node:child_process'),path=require('node:path'),os=require('node:os'),{pathToFileURL}=require('node:url')
const css=html.match(/<style>([\s\S]*?)<\/style>/)[1],code=html.slice(a,html.indexOf('// END BETAGS WINDOW LAB'))
async function browserCheck(w){
 const ok=(v,m)=>{if(!v)throw Error(m)},root=document.querySelector('#r');let calls=0
 const lookup=async()=>{calls++;return {rows,conflicts:0}}
 mountWindowPrecision(root,{canCopilot:false},lookup);ok(!document.querySelector('[data-wp-run]'),'Admin only')
 mountWindowPrecision(root,{canCopilot:true,leagues:[9]},lookup);document.querySelector('details').open=true;ok(calls===0,'Premature query')
 document.querySelector('[data-wp-season]').value=2025;document.querySelector('[data-wp-run]').click()
 for(let j=0;j<2000&&!document.querySelector('[data-wp-table]');j++)await new Promise(r=>setTimeout(r,10))
 const t=document.querySelector('[data-wp-table]');ok(calls===1&&t?.textContent.includes('Conway–Maxwell')&&t?.textContent.includes('Últimos 15'),'No report')
 document.querySelector('[data-wp-mode]').value='raw';document.querySelector('[data-wp-mode]').dispatchEvent(new Event('change'));ok(calls===1,'Unexpected query')
 ok(window.innerWidth===w&&document.documentElement.scrollWidth<=document.documentElement.clientWidth+1,'Overflow '+document.documentElement.scrollWidth)
 document.querySelector('[data-wp-season]').dispatchEvent(new Event('input'));ok(!document.querySelector('[data-wp-table]'),'Stale report')
 return {w,status:'PASS'}
}
const widths=[320,390,1280],child=w=>'<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><style>'+css+'</style><main id=app><div id=r></div></main><script>const leagues=[{id:9,name:"Liga sintética",country:"Prueba",season:2025}],rows='+JSON.stringify(rows.filter(r=>r.season>=2024))+';'+code+'\n('+browserCheck.toString()+')('+w+').then(r=>parent.reportResult('+w+',r),e=>parent.reportResult('+w+',{error:e.message}));</script>'
const sources=JSON.stringify(widths.map(w=>({w,src:child(w)}))).replace(/</g,'\\u003c')
const fixture='<!doctype html><pre id="result" data-status="PENDING"></pre><script>const fixtures='+sources+',done=new Map(),out=document.getElementById("result");window.reportResult=(w,r)=>{done.set(w,r);out.textContent=JSON.stringify([...done.values()]);if(done.size===fixtures.length)out.dataset.status=[...done.values()].every(r=>r.status==="PASS")?"PASS":"FAIL"};for(const f of fixtures){const el=document.createElement("iframe");el.style.cssText="width:"+f.w+"px;height:2000px;border:0;display:block";el.srcdoc=f.src;document.body.append(el)}</script>'
const browser=['google-chrome','google-chrome-stable','chromium','chromium-browser'].find(x=>{try{execFileSync(x,['--version'],{timeout:5000,stdio:'ignore'});return true}catch{return false}})
assert(browser,'No Chromium for visual regression');const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags-window-'))
try{const file=path.join(dir,'fixture.html');fs.writeFileSync(file,fixture);const dom=execFileSync(browser,['--headless','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--disable-background-networking','--user-data-dir='+path.join(dir,'profile'),'--window-size=1400,900','--virtual-time-budget=30000','--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:90000,maxBuffer:8*1024*1024,stdio:['ignore','pipe','ignore']});const marker=dom.match(/<pre id="result" data-status="(PASS|FAIL|PENDING)">([\s\S]*?)<\/pre>/);assert(marker,'Visual fixture did not run');assert.equal(marker[1],'PASS',marker[2]);console.log('Window precision visual '+marker[2])}finally{fs.rmSync(dir,{recursive:true,force:true})}
