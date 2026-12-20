// Offline research only: Cox-style integrated-hazard candidate, not a deployed Cox fit.
// JSON array on stdin from the documented private SQL export. No API calls or bets.
import {readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';
const FEATURES=['xg_h','xg_a','shots_h','shots_a','sot_h','sot_a','red_h','red_a','corners_h','corners_a','possession_h','delta_xg_h','delta_xg_a','delta_sot_h','delta_sot_a','stats_lag_seconds'];
const finite=x=>x!==null&&x!==undefined&&x!==''&&Number.isFinite(Number(x));
const clamp=(p,a=1e-9,b=1-1e-9)=>Math.max(a,Math.min(b,p));
const loss=(y,p)=>-y*Math.log(clamp(p))-(1-y)*Math.log1p(-clamp(p));
const brier=(y,p)=>(y-p)**2;
const mean=a=>a.reduce((s,v)=>s+v,0)/a.length;
const key=r=>String(r.fid)+'/'+r.kick;
function prepare(rows,period){
 const out=[],seen=new Set();
 for(const r of rows){
  const t=Date.parse(r.captured_at),s=Date.parse(r.stats_at),p=Date.parse(r.provider_at),settled=Date.parse(r.settled_at),kick=Date.parse(r.kick),id=String(r.odds_feed)+'/'+String(r.fid);
  if(r.period!==period||!['won','lost'].includes(r.result_state)||!finite(r.fid)||!finite(r.odds_feed)||!finite(r.stats_feed)||seen.has(id)||
   ![t,s,p,settled,kick].every(Number.isFinite)||s>p||p>t+2000||t-s>480000||p<t-110000||settled<=t||kick>=s||
   !finite(r.p_dynamic)||Number(r.p_dynamic)<=0||Number(r.p_dynamic)>=1||!finite(r.price)||Number(r.price)<=1||Number(r.price)>100||
   !finite(r.minute)||!finite(r.stats_minute)||Number(r.stats_minute)>Number(r.minute)||Number(r.minute)-Number(r.stats_minute)>6||
   !finite(r.stats_lag_seconds)||Math.abs(Number(r.stats_lag_seconds)-(t-s)/1000)>1||
   !(period==='HT'?Number(r.minute)>=1&&Number(r.minute)<=44:Number(r.minute)>=46&&Number(r.minute)<=89))continue;
  seen.add(id);out.push({...r,t,settled,kickTime:kick,y:Number(r.result_state==='won'),base:Number(r.p_dynamic)});
 }
 return out.sort((a,b)=>a.kickTime-b.kickTime||a.t-b.t);
}
function groups(rows){const m=new Map();for(const r of rows){const k=key(r);if(!m.has(k))m.set(k,[]);m.get(k).push(r);}return [...m.values()];}
function weights(rows){const sizes=new Map();for(const r of rows){const k=key(r);sizes.set(k,(sizes.get(k)||0)+1);}return rows.map(r=>1/sizes.get(key(r)));}
function average(rows,fn){const w=weights(rows);return rows.reduce((s,r,i)=>s+w[i]*fn(r),0)/w.reduce((a,b)=>a+b,0);}
function fitScale(rows){return FEATURES.map(name=>{const v=rows.map(r=>r[name]).filter(finite).map(Number);const m=v.length?mean(v):0,sd=v.length?Math.sqrt(mean(v.map(z=>(z-m)**2))):1;return {name,mean:m,sd:Math.max(sd,1e-6)};});}
function vector(r,scale){return [1,...scale.flatMap(({name,mean,sd})=>finite(r[name])?[Math.max(-5,Math.min(5,(Number(r[name])-mean)/sd)),0]:[0,1])];}
function predict(r,beta,scale){
 const eta=Math.log(-Math.log1p(-r.base))+vector(r,scale).reduce((s,v,i)=>s+v*beta[i],0);
 return clamp(-Math.expm1(-Math.exp(Math.max(-20,Math.min(8,eta)))));
}
function train(rows){
 const scale=fitScale(rows),w=weights(rows),x=rows.map(r=>vector(r,scale)),den=w.reduce((a,b)=>a+b,0),ridge=0.05;
 let beta=Array(x[0].length).fill(0);
 const objective=b=>rows.reduce((acc,r,i)=>acc+w[i]*loss(r.y,predict(r,b,scale)),0)/den+ridge*b.slice(1).reduce((s,v)=>s+v*v,0)/2;
 let obj=objective(beta);
 for(let iter=0;iter<350;iter++){
  let g=beta.map((v,j)=>j===0?0:ridge*v);
  for(let i=0;i<rows.length;i++){
   const r=rows[i],eta=Math.log(-Math.log1p(-r.base))+x[i].reduce((s,v,j)=>s+v*beta[j],0);
   const H=Math.exp(Math.max(-20,Math.min(8,eta))),d=r.y?(H>40?0:-H/Math.expm1(H)):H;
   for(let j=0;j<g.length;j++)g[j]+=w[i]*d*x[i][j]/den;
  }
  if(Math.hypot(...g)<1e-6)break;
  let step=0.5,improved=false;
  while(step>1e-8){const b=beta.map((v,j)=>v-step*g[j]),next=objective(b);if(next<obj-1e-10){beta=b;obj=next;improved=true;break;}step/=2;}
  if(!improved)break;
 }
 return {beta,scale,objective:obj};
}
function metrics(rows,fn){return {matches:groups(rows).length,observations:rows.length,brier:average(rows,r=>brier(r.y,fn(r))),logloss:average(rows,r=>loss(r.y,fn(r)))};}
function pairedCI(rows,fn){
 let rng=1731;const rand=()=>{rng=(Math.imul(1664525,rng)+1013904223)>>>0;return rng/4294967296;};
 const d=groups(rows).map(g=>mean(g.map(r=>loss(r.y,fn(r))-loss(r.y,r.base))));
 const sims=Array.from({length:1000},()=>mean(Array.from({length:d.length},()=>d[Math.floor(rand()*d.length)]))).sort((a,b)=>a-b);
 return [sims[25],sims[974]];
}
export function evaluate(input,period){
 const rows=prepare(input,period),g=groups(rows),n=g.length;
 if(n<300)return {period,stage:'insufficient_data',matches:n,minimum:300,active:false};
 const vCut=g[Math.floor(n*.6)][0].kickTime,tCut=g[Math.floor(n*.8)][0].kickTime;
 // Entire fixtures stay together. Embargo settlements not confirmed before the next split opens.
 const tr=rows.filter(r=>r.kickTime<vCut&&r.settled<vCut);
 const va=rows.filter(r=>r.kickTime>=vCut&&r.kickTime<tCut&&r.settled<tCut);
 const te=rows.filter(r=>r.kickTime>=tCut);
 if([tr,va,te].some((r,i)=>groups(r).length<[160,45,45][i]||!r.some(x=>x.y===0)||!r.some(x=>x.y===1)))return {period,stage:'insufficient_chronological_data',matches:n,active:false};
 const model=train(tr),candidate=r=>predict(r,model.beta,model.scale);
 let blend=0,best=average(va,r=>loss(r.y,r.base));
 for(let j=1;j<=10;j++){const w=j/10,v=average(va,r=>loss(r.y,(1-w)*r.base+w*candidate(r)));if(v<best-1e-8){best=v;blend=w;}}
 const consensus=r=>(1-blend)*r.base+blend*candidate(r),base=metrics(te,r=>r.base),test=metrics(te,consensus),ci=pairedCI(te,consensus);
 return {period,stage:'evaluated_shadow',active:false,method:'complementary-log-log integrated-hazard candidate (not partial-likelihood Cox)',training:metrics(tr,candidate),validation:{baseline:metrics(va,r=>r.base),candidate:metrics(va,candidate),consensus:metrics(va,consensus)},test:{baseline:base,candidate:metrics(te,candidate),consensus:test,paired_logloss_delta_95ci:ci},blend,review_candidate:blend>0&&test.brier<base.brier&&ci[1]<0,cutoffs:{validation:new Date(vCut).toISOString(),test:new Date(tCut).toISOString()},model};
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
 const input=JSON.parse(readFileSync(0,'utf8'));if(!Array.isArray(input))throw Error('Expected JSON array');
 console.log(JSON.stringify(['HT','FT'].map(p=>evaluate(input,p)),null,2));
}
