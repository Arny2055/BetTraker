import {createClient} from "npm:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const secret=Deno.env.get('BETAGS_TELEGRAM_BOT_TOKEN');
async function telegram(method:string,body:object){
 const r=await fetch('https://api.telegram.org/bot'+secret+'/'+method,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(9000)});
 return await r.json()
}
const endpoint=Deno.env.get('SUPABASE_URL')+'/functions/v1/scanner-link'
async function hookKey(){
 const bytes=await crypto.subtle.digest('SHA-256',new TextEncoder().encode('betags-link-v1:'+secret))
 return Array.from(new Uint8Array(bytes),x=>x.toString(16).padStart(2,'0')).join('')
}
Deno.serve(async req=>{
 if(req.method!=='POST'||!secret)return new Response('',{status:403})
 try{
 const token=req.headers.get('x-scanner')
 if(token){
 const {error}=await db.rpc('sc_telegram',{token,action:'auth',item:0,mid:0,delay:0})
 if(error)return new Response('',{status:403})
 const {op}=await req.json()
 const w=await telegram('getWebhookInfo',{}),me=await telegram('getMe',{})
 if(!w.ok||me.result?.username?.toLowerCase()!=='betags_pro_bot')return Response.json({ready:false})
 if(op==='install'&&(!w.result.url||w.result.url===endpoint)){
 const set=await telegram('setWebhook',{url:endpoint,secret_token:await hookKey(),allowed_updates:['message'],drop_pending_updates:false})
 return Response.json({installed:set.ok,code:set.error_code})
 }
 return Response.json({connected:w.result.url===endpoint,pending:w.result.pending_update_count,last_error:w.result.last_error_date||null})
 }
 if(req.headers.get('x-telegram-bot-api-secret-token')!==await hookKey())return new Response('',{status:403})
 const m=(await req.json()).message
 if(m?.chat?.type!=='private'||m.from?.is_bot||m.from?.id!==m.chat.id||m.forward_origin||typeof m.text!=='string')return new Response('ok')
 if(/^\/(?:recuperar(?:@BetAGS_Pro_bot)?|start(?:@BetAGS_Pro_bot)? clave)$/i.test(m.text.trim())){
 if(!Number.isSafeInteger(m.message_id)||!Number.isSafeInteger(m.date)||Math.abs(Date.now()/1000-m.date)>120||m.via_bot||m.is_automatic_forward)return new Response('ok')
 const {data:code,error}=await db.rpc('sc_owner_issue',{recipient:m.chat.id,message_no:m.message_id})
 if(error)return new Response('',{status:503})
 if(!code)return new Response('ok')
 return Response.json({method:'sendMessage',chat_id:m.chat.id,protect_content:true,parse_mode:'HTML',text:'🔐 <b>BETAGS · Nueva contraseña</b>\n\nPulsa Copiar código. Solo sirve una vez durante 10 minutos.\n\n<code>'+code+'</code>\n\nPégalo únicamente en BETAGS. No lo envíes a nadie. Si no lo pediste, ignora este mensaje.',reply_markup:{inline_keyboard:[[{text:'Copiar código',copy_text:{text:code}}],[{text:'Establecer contraseña',url:'https://arny2055.github.io/BetTraker/?clave=1'}]]}})
 }
 const match=m.text.match(/^\/start(?:@BetAGS_Pro_bot)? (bt_[a-f0-9]{48})$/i)
 if(!match)return new Response('ok')
 const {data,error}=await db.rpc('sc_pair_telegram',{recipient:m.chat.id,code:match[1].slice(3)})
 if(error)return new Response('',{status:503})
 const text=data==='linked'?'✅ BETAGS conectado. Recibirás aquí las alertas de tus bots. Para desconectar, entra en Mi cuenta.':data==='occupied'?'Este chat o la cuenta ya tiene una vinculación. Desconéctala primero desde Mi cuenta.':'El enlace venció o ya fue utilizado. Consulta Mi cuenta en BETAGS.'
 return Response.json({method:'sendMessage',chat_id:m.chat.id,text})
 }catch{return new Response('',{status:500})}
})