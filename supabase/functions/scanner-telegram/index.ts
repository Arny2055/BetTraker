import {createClient} from "npm:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const secret=Deno.env.get('BETAGS_TELEGRAM_BOT_TOKEN'),chat=Deno.env.get('BETAGS_TELEGRAM_CHAT_ID');
async function telegram(method:string,body:object){
 const r=await fetch('https://api.telegram.org/bot'+secret+'/'+method,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(9000)});
 return await r.json()
}
const labels:Record<string,string>={'1':'Victoria local','X':'Empate','2':'Victoria visitante',O:'Over 2.5',U:'Under 2.5',Y:'Ambos anotan · Sí',N:'Ambos anotan · No'};
function message(p:any){
const when=new Intl.DateTimeFormat('es-MX',{timeZone:'America/Mexico_City',day:'2-digit',month:'short',hour:'2-digit',minute:'2-digit',hourCycle:'h23'}).format(new Date(p.kick));
return ['⚽ BETAGS · '+p.bot.replace(/[\r\n]/g,' '),p.country+' · '+p.league,p.home+' vs '+p.away,'🕒 '+when+' · Aguascalientes','',labels[p.market]+' @ '+Number(p.price).toFixed(2)+' · '+p.book,'Probabilidad '+(100*p.prob).toFixed(2)+'% · EV '+(p.ev>0?'+':'')+Number(p.ev).toFixed(2)+'%'].join('\n')
}
Deno.serve(async req=>{
 const token=req.headers.get('x-scanner')
 if(!token||req.method!=='POST')return new Response('',{status:403})
 async function rpc(action:string,id=0,mid=0,delay=0){
 const {data,error}=await db.rpc('sc_telegram',{token,action,item:id,mid,delay})
 if(error)throw Error('db')
 return data
 }
 let sent=0;
 try{
 await rpc('auth')
 if(!secret||!chat)return Response.json({configured:false})
 const c=await telegram('getChat',{chat_id:chat})
 if(!c.ok||c.result.type!=='private'||String(c.result.id)!==chat)return Response.json({private:false})
 for(let i=0;i<15;i++){
 const p=await rpc('claim')
 if(!p)break
 let r
 try{
 if(Date.parse(p.kick)<=Date.now()){await rpc('expired',p.id);continue}
 r=await telegram('sendMessage',{chat_id:chat,text:message(p),link_preview_options:{is_disabled:true}})
 }catch{await rpc('unknown',p.id);break}
 if(r.ok&&r.result?.message_id){await rpc('sent',p.id,r.result.message_id);sent++}
 else if(r.error_code===429||r.error_code>=500){await rpc('retry',p.id,0,r.parameters?.retry_after||60);break}
 else{await rpc('failed',p.id);break}
 await new Promise(resolve=>setTimeout(resolve,1100))
 }
 return Response.json({ready:true,sent})
 }catch{return new Response('Unavailable',{status:403})}
})