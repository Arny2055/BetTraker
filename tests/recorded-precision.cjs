const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm')
const html=fs.readFileSync('index.html','utf8'),ctx=vm.createContext({})
const a=html.indexOf('// BEGIN BETAGS PRECISION LAB'),z=html.indexOf('// END BETAGS RECORDED PRECISION')
assert(a>=0&&z>a);vm.runInContext(html.slice(a,z)+'\nthis.run=recordedPrecision;this.family=recordedFamily;this.mount=mountRecordedPrecision;',ctx)
const p={O:.7,U:.3,Y:.6,N:.4,'1':.5,X:.3,'2':.2},models={}
for(const m of ['geo','force','maher','dixon','cmp','consensus'])models[m]={p,trained:'2022-01-01T00:00:00Z'}
const base={id:1,season:2022,kick:'2022-05-01T12:00:00Z',requested:'2022-05-01T08:59:00Z',finished:'2022-05-01T09:01:00Z',at:'2022-05-01T09:01:00Z',status:'FT',h:1,a:2,hg:2,ag:1,lid:9,policy:'ft90-v1',engine:'geo_poisson_v1',snapshot_home:1,snapshot_away:2,snapshot_season:2022,snapshot_league:9,home_n:4,away_n:4,models,prices:{O:2,U:2,Y:1.8,N:2.2,'1':2,X:3,'2':4}}
const run=rows=>ctx.run(rows,2023,Date.UTC(2024,0,1))
const close=(a,b)=>assert(Math.abs(a-b)<1e-10)
let t=run([base]),g=t.groups.total.O
assert.equal(t.captured,1);for(const m in models){assert.equal(g[m].common.n,1);assert.equal(g[m].shared.n,1);close(g[m].pair.b,.09);close(g[m].book.b,.25);close(g[m].sharedBook.l,-Math.log(.5))}
close(ctx.family({'1':2,X:3,'2':4},['1','X','2'],true)['1'],.5/(.5+1/3+.25))
assert.equal(ctx.family({O:2},['O','U'],true),null);assert.equal(ctx.family({O:.7,U:.4},['O','U']),null)
t=run([{...base,models:{...models,cmp:{p,trained:'2022-05-01T10:00:00Z'}}}]);g=t.groups.total.O
assert.equal(g.cmp.raw.n,0);assert.equal(g.geo.pair.n,1);assert.equal(g.geo.common.n,0);assert.equal(g.geo.shared.n,0)
t=run([{...base,prices:{O:2}}]);assert.equal(t.groups.total.O.geo.pair.n,0);assert.equal(t.groups.total.O.geo.common.n,1)
for(const bad of [{finished:'2022-05-01T11:00:00Z'},{at:'2022-05-01T10:30:00Z'},{snapshot_home:3},{policy:'legacy'},{requested:'2022-05-01T07:00:00Z'},{home_n:3}])assert.equal(run([{...base,...bad}]).captured,0)
assert.equal(run([base,{...base,id:2}]).captured,0)
assert.equal(run([base,base]).captured,0)
assert.equal(run([{...base,finished:null}]).available,1)
assert.equal(run([{...base,finished:null}]).captured,0)
assert.doesNotThrow(()=>ctx.mount(null,{canCopilot:false}))
assert.match(html,/mountRecordedPrecision\(out,b\)/)
const sql=fs.readFileSync('docs/proposals/precision-recorded.sql','utf8')
assert.match(sql,/sc_precision_fixtures\(p_league,p_last_season\)/);assert.match(sql,/c\.book_prices->p_book/);assert.match(sql,/o\.finished<=g\.kick-interval '2 hours'/);assert.match(sql,/revoke all.*public,anon,authenticated/);assert.doesNotMatch(sql,/\b(insert into|update public\.|delete from)\b/i)
console.log('Recorded precision: matched models, de-vig, timestamp and sample guards PASS')

