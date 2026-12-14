const base=Deno.env.get('SUPABASE_URL')??'',service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')??'',bot=Deno.env.get('BETAGS_TELEGRAM_BOT_TOKEN')??'',owner=Deno.env.get('BETAGS_TELEGRAM_CHAT_ID')??'';
const headers={'Cache-Control':'no-store','Access-Control-Allow-Origin':'*','Access-Control-Allow-Methods':'POST, OPTIONS','Access-Control-Allow-Headers':'authorization, apikey, content-type, x-client-info'};
const reply=(x:unknown,status=200)=>Response.json(x,{status,headers});
async function rpc(name:string,body:unknown,key=service,auth='Bearer '+service){
 const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:key,Authorization:auth,'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(8000),redirect:'error'});
 if(!r.ok)throw Error('RPC');return await r.json();
}
const safe=(v:unknown)=>String(v??'').replace(/[\r\n\u0000-\u001f]/g,' ').slice(0,100);
function message(a:any){
 const p=a.payload;
 const prob=Number(p?.probability),odds=Number(p?.odds),ev=Number(p?.ev);
 if(!p||!p.home_team||!p.away_team||!Number.isFinite(prob)||prob<=0||prob>=1||!Number.isFinite(odds)||odds<=1||!Number.isFinite(ev)||Math.abs(prob*odds-1-ev)>1e-6||!Array.isArray(p.bots)||!p.bots.length)throw Error('INVALID_PAYLOAD');
 const bots=p.bots.map((b:any)=>safe(b.name)).join(', ').slice(0,600);
 return ['BETAGS PRO · ALERTA PERSONAL','',safe(p.home_team)+' vs '+safe(p.away_team),'Inicio: '+new Date(a.kickoff).toLocaleString('es-MX',{timeZone:'America/Mexico_City'})+' (México centro)',safe(a.market)+' · '+safe(a.selection),'Probabilidad: '+(100*prob).toFixed(1)+'%','Cuota registrada: '+odds.toFixed(2)+' · '+safe(p.bookmaker_name),'EV estimado: '+(100*ev).toFixed(1)+'%','Bots: '+bots,'Captura: '+new Date(p.captured_at).toISOString(),'','Informe estadístico experimental. Cuota histórica: verifica el precio.'].join('\n');
}
Deno.serve(async req=>{
 if(req.method==='OPTIONS')return new Response(null,{status:204,headers});
 if(req.method!=='POST')return reply({estado:'METODO'},405);
 if(!base||!service||!bot||!/^\d+$/.test(owner))return reply({estado:'CONFIGURACION_PENDIENTE'},503);
 const auth=req.headers.get('authorization')??'',key=req.headers.get('apikey')??'';
 if(!auth.startsWith('Bearer ')||!key)return reply({estado:'NO_AUTORIZADO'},401);
 try{
  const raw=await req.text();if(raw.length>256)return reply({estado:'INVALIDO'},400);
  const body=JSON.parse(raw||'{}');if(body?.action!=='status'&&body?.action!=='dispatch')return reply({estado:'INVALIDO'},400);
  const user=await fetch(base+'/auth/v1/user',{headers:{apikey:key,Authorization:auth},signal:AbortSignal.timeout(8000),redirect:'error'});
  if(!user.ok)return reply({estado:'NO_AUTORIZADO'},401);
  let status:any;try{status=await rpc('betags_v25_dispatch_status',{},key,auth);}catch{return reply({estado:'NO_AUTORIZADO'},403);}
  if(body.action==='status'||!status.enabled)return reply({estado:status.enabled?'DISPONIBLE':'PAUSADO',status,football_calls:0,telegram_calls:0});
  await rpc('betags_v25_dispatch_prepare',{});
  const a=await rpc('betags_v25_dispatch_claim',{});
  if(a.estado!=='CLAIMED')return reply({estado:a.estado,football_calls:0,telegram_calls:0});
  let state='CANCELLED',http:number|null=null,mid:number|null=null,chat:string|null=null,calls=0;
  try{
   const text=message(a);
   if(typeof a.chat_id!=='string'||!/^\d+$/.test(a.chat_id)||a.chat_id===owner||!Number.isSafeInteger(Number(a.chat_id))||Date.parse(a.expires_at)<=Date.now()+12000)throw Error('DESTINO_O_VIGENCIA');
   if(await rpc('betags_v25_dispatch_recheck',{p_id:a.id,p_token:a.token})!==true||Date.parse(a.expires_at)<=Date.now()+12000)throw Error('RECHECK');
   state='UNCERTAIN';calls=1;
   const res=await fetch('https://api.telegram.org/bot'+bot+'/sendMessage',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({chat_id:a.chat_id,text,protect_content:true,disable_notification:true}),signal:AbortSignal.timeout(10000),redirect:'error'});
   http=res.status;const j=await res.json();
   if(res.status===200&&j.ok===true&&j.result?.chat?.type==='private'&&String(j.result.chat.id)===a.chat_id&&Number.isSafeInteger(j.result.message_id)&&j.result.message_id>0){state='SENT';mid=j.result.message_id;chat=a.chat_id;}
   else if(j.ok===false&&[400,403,429].includes(res.status))state='FAILED';
  }catch{/* preserve UNCERTAIN after network start, CANCELLED before it */}
  try{const done=await rpc('betags_v25_dispatch_finish',{p_id:a.id,p_token:a.token,p_state:state,p_chat:chat,p_message:mid,p_http:http});return reply({estado:done.estado,football_calls:0,telegram_calls:calls});}catch{return reply({estado:'CIERRE_NO_CONFIRMADO',football_calls:0,telegram_calls:calls},503);}
 }catch{return reply({estado:'NO_VERIFICADO'},503);}
});
