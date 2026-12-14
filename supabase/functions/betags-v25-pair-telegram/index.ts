const cors={'Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info','Access-Control-Allow-Methods':'POST, OPTIONS','Cache-Control':'no-store'};
const respond=(v:unknown,status=200)=>Response.json(v,{status,headers:cors});
const base=Deno.env.get('SUPABASE_URL')??'';
const service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')??'';
const bot=Deno.env.get('BETAGS_TELEGRAM_BOT_TOKEN')??'';
const ownerChat=Deno.env.get('BETAGS_TELEGRAM_CHAT_ID')??'';
async function rpc(name:string,body:unknown,key:string,authorization:string){
 const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:key,Authorization:authorization,'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(8000)});
 if(!r.ok)throw Error('RPC');return await r.json();
}
Deno.serve(async req=>{
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers:cors});
 if(req.method!=='POST')return respond({estado:'METODO'},405);
 if(!base||!service||!bot||!/^\d+$/.test(ownerChat))return respond({estado:'CONFIGURACION_PENDIENTE'},503);
 const auth=req.headers.get('authorization')??'',key=req.headers.get('apikey')??'';
 if(!auth.startsWith('Bearer ')||!key)return respond({estado:'NO_AUTORIZADO'},401);
 try{
  const raw=await req.text();if(raw.length>512)return respond({estado:'INVALIDO'},400);
  const body=JSON.parse(raw);const code=body?.code;
  if(typeof code!=='string'||!/^B25_[0-9a-f]{32}$/.test(code))return respond({estado:'INVALIDO'},400);
  const ur=await fetch(base+'/auth/v1/user',{headers:{apikey:key,Authorization:auth},signal:AbortSignal.timeout(8000)});
  if(!ur.ok)return respond({estado:'NO_AUTORIZADO'},401);
  const user=await ur.json();if(!user?.id)return respond({estado:'NO_AUTORIZADO'},401);
  const gate=await rpc('betags_v25_pair_check',{p_code:code},key,auth);
  if(gate?.estado!=='OK')return respond({estado:gate?.estado==='ESPERA'?'ESPERA':'INVALIDO'},409);
  // Read-only discovery: no offset, no webhook changes and no sent messages.
  const tr=await fetch('https://api.telegram.org/bot'+bot+'/getUpdates',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({limit:100,timeout:0}),signal:AbortSignal.timeout(8000),redirect:'error'});
  if(!tr.ok)return respond({estado:tr.status===409?'TELEGRAM_RECEPTOR_OCUPADO':'TELEGRAM_NO_DISPONIBLE'},409);
  const data=await tr.json();if(!data.ok||!Array.isArray(data.result))return respond({estado:'TELEGRAM_NO_DISPONIBLE'},502);
  const issued=Math.floor(Date.parse(gate.issued_at)/1000),expires=Math.floor(Date.parse(gate.expires_at)/1000);
  const matches=data.result.map((u:any)=>u?.message).filter((m:any)=>m?.chat?.type==='private'&&m?.from?.is_bot===false&&Number.isSafeInteger(m.chat.id)&&m.chat.id>0&&m.from.id===m.chat.id&&String(m.chat.id)!==ownerChat&&Number.isSafeInteger(m.date)&&m.date>=issued&&m.date<=expires&&m.text===('/start '+code));
  const ids=[...new Set(matches.map((m:any)=>m.chat.id))];
  if(ids.length!==1)return respond({estado:ids.length>1?'DESTINO_AMBIGUO':'MENSAJE_NO_ENCONTRADO'},409);
  const m=matches[0];const result=await rpc('betags_v25_pair_finish',{p_user:user.id,p_code:code,p_chat:m.chat.id,p_message_at:new Date(m.date*1000).toISOString()},service,'Bearer '+service);
  return respond(result,result?.estado==='VINCULADO_EN_PREPARACION'?200:409);
 }catch{return respond({estado:'NO_VERIFICADO'},409);}
});
