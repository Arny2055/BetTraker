// Staged Supabase Edge Function. No cron or deployment until Apple onboarding.
// APNS_ENABLE must be deliberately set to 'true' ONLY after device verification.
import {activityPayload,disposition} from "./payload.mjs";
const env=(name:string)=>Deno.env.get(name) || "";
const b64=(data:Uint8Array)=>btoa(String.fromCharCode(...data)).replaceAll("+","-").replaceAll("/","_").replaceAll("=","");
const json64=(value:unknown)=>b64(new TextEncoder().encode(JSON.stringify(value)));
let jwt:string="", issued=0;
async function appleToken() {
  const now=Math.floor(Date.now()/1000);
  if(jwt && now-issued<3000) return jwt;
  const pem=env("APNS_PRIVATE_KEY").replace(/\\n/g,"\n").replace(/-----[^-]+-----/g,"").replace(/\s/g,"");
  const key=await crypto.subtle.importKey("pkcs8",Uint8Array.from(atob(pem),c=>c.charCodeAt(0)),
     {name:"ECDSA",namedCurve:"P-256"},false,["sign"]);
  const input=json64({alg:"ES256",kid:env("APNS_KEY_ID")})+"."+json64({iss:env("APNS_TEAM_ID"),iat:now});
  jwt=input+"."+b64(new Uint8Array(await crypto.subtle.sign({name:"ECDSA",hash:"SHA-256"},key,new TextEncoder().encode(input))));
  issued=now; return jwt;
}
async function rpc(name:string,body:unknown) {
  const key=env("SUPABASE_SERVICE_ROLE_KEY");
  const res=await fetch(env("SUPABASE_URL")+"/rest/v1/rpc/"+name,{
    method:"POST",headers:{apikey:key,Authorization:"Bearer "+key,"content-type":"application/json"},
    body:JSON.stringify(body),signal:AbortSignal.timeout(12000)
  });
  if(!res.ok) throw Error("RPC failed "+res.status);
  return res.json();
}
async function same(a:string,b:string) {
  // Hash before constant-length comparison; caller passes a randomly generated dispatch secret.
  const digest=async(s:string)=>new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(s)));
  const [x,y]=await Promise.all([digest(a),digest(b)]);
  return x.reduce((acc,v,i)=>acc|(v^y[i]),0)===0;
}
Deno.serve(async(req)=>{
  const secret=env("BETAGS_IOS_DISPATCH_SECRET");
  if (req.method!=="POST" || !secret || !await same(req.headers.get("authorization")||"","Bearer "+secret))
    return new Response("Unauthorized",{status:401});
  if(env("APNS_ENABLE")!=="true") return Response.json({enabled:false});
  if(!["APNS_TEAM_ID","APNS_KEY_ID","APNS_PRIVATE_KEY","APNS_BUNDLE_ID","APNS_ENVIRONMENT"].every(k=>env(k)) ||
     !["production","sandbox"].includes(env("APNS_ENVIRONMENT")))
    return new Response("APNs not configured",{status:503});
  try {
    const auth=await appleToken();
    const host=env("APNS_ENVIRONMENT")==="production"?"api.push.apple.com":"api.sandbox.push.apple.com";
    const rows=await rpc("sc_ios_claim_activities",{});
    let accepted=0, retry=0, invalid=0;
    // Bounded concurrent dispatch; no API-Football traffic.
    for(let offset=0;offset<rows.length;offset+=10) {
      await Promise.all(rows.slice(offset,offset+10).map(async(row:{lease:string,token:string,state:Record<string,unknown>,ending:boolean})=>{
        let outcome="retry";
        try {
          const response=await fetch("https://"+host+"/3/device/"+row.token,{
            method:"POST",headers:{
              authorization:"bearer "+auth,"apns-topic":env("APNS_BUNDLE_ID")+".push-type.liveactivity",
              "apns-push-type":"liveactivity","apns-priority":row.ending?"10":"5",
              "apns-expiration":String(Math.floor(Date.now()/1000)+120),"content-type":"application/json"
            },body:JSON.stringify(activityPayload(row.state,row.ending)),signal:AbortSignal.timeout(10000)
          });
          const reason=response.ok?"":(await response.json().catch(()=>({}))).reason;
          outcome=disposition(response.status,reason,row.ending);
        } catch { /* Retry without logging device tokens or credentials. */ }
        await rpc("sc_ios_ack_activity",{p_lease:row.lease,p_state:row.state,p_outcome:outcome});
        if(outcome==="retry") retry++; else if(outcome==="invalid") invalid++; else accepted++;
      }));
    }
    return Response.json({accepted,retry,invalid});
  } catch {
    return new Response("Dispatch unavailable",{status:503});
  }
});