if(process.argv.includes('--unit-only'))process.exit(0)
const {execFileSync}=require('node:child_process'),path=require('node:path'),os=require('node:os'),{pathToFileURL}=require('node:url')
const css=html.match(/<style>([\s\S]*?)<\/style>/)[1],code=html.slice(a,z)
async function browserCheck(w){
 const ok=(v,m)=>{if(!v)throw Error(m)},root=document.querySelector('#r');let calls=0
 const lookup=async args=>{calls++;ok(args.p_book==='Synthetic','wrong book');return {rows:[base]}}
 mountRecordedPrecision(root,{canCopilot:false},lookup,()=>{});ok(!document.querySelector('[data-rp-run]'),'Admin only')
 mountRecordedPrecision(root,{canCopilot:true,leagues:[9]},lookup,select=>{select.add(new Option('Synthetic','Synthetic'));select.value='Synthetic'})
 const panel=document.querySelector('[data-rp-panel]');panel.open=true
 for(let j=0;j<20&&!document.querySelector('[data-rp-book]').value;j++)await new Promise(r=>setTimeout(r,10))
 ok(calls===0,'Unexpected network');document.querySelector('[data-rp-season]').value=2023;document.querySelector('[data-rp-run]').click()
 for(let j=0;j<100&&!document.querySelector('[data-rp-table]');j++)await new Promise(r=>setTimeout(r,10))
 ok(calls===1&&document.querySelector('[data-rp-table]')?.textContent.includes('0.0900'),'No matched result')
 document.querySelector('[data-rp-cohort]').value='raw';document.querySelector('[data-rp-cohort]').dispatchEvent(new Event('change'));ok(calls===1,'New network on cohort change')
 ok(window.innerWidth===w&&document.documentElement.scrollWidth<=document.documentElement.clientWidth+1,'Overflow')
 return {w,status:'PASS'}
}
const widths=[320,390,1280],child=w=>'<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><style>'+css+'</style><main id=app><div id=r></div></main><script>const leagues=[{id:9,name:"Liga sintética",country:"Prueba",season:2023}],base='+JSON.stringify(base)+';'+code+'\n('+browserCheck.toString()+')('+w+').then(r=>parent.reportResult('+w+',r),e=>parent.reportResult('+w+',{error:e.message}));</script>'
const sources=JSON.stringify(widths.map(w=>({w,src:child(w)}))).replace(/</g,'\\u003c')
const fixture='<!doctype html><pre id="result" data-status="PENDING"></pre><script>const fixtures='+sources+',done=new Map(),out=document.getElementById("result");window.reportResult=(w,r)=>{done.set(w,r);out.textContent=JSON.stringify([...done.values()]);if(done.size===fixtures.length)out.dataset.status=[...done.values()].every(r=>r.status==="PASS")?"PASS":"FAIL"};for(const f of fixtures){const el=document.createElement("iframe");el.style.cssText="width:"+f.w+"px;height:2000px;border:0;display:block";el.srcdoc=f.src;document.body.append(el)}</script>'
const browser=['google-chrome','google-chrome-stable','chromium','chromium-browser'].find(x=>{try{execFileSync(x,['--version'],{timeout:5000,stdio:'ignore'});return true}catch{return false}})
assert(browser,'No Chromium for visual regression');const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags-recorded-'))
try{const file=path.join(dir,'fixture.html');fs.writeFileSync(file,fixture);const dom=execFileSync(browser,['--headless','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--disable-background-networking','--user-data-dir='+path.join(dir,'profile'),'--window-size=1400,900','--virtual-time-budget=12000','--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:60000,maxBuffer:8*1024*1024,stdio:['ignore','pipe','ignore']});const marker=dom.match(/<pre id="result" data-status="(PASS|FAIL|PENDING)">([\s\S]*?)<\/pre>/);assert(marker,'Visual fixture did not run');assert.equal(marker[1],'PASS',marker[2]);console.log('Recorded precision visual '+marker[2])}finally{fs.rmSync(dir,{recursive:true,force:true})}
