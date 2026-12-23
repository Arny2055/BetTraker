import {createClient} from "npm:@supabase/supabase-js@2";
const db=createClient(Deno.env.get("SUPABASE_URL")!,Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
const secret=Deno.env.get('BETAGS_TELEGRAM_BOT_TOKEN');
async function telegram(method:string,body:object){
 const r=await fetch('https://api.telegram.org/bot'+secret+'/'+method,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(9000)});
 return await r.json()
}
const labels:Record<string,string>={'1':'Victoria local','X':'Empate','2':'Victoria visitante',O:'Over 2.5',U:'Under 2.5',Y:'Ambos anotan · Sí',N:'Ambos anotan · No'};
function html(value:unknown){
 return String(value??'').replace(/[\r\n\t]+/g,' ').trim().replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;')
}
function leagueProfitLines(p:any):string[]{
 const data=p.league_profit
 if(!data||!data.league||!data.market)return []
 function line(title:string,s:any){
  const n=Number(s?.n),profit=Number(s?.profit),yieldPct=Number(s?.yield)
  if(!Number.isSafeInteger(n)||n<=0||s?.profit==null||s?.yield==null||!Number.isFinite(profit)||!Number.isFinite(yieldPct))return '📈 '+title+' · Sin muestra liquidada'
  const fmt=(v:number)=>(v>0?'+':'')+v.toFixed(2)
  const emoji=profit>0?'🟢':profit<0?'🔴':'⚪'
  return emoji+' '+title+' · <b>'+fmt(profit)+' u</b> · Yield '+fmt(yieldPct)+'% · '+n+' '+(n===1?'señal':'señales')
 }
 const same=Number(data.league.n)===Number(data.market.n)
 return same?[line('Profit liga · '+html(labels[p.market]??p.market),data.market),'  Historial del bot/modelo · Stake fijo 1 u']:
 [line('Profit liga (bot/modelo)',data.league),line('Profit · '+html(labels[p.market]??p.market),data.market),'  Historial liquidado · Stake fijo 1 u']
}
function message(p:any){
 const date=new Date(p.kick)
 const zone='America/Mexico_City'
 const when=new Intl.DateTimeFormat('es-MX',{timeZone:zone,weekday:'short',day:'numeric',month:'short',year:'numeric'}).format(date)
 const time=new Intl.DateTimeFormat('es-MX',{timeZone:zone,hour:'2-digit',minute:'2-digit',hourCycle:'h23'}).format(date)
 const pure=p.prob==null||p.model==='frequency_pure_v1'
 const prob=Number(p.prob),ev=Number(p.ev)
 const fair=prob>0?(1/prob).toFixed(2):'—'
 const value=(ev>0?'+':'')+ev.toFixed(2)+'%'
 const indicator=ev>0?'🟢':ev<0?'🔴':'⚪'
 return [
  '🏆 '+html(p.league)+', '+html(p.country),
  '🆚 <b>'+html(p.home)+' – '+html(p.away)+'</b>',
  '📅 '+when+' · <b>'+time+'</b>',
  '📍 Hora de Aguascalientes',
  '',
  '🎯 Mercado · <b>'+html(labels[p.market]??p.market)+'</b>',
  ...(pure?['📊 Frecuencias históricas · Reglas cumplidas']:['📊 Probabilidad · <b>'+(100*prob).toFixed(2)+'%</b>']),
  '',
  ...(pure?[]:['💰 Cuota justa BETAGS · <b>'+fair+'</b>']),
  '🏦 '+html(p.book)+' · <b>'+Number(p.price).toFixed(2)+'</b>',
  ...(pure?[]:[indicator+' Valor esperado (EV) · <b>'+value+'</b>']),
  '',
  '📐 Modelo · '+(p.model==='frequency_pure_v1'?'Frecuencia pura':p.model==='frequency_bayes_v1'?'Frecuencia bayesiana':p.model==='consensus_v1'?'Consensus adaptativo':p.model==='cmp_poisson_v1'?'Poisson Conway-Maxwell':p.model==='dixon_coles_poisson_v1'?'Poisson Dixon-Coles':p.model==='maher_poisson_v1'?'Poisson Maher':p.model==='force_poisson_v1'?'Poisson de fuerzas':'Poisson geométrico'),
  ...(p.league_profit?['',...leagueProfitLines(p)]:[]),
  '🤖 <b>BETAGS</b> · '+html(p.bot)
 ].join('\n')
}
function finalMessage(p:any){
 const headline=p.outcome==='won'?'✅ SEÑAL GANADORA':p.outcome==='lost'?'❌ SEÑAL PERDIDA':'⚪ SEÑAL ANULADA'
 const score=p.outcome==='void'?'Sin ganancia ni pérdida':'🏁 Marcador final · <b>'+html(p.home)+' '+p.hg+' – '+p.ag+' '+html(p.away)+'</b>'
 return message(p)+'\n\n<b>'+headline+'</b>\n'+score
}

