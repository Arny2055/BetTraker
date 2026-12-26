// Research pilot only. No signals, bot changes, or live stakes.
const base=Deno.env.get("SUPABASE_URL"),admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),key=Deno.env.get("API_FOOTBALL_KEY");
async function rpc(name:string,body:unknown){
 const res=await fetch(base+"/rest/v1/rpc/"+name,{method:"POST",headers:{apikey:admin!,Authorization:"Bearer "+admin,"Content-Type":"application/json"},body:JSON.stringify(body),signal:AbortSignal.timeout(20000)});
 if(!res.ok)throw Error("DB "+res.status);
 return await res.json();
}
const isInt=(v:unknown)=>typeof v==="number"&&Number.isInteger(v);
function normalize(x:any,i:any){
 if(x?.fixture?.id!==i.fid||x.fixture.status?.short!=="FT"||x.teams?.home?.id!==i.h||x.teams?.away?.id!==i.a||x.score?.fulltime?.home!==i.hg||x.score?.fulltime?.away!==i.ag)return null;
 const ht=x.score?.halftime;
 if(!isInt(ht?.home)||!isInt(ht?.away)||!Array.isArray(x.events))return null;
 const goals=[];
 for(const e of x.events){
  if(e?.type!=="Goal"||/missed|cancel|disallow/i.test(String(e.detail)))continue;
  if(!/^(Normal Goal|Own Goal|Penalty)$/i.test(String(e.detail)))return null;
  const minute=e?.time?.elapsed,extra=e?.time?.extra??0,side=e.team?.id===i.h?0:e.team?.id===i.a?1:-1;
  if(!isInt(minute)||minute<1||minute>90||!isInt(extra)||extra<0||extra>30||side<0)return null;
  goals.push([minute,extra,side]);
 }
 if(goals.length!==i.hg+i.ag||goals.filter(g=>g[2]===0).length!==i.hg||goals.filter(g=>g[2]===1).length!==i.ag||goals.filter(g=>g[0]<=45&&g[2]===0).length!==ht.home||goals.filter(g=>g[0]<=45&&g[2]===1).length!==ht.away)return null;
 return {fid:i.fid,ht_h:ht.home,ht_a:ht.away,goals};
}
async function captureFeed(token:string,kind:"catalog"|"odds"){
 const claim=await rpc("sc_live_research_feed_claim",{p_token:token,p_kind:kind});
 if(!claim)return Response.json({attempted:0});
 let payload:any=null,error:string|null=null,remaining:number|null=null;
 try{
  const res=await fetch("https://v3.football.api-sports.io/"+(kind==="catalog"?"odds/live/bets":"odds/live"),{headers:{"x-apisports-key":key!},signal:AbortSignal.timeout(18000),redirect:"error"});
  const remain=res.headers.get("x-ratelimit-requests-remaining");
  if(remain!==null&&/^\d+$/.test(remain))remaining=Number(remain);
  if(res.status===429){error="rate_limited";throw Error("limit");}
  if(!res.ok)throw Error("HTTP");
  const data=await res.json();
  if(!Array.isArray(data.response)||Object.keys(data.errors||{}).length){if(/limit|quota|request/i.test(Object.keys(data.errors||{}).join(" ")))error="rate_limited";throw Error("data");}
  const allow=new Set([39,140,135,78,61,40,94,88]);
  const rows=kind==="catalog"?data.response:data.response.filter((x:any)=>allow.has(x?.league?.id));
  payload={results:data.results??null,paging:data.paging??null,response:rows};
  if(JSON.stringify(payload).length>1500000)throw Error("Response too large");
 }catch{error=error||"provider_error";payload=null;}
 const done=await rpc("sc_live_research_feed_finish",{p_token:token,p_claim:claim,p_payload:payload,p_error:error,p_remaining:remaining});
 let paper=0;
 if(done&&kind==="odds"&&!error)paper=Number(await rpc("sc_live_paper_record",{p_token:token,p_claim:claim}))||0;
 return Response.json({attempted:1,saved:payload?.response?.length??0,paper,error});
}
async function captureResults(token:string){
 const c=await rpc("sc_live_paper_results_claim",{p_token:token});
 if(!c)return Response.json({attempted:0});
 if(!Array.isArray(c.items)||!c.items.length||c.items.length>20||c.items.some((x:any)=>!isInt(x.fid)||x.fid<1))throw Error("Invalid results claim");
 let payload:any=null,error:string|null=null,remaining:number|null=null;
 try{
  const res=await fetch("https://v3.football.api-sports.io/fixtures?ids="+c.items.map((x:any)=>x.fid).join("-"),{headers:{"x-apisports-key":key!},signal:AbortSignal.timeout(18000),redirect:"error"});
  const remain=res.headers.get("x-ratelimit-requests-remaining");
  if(remain!==null&&/^\d+$/.test(remain))remaining=Number(remain);
  if(res.status===429){error="rate_limited";throw Error("limit");}
  if(!res.ok)throw Error("HTTP");
  const raw=await res.json();
  if(!Array.isArray(raw.response)||Object.keys(raw.errors||{}).length){if(/limit|quota|request/i.test(Object.keys(raw.errors||{}).join(" ")))error="rate_limited";throw Error("data");}
  const ids=new Set(c.items.map((x:any)=>x.fid));
  payload={response:raw.response.filter((x:any)=>ids.has(x?.fixture?.id)).map((x:any)=>({fixture:x.fixture,league:x.league,teams:x.teams,score:x.score,events:Array.isArray(x.events)?x.events.map((v:any)=>({time:v.time,team:v.team,type:v.type,detail:v.detail})):null}))};
  if(JSON.stringify(payload).length>1500000)throw Error("Response too large");
 }catch{payload=null;error=error||"provider_error";}
 const done=await rpc("sc_live_research_feed_finish",{p_token:token,p_claim:c.claim,p_payload:payload,p_error:error,p_remaining:remaining});
 const settled=done&&!error?Number(await rpc("sc_live_paper_settle",{p_token:token,p_claim:c.claim}))||0:0;
 return Response.json({attempted:1,settled,error});
}
async function captureStats(token:string){
 const c=await rpc("sc_live_intelligence_stats_claim",{p_token:token});
 if(!c)return Response.json({attempted:0});
 if(!Array.isArray(c.items)||!c.items.length||c.items.length>20||c.items.some((x:any)=>!isInt(x.fid)||x.fid<1))throw Error("Invalid stats claim");
 let payload:any=null,error:string|null=null,remaining:number|null=null;
 try{
  const res=await fetch("https://v3.football.api-sports.io/fixtures?ids="+c.items.map((x:any)=>x.fid).join("-"),{headers:{"x-apisports-key":key!},signal:AbortSignal.timeout(18000),redirect:"error"});
  const remain=res.headers.get("x-ratelimit-requests-remaining");
  if(remain!==null&&/^\d+$/.test(remain))remaining=Number(remain);
  if(res.status===429){error="rate_limited";throw Error("limit");}
  if(!res.ok)throw Error("HTTP");
  const raw=await res.json();
  if(!Array.isArray(raw.response)||Object.keys(raw.errors||{}).length){if(/limit|quota|request/i.test(Object.keys(raw.errors||{}).join(" ")))error="rate_limited";throw Error("data");}
  const ids=new Set(c.items.map((x:any)=>x.fid));
  payload={response:raw.response.filter((x:any)=>ids.has(x?.fixture?.id)).map((x:any)=>({fixture:x.fixture,league:x.league,teams:x.teams,goals:x.goals,statistics:x.statistics,events:Array.isArray(x.events)?x.events.map((v:any)=>({time:v.time,team:v.team,type:v.type,detail:v.detail})):null}))};
  if(JSON.stringify(payload).length>1500000)throw Error("Response too large");
 }catch{payload=null;error=error||"provider_error";}
 const done=await rpc("sc_live_research_feed_finish",{p_token:token,p_claim:c.claim,p_payload:payload,p_error:error,p_remaining:remaining});
 return Response.json({attempted:1,saved:done?payload?.response?.length??0:0,error});
}
Deno.serve(async(req)=>{
 const token=req.headers.get("x-scanner");
 if(req.method!=="POST"||!token||!base||!admin||!key)return new Response("Denied",{status:403});
 let attempted=0,saved=0;
 try{
  const body=await req.json().catch(()=>({}));
  if(body?.kind==="stats")return await captureStats(token);
  if(body?.kind==="cycle"){
   const out:Record<string,unknown>={};
   // Preserve fast paper notifications. Every external call has its own locked budget reservation.
   if(body.results===true)out.results=await (await captureResults(token)).json();
   else if(body.odds===true)out.odds=await (await captureFeed(token,"odds")).json();
   if(body.stats===true)out.stats=await (await captureStats(token)).json();
   return Response.json(out);
  }
  if(body?.kind==="results")return await captureResults(token);
  if(body?.kind==="catalog"||body?.kind==="odds")return await captureFeed(token,body.kind);
  for(let j=0;j<10;j++){
   const c=await rpc("sc_live_research_claim",{p_token:token});
   if(!c)break;
   if(!Array.isArray(c.items)||c.items.length<1||c.items.length>20||c.items.some((x:any)=>!isInt(x.fid)||x.fid<1))throw Error("Invalid claim");
   attempted++;
   let rows:any[]=[],remaining:number|null=null,error:string|null=null;
   try{
    const response=await fetch("https://v3.football.api-sports.io/fixtures?ids="+c.items.map((i:any)=>i.fid).join("-"),{headers:{"x-apisports-key":key},signal:AbortSignal.timeout(18000),redirect:"error"});
    const remain=response.headers.get("x-ratelimit-requests-remaining");
    if(remain!==null&&/^\d+$/.test(remain))remaining=Number(remain);
    if(response.status===429){error="rate_limited";throw Error("limit");}
    if(!response.ok)throw Error("HTTP");
    const data=await response.json();
    if(!Array.isArray(data.response)||Object.keys(data.errors||{}).length){if(/limit|quota|request/i.test(Object.keys(data.errors||{}).join(" ")))error="rate_limited";throw Error("data");}
    rows=c.items.map((i:any)=>normalize(data.response.find((x:any)=>x?.fixture?.id===i.fid),i)).filter(Boolean);
   }catch{error=error||"provider_error";}
   saved+=Number(await rpc("sc_live_research_finish",{p_token:token,p_claim:c.claim,p_items:rows,p_error:error,p_remaining:remaining}))||0;
   if(error||remaining!==null&&remaining<1000)break;
   await new Promise(r=>setTimeout(r,1100));
  }
  return Response.json({attempted,saved});
 }catch(e){const m=e instanceof Error?e.name+" "+e.message:"";return new Response("Research worker error",{status:/DB 5|AbortError|TimeoutError/i.test(m)?503:403});}
});