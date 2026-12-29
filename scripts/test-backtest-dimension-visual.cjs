// Real browser regression, using only local code and generated synthetic data.
'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs');
const os=require('node:os');
const path=require('node:path');
const vm=require('node:vm');
const {execFileSync}=require('node:child_process');
const {pathToFileURL}=require('node:url');
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const css=html.match(/<style>([\s\S]*?)<\/style>/)?.[1];
const start=html.indexOf('function btMetrics('),end=html.indexOf('function sixReport(',start);
assert.ok(css&&start>=0&&end>start,'Expected application styles and analytics block');
const functions=html.slice(start,end)+html.slice(html.indexOf('function bindBotBands('),html.indexOf('function backtestPanel('));
const widths=[320,390,1280];
const series=Array.from({length:28},(_,i)=>{
 const at=1700000000+i*86400;
 return [i+1,1,['1','X','2','O','U','Y','N'][i%7],i%2?1:-1,.6,at+100,at,at+200,'synthetic',[i%4?1.85:null,i%3?2:null,'Synthetic']];
});
const globals=`
const $=s=>document.getElementById(s);
const labels={'1':'Local','X':'Empate','2':'Visitante',O:'Over 2.5',U:'Under 2.5',Y:'BTTS Sí',N:'BTTS No'};
const esc=x=>String(x??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
const time=d=>new Date(d).toLocaleTimeString('es-MX',{timeZone:'America/Mexico_City',hour:'2-digit',minute:'2-digit',hourCycle:'h23'}),date=d=>new Date(d).toLocaleDateString('sv-SE',{timeZone:'America/Mexico_City'}),fmt=x=>Number(x).toFixed(2),signed=x=>'<span class="'+(x<0?'neg':'pos')+'">'+(x>0?'+':'')+fmt(x)+'</span>';
const methodName=()=> 'Modelo sintético', pureFrequency='pure', leagues=[{id:1,name:'Liga sintética',country:'MX'}],marketFamilies=[];
const report={model:'example',premium_report:true,allow_yield:false,allow_league_profit:false,series:${JSON.stringify(series)},total:${series.length},stake:1,unit:'u'};
`;
async function browserCheck(width){
 const require=(condition,message)=>{if(!condition)throw Error(message)};
 require(document.documentElement.clientWidth===width,
  'Viewport mismatch: '+document.documentElement.clientWidth+' != '+width);
 btAnalytics(report,{}, {period:'day'});
 const panel=$('btDimensionAudit'),summary=panel?.parentElement.querySelector('summary');
 require(summary,'Missing panel summary'); summary.click();
 require(panel.parentElement.open,'Panel does not expand');
 const inputs=[...panel.querySelectorAll('input[type=checkbox]')];
 require(inputs.length===3&&inputs.every(x=>!x.checked&&!x.disabled),'Expected three available, initially unchecked controls');
 for(let mask=0;mask<8;mask++){
  for(let i=0;i<3;i++)if(inputs[i].checked!==Boolean(mask&(1<<i)))inputs[i].click();
  const count=inputs.filter(x=>x.checked).length;
  require(count===mask.toString(2).replaceAll('0','').length,'Checkbox combination '+mask);
  const cols=panel.querySelectorAll('thead th').length;
  require(cols===3+count+(count?1:0),'Unexpected visible columns '+cols+' for '+mask);
  const row=panel.querySelector('.row'),scroll=panel.querySelector('.btScroll');
  const box=row.getBoundingClientRect();
  require(document.documentElement.scrollWidth<=width+1,'Page overflow: '+document.documentElement.scrollWidth);
  require(row.scrollWidth<=row.clientWidth+1,'Control row overflow');
  require([...row.querySelectorAll('label')].every(x=>{const q=x.getBoundingClientRect();return q.left>=box.left-1&&q.right<=box.right+1&&q.width>0&&q.height>0}),'Control outside visible row');
  require(scroll&&scroll.clientWidth>0&&scroll.clientWidth<=panel.clientWidth+1,'Table scroll container is not constrained');
 }
 const bands=document.createElement('div');
 document.querySelector('#detail').prepend(bands);
 const calls=[];
 const ranges=[{m:'O',k:2,bt:30,live:1,n:31,profit:6,y:19.35,ok:true},{m:'O',k:3,bt:30,live:2,n:32,profit:-2,y:-6.25,ok:false}];
 const config={prob:{enabled:false,revision:1,minimum:30,profit_min:5,ranges},odds:{enabled:true,revision:1,minimum:30,profit_min:5,ranges:[]}};
 window.request=(url,args)=>{
  calls.push(args);
  if(args.op==='save')config[args.dim_name].enabled=args.turn_on;
  return Promise.resolve({signature:'demo',config,stats:[]});
 };
 const seed=bindBotBands(bands,{id:'demo',model:'example',canEvFilter:true,markets:['O']});
 await Promise.resolve();
 require(bands.querySelector('[data-band=odds] [data-band-ranges]').open,'Active odds ranges not open');
 require(!bands.querySelector('[data-band=prob] [data-band-ranges]').open,'Inactive probability expanded');
 require(bands.querySelector('[data-band=odds]').textContent.includes('Silenciado'),'Missing silenced label');
 require(bands.querySelector('[data-band=odds]').textContent.includes('Sin muestra'),'Missing unsampled odds ranges');
 require(bands.querySelectorAll('[data-band=odds] .btScopeRow').length===7,'Missing full odds interval list');
 require(bands.querySelectorAll('[data-do=toggle]').length===2,'Missing active controls');
 require(bands.querySelectorAll('[data-do=seed]:not([hidden])').length===0,'Seed visible prematurely');
 seed(report,{first_day:'2026-01-01',last_day:'2026-01-31',house:''});
 require(bands.querySelectorAll('[data-do=seed]:not([hidden])').length===2,'Missing seed controls');
 require(document.documentElement.scrollWidth<=width+1,'Bands panel overflow');
 for(const btn of bands.querySelectorAll('button')){
  const rect=btn.getBoundingClientRect();
  require(rect.width>0&&rect.left>=0&&rect.right<=width,'Button outside viewport');
 }
 bands.querySelector('[data-band=prob] [data-do=toggle]').click();
 require(calls.length===2&&calls[1].dim_name==='prob'&&calls[1].turn_on===true,'Independent activation');
 await Promise.resolve();
 require(bands.querySelector('[data-band=prob] [data-band-ranges]').open,'Newly activated probability ranges not open');
 require(bands.querySelector('[data-band=prob]').textContent.includes('31 señales'),'Missing sample totals');
 require(bands.querySelector('[data-band=prob]').textContent.includes('Silenciado'),'Missing probability silenced range');
 require(bands.querySelector('[data-band=prob]').textContent.includes('Enviando si cumple los demás filtros'),'Missing eligible label');
 require(bands.querySelectorAll('[data-band=prob] .btScopeRow').length===11,'Missing full probability interval list');
 // Real restricted renderer must not reveal controls.
 const restricted=document.createElement('div');
 btDimensionAuditPanel(restricted,{...report,premium_report:false});
 require(!restricted.querySelector('input'),'Restricted report rendered controls');
 return {width,combinations:8,overflow:false,tableScrollable:panel.querySelector('.btScroll').scrollWidth>panel.querySelector('.btScroll').clientWidth};
}
const childScript=width=>globals+functions+'\n('+browserCheck.toString()+')('+width+').then(r=>parent.visualReport('+width+',r),e=>parent.visualReport('+width+',{error:e.message}));';
function childHtml(width){
 return '<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>'+css+'</style></head><body><nav id="tabs"><button id="bots" class="on">Bots</button></nav><main id="app"><section id="detail"><div id="btAnalytics"></div></section></main><script>'+childScript(width)+'</script></body></html>';
}
function outerHtml(){
 const sources=JSON.stringify(widths.map(width=>({width,src:childHtml(width)}))).replace(/</g,'\\u003c');
 const script=`
 const results=new Map(),fixtures=${sources},out=document.getElementById('result');
 window.visualReport=(width,result)=>{
  results.set(width,result);
  out.textContent=JSON.stringify([...results.values()]);
  if(results.size===fixtures.length)out.dataset.visualStatus=fixtures.every(f=>results.get(f.width)?.combinations===8&&!results.get(f.width)?.error)?'PASS':'FAIL';
 };
 for(const f of fixtures){
  const iframe=document.createElement('iframe');
  iframe.style.cssText='display:block;border:0;width:'+f.width+'px;height:3200px';
  iframe.srcdoc=f.src;document.body.append(iframe);
 }`;
 new vm.Script(script);
 return '<!doctype html><html><head><meta charset="utf-8"></head><body><pre id="result" data-visual-status="PENDING"></pre><script>'+script+'</script></body></html>';
}
for(const width of widths)new vm.Script(childScript(width));
const fixture=outerHtml();
if(process.argv.includes('--self-test')){
 assert.ok(fixture.includes('data-visual-status="PENDING"'));
 assert.ok(!fixture.includes('supabase.co'),'No application credentials or production URLs');
 console.log('Synthetic browser fixtures generated and syntax checked for all three viewport widths.');
 process.exit(0);
}
const candidates=['google-chrome','google-chrome-stable','chromium','chromium-browser'];
const chrome=candidates.find(bin=>{try{execFileSync(bin,['--version'],{stdio:'ignore',timeout:5000});return true}catch{return false}});
assert.ok(chrome,'No working Chromium executable on the test runner');
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags89-browser-'));
try{
 const file=path.join(dir,'fixture.html');fs.writeFileSync(file,fixture);
 const result=execFileSync(chrome,['--headless','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--disable-background-networking','--no-first-run','--no-default-browser-check','--user-data-dir='+path.join(dir,'profile'),'--window-size=1400,900','--virtual-time-budget=6000','--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:60000,maxBuffer:8*1024*1024,stdio:['ignore','pipe','ignore']});
 const marker=result.match(/<pre id="result" data-visual-status="(PASS|FAIL|PENDING)">([\s\S]*?)<\/pre>/);
 assert.ok(marker,'Browser did not render result marker');
 assert.equal(marker[1],'PASS',marker[2]);
 console.log('Visual regression passed: '+marker[2]);
}finally{fs.rmSync(dir,{recursive:true,force:true})}