function short(value:unknown, max:number){
 return Array.from(String(value??'').replace(/[\r\n\t]+/g,' ').trim()).slice(0,max).join('')
}
function agendaMessage(p:any){
 const zone='America/Mexico_City'
 const day=new Intl.DateTimeFormat('es-MX',{timeZone:zone,weekday:'long',day:'numeric',month:'long',year:'numeric'}).format(new Date(p.day+'T12:00:00Z'))
 const time=new Intl.DateTimeFormat('es-MX',{timeZone:zone,hour:'2-digit',minute:'2-digit',hourCycle:'h23'})
 const status:Record<string,string>={won:'✅ Ganada',lost:'❌ Perdida',void:'⚪ Anulada',live:'🔴 En vivo',pending:'⏳ Pendiente'}
 const lines=['📅 BETAGS PRO · Agenda diaria',day+' · Parte '+p.page,'Hora de México · '+p.rows.length+' señales','']
 for(const r of p.rows){
  const ev=Number(r.ev), prob=Number(r.prob)
  lines.push(time.format(new Date(r.kick))+' | '+short(r.home,42)+' – '+short(r.away,42))
  lines.push(short(labels[r.market]??r.market,24)+' · '+Number(r.price).toFixed(2)+(r.prob==null?' · Frecuencia pura':' · '+(prob*100).toFixed(1)+'% · EV '+(ev>0?'+':'')+ev.toFixed(1)+'%'))
  lines.push((status[r.outcome]??'⏳ Pendiente')+(r.score?' ('+short(r.score,12)+')':'')+' · '+short(r.bot,30)+' · '+short(r.book,23),'')
 }
 return lines.join('\n')
}

