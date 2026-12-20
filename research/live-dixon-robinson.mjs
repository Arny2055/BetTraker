// Discrete-minute approximation of the Dixon–Robinson birth process.
// Goals at 45+ and 90+ are grouped into separate terminal bins. The bins
// cannot be used for forecasts once elapsed reaches 45 or 90.
// Pre-match lambdas must be frozen before kickoff; no future information.
const clip=(x,a,b)=>Math.max(a,Math.min(b,x));
function features(minute,diff,dynamic=true){
  if(!Number.isInteger(minute)||minute<1||minute>90)throw Error("minute");
  const f=Array(dynamic?10:8).fill(0);
  f[minute===45?6:minute===90?7:Math.floor((minute-1)/15)]=1;
  if(dynamic){f[8]=clip(-diff,0,2);f[9]=clip(diff,0,2);}
  return f;
}
function rate(lambda,minute,diff,beta){
 if(!Number.isFinite(lambda)||lambda<=0||![0,8,10].includes(beta.length)||beta.some(v=>!Number.isFinite(v)))throw Error("rate input");
 if(!beta.length)return lambda/90;
 const f=features(minute,diff,beta.length===10);
 return lambda/90*Math.exp(f.reduce((s,v,j)=>s+v*beta[j],0));
}
function oneMoreGoal(lambdaH,lambdaA,minute,hg,ag,period,beta){
 if(!Number.isInteger(minute)||!Number.isInteger(hg)||!Number.isInteger(ag)||Math.min(hg,ag)<0||!["HT","FT"].includes(period)||minute<0||(period==="HT"?minute>=45:minute<46||minute>=90))throw Error("invalid state");
 const end=period==="HT"?45:90;
 let integral=0;
 for(let m=minute+1;m<=end;m++)integral+=rate(lambdaH,m,hg-ag,beta)+rate(lambdaA,m,ag-hg,beta);
 return -Math.expm1(-integral);
}
function goalCounts(g){
 const h=Array(91).fill(0),a=Array(91).fill(0);
 for(const [m,e,s] of g.goals)(s===0?h:a)[m]++;
 return [h,a];
}
function makeRows(matches,dynamic){
 // Group identical feature/offset rows for a small, deterministic fit.
 const grouped=new Map();
 for(const g of matches){
  const [h,a]=goalCounts(g);let hg=0,ag=0;
  for(let m=1;m<=90;m++){
   for(const [lambda,diff,y] of [[g.lambda_h,hg-ag,h[m]],[g.lambda_a,ag-hg,a[m]]]){
    const f=features(m,diff,dynamic),key=f.join(",");
    let row=grouped.get(key);
    if(!row){row={f,exposure:0,y:0};grouped.set(key,row);}
    row.exposure+=lambda/90;row.y+=y;
   }
   hg+=h[m];ag+=a[m];
  }
 }
 return [...grouped.values()];
}
function solve(A,b){
 const m=A.map((r,i)=>[...r,b[i]]),n=b.length;
 for(let i=0;i<n;i++){
  let pivot=i;for(let j=i+1;j<n;j++)if(Math.abs(m[j][i])>Math.abs(m[pivot][i]))pivot=j;
  [m[i],m[pivot]]=[m[pivot],m[i]];
  if(Math.abs(m[i][i])<1e-10)throw Error("singular");
  let v=m[i][i];for(let k=i;k<=n;k++)m[i][k]/=v;
  for(let j=0;j<n;j++)if(j!==i){v=m[j][i];for(let k=i;k<=n;k++)m[j][k]-=v*m[i][k];}
 }
 return m.map(r=>r[n]);
}
function fit(matches,dynamic=true,ridge=8){
 const rows=makeRows(matches,dynamic),n=dynamic?10:8,beta=Array(n).fill(0);
 function stats(b,derivatives){
  let ll=-ridge/2*b.reduce((s,x)=>s+x*x,0);
  const gradient=b.map(v=>-ridge*v),info=b.map((_,i)=>b.map((_,j)=>i===j?ridge:0));
  for(const {f,exposure,y} of rows){
   const z=f.reduce((s,v,i)=>s+v*b[i],0),mu=exposure*Math.exp(z);
   ll+=y*z-mu;
   if(derivatives)for(let i=0;i<n;i++){gradient[i]+=(y-mu)*f[i];for(let j=0;j<n;j++)info[i][j]+=mu*f[i]*f[j];}
  }
  return {ll,gradient,info};
 }
 let converged=false,iterations=0;
 for(;iterations<80;iterations++){
  const {ll,gradient,info}=stats(beta,true);
  if(Math.max(...gradient.map(Math.abs))<1e-6){converged=true;break;}
  const step=solve(info,gradient);
  let scale=1,accepted=false;
  while(scale>1e-8){const trial=beta.map((v,i)=>v+scale*step[i]);if(stats(trial,false).ll>=ll-1e-10){beta.splice(0,n,...trial);accepted=true;break;}scale/=2;}
  if(!accepted)break;
 }
 return {beta,converged,iterations,ridge,trainingGames:matches.length};
}
const loss=(p,y)=>-(y*Math.log(clip(p,1e-9,1-1e-9))+(1-y)*Math.log(clip(1-p,1e-9,1-1e-9)));
function evaluate(matches,dynamic,timeOnly){
 const results=[];
 for(const g of matches){
  const [h,a]=goalCounts(g);
  for(const [period,mins] of [["HT",[30,35,40]],["FT",[70,75,80]]]){
   for(const t of mins){
    const hg=h.slice(1,t+1).reduce((s,v)=>s+v,0),ag=a.slice(1,t+1).reduce((s,v)=>s+v,0);
    const total=period==="HT"?g.ht_h+g.ht_a:g.hg+g.ag, y=Number(total>hg+ag);
    const p=oneMoreGoal(g.lambda_h,g.lambda_a,t,hg,ag,period,dynamic);
    const q=oneMoreGoal(g.lambda_h,g.lambda_a,t,hg,ag,period,timeOnly);
    const base=oneMoreGoal(g.lambda_h,g.lambda_a,t,hg,ag,period,[]);
    results.push({fid:g.fid,period,t,y,p,q,base});
   }
  }
 }
 let seed=127391;const rand=()=>((seed=(Math.imul(seed,1664525)+1013904223)>>>0)/4294967296);
 const output={};
 for(const period of ["HT","FT"]){
  const rr=results.filter(r=>r.period===period),mean=(fn)=>rr.reduce((s,r)=>s+fn(r),0)/rr.length;
  const measures={games:matches.length,observations:rr.length,actual:mean(r=>r.y)};
  for(const k of ["p","q","base"])measures[k]={mean:mean(r=>r[k]),brier:mean(r=>(r[k]-r.y)**2),logloss:mean(r=>loss(r[k],r.y))};
  const perGame=new Map();
  for(const r of rr)perGame.set(r.fid,(perGame.get(r.fid)||0)+((r.p-r.y)**2-(r.q-r.y)**2)/3);
  const diffs=[...perGame.values()],boot=[];
  for(let b=0;b<1200;b++){let s=0;for(let i=0;i<diffs.length;i++)s+=diffs[Math.floor(rand()*diffs.length)];boot.push(s/diffs.length);}
  boot.sort((a,b)=>a-b);
  measures.dynamic_minus_time_brier_ci95=[boot[30],boot[1170]];
  measures.by_minute=[...new Set(rr.map(r=>r.t))].map(t=>{const r=rr.filter(x=>x.t===t);const avg=fn=>r.reduce((s,x)=>s+fn(x),0)/r.length;return {minute:t,n:r.length,actual:avg(x=>x.y),predicted:avg(x=>x.p),brier:avg(x=>(x.p-x.y)**2),time_brier:avg(x=>(x.q-x.y)**2)};});
  output[period]=measures;
 }
 return output;
}

export {features, rate, oneMoreGoal, fit, evaluate};
