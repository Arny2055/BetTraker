import {createClient} from "npm:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const reply=(status:number)=>new Response(JSON.stringify({ok:status===200}),{status,headers:{"Content-Type":"application/json","Cache-Control":"no-store"}});
Deno.serve(async(req)=>{
 if(req.method!=="POST")return reply(405);
 const token=req.headers.get("x-scanner");
 if(!token)return reply(403);
 try{
  const auth=await db.rpc("sc_telegram",{token,action:"auth",item:null,mid:null,delay:null});
  if(auth.error||auth.data!==true)return reply(403);
  const key=Deno.env.get("API_FOOTBALL_KEY");
  if(!key)return reply(503);
  const res=await fetch("https://v3.football.api-sports.io/status",{headers:{"x-apisports-key":key},signal:AbortSignal.timeout(12000)});
  if(!res.ok)return reply(502);
  const json=await res.json();
  if(Object.keys(json.errors||{}).length)return reply(502);
  const data=json.response;
  const used=data?.requests?.current,limit=data?.requests?.limit_day;
  if(!Number.isSafeInteger(used)||used<0||!Number.isSafeInteger(limit)||limit<=0||used>2147483647||limit>2147483647)return reply(502);
  const plan=typeof data?.subscription?.plan==="string"?data.subscription.plan.slice(0,80):"";
  const saved=await db.rpc("sc_api_football_usage_record",{p_used:used,p_limit:limit,p_plan:plan,p_checked_at:new Date().toISOString()});
  if(saved.error)return reply(500);
  return reply(200);
 }catch{return reply(502)}
});
