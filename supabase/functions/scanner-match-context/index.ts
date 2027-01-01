// Dedicated collection only: no betting calls, prediction, or worker modifications.
import { endpoint, normalizeCapture, remainingHeader } from './capture.mjs';
const base=Deno.env.get('SUPABASE_URL');
const admin=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
const key=Deno.env.get('API_FOOTBALL_KEY');
async function rpc(name:string,body:unknown){
 const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:admin!,Authorization:'Bearer '+admin,'Content-Type':'application/json'},
  body:JSON.stringify(body),signal:AbortSignal.timeout(10000),redirect:'error'});
 if(!r.ok)throw Error('RPC rejected');return await r.json();
}
Deno.serve(async req=>{
 const token=req.headers.get('x-scanner');
 if(req.method!=='POST'||!token||!base||!admin||!key)return new Response('Denied or unconfigured',{status:403});
 try{
  const c=await rpc('sc_context_ingest_claim',{p_token:token});
  if(!c?.claim)return Response.json({attempted:0,cached:c?.cached??0});
  let remaining:number|null=null;
  let outcome='provider_error',payload:unknown=null;
  try{
   const path=endpoint(c.item);
   if(!['final','coverage'].includes(c.item.stage)&&Date.now()>=Date.parse(c.item.kick))outcome='invalid';
   else{
    const r=await fetch('https://v3.football.api-sports.io/'+path,{headers:{'x-apisports-key':key},signal:AbortSignal.timeout(16000),redirect:'error'});
    const receivedAt=new Date().toISOString();
    remaining=remainingHeader(r.headers.get('x-ratelimit-requests-remaining'));
    if(r.status===429)outcome='rate_limited';
    else if(r.ok){
     const body=await r.json();
     if(body.errors&&/limit|quota|request/i.test(Object.keys(body.errors).join(' ')))outcome='rate_limited';
     else{
      const result=normalizeCapture(c.item,body,receivedAt);
      outcome=result.outcome;payload=result.payload;
     }
    }
   }
  }catch{outcome='provider_error';payload=null;}
  const saved=await rpc('sc_context_ingest_finish',{p_token:token,p_claim:c.claim,p_outcome:outcome,p_remaining:remaining,p_payload:payload});
  return Response.json({attempted:1,saved:saved===true,cached:c.cached??0});
 }catch{return new Response('Context capture unavailable',{status:503});}
});
