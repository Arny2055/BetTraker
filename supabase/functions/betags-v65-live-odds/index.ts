import { createClient } from "npm:@supabase/supabase-js@2.49.4";
import { evaluateLateGoals } from "./v64-late-goals.mjs";
const reply=(body:unknown,status=200)=>Response.json(body,{status,headers:{"Cache-Control":"no-store"}});
const nonceRe=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
Deno.serve(async(req)=>{
 if(req.method!=="POST")return reply({status:"METHOD"},405);
 let nonce:string;
 try{const data=await req.json();nonce=data.nonce;if(typeof nonce!=="string"||!nonceRe.test(nonce))return reply({status:"INVALID"},400);}catch{return reply({status:"INVALID"},400);}
 let admin:string|undefined;try{admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")||JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}").default;}catch{return reply({status:"CONFIG"},503);}
 const url=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("API_FOOTBALL_KEY");
 if(!url||!admin||!key||Deno.env.get("BETAGS_LIVE_ENABLED")!=="true")return reply({status:"CONFIG_OR_DISABLED"},503);
 const db=createClient(url,admin,{auth:{persistSession:false,autoRefreshToken:false}});
 const gate=await db.rpc("betags_v65_live_odds_claim",{p_nonce:nonce});
 if(gate.error||gate.data?.status!=="CLAIMED"||!Array.isArray(gate.data.contexts))return reply({status:"DENIED"},403);
 let remaining:number|null=null,http:number|null=null,reason:string|null=null,results:number|null=null,rows:unknown[]=[];
 try{
  const at=Date.now(),ctx=gate.data.contexts.filter((c:any)=>c?.phase==="2H"&&Number.isInteger(c.minute)&&c.minute>=70&&c.minute<=80&&Number.isFinite(Date.parse(c.observed_at))&&at-Date.parse(c.observed_at)>=0&&at-Date.parse(c.observed_at)<=55000&&Array.isArray(c.strategies)&&c.strategies.length>0);
  if(!ctx.length)reason="PRECALL_EXPIRED";
  else{
   // One provider request, only if authorized and at least one eligible match. No pagination or retry.
   const r=await fetch("https://v3.football.api-sports.io/odds/live",{headers:{"x-apisports-key":key},signal:AbortSignal.timeout(12000),redirect:"error"});
   http=r.status;
   const rh=r.headers.get("x-ratelimit-requests-remaining");
   if(rh!==null&&/^\d{1,9}$/.test(rh))remaining=Number(rh);
   if(http===429)reason="PROVIDER_LIMIT";
   else if(!r.ok||remaining===null)reason="PROVIDER_HTTP";
   else if(remaining<=1000)reason="PROVIDER_RESERVE";
   else{
    const reader=r.body?.getReader();if(!reader)throw Error("body");
    const parts:Uint8Array[]=[];let size=0;
    while(true){const {done,value}=await reader.read();if(done)break;size+=value?.length||0;if(size>8_000_000){await reader.cancel();throw Error("body size");}if(value)parts.push(value);}
    const buf=new Uint8Array(size);let off=0;for(const part of parts){buf.set(part,off);off+=part.length;}
    const data=JSON.parse(new TextDecoder().decode(buf));
    if(data?.get!=="odds/live"||!Array.isArray(data.response)||!data.errors||typeof data.errors!=="object"||
      Object.keys(data.errors).length>0||data.results!==data.response.length||
      data.paging?.current!==1||!(data.paging?.total===1||(data.paging?.total===0&&data.results===0)))reason="PROVIDER_CONTRACT";
    else{results=data.results;rows=evaluateLateGoals(data,ctx,Date.now());}
   }
  }
 }catch{reason="TRANSPORT";}
 const finish=await db.rpc("betags_v65_live_odds_finish",{p_nonce:nonce,p_rows:rows,p_remaining:remaining,p_http:http,p_reason:reason,p_results:results});
 if(finish.error)return reply({status:"FINISH_ERROR"},500);
 return reply(finish.data,finish.data?.status==="OK"?200:502);
});