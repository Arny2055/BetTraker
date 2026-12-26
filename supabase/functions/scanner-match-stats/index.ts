// Separate worker: never writes fixtures, odds, bot signals or push settings.
const base=Deno.env.get("SUPABASE_URL")!;
const admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const apiKey=Deno.env.get("API_FOOTBALL_KEY");
const terminal=new Set(["FT","AET","PEN"]);
type ClaimItem={fid:number,h:number,a:number,status:string,elapsed:number|null};
const validId=(x:unknown)=>Number.isSafeInteger(x)&&Number(x)>0;
const numeric=(x:unknown)=>typeof x==="number"?Number.isFinite(x):typeof x==="string"&&/^\d+(?:\.\d+)?%?$/.test(x.trim());
function hasStat(x:any):boolean{
 if(Array.isArray(x))return x.some(hasStat);
 if(x&&typeof x==="object"){
  if(typeof x.type==="string" && (numeric(x.value)||hasStat(x.value)||Object.keys(x).some(k=>k!=="type"&&numeric(x[k]))))return true;
  return Object.entries(x).some(([k,v])=>k!=="team"&&k!=="id"&&hasStat(v));
 }
 return false;
}
function normalizeTeams(raw:any,h:number,a:number){
 if(!Array.isArray(raw))return null;
 const left=raw.find(x=>x?.team?.id===h),right=raw.find(x=>x?.team?.id===a);
 if(!left||!right||!hasStat(left)||!hasStat(right))return null;
 const safe=(x:any)=>Object.fromEntries(Object.entries(x).filter(([k])=>k==="team"||/stat|half|time|period/i.test(k)));
 return {teams:[safe(left),safe(right)]};
}
const isTransientError=(e:unknown)=>e instanceof Error&&(e.name==="TimeoutError"||e.name==="AbortError"||e.message==="DB_TRANSPORT"||/^DB 5\d\d$/.test(e.message));
const isAuthError=(e:unknown)=>e instanceof Error&&(e.message==="DB 401"||e.message==="DB 403");
async function rpc(name:string,body:unknown) {
 let res:Response;
 try{
  res=await fetch(base+"/rest/v1/rpc/"+name,{method:"POST",headers:{apikey:admin,Authorization:"Bearer "+admin,"Content-Type":"application/json"},body:JSON.stringify(body),signal:AbortSignal.timeout(10000)});
 }catch(e){
  if(e instanceof Error&&(e.name==="TimeoutError"||e.name==="AbortError"))throw e;
  throw Error("DB_TRANSPORT");
 }
 if(!res.ok)throw Error("DB "+res.status);
 return await res.json();
}
Deno.serve(async(req)=>{
 const token=req.headers.get("x-scanner");
 if(req.method!=="POST"||!token||!base||!admin||!apiKey)return new Response("Denied or unconfigured",{status:403});
 let attempted=0,saved=0,missing=0,no_coverage=0;
 try{
 for(let i=0;i<3;i++){
  const claim=await rpc("sc_match_stats_claim",{p_token:token});
  if(!claim)break;
  const items:ClaimItem[]=claim.items;
  if(!Array.isArray(items)||!items.length||items.length>20||items.some(x=>!validId(x.fid)||!validId(x.h)||!validId(x.a))||!["full","half"].includes(claim.kind)||(claim.kind==="half"&&items.length!==1))throw Error("Invalid claim");
  let result:any[]=[],error:string|null=null,remaining:number|null=null;
  const missingFids:number[]=[],noCoverageFids:number[]=[];
  try{
   const path=claim.kind==="half"?"fixtures/statistics?fixture="+items[0].fid+"&half=true":"fixtures?ids="+items.map(x=>x.fid).join("-");
   attempted++;
   const res=await fetch("https://v3.football.api-sports.io/"+path,{headers:{"x-apisports-key":apiKey},signal:AbortSignal.timeout(16000),redirect:"error"});
   const hdr=res.headers.get("x-ratelimit-requests-remaining");
   if(hdr!==null&&/^\d+$/.test(hdr))remaining=Number(hdr);
   if(res.status===429){error="rate_limited";throw Error("Rate limited");}
   if(!res.ok)throw Error("Provider HTTP");
   const raw=await res.json();
   if(raw.errors&&Object.keys(raw.errors).length){
    const keys=Object.keys(raw.errors).join(" ");
    if(/limit|request|quota/i.test(keys))error="rate_limited";
    throw Error("Provider errors");
   }
   if(!Array.isArray(raw.response))throw Error("Invalid response");
   if(claim.kind==="half"){
    const item=items[0],payload=normalizeTeams(raw.response,item.h,item.a);
    if(payload)result.push({fid:item.fid,status:item.status,elapsed:item.elapsed,payload});
    else{no_coverage++;noCoverageFids.push(item.fid);}
   }else for(const item of items){
    const row=raw.response.find((x:any)=>x?.fixture?.id===item.fid);
    if(!row||row.teams?.home?.id!==item.h||row.teams?.away?.id!==item.a){missing++;missingFids.push(item.fid);continue;}
    const payload=normalizeTeams(row.statistics,item.h,item.a);
    if(!payload){no_coverage++;noCoverageFids.push(item.fid);continue;}
    const st=row.fixture?.status;
    const elapsed=Number.isInteger(st?.elapsed)&&st.elapsed>=0&&st.elapsed<=200?st.elapsed:null;
    result.push({fid:item.fid,status:typeof st?.short==="string"?st.short:null,elapsed,payload});
   }
  }catch{error=error||"provider_error";}
  const finishPayload={
   p_token:token,
   p_claim:claim.claim,
   p_items:result,
   p_error:error,
   p_remaining:remaining,
   p_missing_fids:error===null&&missingFids.length?missingFids:null,
   p_no_coverage_fids:error===null&&noCoverageFids.length?noCoverageFids:null,
  };
  saved+=Number(await rpc("sc_match_stats_finish",finishPayload))||0;
  if(error||remaining!==null&&remaining<800)break;
  await new Promise(r=>setTimeout(r,1050));
 }
 return Response.json({attempted,saved,missing,no_coverage});
 }catch(e){
  if(isTransientError(e))return new Response("Match stats worker transient error",{status:503});
  if(isAuthError(e))return new Response("Denied",{status:403});
  return new Response("Worker error",{status:500});
 }
});