Deno.serve(async req=>{
 const token=req.headers.get('x-scanner')
 if(!token||req.method!=='POST')return new Response('',{status:403})
 async function rpc(action:string,id=0,mid=0,delay=0){
 const {data,error}=await db.rpc('sc_telegram',{token,action,item:id,mid,delay})
 if(error)throw Error('db')
 return data
 }

 async function channelRpc(action:string,p:any={},mid=0,title:string|null=null,error_code=0,delay=0){
  const {data,error}=await db.rpc('sc_agenda_channel',{token,action,item:Number(p.id??0),mid,channel_title:title,error_code,delay})
  if(error)throw Error('channel db')
  return data
 }


 async function forumRpc(action:string,p:any={},mid=0,title:string|null=null,error_code=0,delay=0){
  const {data,error}=await db.rpc('sc_agenda_forum',{token,action,item:Number(p.id??0),mid,forum_title:title,error_code,delay})
  if(error)throw Error('forum db')
  return data
 }

 let sent=0,edited=0,agendas=0,blocked=false;
 try{
 await rpc('auth')
 if(!secret)return Response.json({configured:false})
 for(let i=0;i<15;i++){
 const p=await rpc('claim')
 if(!p)break
 const chat=p.recipient
 if(typeof chat!=='string'||!/^\d{1,16}$/.test(chat)){await rpc('retry',p.id,0,30);break}
 let r
 try{
 if(Date.parse(p.kick)<=Date.now()){await rpc('expired',p.id);continue}
 r=await telegram('sendMessage',{chat_id:chat,text:message(p),parse_mode:"HTML",link_preview_options:{is_disabled:true}})
 }catch{await rpc('unknown',p.id);break}
 if(r.ok&&r.result?.message_id){await rpc('sent',p.id,r.result.message_id);sent++}
 else if(r.error_code===429||r.error_code>=500){await rpc('retry',p.id,Number(r.error_code)||0,r.parameters?.retry_after||60);blocked=true;break}
 else{await rpc('failed',p.id,Number(r.error_code)||0);continue}
 await new Promise(resolve=>setTimeout(resolve,1100))
 }
 for(let i=0;!blocked&&i<15-sent;i++){
 const p=await rpc('claim_result')
 if(!p)break
 if(!/^\d{1,16}$/.test(p.recipient)||!Number.isSafeInteger(p.mid)||p.mid<=0||!['won','lost','void'].includes(p.outcome)){
 await rpc('edit_failed',p.id,p.mid);continue
 }
 let r
 try{
 r=await telegram('editMessageText',{chat_id:p.recipient,message_id:p.mid,text:finalMessage(p),parse_mode:'HTML',link_preview_options:{is_disabled:true}})
 }catch{await rpc('edit_retry',p.id,p.mid,60);break}
 if(r.ok||(r.error_code===400&&/message is not modified/i.test(r.description||''))){
 await rpc('edited',p.id,p.mid);edited++
 }else if(r.error_code===429||r.error_code>=500){
 await rpc('edit_retry',p.id,p.mid,r.parameters?.retry_after||60);blocked=true;break
 }else{await rpc('edit_failed',p.id,p.mid)}
 await new Promise(resolve=>setTimeout(resolve,1100))
 }

 // Individual alerts and results retain priority. Agenda sends are silent and capped.
 if(!blocked){
  try{

   // Activate only after the bot can administer the exact private channel.
   const candidate=await channelRpc('check')
   if(candidate){
    try{
     const chat=await telegram('getChat',{chat_id:candidate.id})
     const me=await telegram('getMe',{})
     const member=chat.ok&&me.ok?await telegram('getChatMember',{chat_id:candidate.id,user_id:me.result.id}):null
     const failure=[chat,me,member].find(x=>x&&!x.ok)
     const allowed=chat.ok&&String(chat.result?.id)===candidate.id&&chat.result?.type==='channel'&&!chat.result.username&&!(chat.result.active_usernames?.length)&&member?.ok&&member.result?.status==='administrator'&&member.result?.can_post_messages===true&&member.result?.can_edit_messages===true
     if(allowed)await channelRpc('verified',candidate,0,String(chat.result.title??'')) 
     else if(failure&&(failure.error_code===429||failure.error_code>=500)){await channelRpc('check_retry',candidate,0,null,Number(failure.error_code)||0,failure.parameters?.retry_after||60)}
     else await channelRpc('check_failed',candidate,0,null,Number(failure?.error_code)||400)
    }catch{await channelRpc('check_retry',candidate,0,null,0,60)}
   }


   const group=await forumRpc('check')
   if(group){
    try{
     const chat=await telegram('getChat',{chat_id:group.id})
     const me=await telegram('getMe',{})
     const member=chat.ok&&me.ok?await telegram('getChatMember',{chat_id:group.id,user_id:me.result.id}):null
     const failure=[chat,me,member].find(x=>x&&!x.ok)
     const allowed=chat.ok&&String(chat.result?.id)===group.id&&chat.result?.type==='supergroup'&&chat.result?.is_forum===true&&!chat.result.username&&!(chat.result.active_usernames?.length)&&member?.ok&&member.result?.status==='administrator'&&member.result?.can_manage_topics===true&&member.result?.can_pin_messages===true
     if(allowed)await forumRpc('verified',group,0,String(chat.result.title??''))
     else if(failure&&(failure.error_code===429||failure.error_code>=500))await forumRpc('check_retry',group,0,null,Number(failure.error_code)||0,failure.parameters?.retry_after||60)
     else await forumRpc('check_failed',group,0,null,Number(failure?.error_code)||400)
    }catch{await forumRpc('check_retry',group,0,null,0,60)}
   }
   for(let i=0;i<7;i++){
    const t=await forumRpc('topic_claim')
    if(!t)break
    if(!/^-100\d{1,13}$/.test(t.chat)||!t.title){await forumRpc('topic_failed',t,0,null,400);continue}
    try{
     const res=await telegram('createForumTopic',{chat_id:t.chat,name:t.title})
     if(res.ok&&Number.isSafeInteger(res.result?.message_thread_id)&&res.result.message_thread_id>0)await forumRpc('topic_done',t,res.result.message_thread_id)
     else if(res.error_code===429){await forumRpc('topic_retry',t,0,null,429,res.parameters?.retry_after||60);break}
     else if(res.error_code>=500){await forumRpc('topic_unknown',t,0,null,Number(res.error_code)||0);break}
     else await forumRpc('topic_failed',t,0,null,Number(res.error_code)||0)
    }catch{await forumRpc('topic_unknown',t);break}
    await new Promise(resolve=>setTimeout(resolve,1100))
   }

   async function agendaRpc(action:string,p:any={},mid=0,delay=0,error_code=0){
    const {data,error}=await db.rpc('sc_telegram_agenda',{token,action,item:p.id??0,mid,delay,error_code,claim_hash:p.hash??null})
    if(error)throw Error('agenda db')
    return data
   }
   for(let i=0;i<4;i++){
    const p=await agendaRpc('claim')
    if(!p)break
    const editing=p.mid!==null&&p.mid!==undefined
    if(!/^(?:\d{1,16}|-100\d{1,13})$/.test(p.recipient)||!Array.isArray(p.rows)||p.rows.length>15||!p.rows.length||(editing&&(!Number.isSafeInteger(p.mid)||p.mid<=0))){
     await agendaRpc('failed',p);continue
    }
    const text=agendaMessage(p)
    if(text.length>4096){await agendaRpc('failed',p,0,0,400);continue}
    let r
    try{
     r=await telegram(editing?'editMessageText':'sendMessage',editing?{chat_id:p.recipient,message_id:p.mid,text,link_preview_options:{is_disabled:true}}:{chat_id:p.recipient,text,disable_notification:true,...(Number.isSafeInteger(p.thread)&&p.thread>0?{message_thread_id:p.thread}:{}),link_preview_options:{is_disabled:true}})
    }catch{
     await agendaRpc(editing?'retry':'unknown',p,0,60);break
    }
    if(r.ok&&(editing||r.result?.message_id) || editing&&r.error_code===400&&/message is not modified/i.test(r.description||'')){
     await agendaRpc('done',p,editing?p.mid:r.result.message_id);agendas++
    }else if(editing&&r.error_code===400&&/message to edit not found/i.test(String(r.description??''))){
     // Telegram explicitly says the referenced message is missing. Request a new
     // publication for this same agenda page, never a duplicate on timeout.
     await agendaRpc('missing_message',p,p.mid,0,400)
    }else if(r.error_code===429){
     await agendaRpc('retry',p,0,r.parameters?.retry_after||60,429);break
    }else if(r.error_code>=500){
     await agendaRpc(editing?'retry':'unknown',p,0,60,Number(r.error_code)||0);break
    }else{
     const desc=String(r.description??'')
     const reason=/message can't be edited|message can not be edited/i.test(desc)?'not_editable':/thread not found|topic.*closed|topic.*deleted/i.test(desc)?'topic_unavailable':/message is too long/i.test(desc)?'message_too_long':r.error_code===403?'forbidden':'other'
     console.warn('Agenda Telegram rejected',Number(r.error_code)||0,reason)
     await agendaRpc('failed',p,0,0,Number(r.error_code)||0)
    }
    await new Promise(resolve=>setTimeout(resolve,1100))
   }

   const pin=await channelRpc('pin_claim')
   if(pin&&/^-100\d{1,13}$/.test(pin.id)&&Number.isSafeInteger(pin.mid)&&pin.mid>0){
    try{
     const res=await telegram('pinChatMessage',{chat_id:pin.id,message_id:pin.mid,disable_notification:true})
     if(res.ok||(res.error_code===400&&/already pinned/i.test(res.description||''))){
      await channelRpc('pin_done',pin,pin.mid)
      if(Number.isSafeInteger(pin.old_mid)&&pin.old_mid>0&&pin.old_mid!==pin.mid){
       try{await telegram('unpinChatMessage',{chat_id:pin.id,message_id:pin.old_mid})}catch{}
      }
     }else await channelRpc('pin_retry',pin,pin.mid,null,Number(res.error_code)||0,res.parameters?.retry_after||120)
    }catch{await channelRpc('pin_retry',pin,pin.mid,null,0,120)}
   }


   for(let i=0;i<2;i++){
    const p=await forumRpc('pin_claim')
    if(!p)break
    if(!/^-100\d{1,13}$/.test(p.chat)||!Number.isSafeInteger(p.mid)||p.mid<=0)break
    try{
     const res=await telegram('pinChatMessage',{chat_id:p.chat,message_id:p.mid,disable_notification:true})
     if(res.ok||(res.error_code===400&&/already pinned/i.test(res.description||''))){
      await forumRpc('pin_done',p,p.mid)
      if(Number.isSafeInteger(p.old_mid)&&p.old_mid>0&&p.old_mid!==p.mid){try{await telegram('unpinChatMessage',{chat_id:p.chat,message_id:p.old_mid})}catch{}}
     }else{await forumRpc('pin_retry',p,p.mid,null,Number(res.error_code)||0,res.parameters?.retry_after||120);break}
    }catch{await forumRpc('pin_retry',p,p.mid,null,0,120);break}
   }

  }catch{console.warn('Agenda worker unavailable')}
 }

 return Response.json({ready:true,sent,edited,agendas})
 }catch{return new Response('Unavailable',{status:403})}
})