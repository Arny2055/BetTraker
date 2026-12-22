// Owner-only, independent LIVE Telegram transport. No football API requests.
const origin=Deno.env.get("SUPABASE_URL");
const admin=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
const bot=Deno.env.get("TELEGRAM_LIVE_BOT_TOKEN");
const previous=Deno.env.get("BETAGS_TELEGRAM_BOT_TOKEN");
type Item={key:string;kind:string;chat:string;body:string;mid:number|null;expiry:string;attempt:number};
Deno.serve(async(req:Request)=>{
 const passcode=req.headers.get("x-betags-worker");
 if(req.method!=="POST"||!passcode||!origin||!admin) return new Response(null,{status:403});
 if(!bot||!previous||bot===previous) return new Response(null,{status:503});
 async function rpc(report?:Record<string,unknown>){
  const response=await fetch(origin+"/rest/v1/rpc/sc_live_telegram_worker",{method:"POST",headers:{apikey:admin!,Authorization:"Bearer "+admin,"Content-Type":"application/json"},body:JSON.stringify({passcode,report:report??null}),signal:AbortSignal.timeout(5000)});
  if(!response.ok) throw Error("worker rpc");
  return await response.json();
 }
 let items:Item[];
 try{items=await rpc();if(!Array.isArray(items))throw Error("invalid batch")}catch{return new Response(null,{status:403})}
 for(const i of items){
  let code=0,mid=0,retry=0;
  try{
   if(Date.parse(i.expiry)<=Date.now()+2000){code=499}
   else if(!/^\d{1,16}$/.test(i.chat)||!i.body||i.body.length>4096||!["test","entry","result"].includes(i.kind)){code=400}
   else{
    const edit=i.kind==="result";
    if(edit&&(!Number.isSafeInteger(i.mid)||(i.mid??0)<=0)){code=400}
    else{
     const r=await fetch("https://api.telegram.org/bot"+bot+"/"+(edit?"editMessageText":"sendMessage"),{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify({chat_id:i.chat,text:i.body,...(edit?{message_id:i.mid}:{}),link_preview_options:{is_disabled:true}}),signal:AbortSignal.timeout(3500)});
     const data=await r.json();
     if(data.ok&&Number.isSafeInteger(data.result?.message_id)&&data.result.message_id>0&&String(data.result?.chat?.id)===i.chat){code=200;mid=data.result.message_id}
     else if(edit&&data.error_code===400&&/message is not modified/i.test(String(data.description??""))){code=200;mid=i.mid!}
     else{code=Number(data.error_code)||r.status||0;retry=Number(data.parameters?.retry_after)||0}
    }
   }
  }catch{code=0}
  try{await rpc({key:i.key,attempt:i.attempt,code,mid,retry})}catch{ /* uncertain delivery never retried automatically */ }
 }
 return new Response(JSON.stringify({processed:items.length}),{headers:{"Content-Type":"application/json"}});
});
