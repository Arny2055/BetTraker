const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm');
const html=fs.readFileSync('index.html','utf8'),start=html.indexOf('// BEGIN BETAGS PRECISION LAB'),end=html.indexOf('// END BETAGS PRECISION LAB');
assert(start>=0&&end>start);
const ctx=vm.createContext({});vm.runInContext(html.slice(start,end)+'\nthis.replay=precisionReplay;this.poisson=precisionPoisson;this.mount=mountPrecisionLab;',ctx);
const close=(a,b)=>assert(Math.abs(a-b)<1e-10);
const p=ctx.poisson(1.4,0.9);close(p.O+p.U,1);close(p.Y+p.N,1);close(p['1']+p.X+p['2'],1);close(p.N,1-(1-Math.exp(-1.4))*(1-Math.exp(-0.9)));
const rows=[];let id=0;
for(let season=2022;season<=2025;season++)for(let i=0;i<45;i++){
 const kick=new Date(Date.UTC(season,0,1)+i*3*86400000);
 rows.push({id:++id,season,kick:kick.toISOString(),known_at:new Date(+kick+3*3600000).toISOString(),status:'FT',h:1,a:2,hg:i%4,ag:i%3})
}
const now=Date.UTC(2026,0,1),r=ctx.replay(rows,2025,now);
assert.equal(r.covered[2022].evaluated,0);assert.equal(r.covered[2025].evaluated,45);assert.equal(r.groups.total.geo.O.n,135);assert.equal(r.groups.total.base.O.n,135);
for(const m of ['base','geo','arith'])for(const k of ['O','U','Y','N','1','X','2']){const v=r.groups.total[m][k];assert(v.brier>=0&&v.brier<=1&&v.logloss>=0);assert.equal(v.bins.reduce((a,b)=>a+b.n,0),v.n)}
const changed=rows.map(x=>({...x,hg:x.season===2025?30:x.hg}));assert.deepEqual(ctx.replay(changed,2025,now).groups[2024],r.groups[2024]);
const delayed=rows.map(x=>({...x,known_at:new Date(Date.UTC(2025,11,31)).toISOString()}));assert.equal(ctx.replay(delayed,2025,now).groups.total.geo.O.n,0);
const proxy=rows.map(x=>({...x,known_at:null}));assert.equal(ctx.replay(proxy,2025,now).covered[2025].proxy,45);
const dup=ctx.replay([...rows,rows[0]],2025,now);assert.equal(dup.excluded.duplicate,1);assert.deepEqual(dup.groups,r.groups);
const conflict=ctx.replay([...rows,{...rows[0],hg:29}],2025,now);assert.equal(conflict.excluded.conflict,1);
const calendar=ctx.replay([...rows,{...rows[0],id:999}],2025,now);assert.equal(calendar.excluded.calendar,2);
assert.equal(ctx.replay(rows.filter(x=>x.season<2025),2025,now).groups[2025].geo.O.brier,null);
assert.throws(()=>ctx.replay(Array(3001).fill(rows[0]),2025,now));
assert.doesNotThrow(()=>ctx.mount(null,{canCopilot:false}));
const sql=fs.readFileSync('docs/proposals/precision-fixtures.sql','utf8');
assert.match(sql,/scanner\.verified_account\(\)/);assert.match(sql,/sc_capacity\(\)->>'manage_accounts'/);assert.match(sql,/limit 3001/i);assert.match(sql,/revoke all.*public,anon,authenticated/i);assert.doesNotMatch(sql,/\b(insert into|update public\.|delete from)\b/i);
assert.match(html,/mountPrecisionLab\(out,b\)/);
console.log('precision lab: synthetic chronology, metrics, coverage, isolation guards PASS');

if(process.argv.includes('--unit-only'))process.exit(0);
const {execFileSync}=require('node:child_process'),path=require('node:path'),os=require('node:os'),{pathToFileURL}=require('node:url');
const css=html.match(/<style>([\s\S]*?)<\/style>/)[1],code=html.slice(start,end);
async function browserCheck(width){
 const check=(v,m)=>{if(!v)throw Error(m)};
 const root=document.querySelector('#r');let calls=0;
 const lookup=async()=>{calls++;return {rows,conflicts:0}};
 mountPrecisionLab(root,{canCopilot:false,leagues:[1]},lookup);check(!document.querySelector('[data-p-run]'),'Restricted user');
 mountPrecisionLab(root,{canCopilot:true,leagues:[1]},lookup);const panel=document.querySelector('details');panel.open=true;
 check(calls===0,'Unexpected query before action');document.querySelector('[data-p-run]').click();
 for(let j=0;j<100&&!document.querySelector('[data-p-table]');j++)await new Promise(r=>setTimeout(r,10));
 check(calls===1&&document.querySelector('[data-p-table]')?.textContent.includes('Brier'),'No scores');
 document.querySelector('[data-p-market]').value='Y';document.querySelector('[data-p-market]').dispatchEvent(new Event('change'));
 check(calls===1,'Market change issued new query');
 check(window.innerWidth===width&&document.documentElement.scrollWidth<=document.documentElement.clientWidth+1,'Overflow '+document.documentElement.scrollWidth);
 document.querySelector('[data-p-season]').dispatchEvent(new Event('input'));check(!document.querySelector('[data-p-table]'),'Stale result');
 return {width,status:'PASS'};
}
const widths=[320,390,1280],child=w=>'<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1"><style>'+css+'</style><main id=app><div id=r></div></main><script>const leagues=[{id:1,name:"Liga sintética",country:"Prueba",season:2026}];const rows='+JSON.stringify(rows)+';'+code+'\n('+browserCheck.toString()+')('+w+').then(r=>parent.reportResult('+w+',r),e=>parent.reportResult('+w+',{error:e.message}));</script>';
const sources=JSON.stringify(widths.map(w=>({w,src:child(w)}))).replace(/</g,'\\u003c');
const fixture='<!doctype html><pre id="result" data-status="PENDING"></pre><script>const fixtures='+sources+',done=new Map(),out=document.getElementById("result");window.reportResult=(w,r)=>{done.set(w,r);out.textContent=JSON.stringify([...done.values()]);if(done.size===fixtures.length)out.dataset.status=[...done.values()].every(r=>r.status==="PASS")?"PASS":"FAIL"};for(const f of fixtures){const el=document.createElement("iframe");el.style.cssText="width:"+f.w+"px;height:2000px;border:0;display:block";el.srcdoc=f.src;document.body.append(el)}</script>';
const browser=['google-chrome','google-chrome-stable','chromium','chromium-browser'].find(x=>{try{execFileSync(x,['--version'],{timeout:5000,stdio:'ignore'});return true}catch{return false}});
assert(browser,'No Chromium for visual regression');const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags-precision-'));
try{const file=path.join(dir,'fixture.html');fs.writeFileSync(file,fixture);const dom=execFileSync(browser,['--headless','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--disable-background-networking','--user-data-dir='+path.join(dir,'profile'),'--window-size=1400,900','--virtual-time-budget=12000','--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:60000,maxBuffer:8*1024*1024,stdio:['ignore','pipe','ignore']});const marker=dom.match(/<pre id="result" data-status="(PASS|FAIL|PENDING)">([\s\S]*?)<\/pre>/);assert(marker,'Visual fixture did not run');assert.equal(marker[1],'PASS',marker[2]);console.log('Precision lab visual '+marker[2])}finally{fs.rmSync(dir,{recursive:true,force:true})}
