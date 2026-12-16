
'use strict';
const $=id=>document.getElementById(id), el=(tag,txt,cls)=>{const e=document.createElement(tag);if(txt!==undefined)e.textContent=String(txt);if(cls)e.className=cls;return e};

let session=null, active=mods[0], last=null, serial=0, inflight=null, linkDraft=null;
let dropMonitor=null,dropFocus=false;
const labels={geo_total:'Pronósticos GEO',pares:'Pares registrados',pares_evaluables:'Pares evaluables',evaluables:'Evaluables',pares_nuevos:'Pares nuevos',referencias_registradas:'Referencias registradas',pares_sin_referencia:'Sin referencia',sombra_registrados:'Registros isotónica',pares_sin_registro:'Sin registro',partidos_comparables:'Comparables',geo_con_snapshot:'Con captura original',geo_con_snapshot_original:'Con captura original',partidos_tres_mercados:'Con tres mercados',partidos_elegibles:'Partidos elegibles',partidos_revisados:'Partidos revisados',temporadas_vigentes:'Temporadas vigentes',rho_ajustado:'Rho ajustado',rho_respaldo:'Rho de respaldo',rho_no_cero:'Rho distinto de cero',OU25:'Over / Under 2.5',BTTS:'Ambos anotan',brier_geo:'Brier GEO',brier_adaptive:'Brier ADAPTIVE',brier_market:'Brier mercado',brier_dc:'Brier DC',logloss_geo:'Log Loss GEO',logloss_adaptive:'Log Loss ADAPTIVE',logloss_market:'Log Loss mercado',logloss_dc:'Log Loss DC',bss_vs_liga:'BSS vs. liga',bss_geo:'BSS GEO',bss_adaptive:'BSS ADAPTIVE',n:'N',league_id:'Liga ID',season:'Temporada',model:'Modelo',method:'Método',modelo:'Modelo',mercado:'Mercado',market:'Mercado',estado:'Estado',brier:'Brier',logloss:'Log Loss',ece10:'ECE (10 rangos)',prob_media:'Prob. media',frecuencia_real:'Frecuencia real'};
const label=k=>labels[k]||k.replaceAll('_',' ');const fmt=(v,k='')=>v===null||v===undefined?'—':typeof v==='number'?(k.startsWith('bss')?`${(v*100).toFixed(2)}%`:Number.isInteger(v)&&/^(season|temporada_actual)$/.test(k)?String(v):Number.isInteger(v)&&!/(brier|logloss|prob|ece|frecuencia|delta)/i.test(k)?v.toLocaleString('es-MX'):v.toFixed(6)):typeof v==='boolean'?(v?'Sí':'No'):typeof v==='object'?JSON.stringify(v):labels[v]||v;
function showMsg(id,t,error=false){const e=$(id);e.textContent=t;e.hidden=!t;e.classList.toggle('error',error)}

const SESSION_KEY='betags.pro.session.v1:'+location.pathname;
let refreshTask=null;
const BETAGS_PROJECT=Object.freeze({base:"https://djvjhtkvghxnwlmaldiz.supabase.co",key:"sb_publishable_UrdIPeKXpOlKJkXkWDSy1Q_2P5Ui44c"});
const CONFIG_KEY='betags.pro.public-config.v21:'+location.pathname;
function fillConfig(){try{localStorage.removeItem(CONFIG_KEY)}catch{}if($('url'))$('url').value=BETAGS_PROJECT.base;if($('key'))$('key').value=BETAGS_PROJECT.key;if($('projectSettings'))$('projectSettings').hidden=true;}
function clearStored(){try{sessionStorage.removeItem(SESSION_KEY)}catch{}}
function saveSession(s){try{sessionStorage.setItem(SESSION_KEY,JSON.stringify({base:s.base,key:s.key,token:s.token,refresh:s.refresh,expires:s.expires}));return true}catch{return false}}
function applyTokens(s,j){const ttl=Number(j.expires_in);if(typeof j.access_token!=='string'||!j.access_token||typeof j.refresh_token!=='string'||!j.refresh_token||!Number.isFinite(ttl)||ttl<=0)throw Error('Supabase no devolvió una sesión renovable válida.');s.token=j.access_token;s.refresh=j.refresh_token;s.expires=Date.now()+ttl*1000;}
function showApp(s,message){$('v25AdminOpen').hidden=!s.access?.admin;$('v25AdminPanel').hidden=true;$('v25MemberPanel').hidden=true;if(s.access?.estado==='PORTAL_PREPARACION'){$('loginform').reset();$('login').hidden=true;$('app').hidden=true;$('v25MemberPanel').hidden=false;$('status').textContent='Cuenta autorizada · preparación';$('status').classList.add('connected');void v25OpenMember(s);return;}$('loginform').reset();fillConfig();$('login').hidden=true;$('app').hidden=false;$('status').textContent='Sesión autenticada';$('status').classList.add('connected');select('home');startOddsDropMonitor(s);showMsg('message',message);}
function invalidate(message){stopOddsDropMonitor();if($('v30Settings')?.open)$('v30Settings').close();$('v25AdminOpen').hidden=true;$('v25AdminPanel').hidden=true;$('v25MemberPanel').hidden=true;$('v25AdminBody').replaceChildren();$('v25MemberBody').replaceChildren();cancelAuto();viewTouched=false;lastRead=0;$('loading').hidden=true;linkDraft=null;serial++;inflight?.abort();inflight=null;session=null;last=null;clearStored();$('content').replaceChildren();$('stamp').textContent='';$('download').disabled=true;$('app').hidden=true;$('login').hidden=false;$('status').textContent='Sin conexión';$('status').classList.remove('connected');$('loginform').reset();fillConfig();showMsg('loginmsg',message);}
async function revoke(s){if(!s?.token)return;try{const r=await fetch(s.base+'/auth/v1/logout?scope=local',{method:'POST',headers:{apikey:s.key,Authorization:'Bearer '+s.token},signal:AbortSignal.timeout(10000),cache:'no-store',credentials:'omit',redirect:'error',referrerPolicy:'no-referrer'});if(!r.ok)throw Error('No se confirmó la revocación');}catch{if(!session)showMsg('loginmsg','Sesión local cerrada. No se pudo confirmar la revocación remota.');}}
function logout(){const s=session;invalidate('Sesión local cerrada.');void revoke(s);}
async function ensureSession(s,force=false){if(session!==s)throw Error('Sesión cerrada.');if(!force&&Date.now()<s.expires-60000)return;if(refreshTask?.owner===s)return refreshTask.promise;
 const job={owner:s,promise:null};refreshTask=job;job.promise=(async()=>{try{const j=await request(s.base+'/auth/v1/token?grant_type=refresh_token',{method:'POST',headers:{apikey:s.key,'Content-Type':'application/json'},body:JSON.stringify({refresh_token:s.refresh})},AbortSignal.timeout(20000));if(session!==s){try{applyTokens(s,j);void revoke(s)}catch{}throw Error('Sesión cerrada.');}applyTokens(s,j);saveSession(s);}catch(e){if(session===s&&[400,401,403].includes(e.httpStatus))invalidate('Sesión expirada o revocada. Vuelve a conectar.');throw e;}finally{if(refreshTask===job)refreshTask=null}})();return job.promise;}

async function checkBetagsAccess(s){
 const j=await request(s.base+'/rest/v1/rpc/betags_v25_login_access',{method:'POST',headers:{apikey:s.key,Authorization:'Bearer '+s.token,'Content-Type':'application/json'},body:'{}'},AbortSignal.timeout(15000));
 if(!['ACTIVO','PORTAL_PREPARACION'].includes(j?.estado))throw Error(j?.estado==='SUSPENDIDO'?'Tu cuenta está suspendida. Contacta al administrador.':'Tu cuenta aún espera la autorización del administrador.');
 s.access=j;
}
let inviteToken=null;
function setupRegistration(){
 const section=$('registration'),toggle=$('registerToggle'),form=$('inviteForm');
 if(!section||!toggle||!form)return false;
 const open=()=>{section.hidden=false;$('loginform').hidden=true;toggle.hidden=true};
 $('registerBack').onclick=()=>{section.hidden=true;$('loginform').hidden=false;toggle.hidden=false;};
 toggle.onclick=()=>{open();$('signupForm').hidden=!!inviteToken;};
 const signup=$('signupForm');
 signup.onsubmit=async e=>{
  e.preventDefault();
  const email=$('signupEmail').value.trim(),password=$('signupPassword').value;
  if(password!==$('signupConfirm').value||password.length<8||new TextEncoder().encode(password).length>72){showMsg('registerMsg','Las contraseñas deben coincidir, tener al menos 8 caracteres y no superar 72 bytes.',true);return;}
  $('signupSave').disabled=true;showMsg('registerMsg','Enviando solicitud de registro…');
  try{
   const {base,key}=BETAGS_PROJECT;
   const redirect=location.origin+location.pathname;
   const j=await request(base+'/auth/v1/signup?redirect_to='+encodeURIComponent(redirect),{method:'POST',headers:{apikey:key,'Content-Type':'application/json'},body:JSON.stringify({email,password})},AbortSignal.timeout(20000));
   if(j?.access_token)void revoke({base,key,token:j.access_token});
   signup.reset();showMsg('registerMsg','Si el correo es elegible, recibirás las instrucciones de confirmación. Después, tu acceso estará sujeto a la autorización del administrador.');
  }catch(err){const msg=String(err?.message||'');showMsg('registerMsg',/signup.*disabled|signups.*not allowed|registration.*disabled/i.test(msg)?'El registro directo está deshabilitado en Supabase. Solicita una invitación al administrador.':err.httpStatus===429?'Demasiadas solicitudes. Intenta más tarde.':'No se pudo completar el registro. Comprueba tus datos o solicita ayuda al administrador.',true);}
  finally{$('signupPassword').value='';$('signupConfirm').value='';$('signupSave').disabled=false;}
 };

 const hash=new URLSearchParams(location.hash.slice(1));
 const token=hash.get('access_token');const type=hash.get('type');
 if(type==='invite'&&token){
  history.replaceState(null,'',location.pathname+location.search);
  open();inviteToken=token;signup.hidden=true;
  void (async()=>{try{const u=await request(BETAGS_PROJECT.base+'/auth/v1/user',{headers:{apikey:BETAGS_PROJECT.key,Authorization:'Bearer '+token}},AbortSignal.timeout(15000));if(!u?.email)throw Error('Invitación inválida');$('inviteEmail').value=u.email;form.hidden=false;}catch{inviteToken=null;signup.hidden=false;showMsg('registerMsg','La invitación es inválida o expiró. Solicita otra al administrador.',true)}})();
 }
 form.onsubmit=async e=>{e.preventDefault();if(!inviteToken)return;const password=$('invitePassword').value;if(password.length<8||password!==$('inviteConfirm').value){showMsg('registerMsg','Las contraseñas deben coincidir y tener al menos ocho caracteres.',true);return;}const t=inviteToken;$('inviteSave').disabled=true;
 try{await request(BETAGS_PROJECT.base+'/auth/v1/user',{method:'PUT',headers:{apikey:BETAGS_PROJECT.key,Authorization:'Bearer '+t,'Content-Type':'application/json'},body:JSON.stringify({password})},AbortSignal.timeout(20000));inviteToken=null;form.hidden=true;signup.hidden=false;void revoke({base:BETAGS_PROJECT.base,key:BETAGS_PROJECT.key,token:t});$('registerBack').click();showMsg('loginmsg','Contraseña creada. Inicia sesión con tu correo y contraseña; tu acceso depende de la autorización del administrador.');}
 catch{showMsg('registerMsg','No se pudo establecer la contraseña. Comprueba que la invitación siga vigente.',true);}finally{$('invitePassword').value='';$('inviteConfirm').value='';$('inviteSave').disabled=false;}
 };
 return type==='invite'&&!!token;
}

async function v25OpenAdmin(){
 const s=session,root=$('v25AdminBody');
 if(!s?.access?.admin)return;
 cancelAuto();serial++;inflight?.abort();inflight=null;
 $('app').hidden=true;$('v25AdminPanel').hidden=false;root.replaceChildren(el('p','Cargando administración…'));
 try{
  const j=await rpc(s,'betags_v25_admin_dashboard',{},AbortSignal.timeout(20000));
  if(session!==s||$('v25AdminPanel').hidden)return;
  if(j?.estado!=='OK')throw Error('No autorizado');
  const us=Array.isArray(j.users)?j.users:[],d=j.dispatch||{},grid=el('div',undefined,'stats');
  for(const [name,n] of [['Cuentas',us.length],['Solicitudes',us.filter(u=>u.state==='NO_AUTORIZADO').length],['Portal autorizado',us.filter(u=>u.state==='PENDING').length],['Suspendidos',us.filter(u=>u.state==='SUSPENDED').length],['Telegram vinculados',us.filter(u=>u.telegram_linked).length],['Bots registrados',us.reduce((a,u)=>a+Number(u.bot_count||0),0)]]){
   const c=el('div',undefined,'stat');c.append(el('small',name),el('b',String(n)));grid.append(c);
  }
  root.replaceChildren(grid,el('p','Las nuevas cuentas requieren correo confirmado. Autorizar habilita únicamente el portal de preparación; todavía no concede acceso a los módulos históricos.','notice'));
  const refresh=el('button','Actualizar solicitudes','btn secondary');refresh.type='button';refresh.onclick=()=>void v25OpenAdmin();root.append(refresh);
  for(const u of us){
   const b=el('div'),st={ADMIN:'Administrador principal',LEGACY_READER:'Acceso histórico',NO_AUTORIZADO:'Solicitud pendiente',PENDING:'Portal autorizado',SUSPENDED:'Suspendido'}[u.state]||u.state;
   b.append(el('p',st+' · '+(u.verified?'Correo confirmado':'Correo sin confirmar')),el('p','Bots: '+u.bot_count+' / '+u.bot_limit+' · Telegram: '+(u.state==='ADMIN'?'Canal original':u.telegram_linked?'Vinculado':'Sin vincular'),'muted'));
   if(u.verified&&!['ADMIN','LEGACY_READER'].includes(u.state)){
    const l=el('label','Capacidad de bots (7–30)'),inp=el('input'),ok=el('button',u.state==='PENDING'?'Guardar capacidad':u.state==='SUSPENDED'?'Reactivar portal':'Autorizar portal','btn'),stop=el('button','Suspender','btn secondary'),msg=el('p','','notice');inp.type='number';inp.min='7';inp.max='30';inp.value=String(u.bot_limit||7);l.append(inp);ok.type=stop.type='button';stop.disabled=u.state==='SUSPENDED';
    const act=async state=>{const n=Number(inp.value);if(!Number.isInteger(n)||n<7||n>30){msg.textContent='Usa un entero entre 7 y 30.';return;}if(state==='SUSPENDED'&&!confirm('¿Suspender esta cuenta? Se conservará su historial.'))return;
     ok.disabled=stop.disabled=true;try{await rpc(s,'betags_v25_admin_set_member',{p_user:u.id,p_state:state,p_bot_limit:n},AbortSignal.timeout(20000));if(session===s&&!$('v25AdminPanel').hidden)await v25OpenAdmin();}catch(e){msg.textContent=e.message;ok.disabled=false;stop.disabled=u.state==='SUSPENDED';}};
    ok.onclick=()=>void act('PENDING');stop.onclick=()=>void act('SUSPENDED');b.append(l,ok,stop,msg);
   }
   root.append(panel(u.email||'Cuenta sin correo',b));
  }
  const controls=el('div'),daily=el('input'),l=el('label','Límite diario de distribución (1–1000)'),save=el('button','Guardar límite y pausar distribución','btn secondary'),status=el('p','','notice');daily.type='number';daily.min='1';daily.max='1000';daily.value=String(d.daily_limit||100);l.append(daily);save.type='button';save.onclick=async()=>{const n=Number(daily.value);if(!Number.isInteger(n)||n<1||n>1000){status.textContent='Límite inválido.';return;}save.disabled=true;try{await rpc(s,'betags_v25_admin_dispatch_settings',{p_daily_limit:n,p_pause:true},AbortSignal.timeout(20000));if(session===s&&!$('v25AdminPanel').hidden)await v25OpenAdmin();}catch(e){status.textContent=e.message;save.disabled=false;}};
  controls.append(el('p',d.enabled?'Distribuidor activo':'Distribuidor pausado'),el('p','Pendientes: '+(d.counts?.STAGED||0)+' · Enviadas: '+(d.counts?.SENT||0)+' · Inciertas: '+(d.counts?.UNCERTAIN||0)),l,save,status,el('p','Activación de envíos reservada hasta concluir las pruebas. Consultar este panel no hace llamadas a API-Football.','muted'));root.append(panel('Distribución Telegram',controls));
  const hist=el('div');for(const x of j.audit||[]){const email=us.find(u=>u.id===x.target)?.email||'Sistema';hist.append(el('p',new Date(x.created_at).toLocaleString('es-MX')+' · '+email+' · '+(x.action==='MEMBER_SET'?'Permiso '+x.details?.state+' / '+x.details?.bot_limit+' bots':'Distribución pausada / límite '+x.details?.daily_limit)));}if(!hist.childElementCount)hist.append(el('p','Sin cambios administrativos registrados.'));root.append(panel('Auditoría reciente',hist));
 }catch(e){if(session===s&&!$('v25AdminPanel').hidden)root.replaceChildren(el('p',e.message,'notice error'));}
}
async function v25OpenMember(s){
 const root=$('v25MemberBody');root.replaceChildren(el('p','Capacidad asignada: '+(s.access?.bot_limit||7)+' bots.'),el('p','La cuenta está autorizada para preparar Telegram. La creación de bots, el historial y los envíos individuales se habilitarán al finalizar las pruebas.','notice'));
 try{
  const j=await rpc(s,'betags_v25_read_personal_telegram',{},AbortSignal.timeout(15000));
  if(session!==s||$('v25MemberPanel').hidden)return;
  if(j.estado==='SUSPENDED'||j.estado==='NO_AUTORIZADO'){logout();return;}
  if(j.vinculado){root.append(el('p','Telegram vinculado. Envíos todavía desactivados.','notice'));return;}
  const b=el('div'),start=el('button','Generar código Telegram','btn'),verify=el('button','Verificar','btn secondary'),codeBox=el('code',''),msg=el('p','','notice');let code=null;start.type=verify.type='button';verify.disabled=true;
  start.onclick=async()=>{start.disabled=true;verify.disabled=true;code=null;codeBox.textContent='';try{const v=await rpc(s,'betags_v25_pair_begin',{},AbortSignal.timeout(15000));if(session!==s||!b.isConnected)return;code=v.code;codeBox.textContent='/start '+code;msg.textContent='Envía el comando al bot de BETAGS en un chat privado. Caduca en 10 minutos.';verify.disabled=false;}catch(e){msg.textContent=e.message;}finally{start.disabled=false;}};
  verify.onclick=async()=>{if(!code)return;verify.disabled=true;try{await ensureSession(s);if(session!==s||!b.isConnected)return;const res=await fetch(s.base+'/functions/v1/betags-v25-pair-telegram',{method:'POST',headers:{apikey:s.key,Authorization:'Bearer '+s.token,'Content-Type':'application/json'},body:JSON.stringify({code}),signal:AbortSignal.timeout(30000)});const v=await res.json();if(session!==s||!b.isConnected)return;if(v.estado==='VINCULADO_EN_PREPARACION'){code=null;codeBox.textContent='';await v25OpenMember(s);}else msg.textContent='Vinculación no confirmada: '+String(v.estado||'ERROR');}catch{msg.textContent='No se pudo confirmar Telegram.';}finally{verify.disabled=!code;}};
  b.append(start,codeBox,verify,msg);root.append(panel('Mi Telegram',b));
 }catch(e){if(session===s)root.append(el('p',e.message,'notice error'));}
}
function v25InitPanels(){
 $('v25AdminOpen').onclick=()=>void v25OpenAdmin();
 $('v25AdminClose').onclick=()=>{if(!session?.access?.admin)return;$('v25AdminPanel').hidden=true;$('v25AdminBody').replaceChildren();$('app').hidden=false;select('day');};
 $('v25MemberLogout').onclick=logout;
}
async function restoreSession(){let s;try{const raw=sessionStorage.getItem(SESSION_KEY);if(!raw)return;s=JSON.parse(raw);if(s.base!==BETAGS_PROJECT.base||typeof s.token!=='string'||!s.token||typeof s.refresh!=='string'||!s.refresh||!Number.isFinite(s.expires))throw Error('Sesión inválida');s.base=BETAGS_PROJECT.base;s.key=BETAGS_PROJECT.key;}catch{clearStored();return;}
 session=s;$('signin').disabled=true;showMsg('loginmsg','Restaurando sesión…');try{await ensureSession(s);let u;try{u=await request(s.base+'/auth/v1/user',{headers:{apikey:s.key,Authorization:'Bearer '+s.token}},AbortSignal.timeout(20000))}catch(e){if(e.httpStatus!==401)throw e;await ensureSession(s,true);u=await request(s.base+'/auth/v1/user',{headers:{apikey:s.key,Authorization:'Bearer '+s.token}},AbortSignal.timeout(20000));}if(!u?.id)throw Error('Usuario no confirmado.');await checkBetagsAccess(s);if(session===s)showApp(s,'Sesión recuperada. Cargando datos…');}catch(e){if(session===s){session=null;if([400,401,403].includes(e.httpStatus)){clearStored();showMsg('loginmsg','Sesión no autorizada. Vuelve a conectar.',true)}else{showMsg('loginmsg','No se pudo verificar la sesión. Recarga para reintentar o inicia sesión de nuevo.',true)}}}finally{$('signin').disabled=false}}

$('loginform').addEventListener('submit',async e=>{e.preventDefault();$('signin').disabled=true;showMsg('loginmsg','Conectando…');try{const {base,key}=BETAGS_PROJECT;validConfig(base,key);const j=await request(base+'/auth/v1/token?grant_type=password',{method:'POST',headers:{apikey:key,'Content-Type':'application/json'},body:JSON.stringify({email:$('email').value.trim(),password:$('password').value})},AbortSignal.timeout(20000));const s={base,key};applyTokens(s,j);try{await checkBetagsAccess(s);}catch(err){void revoke(s);throw err;}session=s;const saved=saveSession(s);showApp(s,saved?'Sesión iniciada. Cargando datos…':'Sesión iniciada, pero el navegador bloqueó el almacenamiento; al recargar deberás conectar de nuevo.')}catch(err){showMsg('loginmsg',err.message,true)}finally{$('password').value='';$('signin').disabled=false}});
$('logout').onclick=logout;

mods.push({group:'Histórico',id:'backtesting',title:'Backtesting',rpc:'betags_v56_read_bot_revision_catalog',desc:'Simulación histórica de las reglas actuales de cada bot sobre cuotas y pronósticos almacenados.',filter:'none'});
sections.splice(sections.findIndex(s=>s.id==='bots')+1,0,{id:'backtesting',name:'Backtesting',hint:'Histórico de estrategias',modules:['backtesting']});
paths.backtesting='M3 4v16h18 M6 15l4-5 4 3 6-8 M16 5h4v4';
const v53Primary=['home','day','bots','backtesting','personal'], v53Calendar=id=>id==='home'||id==='day';
sections.find(s=>s.id==='home').name='Dashboard';
Object.assign(mods.find(m=>m.id==='home'),{title:'Dashboard',desc:'Calendario de cinco días, estados y análisis de las ligas operativas.',filter:'day'});
mods.push({group:'Operación',id:'overview',title:'Resumen operativo',rpc:null,desc:'Resumen de ligas, bots y alertas.',filter:'none'});sections.find(s=>s.id==='v22models').modules.push('overview');
const sectionFor=id=>sections.find(s=>s.modules.includes(id));
if(sections.flatMap(s=>s.modules).length!==mods.length||mods.some(m=>sections.filter(s=>s.modules.includes(m.id)).length!==1))throw Error('Navegación incompleta');
function syncSection(id){const sec=sectionFor(id);$('app').dataset.view=v53Calendar(id)?'day':id;$('v30Back').hidden=v53Primary.includes(id);$('sectionName').textContent=sec.name+' · '+sec.hint;const dropdown=$('moduleSelect');dropdown.replaceChildren();const tabs=$('sectionTabs');tabs.replaceChildren();for(const k of sec.modules){const m=mods.find(x=>x.id===k),o=el('option',m.title);o.value=k;dropdown.append(o);const b=el('button',m.title,'section-tab');b.type='button';b.dataset.id=k;b.classList.toggle('active',k===id);b.setAttribute('aria-current',k===id?'page':'false');b.onclick=()=>select(k);tabs.append(b)}dropdown.value=id;for(const root of [$('nav'),$('bottomnav')])for(const b of root.querySelectorAll('button')){const chosen=b.dataset.id===sec.id;b.classList.toggle('active',chosen);b.setAttribute('aria-current',chosen?'true':'false')}}

const today=()=>{const p=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Mexico_City',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date());return ['year','month','day'].map(k=>p.find(x=>x.type===k).value).join('-')};
function field(id,text,type,value='',placeholder=''){const l=el('label',text),i=el('input');i.id=id;i.type=type;i.value=value;i.placeholder=placeholder;l.append(i);$('filters').append(l);return i}
function select(id){if(!sectionFor(id))return;dayUiState=null;cancelAuto();viewTouched=false;lastRead=0;$('loading').hidden=true;updateAutoState();if(id!=='register')linkDraft=null;syncSection(id);serial++;inflight?.abort();inflight=null;active=mods.find(m=>m.id===id);last=null;$('download').disabled=true;$('refresh').disabled=false;$('content').replaceChildren();$('stamp').textContent='';$('title').textContent=active.title;$('desc').textContent=active.desc;$('filters').replaceChildren();if(['range','market','league'].includes(active.filter)){const li=field('league','Liga (ID o sugerencia)','number','','Todas');li.min=1;li.setAttribute('list','league-options');const dl=el('datalist');dl.id='league-options';for(const [id,name] of Object.entries(leagueNames)){const o=el('option');o.value=id;o.label=name;dl.append(o)}$('filters').append(dl);field('season','Temporada','number','','Todas').min=1900}if(['range','market'].includes(active.filter)){field('from','Desde (UTC)','date');field('to','Hasta (UTC, exclusivo)','date')}if(active.filter==='market')field('book','Casa ID','number','','Consenso').min=1;if(active.filter==='day'){const dateField=field('day','Fecha México','date',today()),rail=el('div',undefined,'v24-date-rail'),dateChips=[];const syncDate=()=>{for(const d of dateChips){const selected=d.dataset.date===dateField.value;d.classList.toggle('selected',selected);d.setAttribute('aria-pressed',String(selected))}};for(const [delta,name] of [[-2,'Anteayer'],[-1,'Ayer'],[0,'Hoy'],[1,'Mañana'],[2,'Pasado mañana']]){const d=el('button',name,'v24-chip'),x=new Date(today()+'T12:00:00Z');x.setUTCDate(x.getUTCDate()+delta);d.dataset.date=x.toISOString().slice(0,10);d.type='button';d.onclick=()=>{dateField.value=d.dataset.date;dateField.dispatchEvent(new Event('input',{bubbles:true}));};dateChips.push(d);rail.append(d)}dateField.addEventListener('input',syncDate);syncDate();$('filters').append(rail);}if(active.filter==='offset'||active.filter==='ledger'){const off=field('offset','Desplazamiento','number','0');off.min=0;if(active.filter==='ledger')off.closest('label').hidden=true;}if(active.filter==='economic'){const l=el('label','Bankroll'),b=el('select'),o=el('option','Primero disponible');b.id='economicBank';o.value='';b.append(o);l.append(b);$('filters').append(l);field('offset','Desplazamiento','number','0').min=0;b.onchange=()=>{$('offset').value='0'}}showMsg('message','Cargando datos almacenados…');scheduleRead(0);}
function args(){const num=id=>{const v=$(id)?.value;if(!v)return null;const n=Number(v);if(!Number.isSafeInteger(n)||n<0)throw Error('Filtro numérico inválido.');return n};const date=id=>$(id)?.value||null;const f=active.filter,a={};if(['range','market','league'].includes(f)){a.p_league_id=num('league');a.p_season=num('season');if(a.p_league_id===0||a.p_season!==null&&(a.p_season<1900||a.p_season>2200))throw Error('Liga o temporada inválida.')}if(['range','market'].includes(f)){a.p_from=date('from')?date('from')+'T00:00:00Z':null;a.p_to=date('to')?date('to')+'T00:00:00Z':null;if(a.p_from&&a.p_to&&a.p_from>=a.p_to)throw Error('Hasta debe ser posterior a Desde.')}if(f==='market'){a.p_bookmaker_id=num('book');if(a.p_bookmaker_id===0)throw Error('Casa inválida.')}if(f==='day'){a.p_day=date('day');if(!a.p_day)throw Error('Selecciona una fecha.')}if(f==='offset'||f==='ledger')a.p_offset=num('offset')||0;if(f==='ledger')a.p_scope=active.id==='personal'?'PERSONAL':'TELEGRAM';if(f==='economic'){a.p_bankroll_id=$('economicBank').value||null;a.p_offset=num('offset')||0}return a}
function table(rows,keys){const w=el('div',undefined,'scroll');if(!rows.length){w.append(el('p','Sin registros para esta muestra.','muted'));return w}if(!rows.every(r=>r&&typeof r==='object'&&!Array.isArray(r))){w.append(el('pre',JSON.stringify(rows,null,2)));return w}const t=el('table'),h=el('thead'),hr=el('tr');keys=keys||Array.from(new Set(rows.flatMap(r=>Object.keys(r))));for(const k of keys)hr.append(el('th',label(k)));h.append(hr);t.append(h);const b=el('tbody');for(const r of rows.slice(0,500)){const tr=el('tr');for(const k of keys){const td=el('td',fmt(r[k],k));if((k.startsWith('delta_brier')||k.startsWith('delta_logloss'))&&typeof r[k]==='number'&&Math.abs(r[k])>1e-12)td.className=r[k]<0?'good':'warn';tr.append(td)}b.append(tr)}t.append(b);w.append(t);if(rows.length>500)w.append(el('small','Se muestran 500 de '+rows.length+' filas. Exporta el JSON para verlas todas.'));return w}
function panel(title,body){const p=el('section',undefined,'panel');p.append(el('h3',title),body);return p}


function v51ValidationPanel(root,live){
 const detail=el('details',undefined,'v30-more'),form=el('div',undefined,'formgrid'),body=el('div'),market=el('select'),selection=el('select'),line=el('input'),from=el('input'),to=el('input'),league=el('select'),hours=el('input'),age=el('input'),run=el('button','Validar mercado histórico','btn secondary');
 const spec={
 '1X2':[['HOME','DRAW','AWAY'],0,0,1,0],'DC':[['HOME/DRAW','HOME/AWAY','DRAW/AWAY'],0,0,1,0],'DNB':[['HOME','AWAY'],0,0,1,0],'BTTS':[['YES','NO'],0,0,1,0],
 OU:[['OVER','UNDER'],0,15,.25,2.5],GOAL_LINE:[['OVER','UNDER'],0,15,.25,2.5],HOME_TOTAL:[['OVER','UNDER'],0,15,.25,1.5],AWAY_TOTAL:[['OVER','UNDER'],0,15,.25,1.5],
 AH:[['HOME','AWAY'],-10,10,.25,0],EH:[['HOME','DRAW','AWAY'],-10,10,1,0],EXACT:[Array.from({length:36},(_,i)=>Math.floor(i/6)+':'+i%6),0,0,1,0],
 RESULT_BTTS:[['HOME/YES','HOME/NO','DRAW/YES','DRAW/NO','AWAY/YES','AWAY/NO'],0,0,1,0],RESULT_OU:[['HOME/OVER','HOME/UNDER','DRAW/OVER','DRAW/UNDER','AWAY/OVER','AWAY/UNDER'],.5,14.5,1,2.5],
 BTTS_OU:[['OVER/YES','OVER/NO','UNDER/YES','UNDER/NO'],.5,14.5,1,2.5],WIN_NIL:[['HOME','AWAY'],0,0,1,0],HOME_SCORE:[['YES','NO'],0,0,1,0],AWAY_SCORE:[['YES','NO'],0,0,1,0],ODD_EVEN:[['ODD','EVEN'],0,0,1,0],
 TOTAL_EXACT:[['EXACT'],0,15,1,2],HOME_EXACT:[['EXACT'],0,15,1,1],AWAY_EXACT:[['EXACT'],0,15,1,1],MARGIN:[['HOME','AWAY','HOME_PLUS','AWAY_PLUS','DRAW'],0,15,1,1]};
 const add=(sel,k,v)=>{const o=el('option',v);o.value=k;sel.append(o);};
 for(const k of Object.keys(spec))add(market,k,v51Names[k]||k);
 market.value='OU';
 add(league,'','Todas las ligas con datos');const leagueOptions={...leagueNames,203:'Süper Lig',40:'Championship',71:'Brasileirão Série A',41:'League One',79:'2. Bundesliga',141:'LaLiga 2',179:'Scottish Premiership',128:'Liga Profesional Argentina',136:'Serie B',169:'Chinese Super League',98:'J1 League',144:'Belgian Pro League',253:'MLS',2:'UEFA Champions League',307:'Saudi Pro League',62:'Ligue 2',89:'Eerste Divisie',95:'Liga Portugal 2',145:'Challenger Pro League',204:'TFF 1. Lig',180:'Scottish Championship',100:'J3 League'};
 for(const [id,name] of Object.entries(leagueOptions).sort((a,b)=>a[1].localeCompare(b[1],'es')))add(league,id,name);
 function mexISO(d){const p=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Mexico_City',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(d);return ['year','month','day'].map(k=>p.find(x=>x.type===k).value).join('-');}
 from.type=to.type='date';from.value=mexISO(new Date(Date.now()-30*86400000));to.value=mexISO(new Date());from.max=to.max=to.value;hours.type=age.type=line.type='number';hours.min='3';hours.max='48';hours.step='1';hours.value='3';age.min='30';age.max='360';age.step='1';age.value='180';run.type='button';
 const lineLabel=el('label','Línea / ajuste local');lineLabel.append(line);
 for(const [label,input] of [['Mercado',market],['Selección',selection],['Desde',from],['Hasta',to],['Liga',league],['Horas antes del inicio',hours],['Edad máxima cuota (min)',age]]){const l=el('label',label);l.append(input);form.append(l);}form.append(lineLabel);
 function update(){const [opts,min,max,step,def]=spec[market.value];selection.replaceChildren();for(const s of opts)add(selection,s,v51Selection({market:'',selection:s,line:0}));line.min=min;line.max=max;line.step=step;line.value=def;lineLabel.hidden=min===max;line.disabled=min===max;}
 market.onchange=update;selection.onchange=()=>{if(market.value==='MARGIN'){if(selection.value==='DRAW'){line.value=0;lineLabel.hidden=true;line.disabled=true}else{if(Number(line.value)===0)line.value=1;lineLabel.hidden=false;line.disabled=false}}};update();
 detail.append(el('summary','Validación estricta de mercados ampliados'),el('p','GEO registrado, resultado conciliado y cuota original capturada al momento simulado. Es una evaluación de una selección fija, no del bot ni una prueba prospectiva. No activa alertas.','notice'),form,run,body);
 run.onclick=async()=>{if(!live()||run.disabled)return;const m=market.value,s=selection.value,l=Number(line.value),h=Number(hours.value),a=Number(age.value);
  if(!from.value||!to.value||from.value>to.value||(Date.parse(to.value)-Date.parse(from.value))/86400000>92||to.value>to.max||line.value===''||!Number.isFinite(l)||l<Number(line.min)||l>Number(line.max)||!Number.isInteger(h)||h<3||h>48||!Number.isInteger(a)||a<30||a>360){body.replaceChildren(el('p','Revisa la línea, rango de fechas (máx. 92 días), horas y edad de cuota.','notice warn'));return}
  const owner=session;run.disabled=true;body.replaceChildren(el('p','Revisando predicciones y cuotas existentes al corte…','muted'));try{
   const z=await rpc(owner,'betags_v51_validate_market',{p_market:m,p_selection:s,p_line:l,p_from:from.value,p_to:to.value,p_league:league.value?Number(league.value):null,p_hours_before:h,p_max_age:a},AbortSignal.timeout(35000));
   if(!live()||owner!==session||!detail.isConnected)return;
   if(z?.estado!=='OK_VALIDATION'||z.version!=='BETAGS_V51_STRICT_GEO_MARKET'||z.external_calls!==0||z.market!==m||z.selection!==s||Number(z.line)!==l||!Array.isArray(z.rows))throw Error('Validación no conciliada');
   body.replaceChildren(el('h3',v51Names[m]+' · '+v51Selection({market:m,selection:s,line:l})),el('p',z.sample_state==='MUESTRA_INSUFICIENTE'?'Muestra insuficiente: no se habilita para bots.':'Requiere validación walk-forward independiente; no se habilita para bots.','notice warn'),
   stats([['Finalizados en calendario',z.calendar_finished],['Predicciones al corte',z.registered_before_cutoff],['Resultados verificados',z.verified_results],['Con cuota válida',z.quoted],['Ganancia completa',z.wins],['Media ganancia',z.half_wins],['Devolución',z.pushes],['Media pérdida',z.half_losses],['Pérdida completa',z.losses],['Brier (5 clases)',v51Num(z.brier_5class)],['Log Loss (5 clases)',v51Num(z.log_loss_5class)],['Profit simulado (u)',v51Num(z.profit_units)],['Yield simulado',v51Pct(z.yield)],['Cuota media',v51Num(z.average_odds)],['EV medio',v51Pct(z.mean_ev)],['Drawdown máx. (u)',v51Num(z.max_drawdown)],['Racha ganadora',z.max_win_streak],['Racha perdedora',z.max_loss_streak]]),
   el('p','Las métricas probabilísticas usan todos los resultados conciliados. Beneficio, yield, drawdown y rachas usan únicamente las capturas válidas al corte, con una unidad fija. Sin confianza calibrada ni CLV certificado.','muted'));
   const settled=z.rows.filter(x=>Number.isFinite(x.profit_units)).sort((a,b)=>Date.parse(a.settled_at)-Date.parse(b.settled_at)||a.fixture_id-b.fixture_id);
   if(settled.length&&!z.rows_truncated){const ns='http://www.w3.org/2000/svg',svg=document.createElementNS(ns,'svg');svg.setAttribute('viewBox','0 0 600 180');svg.setAttribute('role','img');svg.setAttribute('aria-label','Curva de beneficio simulado por liquidación');svg.style.width='100%';let vals=[0];for(const r of settled)vals.push(vals[vals.length-1]+r.profit_units);const lo=Math.min(0,...vals),hi=Math.max(0,...vals),span=hi-lo||1,y=v=>155-(v-lo)/span*135,x=i=>18+i*564/Math.max(1,vals.length-1);const ln=document.createElementNS(ns,'polyline');ln.setAttribute('points',vals.map((v,i)=>x(i)+','+y(v)).join(' '));ln.setAttribute('fill','none');ln.setAttribute('stroke','#48d6a4');ln.setAttribute('stroke-width','3');svg.append(ln);body.append(panel('Curva simulada por liquidación',svg))}
   const labels={'1':'Ganada','0.5':'Media ganancia','0':'Devolución','-0.5':'Media pérdida','-1':'Perdida'};
   body.append(panel('Historial'+(z.rows_truncated?' (primeros 500)':''),table(z.rows.map(r=>({fecha:mexDate(r.kickoff),partido:(r.home||'')+' – '+(r.away||''),casa:r.bookmaker||'Sin cuota',cuota:v51Num(r.odds),resultado:labels[String(r.outcome)]||'—',beneficio:v51Num(r.profit_units)})),['fecha','partido','casa','cuota','resultado','beneficio'])));
  }catch(err){if(live())body.replaceChildren(el('p',err.message||'No se pudo completar','notice warn'))}finally{run.disabled=false}
 };
 root.append(detail);
}

function v55ModelAuditPanel(root,live){
 const d=el('details',undefined,'v30-more'),f=el('div',undefined,'formgrid'),out=el('div'),league=el('select'),market=el('select'),from=el('input'),to=el('input'),run=el('button','Comparar modelos registrados','btn secondary');
 d.append(el('summary','Validación cronológica de modelos'));from.type=to.type='date';to.value=to.max=from.max=today();const x=new Date(to.value+'T12:00:00Z');x.setUTCDate(x.getUTCDate()-90);from.value=x.toISOString().slice(0,10);
 function opt(s,v,t){const o=el('option',t);o.value=v;s.append(o)}
 opt(league,'','Todas · diagnóstico global');for(const [id,name] of Object.entries(leagueNames).sort((a,b)=>a[1].localeCompare(b[1],'es')))opt(league,id,name);
 for(const [v,t] of [['1X2','Resultado'],['OU25','Goles 2.5'],['BTTS','Ambos marcan']])opt(market,v,t);
 for(const [t,i] of [['Liga',league],['Mercado',market],['Desde',from],['Hasta',to]]){const l=el('label',t);l.append(i);f.append(l)}
 d.append(el('p','Compara GEO y ADAPTIVE sobre exactamente los mismos pronósticos originales, anteriores al encuentro. Los bloques son cronológicos y diagnósticos: no se recalibran ni entrenan modelos con el test. No cambia AUTO ni las reglas.','muted'),f,run,out);root.append(d);
 run.type='button';run.onclick=async()=>{if(!live()||run.disabled)return;const days=(Date.parse(to.value)-Date.parse(from.value))/86400000;
 if(!Number.isFinite(days)||days<0||days>365||to.value>today()){out.replaceChildren(el('p','Selecciona un rango válido de hasta 366 días.','notice warn'));return}
 const owner=session;run.disabled=true;out.replaceChildren(el('p','Consultando registros originales…','muted'));
 try{const a=await rpc(owner,'betags_v55_model_audit',{p_league:league.value?Number(league.value):null,p_market:market.value,p_from:from.value,p_to:to.value},AbortSignal.timeout(25000));if(!live()||session!==owner)return;v55DrawModelAudit(out,a)}
 catch(e){if(live())out.replaceChildren(el('p','No se pudo consultar la auditoría. '+(e.message||''),'notice error'))}
 finally{if(live())run.disabled=false}
 };
}
function v55DrawModelAudit(out,a){
 out.replaceChildren();
 if(a?.estado!=='OK_MODEL_AUDIT'||a.version!=='BETAGS_V55'||a.external_calls!==0||a.mode!=='STRICT_REGISTERED_PAIRED_OBSERVATIONAL'||a.auto_promoted!==false||!Array.isArray(a.rows)||!Number.isSafeInteger(a.paired)||a.paired<0){out.append(el('p','Informe no conciliado.','notice error'));return}
 const value=n=>Number.isFinite(n)?n.toFixed(4):'—',ph={BASE:'Base',CALIBRATION_DIAGNOSTIC:'Diagnóstico calibración',VALIDATION:'Validación',TEST:'Prueba'};
 out.append(stats([['Encuentros emparejados',a.paired],['Validación',a.validation_n],['Prueba',a.test_n]]));
 out.append(el('p',a.reason==='MUESTRA_INSUFICIENTE'?'Muestra insuficiente: se conserva el modelo base; no equivale a una garantía de acierto.':'Se mantiene el modelo base hasta disponer de validación prospectiva independiente.','notice warn'));
 if(!a.rows.length){out.append(el('p','Sin pares originales conciliados para esta selección.','muted'));return}
 const t=el('table'),h=el('thead'),hr=el('tr');for(const s of ['Bloque','Modelo','N','Fechas','Brier','Log Loss','RPS','ECE'])hr.append(el('th',s));h.append(hr);t.append(h);
 const tb=el('tbody');for(const row of a.rows){if(!ph[row.phase]||!['GEO','ADAPTIVE'].includes(row.model)||!Number.isSafeInteger(row.n)||row.n<1)continue;const tr=el('tr');for(const v of [ph[row.phase],row.model,String(row.n),row.from_day+' – '+row.to_day,value(row.brier),value(row.logloss),value(row.rps),value(row.ece)])tr.append(el('td',v));tb.append(tr)}t.append(tb);const scroll=el('div',undefined,'scroll');scroll.append(t);out.append(scroll,el('small','Brier, Log Loss, RPS y ECE: menor es mejor. RPS solo en 1X2; ECE en 10 intervalos, con clases agrupadas en 1X2. Las métricas de muestra pequeña son exploratorias.','muted'));
}

function v56BacktestDiagnostics(rows){
 if(!Array.isArray(rows)||!rows.every(r=>r&&typeof r.won==='boolean'&&Number.isFinite(r.probability)&&r.probability>=0&&r.probability<=1&&Number.isFinite(r.profit)&&Number.isFinite(r.odds)&&r.odds>1&&Number.isFinite(Date.parse(r.kickoff))))return null;
 const n=rows.length,ordered=rows.slice().sort((a,b)=>Date.parse(a.kickoff)-Date.parse(b.kickoff)||Number(a.fixture_id)-Number(b.fixture_id));let wins=0,losses=0,w=0,l=0,maxw=0,maxl=0,ll=0,profit=0;
 const buckets=new Map(),days=new Map(),add=(k,r)=>{const v=buckets.get(k)||{n:0,profit:0,wins:0,sumOdds:0,sumP:0};v.n++;v.profit+=r.profit;v.wins+=Number(r.won);v.sumOdds+=r.odds;v.sumP+=r.probability;buckets.set(k,v)};
 for(const r of ordered){wins+=Number(r.won);losses+=Number(!r.won);if(r.won){w++;l=0;maxw=Math.max(maxw,w)}else{l++;w=0;maxl=Math.max(maxl,l)}
 ll-=Math.log(Math.max(1e-12,r.won?r.probability:1-r.probability));profit+=r.profit;const day=dateMX(r.kickoff),d=days.get(day)||{profit:0,n:0};d.profit+=r.profit;d.n++;days.set(day,d);
 add('Liga|'+String(r.league_id??'No informada'),r);add('Modelo|'+String(r.model??'No informado'),r)}
 let wilson=null,bootstrap=null;if(n){const z=1.95996398454,p=wins/n,a=1+z*z/n,center=(p+z*z/(2*n))/a,delta=z*Math.sqrt(p*(1-p)/n+z*z/(4*n*n))/a;wilson=[Math.max(0,center-delta),Math.min(1,center+delta)]}
 const blocks=[...days.values()];if(n>=30&&blocks.length>=10){let state=20261215;const rand=()=>((state=(Math.imul(1664525,state)+1013904223)>>>0)/4294967296),sample=[];for(let i=0;i<1000;i++){let pn=0,pf=0;for(let k=0;k<blocks.length;k++){const d=blocks[Math.floor(rand()*blocks.length)];pn+=d.n;pf+=d.profit}sample.push(pf/pn)}sample.sort((a,b)=>a-b);bootstrap=[sample[24],sample[974]]}
 return {n,wins,losses,profit,logloss:n?ll/n:null,maxw:n?maxw:null,maxl:n?maxl:null,wilson,bootstrap,days:blocks.length,groups:[...buckets.entries()].map(([key,v])=>({tipo:key.split('|')[0],grupo:key.split('|').slice(1).join('|'),n:v.n,ganadas:v.wins,profit:v.profit,yield:v.profit/v.n,cuota:v.sumOdds/v.n,prob:v.sumP/v.n}))};
}
function v56RenderDiagnostics(out,r){
 const d=v56BacktestDiagnostics(r.rows);if(!d){out.append(el('p','Diagnóstico adicional no disponible: filas incompletas.','notice warn'));return}
 const p=n=>Number.isFinite(n)?(n*100).toFixed(2)+'%':'—',f=n=>Number.isFinite(n)?n.toFixed(4):'—';
 out.append(panel('Diagnóstico estadístico',stats([['Log Loss',f(d.logloss)],['Racha máxima ganadas',d.maxw],['Racha máxima perdidas',d.maxl],['ROI sobre unidades arriesgadas',d.n?p(d.profit/d.n):'—'],['IC 95% acierto (Wilson)',d.wilson?p(d.wilson[0])+' – '+p(d.wilson[1]):'—'],['IC 95% yield (días)',d.bootstrap?p(d.bootstrap[0])+' – '+p(d.bootstrap[1]):'No evaluable'],['CLV','Sin cierre certificado']])));
 if(!d.n)return;
 out.append(el('small','Estas simulaciones liquidadas son binarias; devoluciones parciales se analizan en la validación de mercados V51. Las anulaciones se excluyen. El ROI sobre stake equivale al yield, no al rendimiento sobre un bankroll. Rachas: orden por inicio e ID en caso de simultaneidad. IC Wilson supone independencia; bootstrap exploratorio de 1,000 muestras por día, mínimo 30 selecciones y 10 días. No prueba rentabilidad.','muted'));
 const groups=d.groups.map(g=>({tipo:g.tipo,grupo:g.tipo==='Liga'?(leagueNames[g.grupo]||g.grupo):g.grupo,n:g.n,ganadas:g.ganadas,profit:g.profit.toFixed(2)+' u',yield:p(g.yield),cuota:g.cuota.toFixed(2),prob:p(g.prob)}));out.append(panel('Resultados por liga y modelo',table(groups,['tipo','grupo','n','ganadas','profit','yield','cuota','prob'])));
}

function v57ModelComparisonPanel(root,live){
 const d=el('details',undefined,'v30-more'),form=el('div',undefined,'formgrid'),out=el('div'),coverage=el('p','Abre esta sección para consultar la cobertura.','muted'),league=el('select'),market=el('select'),from=el('input'),to=el('input'),run=el('button','Comparar historial por liga','btn secondary');
 d.append(el('summary','Comparación retrospectiva de modelos (walk-forward)'));from.type=to.type='date';to.value=to.max=from.max=today();const x=new Date(to.value+'T12:00:00Z');x.setUTCDate(x.getUTCDate()-365);from.value=x.toISOString().slice(0,10);
 const option=(s,v,t)=>{const o=el('option',t);o.value=v;s.append(o)};
 option(league,'','Cargando ligas…');for(const [v,t] of [['1X2','Resultado 1X2'],['OU25','Total de goles 2.5'],['BTTS','Ambos anotan']])option(market,v,t);
 for(const [t,i] of [['Liga regular ida/vuelta',league],['Familia de mercado',market],['Desde',from],['Hasta',to]]){const l=el('label',t);l.append(i);form.append(l)}
 d.append(el('p','Los modelos se reconstruyen con resultados previos a cada decisión simulada (30 horas antes), no con cuotas ni predicciones registradas en ese momento. Las fases de copas requieren un modelo específico; se excluyen de esta comparación. No modifica AUTO ni los bots.','muted'),form,coverage,run,out);root.append(d);
 run.type='button';run.disabled=true;league.disabled=true;let data=null,loading=false,busy=false;
 function showCoverage(){const row=data?.find(x=>String(x.id)===league.value);coverage.textContent=row?'Historial válido: '+row.history_n+' · con estadísticas de disparos completas: '+row.advanced_n+' · con marcador al descanso: '+row.half_n+' · xG: no capturado':'No hay cobertura disponible';run.disabled=!row||busy}
 d.addEventListener('toggle',async()=>{if(!d.open||data||loading||!live())return;loading=true;coverage.textContent='Consultando catálogo…';try{const c=await rpc(session,'betags_v57_read_model_catalog',{},AbortSignal.timeout(15000));if(!live())return;if(c?.estado!=='OK_MODEL_CATALOG'||c.version!=='BETAGS_V57'||c.external_calls!==0||!Array.isArray(c.leagues))throw Error('Catálogo no conciliado');data=c.leagues.filter(x=>Number.isSafeInteger(x.id)&&x.id>0&&typeof x.name==='string'&&x.format==='IDA_VUELTA'&&Number.isSafeInteger(x.history_n)&&Number.isSafeInteger(x.advanced_n)&&Number.isSafeInteger(x.half_n));league.replaceChildren();for(const x of data)option(league,String(x.id),x.name);if(data.some(x=>x.id===39))league.value='39';league.disabled=!data.length;showCoverage()}catch(e){if(live())coverage.textContent='Catálogo no disponible. Cierra y vuelve a abrir para reintentar.'}finally{loading=false}});
 league.onchange=()=>{if(!busy){out.replaceChildren();showCoverage()}};market.onchange=from.onchange=to.onchange=()=>{if(!busy)out.replaceChildren()};
 run.onclick=async()=>{if(busy||!live()||!data?.some(x=>String(x.id)===league.value))return;const span=(Date.parse(to.value)-Date.parse(from.value))/86400000;if(!Number.isFinite(span)||span<0||span>366||to.value>today()){out.replaceChildren(el('p','Rango inválido. Máximo 367 días.','notice warn'));return}
 busy=true;run.disabled=true;league.disabled=market.disabled=from.disabled=to.disabled=true;out.replaceChildren(el('p','Reconstruyendo modelos cronológicamente…','muted'));
 const args={p_league:Number(league.value),p_from:from.value,p_to:to.value,p_market:market.value};
 try{const a=await rpc(session,'betags_v57_read_model_comparison',args,AbortSignal.timeout(35000));if(!live())return;if(a?.league_id!==args.p_league||a.market!==args.p_market||a.from!==args.p_from||a.to!==args.p_to)throw Error('Informe no conciliado');v57DrawModelComparison(out,a)}
 catch(e){if(live())out.replaceChildren(el('p','No se pudo completar la comparación. '+(e.message||''),'notice error'))}finally{if(live()){busy=false;league.disabled=market.disabled=from.disabled=to.disabled=false;showCoverage()}}
 };
}
function v57DrawModelComparison(out,a){
 out.replaceChildren();const names={GEO_SEASON:'Geométrico temporada',GEO10:'Geométrico últimos 10',CLASSIC_WEIGHTED:'Clásico ponderado',DC_DYNAMIC:'Dixon-Coles dinámico',BIVARIATE:'Poisson bivariado',ELO_DAVIDSON:'Elo (Davidson)'},phase={BASE:'Base',CALIBRATION:'Calibración diagnóstica',VALIDATION:'Validación',TEST:'Prueba'};
 if(a?.estado!=='OK_RETRO_MODEL_COMPARISON'||a.version!=='BETAGS_V57'||a.mode!=='RECONSTRUCTED_WALK_FORWARD_30H'||a.external_calls!==0||a.auto_promoted!==false||!Array.isArray(a.rows)||!Number.isSafeInteger(a.paired)||a.paired<0||![5,6].includes(a.models_count)){out.append(el('p','Informe no conciliado.','notice error'));return}
 const num=x=>Number.isFinite(x)?x.toFixed(4):'—';
 out.append(stats([['Partidos del período',a.eligible_targets],['Comparables',a.paired],['Validación',a.validation_n],['Prueba',a.test_n],['Modelos',a.models_count],['Rho medio DC',num(a.mean_rho)],['DC estimado',a.dc_fitted],['Dependencia bivariada positiva',a.bivariate_positive]]));
 const candidate=names[a.winner_validation]||'No evaluable';
 out.append(el('p','Menor Log Loss en validación: '+candidate+'. '+(a.decision==='MUESTRA_INSUFICIENTE'?'Muestra insuficiente; conservar base.':a.decision==='CANDIDATO_RETROSPECTIVO_NO_PROMOVIDO'?'Candidato retrospectivo; requiere validación prospectiva independiente.':'Conservar base.')+' No se cambia AUTO.','notice warn'));
 if(!a.rows.length){out.append(el('p','Sin encuentros comparables en este período.','muted'));return}
 const t=el('table'),head=el('thead'),hr=el('tr');for(const label of ['Bloque','Modelo','N','Fechas','Brier','Log Loss','RPS','ECE'])hr.append(el('th',label));head.append(hr);t.append(head);const body=el('tbody');
 for(const r of a.rows){if(!phase[r.phase]||!names[r.model]||!Number.isSafeInteger(r.n)||r.n<1)continue;const tr=el('tr');for(const v of [phase[r.phase],names[r.model],r.n,r.from_day+' – '+r.to_day,num(r.brier),num(r.logloss),num(r.rps),num(r.ece)])tr.append(el('td',v));body.append(tr)}t.append(body);const scroll=el('div',undefined,'scroll');scroll.append(t);out.append(scroll,el('small','Menor Brier, Log Loss, RPS y ECE es mejor. Elo se calcula solo en 1X2. Los parámetros se estiman con resultados previos; la fase diagnóstica no recalibra las probabilidades. El candidato se decide en validación y se comprueba en prueba, sin promoción automática.','muted'));
}

function renderV46Backtest(root,j){
 if(j?.estado!=='OK_BOT_STUDIO'||!Array.isArray(j.bots)||j.external_calls!==0)throw Error('Lista de bots no conciliada');
 const owner=session,ticket=serial,live=()=>session===owner&&serial===ticket&&active.id==='backtesting'&&root.isConnected;
 const pct=x=>x==null?'—':(100*Number(x)).toFixed(2)+'%',num=x=>x==null?'—':Number(x).toFixed(2),unit=x=>x==null?'—':(Number(x)>0?'+':'')+num(x)+' u';
 root.append(el('p','Histórico desde las capturas almacenadas. Selecciona una revisión exacta de reglas, incluso de bots eliminados. No crea apuestas ni envía alertas. Los resultados retrospectivos no son una prueba independiente de rentabilidad.','notice'));
 v51ValidationPanel(root,live);
 v55ModelAuditPanel(root,live);
 v57ModelComparisonPanel(root,live);
 const archived=Array.isArray(j.archive)?j.archive:[];if(!j.bots.length&&!archived.length){root.append(el('p','Crea un bot para poder simular sus reglas.','notice'));return}
 const list=el('div',undefined,'v30-bot-list'),box=el('section',undefined,'panel'),out=el('div'),title=el('h3','Selecciona un bot'),rules=el('p',undefined,'muted'),controls=el('div',undefined,'formgrid'),from=el('input'),to=el('input'),mode=el('select'),run=el('button','Ejecutar backtesting','btn'),status=el('p',undefined,'muted');
 from.type=to.type='date';to.max=from.max=today();run.type='button';run.disabled=true;
 for(const [label,input] of [['Desde (México, inclusive)',from],['Hasta (México, inclusive)',to]]){const l=el('label',label);l.append(input);controls.append(l)}
 for(const [value,label] of [['AUTO_ESTRICTO','AUTO estricto · corte del bot si es fijo'],['AMPLIADO_3H','Histórico ampliado · 3 h 40 s'],['AMPLIADO_PREVIO','Histórico ampliado · 5 min 1 s'],['GEO_RETROSPECTIVO_RECUPERADAS','GEO retrospectivo · cuotas recuperadas']]){const o=el('option',label);o.value=value;mode.append(o)}mode.value='AMPLIADO_3H';const modeLabel=el('label','Modo de backtesting');modeLabel.append(mode);controls.append(modeLabel);
 const modeNote=el('p','Histórico ampliado: AUTO congelado o GEO original registrado antes del corte propio del modo. No replica la secuencia de la ventana continua; el respaldo GEO no equivale a AUTO histórico.','notice warn');
 const btns=[],archiveList=el('div',undefined,'v30-bot-list'),archivePanel=el('details',undefined,'v30-more');archivePanel.append(el('summary','Revisiones anteriores y bots eliminados ('+(j.archive_total??archived.length)+')'),archiveList);if((j.archive_total??archived.length)>archived.length)archivePanel.append(el('small','Se muestran las 500 revisiones archivadas más recientes.','muted'));let chosen=null,busy=false;
 function clearResult(){out.replaceChildren();status.textContent='';last=j;$('download').disabled=true}
 for(const b of [...j.bots,...archived]){const c=b.config||{},isArchive=archived.includes(b),card=el('button',undefined,'btn secondary');card.type='button';card.style.whiteSpace='normal';card.style.textAlign='left';card.setAttribute('aria-pressed','false');card.append(el('strong',c.name||'Bot'),el('small',' · '+(botPickNames[c.selection]||c.selection||'—')+' · Rev. '+b.revision+(b.deleted_at?' · Eliminado':isArchive?' · Revisión archivada':b.paused?' · Pausado':' · Activo')+(b.valid===false?' · Regla no compatible':'')));card.onclick=()=>{if(busy||!live())return;chosen=b;for(const v of btns)v.setAttribute('aria-pressed',String(v===card));title.textContent=(c.name||'Bot')+' · Rev. '+b.revision+(isArchive?' · Archivo':'');rules.textContent=[c.market,botPickNames[c.selection]||c.selection,c.model==='AUTO'?(c.bookmaker_id===0?'Mejor cuota por selección':'Casa ID '+c.bookmaker_id):c.model,'Prob. '+pct(c.prob_min)+' a '+pct(c.prob_max),'EV mín. '+pct(c.ev_min),'Cuota '+num(c.odds_min)+' a '+num(c.odds_max),'Confianza mín. '+(c.confidence_min??0)+'/100',botWindowLabel(c),'Favorito: '+({ANY:'Todos',FAVORITE:'Sí',NON_FAVORITE:'No'}[c.favorite_mode]||'Todos'),c.league_id?'Liga '+(leagueNames[c.league_id]||c.league_id):'Todas las ligas'].join(' · ')+' · '+advancedRuleText(c);clearResult();if(b.created_at)status.textContent='Reglas guardadas '+mexDate(b.created_at)+(b.deleted_at?' · bot eliminado':'')+'. Simulación retrospectiva; no modifica el estado.';run.disabled=b.valid===false};btns.push(card);(isArchive?archiveList:list).append(card)}
 box.append(title,rules,controls,modeNote,el('small','Fechas vacías = todo el histórico admitido. Si supera 2,000 candidatos, acota el período. Los filtros estadísticos se evalúan al corte. El modo retrospectivo puede reconstruirlos con datos anteriores al encuentro, capturados después del corte. El modo retrospectivo permite hasta 200 partidos por consulta; sus cuotas recuperadas después del partido se identifican por separado. Los modos históricos ampliados usan su corte propio. La ventana continua no se reproduce minuto a minuto en el backtesting actual. Apuesta fija de 1 unidad.','muted'),run,status,out);
 root.append(list);if(archived.length){archivePanel.open=!j.bots.length;root.append(archivePanel)}root.append(box);btns[0].click();$('download').disabled=true;
 for(const input of [from,to,mode])input.onchange=()=>{if(!busy&&live()){clearResult();modeNote.textContent=mode.value==='AUTO_ESTRICTO'?'AUTO congelado: corte fijo configurado en la revisión; si es continua o anterior, usa el corte histórico de 3 h 40 s. No reproduce toda la secuencia de cuotas.':mode.value==='AMPLIADO_3H'?'AUTO congelado o GEO original registrado antes de 3 h 40 s. El respaldo GEO no equivale a AUTO.':mode.value==='AMPLIADO_PREVIO'?'AUTO congelado o GEO original registrado antes de 5 min 1 s. No replica el horario de alertas.':'GEO original o reconstruido con resultados anteriores. Usa capturas previas y, si faltan, cuotas que el proveedor devuelve después del encuentro con actualización prepartido. No equivale a AUTO ni a un backtest prospectivo.'}};
 run.onclick=async()=>{if(!chosen||busy||!live())return;if(from.value&&to.value&&from.value>to.value){status.textContent='La fecha inicial debe ser anterior o igual a la final.';return}
 const b=chosen;busy=true;run.disabled=true;from.disabled=to.disabled=mode.disabled=true;for(const v of btns)v.disabled=true;clearResult();status.textContent='Evaluando capturas y reglas históricas…';
 try{const r=await rpc(owner,'betags_v56_read_bot_backtest_revision',{p_bot_id:b.bot_id,p_revision:b.revision,p_from:from.value||null,p_to:to.value||null,p_mode:mode.value},AbortSignal.timeout(35000));if(!live()||chosen!==b)return;
 if(r?.bot_id!==b.bot_id||r.revision!==b.revision||r.external_calls!==0)throw Error('Resultado no conciliado');
 if(r.estado==='RANGO_DEMASIADO_AMPLIO'){status.textContent='Hay '+r.candidatos+' candidatos. Acota las fechas a un máximo de '+r.limite+'.';return}
 if(r.estado==='REGLA_NO_COMPATIBLE'){status.textContent='Reglas archivadas incompatibles con el evaluador actual. Se conservan sin alterar.';return}
 if(r.estado==='MODELO_NO_COMPATIBLE'){status.textContent='Esta regla anterior no usa AUTO; la simulación histórica de cuotas requiere una regla AUTO.';return}
 if(r.estado!=='OK_BACKTEST'||!['BETAGS_BACKTEST_V46','BETAGS_BACKTEST_V47','BETAGS_BACKTEST_V48'].includes(r.version)||r.solo_lectura!==true||r.envios_habilitados!==false||!r.metrics||!Array.isArray(r.rows)||r.metrics.n!==r.rows.length)throw Error('Backtesting no conciliado');
 const m=r.metrics,ex=r.excluded||{},f=r.filtered||{};status.textContent='Backtesting completado · '+r.rows.length+' selecciones simuladas';
 out.append(stats([['Selecciones',m.n],['Ganadas',m.wins],['Perdidas',m.losses],['Beneficio simulado',unit(m.profit)],['Yield',pct(m.yield)],['Acierto',pct(m.winrate)],['Cuota media',num(m.mean_odds)],['EV medio',pct(m.mean_ev)],['Drawdown máximo',num(m.max_drawdown)+' u'],['Brier',m.brier==null?'—':Number(m.brier).toFixed(4)]]));
 v56RenderDiagnostics(out,r);
 out.append(el('p',m.n<70?'Muestra insuficiente: '+m.n+' selecciones. No permite concluir rentabilidad.':m.n<200?'Muestra exploratoria: '+m.n+' selecciones. No es validación independiente.':'Muestra de '+m.n+' selecciones. La revisión seleccionada se aplica retrospectivamente; no implica rendimiento futuro.','notice'));
 if(r.version==='BETAGS_BACKTEST_V47')out.append(panel('Origen del modelo',stats([['Respaldo GEO original admitido',r.fallback_admitted??0],['AUTO congelado admitido',r.admitted-(r.fallback_admitted??0)]])));if(r.version==='BETAGS_BACKTEST_V48')out.append(panel('Procedencia histórica',stats([['GEO reconstruido admitido',r.fallback_admitted??0],['GEO original admitido',r.admitted-(r.fallback_admitted??0)],['Cuotas recuperadas admitidas',r.recovered_admitted??0],['Cuotas capturadas antes',r.admitted-(r.recovered_admitted??0)]])),el('p','Las cuotas recuperadas fueron consultadas después del partido. El proveedor informa una fecha de actualización previa, pero no certifica que fueran obtenibles por el bot a esa hora.','notice warn'));out.append(panel('Cobertura y exclusiones',stats([['Pronósticos liquidados revisados',r.candidates],['Datos admitidos',r.admitted],['Sin modelo prepartido conciliado',ex.model??0],['Sin resultado conciliado',ex.result??0],['Sin cuota admisible',ex.odds??0],['Sin confianza al corte',ex.confidence??0],['Fuera de reglas',f.rule??0],['Fuera de confianza',f.confidence??0],['Sin estadística al corte',ex.statistics??0],['Fuera de reglas estadísticas',f.statistics??0]])),el('small','Archivo de cuotas: '+(r.first_quote?mexDate(r.first_quote):'Sin capturas')+' — '+(r.last_quote?mexDate(r.last_quote):'—')+'.','muted'));
 if(Array.isArray(m.curve)&&m.curve.length){const graph=el('div'),ns='http://www.w3.org/2000/svg',svg=document.createElementNS(ns,'svg');svg.setAttribute('viewBox','0 0 600 180');svg.setAttribute('role','img');svg.setAttribute('aria-label','Beneficio acumulado en unidades por grupo de partidos con mismo inicio');svg.style.width='100%';svg.style.maxHeight='230px';
 const vals=[0,...m.curve.map(x=>Number(x.balance))],lo=Math.min(0,...vals),hi=Math.max(0,...vals),span=hi-lo||1,py=v=>155-(v-lo)/span*135,px=i=>18+i*564/Math.max(1,vals.length-1);
 const baseline=document.createElementNS(ns,'line');for(const [k,v] of Object.entries({x1:18,x2:582,y1:py(0),y2:py(0),stroke:'currentColor','stroke-opacity':.35,'stroke-dasharray':'4 4'}))baseline.setAttribute(k,String(v));svg.append(baseline);
 const line=document.createElementNS(ns,'polyline');line.setAttribute('points',vals.map((v,i)=>px(i)+','+py(v)).join(' '));line.setAttribute('fill','none');line.setAttribute('stroke',m.profit>=0?'#48d6a4':'#fb7185');line.setAttribute('stroke-width','3');svg.append(line);graph.append(svg,el('small','Evolución desde 0 unidades · agrupada por hora de inicio; no es saldo real.','muted'));out.append(panel('Curva de rendimiento',graph))}
 const listRows=r.rows.map(x=>({fecha:mexDate(x.kickoff),partido:x.home+' – '+x.away,modelo:x.model_origin==='GEO_RECONSTRUIDO'?'GEO reconstruido':x.model_origin==='GEO_ORIGINAL_REGISTRADO_SIN_AUTO'||x.model_origin==='GEO_ORIGINAL_REGISTRADO'?'GEO original':(x.model||'AUTO'),origen:x.quote_origin==='RECUPERADA_POSTPARTIDO'?'Recuperada después':'Captura previa',casa:x.bookmaker_name,cuota:num(x.odds),probabilidad:pct(x.probability),ev:pct(x.ev),confianza:x.confidence??'—',marcador:x.hg+' – '+x.ag,resultado:x.won?'Ganada':'Perdida',beneficio:unit(x.profit)}));out.append(panel('Historial simulado',table(listRows,['fecha','partido','modelo','origen','casa','cuota','probabilidad','ev','confianza','marcador','resultado','beneficio'])));
 last=r;$('download').disabled=false;
 }catch(e){if(live())status.textContent='No se completó: '+e.message;}finally{busy=false;if(live()){run.disabled=false;from.disabled=to.disabled=mode.disabled=false;for(const v of btns)v.disabled=false;}}
 };
}

function render(j){const root=$('content');root.replaceChildren();if(active.id==='continuity'){renderContinuity(root,j);return}if(active.id==='v22leagues'){renderV22Leagues(root,j);return}if(active.id==='v22models'){renderV22Models(root,j);return}if(active.id==='prospective'){renderProspective(root,j);return}if(active.id==='notifyaudit'){renderNotificationAudit(root,j);return}if(active.id==='scanner'){renderV24Scanner(root,j);return}if(active.id==='bots'){renderBotStudio(root,j);return}if(active.id==='backtesting'){renderV46Backtest(root,j);return}if(active.id==='oddsmonitor'){renderOddsMonitor(root,j);return}if(active.id==='mc'){renderMonteCarlo(root,j);return}if(active.id==='personal'||active.id==='telegram'){renderScopedLedger(root,j,active.id==='telegram');return}if(active.id==='economicblock'){renderEconomicBlock(root,j);return}if(active.id==='settlement'){renderSettlementPreview(root,j);return}if(active.id==='register'){renderEconomicRegister(root,j);return}if(active.id==='documents'){renderEconomicDocs(root,j);return}if(active.id==='economic'){renderEconomic(root,j);return}if(active.id==='risk'){renderRisk(root,j);return}if(active.id==='overview'){renderHome(root,j);return}if(v53Calendar(active.id)){if(j?.estado!=='OK_DAY_FAST'||j.version!=='BETAGS_DAY_V43'||j.external_calls!==0||!Array.isArray(j.fixtures)||!Number.isFinite(Date.parse(j.server_now)))throw Error('Calendario no conciliado');renderDay(root,j);return}if(active.id==='tracker'&&Array.isArray(j.rows)){renderTracker(root,j);audit(root,j);return}if(active.id==='ops'&&j.summary){renderOps(root,j);audit(root,j);return}const s=j.resumen;if(s&&typeof s==='object'&&!Array.isArray(s)){const grid=el('div',undefined,'stats');for(const [k,v] of Object.entries(s)){if(typeof v!=='number')continue;const card=el('div',undefined,'stat');card.append(el('small',label(k)),el('b',fmt(v,k)));grid.append(card)}if(grid.childElementCount)root.append(grid);const n=s.pares_evaluables??s.evaluables;if(typeof n==='number'&&n<200)root.append(el('p','Muestra '+(n<70?'muy escasa':'exploratoria')+' ('+n+' partidos). El objetivo de 200 es orientativo, no una prueba de superioridad.','notice'))}
const mainRows=Array.isArray(j.mercados)?j.mercados.filter(r=>!r.alcance||r.alcance==='GLOBAL'&&(!r.grupo||r.grupo==='TODOS')):Array.isArray(j.test)?j.test:null;if(mainRows){const chart=metricChart(mainRows);if(chart)root.append(chart);const p=panel(active.id==='cal'?'Resultados de test retrospectivo':'Métricas por mercado',table(mainRows));p.append(el('small','Menor Brier y Log Loss es mejor dentro del mismo mercado y muestra. BSS positivo: menor error que la referencia.'));root.append(p)}
for(const [k,v] of Object.entries(j)){if(['resumen','estado','version','mercados','test','external_calls','checked_at'].includes(k))continue;if(Array.isArray(v)){const d=el('details');d.append(el('summary',label(k)+' · '+v.length),table(v));if(k.startsWith('diagnostico'))d.open=true;root.append(panel(label(k),d))}else if(v&&typeof v==='object')root.append(panel(label(k),table([v])));else if(k==='nota'||k==='modo')root.append(el('p',fmt(v),'notice'))}if(Array.isArray(j.mercados)&&j.mercados.length!==(mainRows?.length??0)){const d=el('details');d.append(el('summary','Desglose completo de mercados'),table(j.mercados));root.append(panel('Detalle por grupos',d))}const d=el('details');d.append(el('summary','Respuesta JSON completa'),el('pre',JSON.stringify(j,null,2)));root.append(panel('Auditoría de datos',d))}
// V21A: automatic reads only. Manual write controls remain untouched.
let autoTimer=null,lastRead=0,viewTouched=false,dayUiState=null;
const periodic=new Map([['home',60000],['overview',180000],['day',60000],['ops',60000],['continuity',300000],['prospective',60000],['oddsmonitor',60000],['tracker',300000],['personal',60000],['telegram',60000],['performance',300000],['risk',300000],['economic',300000],['v22leagues',300000],['v22models',300000]]);
function cancelAuto(){if(autoTimer!==null)clearTimeout(autoTimer);autoTimer=null;}
function updateAutoState(){const editing=viewTouched||!periodic.has(active.id);$('autoState').textContent=editing?'Carga al entrar':'Actualización automática';}
function scheduleRead(delay=250){cancelAuto();const m=active,owner=session;autoTimer=setTimeout(()=>{autoTimer=null;if(session===owner&&owner&&active===m&&!document.hidden&&!$('app').hidden)void readView('auto')},delay);}
function markTouched(){if(v53Calendar(active.id))return;if(!viewTouched){viewTouched=true;updateAutoState();}}
$('content').addEventListener('input',markTouched);$('content').addEventListener('change',markTouched);$('content').addEventListener('click',markTouched);
$('filters').addEventListener('input',e=>{if(!session)return;if(e.target.id==='economicBank'&&$('offset'))$('offset').value='0';cancelAuto();++serial;inflight?.abort();inflight=null;$('refresh').disabled=false;$('loading').hidden=true;last=null;$('download').disabled=true;$('content').replaceChildren();$('stamp').textContent='';viewTouched=false;updateAutoState();showMsg('message','Actualizando filtros…');scheduleRead(350);});
$('filters').addEventListener('change',()=>{if(!session)return;scheduleRead(250);});
async function readView(mode='manual'){
 cancelAuto();if(!session||document.hidden)return;
 let a;try{a=args()}catch(e){showMsg('message',e.message,true);return}
 if(mode==='periodic'&&(inflight||viewTouched||document.querySelector('dialog[open]')||(mDayFocusBlocked())))return;
 function mDayFocusBlocked(){const e=document.activeElement;return v53Calendar(active.id)?!!e?.matches('input[type="search"],textarea')&&($('content').contains(e)||$('filters').contains(e)):$('content').contains(e)||$('filters').contains(e)}
 const ticket=++serial,m=active,s=session;inflight?.abort();viewTouched=false;updateAutoState();lastRead=Date.now();const retain=v53Calendar(m.id)&&last?.day===a.p_day;if(!retain){last=null;$('content').replaceChildren();$('stamp').textContent='';$('download').disabled=true;}$('refresh').disabled=true;$('loading').hidden=false;showMsg('message','Cargando '+m.title+'…');const c=new AbortController();inflight=c;const timer=setTimeout(()=>c.abort(),60000);
 try{const dayTask=v53Calendar(m.id)?rpc(s,'betags_v43_read_day_fast',a,c.signal):null;const [j,scope]=dayTask?await Promise.all([dayTask,dayTask.then(x=>x.scope)]):await Promise.all([m.id==='overview'?loadHome(s,c.signal):m.id==='scanner'?loadV24Scanner(s,c.signal):m.id==='bots'?rpc(s,'betags_v44_read_bots_fast',{},c.signal):rpc(s,m.rpc,a,c.signal),rpc(s,'betags_v28_read_active_league_scope',{},c.signal)]);if(ticket!==serial||session!==s)return;if(scope?.estado!=='OK'||!Array.isArray(scope.leagues)||!Number.isSafeInteger(scope.capacity)||scope.capacity<20||scope.capacity>30||scope.leagues.length>scope.capacity||scope.leagues.some(l=>!Number.isSafeInteger(l.id)||typeof l.name!=='string'||typeof l.active!=='boolean')||new Set(scope.leagues.map(l=>l.id)).size!==scope.leagues.length)throw Error('Catálogo operativo no conciliado');PRODUCTION_LEAGUES=Object.fromEntries(scope.leagues.filter(l=>l.active).map(l=>[l.id,l.name]));for(const l of scope.leagues)leagueNames[l.id]=l.name;$('leagueCount').textContent='QUANT · '+Object.keys(PRODUCTION_LEAGUES).length+' / '+scope.capacity+' LIGAS';if(!j||typeof j!=='object'||Array.isArray(j))throw Error('Contrato de respuesta inesperado.');render(j);last=j;$('download').disabled=false;$('stamp').textContent='Actualizado '+new Date().toLocaleString('es-MX',{timeZone:'America/Mexico_City'});showMsg('message',j.estado&&!/^OK(?:_|$)/.test(j.estado)&&/ERROR|BLOQUE|REVISAR|INVALID|VENCID|FALLO/.test(j.estado)?String(j.estado).replaceAll('_',' '):'',false);compactView($('content'));}
 catch(e){if(ticket===serial&&session===s){const msg=e.name==='AbortError'?'Tiempo de consulta agotado. Usa Actualizar para reintentar.':e.message;showMsg('message',retain?'Datos anteriores conservados; estados no actualizados. '+msg:msg,true);if(retain)$('stamp').textContent='Último calendario consultado: '+mexDate(last?.server_now);}}finally{clearTimeout(timer);if(ticket===serial){inflight=null;$('refresh').disabled=false;$('loading').hidden=true}}
}
$('refresh').onclick=()=>readView('manual');
function refreshVisible(){if(!session||document.hidden||inflight||autoTimer!==null||viewTouched||$('app').hidden)return;const ms=periodic.get(active.id);if(ms&&Date.now()-lastRead>=ms)void readView('periodic');else if(lastRead===0)void readView('auto');}
setInterval(refreshVisible,15000);document.addEventListener('visibilitychange',()=>{if(!document.hidden){if(session&&v53Calendar(active.id))lastRead=0;refreshVisible()}});
$('download').onclick=()=>{if(!last)return;const u=URL.createObjectURL(new Blob([JSON.stringify(last,null,2)],{type:'application/json'})),a=el('a');a.href=u;a.download='BETAGS_'+active.id+'_'+today()+'.json';a.click();setTimeout(()=>URL.revokeObjectURL(u),1000)};

const leagueNames={39:'Premier League',61:'Ligue 1',78:'Bundesliga',88:'Eredivisie',94:'Primeira Liga',135:'Serie A',140:'LaLiga',262:'Liga MX'};
Object.assign(labels,{ready:'Listos para nuevo pronóstico',seasons:'Temporadas',settled:'Liquidados',fixtures:'Encuentros almacenados',upcoming:'Próximos 48 h',snapshots:'Capturas de cuotas',csv_matches:'Partidos CSV',predictions:'Pronósticos registrados',calendar_days:'Días de calendario',calendar_latest:'Última captura de calendario',historical_matches:'Partidos históricos API',history_source_rows:'Filas históricas por fuente',attempts_today:'Intentos de API hoy',local_daily_limit:'Límite local diario',local_remaining:'Saldo local',manual_remaining:'Saldo manual',result_reserve:'Reserva para resultados',cooldown_seconds:'Espera (segundos)',cantidad:'Cantidad',home_team:'Local',away_team:'Visitante',kickoff:'Inicio (UTC)',status:'Estado del partido',league_name:'Liga',fixture_id:'ID encuentro',umbral_orientativo:'Objetivo orientativo'});
$('moduleSelect').onchange=e=>select(e.target.value);

function sectionButton(sec){const b=el('button');b.type='button';b.dataset.id=sec.id;const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('viewBox','0 0 24 24');svg.setAttribute('aria-hidden','true');const path=document.createElementNS(svg.namespaceURI,'path');path.setAttribute('d',paths[sec.id]);svg.append(path);b.append(svg,el('span',sec.name));b.onclick=()=>{if(active.id!==sec.id)select(sec.id)};return b}
for(const sec of v53Primary.map(id=>sections.find(s=>s.id===id))){$('nav').append(sectionButton(sec));$('bottomnav').append(sectionButton(sec))}
const v30Menu=$('v30Settings');
function v30CloseMenu(){if(v30Menu.open)v30Menu.close()}
function v30OpenMenu(){
 if(!session||$('app').hidden)return;
 const body=$('v30SettingsBody');body.replaceChildren();
 const action=(label,fn)=>{const b=el('button',label,'btn secondary');b.type='button';b.onclick=()=>{v30CloseMenu();fn()};return b};
 const groups=new Map();
 for(const m of mods){if(v53Primary.includes(m.id))continue;if(m.id==='adminUsers'&&!session.access?.admin)continue;if(!groups.has(m.group))groups.set(m.group,[]);groups.get(m.group).push(m)}
 for(const [group,list] of groups){const d=el('details',undefined,'v30-menu-group');d.append(el('summary',group));for(const m of list)d.append(action(m.title,()=>select(m.id)));body.append(d)}
 const actions=el('div',undefined,'v30-menu-actions');
 if(session.access?.admin)actions.append(action('Administrar usuarios',()=>v25OpenAdmin()));
 if(last)actions.append(action('Exportar datos de esta pantalla',()=>$('download').click()));
 actions.append(action('Cerrar sesión',()=>logout()));body.append(actions);v30Menu.showModal();
}
$('appMenuOpen').onclick=v30OpenMenu;$('v30SettingsClose').onclick=v30CloseMenu;
$('v30Back').onclick=()=>select('day');
const mexDate=v=>{if(!v||!Number.isFinite(Date.parse(v)))return '—';return new Intl.DateTimeFormat('es-MX',{timeZone:'America/Mexico_City',dateStyle:'medium',timeStyle:'short'}).format(new Date(v))};
const mexTime=v=>{if(!v||!Number.isFinite(Date.parse(v)))return 'Sin hora';return new Intl.DateTimeFormat('es-MX',{timeZone:'America/Mexico_City',hour:'2-digit',minute:'2-digit',hour12:false}).format(new Date(v))};
async function rpc(s,name,a,signal){await ensureSession(s);if(session!==s||signal?.aborted)throw Error('Consulta cancelada.');return request(s.base+'/rest/v1/rpc/'+name,{method:'POST',headers:{apikey:s.key,Authorization:'Bearer '+s.token,'Content-Type':'application/json'},body:JSON.stringify(a)},signal)}
async function loadHome(s,signal){
 const results=await Promise.allSettled([rpc(s,'betags_v1_read_day',{p_day:today()},signal),rpc(s,'betags_v16_read_bots',{},signal),rpc(s,'betags_v23_read_scoped_ledger',{p_scope:'TELEGRAM',p_offset:0},signal)]);
 if(results.every(r=>r.status==='rejected'))throw Error('No se pudo consultar Inicio.');
 const j={estado:'OK',day:null,studio:null,alerts:null,errores:[]};
 ['day','studio','alerts'].forEach((k,i)=>{const r=results[i];if(r.status==='fulfilled'&&r.value&&typeof r.value==='object')j[k]=r.value;else j.errores.push(['Partidos','Bots','Alertas'][i]);});return j;
}
function stats(items){const g=el('div',undefined,'stats');for(const [name,value] of items){const c=el('div',undefined,'stat');const text=value==null?'—':typeof value==='number'?value.toLocaleString('es-MX'):String(value);const friendly=text==='OK_EXPLORATORIO'?'Exploratorio':text;const display=el('b',friendly);if(typeof value==='string'&&friendly.length>=9)display.classList.add('stat-text');if(friendly!==text)display.title=text;c.append(el('small',name),display);g.append(c)}return g}
function audit(root,j){const d=el('details',undefined,'technical-details');d.append(el('summary','Datos técnicos'),el('pre',JSON.stringify(j,null,2)));root.append(d)}
// V22F2: gestion de catalogo y laboratorio privado; no habilita descargas.
let v22WriteBusy=false;
async function v22Write(button,name,args,confirmation){
 if(v22WriteBusy||!session||!confirm(confirmation))return;
 const s=session,m=active;v22WriteBusy=true;button.disabled=true;markTouched();
 try{const j=await rpc(s,name,args,AbortSignal.timeout(60000));if(session!==s||active!==m)return;alert(j.estado||'Operación respondida.');await readView('manual');}
 catch(e){if(session===s&&active===m)showMsg('message','No se confirmó la operación: '+e.message+'. Actualiza antes de reintentar.',true);}
 finally{v22WriteBusy=false;if(button.isConnected)button.disabled=false;}
}

function renderContinuity(root,j){
 if(j.contrato!=='BETAGS_V23_CONTINUITY_1'||j.modo!=='SOLO_LECTURA'||j.external_calls!==0||!Array.isArray(j.controles)||!Array.isArray(j.ligas)||!Array.isArray(j.jobs)||!j.integridad||!j.presupuesto||!j.capacidad_20){root.append(el('p','Contrato de continuidad no admitido.','notice error'));return}
 const d=j.integridad,b=j.presupuesto,c=j.capacidad_actual||j.capacidad_20;
 const names={REFRESCO_TEMPORADAS:'Refresco de temporadas',CALENDARIO:'Calendario',CUOTAS:'Cuotas',PRONOSTICOS:'Pronósticos',IMPORTACION_HISTORICA:'Importación histórica',TELEGRAM:'Telegram',OBSERVACION_PROSPECTIVA:'Observación prospectiva',REVISION_SEMANAL:'Revisión semanal'};
 const namesState={VIGENTE:'Vigente',VENCE_EN_7_DIAS:'Vence en 7 días',VENCIDO:'Vencido',CAPTURA_VENCIDA:'Captura vencida',REFRESCO_REQUERIDO:'Refresco requerido',CAPACIDAD_48H_INSUFICIENTE:'Capacidad insuficiente para 48 h',CAPACIDAD_TEORICA_48H:'Capacidad teórica suficiente'};
 const pretty=v=>namesState[v]||String(v??'No informado').replaceAll('_',' ');
 root.append(el('p','Datos de Supabase: '+mexDate(j.evaluado_en)+'. Solo lectura; no renueva permisos ni realiza descargas.','notice'),stats([['Ligas ocupadas',j.ligas_ocupadas+' / '+(c.ligas_objetivo||20)],['Rutas operativas',j.ligas_operativas],['Controles principales vencidos',j.core_vencidos],['Por vencer en 7 días',j.core_por_vencer_7d],['Resultados pendientes',j.resultados_pendientes],['Capturas vencidas',j.capturas_vencidas]]));
 if(j.core_vencidos>0||j.core_por_vencer_7d>0)root.append(el('p','Revisa los vencimientos. Próximo vencimiento: '+mexDate(j.proximo_vencimiento_core),'notice error'));
 const controls=el('div');
 for(const r of j.controles){const card=el('div',undefined,'predcard');card.append(el('h3',names[r.module]||r.module),el('p',pretty(r.estado)+' · '+mexDate(r.valid_until),r.estado==='VIGENTE'?'muted':'notice'),el('p','Límite diario: '+(r.daily_limit??'No definido en este control'),'muted'));controls.append(card)}
 root.append(panel('Vigencia de módulos',controls));
 const capacity=el('div');capacity.append(stats([['Refrescos diarios',c.limite_refresco_diario],['Capacidad teórica / 48 h',c.capacidad_teorica_48h],['Mínimo diario para '+(c.ligas_objetivo||20)+' ligas',c.minimo_diario_48h],['Límite interno',b.daily_limit],['Intentos hoy (UTC)',b.attempts_today],['Reserva de resultados',b.result_reserve],['Último saldo del proveedor',j.saldo_proveedor_ultimo]]),el('p',pretty(c.estado)+'. Estimación teórica; no garantiza frescura ni autoriza consumo.','notice'));root.append(panel('Capacidad y presupuesto',capacity));
 const captures=el('div');
 for(const l of j.ligas){const card=el('div',undefined,'predcard');card.append(el('h3',l.nombre+' · '+String(l.temporada_actual)),el('p',pretty(l.estado)+' · '+(l.ruta_operativa?'Ruta operativa disponible':'Sin autorización operativa'),l.estado==='VIGENTE'?'muted':'notice'),stats([['FT admitidos',l.ft],['NS registrados',l.ns]]),el('p','Captura: '+mexDate(l.source_fetched_at)+' · Refresco desde: '+mexDate(l.refresh_due_at)+' · Caduca: '+mexDate(l.expires_at),'muted'));captures.append(card)}
 root.append(panel('Frescura por liga',captures));
 const checks=[['Duplicados en historial',d.duplicados_historial],['Pronósticos duplicados',d.duplicados_pronosticos],['Cortes inválidos',d.cortes_invalidos],['Probabilidades inválidas',d.probabilidades_invalidas],['Pares no conciliados',d.pares_no_conciliados]];
 const valid=checks.every(([,v])=>v===0)&&d.respaldos_h4_conciliados===4;
 const integrity=el('div');integrity.append(el('p',valid?'Comprobaciones de integridad conciliadas. No certifican calidad predictiva ni seguridad completa.':'Hay comprobaciones pendientes de revisión.',valid?'notice':'notice error'),stats([['Historial',d.historial],['Pronósticos',d.pronosticos],['Pares',d.pares],['Liquidados',d.liquidados],...checks,['Respaldos H4 conciliados',d.respaldos_h4_conciliados],['Permisos dinámicos vigentes',d.permisos_dinamicos]]),el('p','La evaluación de modelos sigue siendo experimental. Una muestra pequeña no demuestra superioridad ni rentabilidad.','muted'));root.append(panel('Integridad y trazabilidad',integrity));
 root.append(panel('Tareas programadas · últimas 24 h',table(j.jobs.map(x=>({tarea:x.jobname,activa:x.active,exitos_24h:x.exitos_24h,fallos_24h:x.fallos_24h,ultimo_exito:mexDate(x.ultimo_exito)})),['tarea','activa','exitos_24h','fallos_24h','ultimo_exito'])));audit(root,j);
}

function renderV22Leagues(root,j){
 const d=j.datos||{},c=j.catalogo||{},leagues=Array.isArray(c.ligas)?c.ligas:[],plan=Array.isArray(j.plan_transporte)?j.plan_transporte:[];
 for(const l of leagues)if(Number.isSafeInteger(l.league_id)&&typeof l.nombre==='string')leagueNames[l.league_id]=l.nombre;
 root.append(stats([['Operativas',Object.keys(PRODUCTION_LEAGUES).length],['Plazas ocupadas',j.plazas_ocupadas],['Plazas libres',j.plazas_libres],['Partidos admitidos',d.ft_admitidos],['Temporadas aptas',d.aptas_backtest]]));
 root.append(el('p','Catálogo de preparación: registrar una liga no la activa para pronósticos. La ruta multiliga V22H está instalada. Refresco y pronósticos de nuevas ligas requieren permisos separados, datos admitidos y validación operativa.','notice'));
 root.append(panel('Ligas registradas',table(leagues.map(l=>({league_id:l.league_id,nombre:l.nombre,plaza:l.plaza,estado:Object.hasOwn(PRODUCTION_LEAGUES,String(l.league_id))?'OPERATIVA':l.estado,temporada_actual:l.temporada_actual,tercera:l.tercera})),['league_id','nombre','plaza','estado','temporada_actual','tercera'])));
 root.append(panel('Temporadas y calidad',table((d.detalle||[]).map(r=>({nombre:r.nombre,season:r.season,uso:r.uso,ft:r.ft,ns:r.ns,anomalies:r.anomalies,estado:r.estado})),['nombre','season','uso','ft','ns','anomalies','estado'])));
 if(j.puede_administrar===true){
  const form=el('form'), fields=el('div',undefined,'filters');
  function entry(key,title,type,value,min,max,maxlen){const label=el('label',title),input=el('input');input.name=key;input.type=type;input.required=true;input.value=value||'';if(min!=null)input.min=String(min);if(max!=null)input.max=String(max);if(type==='number')input.step='1';if(maxlen)input.maxLength=maxlen;label.append(input);fields.append(label);return input;}
  const choose=el('select'),label=el('label','Liga conocida (opcional)');choose.append(el('option','Nueva liga · introducir ID'));choose.options[0].value='';for(const l of leagues.filter(x=>x.estado==='CATALOGADA'&&x.formato==='IDA_VUELTA')){const o=el('option',l.nombre+' · '+l.league_id);o.value=String(l.league_id);choose.append(o)}label.append(choose);fields.append(label);
  const id=entry('league','ID de API-Football','number','',1,Number.MAX_SAFE_INTEGER),name=entry('name','Nombre','text','',null,null,120),year=entry('season','Temporada actual (ID API)','number',String(new Date().getFullYear()),1902,2100),now=entry('current','Equipos temporada actual','number','',2,60),prev=entry('previous','Equipos temporada anterior','number','',2,60),ref=entry('ref','Referencia de formato y equipos','text','',null,null,200);
  choose.onchange=()=>{const l=leagues.find(x=>String(x.league_id)===choose.value);if(l){id.value=l.league_id;name.value=l.nombre;year.value=l.temporada_actual;}};
  const save=el('button','Preparar liga y dos temporadas','btn');save.type='submit';form.append(fields,el('p','Solo ligas de ida y vuelta con formato y equipos verificados. No se admiten torneos cortos desde este formulario.','muted'),save);
  form.onsubmit=e=>{e.preventDefault();if(!form.reportValidity())return;const n=Number(id.value),y=Number(year.value),a=Number(now.value),b=Number(prev.value);if(![n,y,a,b].every(Number.isSafeInteger)||!name.value.trim()||!ref.value.trim()){showMsg('message','Revisa los datos de la liga.',true);return;}void v22Write(save,'betags_v22f1_prepare',{p_league:n,p_nombre:name.value.trim(),p_actual:y,p_equipos_actual:a,p_equipos_anterior:b,p_referencia:ref.value.trim()},'¿Reservar una plaza para '+name.value.trim()+' y preparar dos temporadas? No se descargarán datos.');};
  root.append(panel('Administración privada',form));
 }else root.append(el('p','Usuario lector: los cambios de catálogo requieren administrador.','muted'));
 const q=el('div');q.append(el('p','Importación inicial: solo se encola una temporada faltante con confirmación. El control de importación debe estar bloqueado y la cola libre.','muted'),table(plan.map(r=>({nombre:r.nombre,season:r.season,accion:r.accion,transporte:r.transporte,estado_cola:r.estado_cola})),['nombre','season','accion','transporte','estado_cola']));
 if(j.puede_administrar===true)for(const r of plan.filter(r=>r.transporte==='IMPORTACION_INICIAL_ENCOLABLE_CON_CONFIRMACION')){const b=el('button','Encolar '+r.nombre+' '+r.season,'btn secondary');b.type='button';b.onclick=()=>void v22Write(b,'betags_v22f1_queue_missing',{p_league:r.league_id,p_season:r.season,p_confirm:true},'¿Encolar esta temporada? Quedará pendiente de autorización. No se descargará ahora.');q.append(b);}
 root.append(panel('Plan de transporte',q));audit(root,j);
}
function v26CoveragePanel(){
 const body=el('div'),button=el('button','Consultar backtesting bivariado por liga','btn secondary'),out=el('div');button.type='button';body.append(el('p','Temporada actual · Comparación cronológica · Sin promoción automática','muted'),button,out);
 button.onclick=async()=>{const s=session,ticket=serial;if(!s)return;button.disabled=true;out.replaceChildren(el('p','Leyendo resultados guardados…','notice'));
 try{const j=await rpc(s,'betags_v26_read_bivariate_coverage',{},AbortSignal.timeout(20000));if(session!==s||serial!==ticket||!out.isConnected)return;if(j?.estado!=='OK'||j.external_calls!==0||!Array.isArray(j.ligas))throw Error('Cobertura no conciliada');
 const ls=j.ligas,summary=stats([['Competiciones catalogadas',ls.length],['Datos aptos actuales',ls.filter(x=>x.coverage==='HABILITADA_EXPERIMENTAL').length],['Backtesting disponible',ls.filter(x=>x.backtest).length],['Partidos comparables',ls.reduce((a,x)=>a+Number(x.backtest?.paired||0),0)]]);
 const select=el('select'),detail=el('div'),lab=el('label','Detalle por liga');for(const l of ls){const o=el('option',l.nombre);o.value=String(l.league_id);select.append(o);}lab.append(select);
 const coverage={HABILITADA_EXPERIMENTAL:'Datos aptos · previa experimental',SOLO_BACKTEST:'Solo histórico · no apto para previa',HISTORICO_NO_ADMITIDO:'Sin histórico admitido'};
 const renderDetail=()=>{const l=ls.find(x=>String(x.league_id)===select.value);detail.replaceChildren();if(!l)return;const r=l.backtest;detail.append(el('p',l.nombre+' · '+l.season+' · '+(coverage[l.coverage]||l.coverage),'notice'));if(!r){detail.append(el('p','No hay backtesting guardado.'));return;}detail.append(el('p',r.history+' resultados · '+r.paired+' comparables · '+r.invalid+' inválidos · '+r.positive_cov+' con dependencia positiva. '+(r.paired<50?'Muestra insuficiente.':'Exploratorio, no validación prospectiva.')+' '+(l.matches_current_capture?'Captura coincidente.':'Histórico de una captura anterior.'),'muted'));
 detail.append(table((r.metrics||[]).map(x=>({modelo:x.model,mercado:x.market,n:x.n,brier:x.brier,logloss:x.logloss})),['modelo','mercado','n','brier','logloss']));
 const selections=['Local','Empate','Visitante','Over 2.5','Under 2.5','BTTS Sí','BTTS No'];detail.append(panel('Siete selecciones · Brier, Log Loss y calibración media',table((r.selections||[]).map(x=>({modelo:x.model,seleccion:selections[x.i-1],n:x.n,brier:x.brier,logloss:x.logloss,prob_media:x.mean_p,frecuencia_real:x.actual})),['modelo','seleccion','n','brier','logloss','prob_media','frecuencia_real'])));};
 select.onchange=renderDetail;out.replaceChildren(summary,el('p','Reconstrucción retrospectiva con resultados anteriores por al menos 30 h; no acredita la captura histórica de cada dato. Sin cuotas, beneficio ni selección AUTO.','notice'),table(ls.map(l=>({liga:l.nombre,temporada:l.season,estado:coverage[l.coverage]||l.coverage,historico:l.backtest?.history??l.history,comparables:l.backtest?.paired??null,dependencia_positiva:l.backtest?.positive_cov??null})),['liga','temporada','estado','historico','comparables','dependencia_positiva']),lab,detail);renderDetail();
 }catch(e){if(session===s&&serial===ticket&&out.isConnected)out.replaceChildren(el('p',e.message||'No disponible','notice error'));}finally{button.disabled=false;}
 };return panel('Poisson bivariado V26 · Cobertura y backtesting',body);
}

function renderV22Models(root,j){
 root.append(v26CoveragePanel());root.append(v27Geo10Coverage());
 const m=j.monitor||{},o=m.monitor_observacion||{},r=j.ultimo_backtest_ok||{},p=m.ultimo_informe?.prospectivo||{};
 root.append(stats([['Aspirantes congelados',(j.aspirantes||[]).length],['Observaciones',o.observaciones],['Liquidadas',o.liquidadas_conciliadas],['Informes',m.informes],['Observación',o.vigente_efectivo?'Habilitada':'No vigente'],['Reevaluación',m.vigente_efectivo?'Habilitada':'No vigente']]));
 root.append(el('p','Modelos experimentales. No se sustituyen los pronósticos actuales ni se demuestra rentabilidad. Último backtesting semanal guardado: '+mexDate(r.evaluated_at)+'. Puede diferir del catálogo de datos actual.','notice'));
 root.append(panel('Aspirantes prospectivos congelados',table((j.aspirantes||[]).map(c=>({liga:leagueNames[c.league_id]||c.league_id,mercado:c.mercado,modelo:c.model,estado:c.estado,mejora_test_pct:c.evidencia?.mejora_ll_geo_test_pct,congelado:mexDate(c.frozen_at)})),['liga','mercado','modelo','estado','mejora_test_pct','congelado'])));
 root.append(panel('Último selector retrospectivo guardado',table((r.matriz||[]).map(c=>({liga:leagueNames[c.league_id]||c.league_id,mercado:c.mercado,modelo:c.lider_validacion,decision:c.decision,validacion:c.validacion,test:c.test})),['liga','mercado','modelo','decision','validacion','test'])));
 root.append(panel('Cobertura por liga · último informe',table((r.bloques||[]).map(b=>({...b,liga:leagueNames[b.league_id]||b.league_id})),['liga','n','ajuste','validacion','test','embargo','muestra_ok'])));
 root.append(panel('Comparación prospectiva · último informe',table((p.comparaciones||[]).map(b=>({...b,liga:leagueNames[b.league_id]||b.league_id})),['liga','mercado','model','baseline','n','semanas','mejora_ll_pct','ic95_aprox_inferior','ic95_aprox_superior','decision'])));
 root.append(el('p','Vigencia observación: '+mexDate(o.valid_until)+' · Próximo informe no antes de: '+mexDate(m.next_due_no_antes_de)+'. Sin promoción automática.','muted'));audit(root,j);
}

function renderHome(root,j){
 const day=Array.isArray(j.day?.fixtures)?j.day.fixtures.filter(isProductionFixture).map(r=>match(r)).filter(m=>m.home&&m.away):null;
 const bots=j.studio?.estado==='OK_BOT_STUDIO'&&Array.isArray(j.studio.bots)?j.studio.bots:null;
 const alerts=j.alerts?.scope==='TELEGRAM'&&Array.isArray(j.alerts.rows)?j.alerts.rows:null;
 const sent=alerts?new Set(alerts.filter(r=>r.telegram?.draft_id!=null&&dateMX(r.telegram.sent_at)===today()).map(r=>r.telegram.draft_id)).size:null;
 const action=(label,id)=>{const b=el('button',label,'btn secondary neon-link');b.type='button';b.onclick=()=>select(id);return b};
 const heading=(name,button)=>{const h=el('div',undefined,'neon-heading');h.append(el('h3',name));if(button)h.append(button);return h};
 const hero=el('section',undefined,'neon-intro');hero.append(el('small','FOOTBALL QUANT INTELLIGENCE','neon-eyebrow'),el('h2','Tu centro de juego'),el('p','Partidos, modelos y seguimiento en un solo lugar.','muted'));
 const grid=el('div',undefined,'neon-kpis');
 for(const [symbol,label,value,id] of [['◈','Ligas activas',Object.keys(PRODUCTION_LEAGUES).length,'v22leagues'],['⌘','Bots activos',bots?bots.filter(b=>!b.paused).length:null,'bots'],['◉','Alertas hoy*',sent,'telegram']]){
 const b=el('button',undefined,'neon-kpi');b.type='button';b.append(el('span',symbol,'neon-kpi-icon'),el('small',label),el('strong',value==null?'—':String(value)));b.onclick=()=>select(id);grid.append(b)}
 hero.append(grid,el('small','*Alertas enviadas hoy presentes en el historial consultado.','muted'));root.append(hero);
 if(j.errores?.length)root.append(el('p','Consulta parcial: '+j.errores.join(', ')+'. Actualiza para reintentar.','notice warn'));
 const matches=el('section',undefined,'neon-section');matches.append(heading('Partidos de hoy',action('Ver todos →','day')));
 const upcoming=day?.filter(m=>m.status==='NS'&&Number.isFinite(Date.parse(m.kickoff))).sort((a,b)=>Date.parse(a.kickoff)-Date.parse(b.kickoff))||[];
 const display=(upcoming.length?upcoming:day||[]).slice(0,3);
 if(!display.length)matches.append(el('p',day?'No hay encuentros en las ligas activas para hoy.':'Calendario no disponible.','notice'));
 const owner=session,ticket=serial;
 for(const m of display){const c=el('article',undefined,'neon-match');c.append(proMatchHeader(m));const info=el('div',undefined,'neon-mini-metrics');info.append(el('small','Probabilidad, cuota y EV en la tarjeta del encuentro.','muted'));c.append(info,fixtureAnalysis(m));matches.append(c);
 if(m.status==='NS')void (async()=>{try{
 const z=await rpc(owner,'betags_v18c_read_fixture_card',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff},AbortSignal.timeout(20000));
 if(session!==owner||serial!==ticket||!info.isConnected)return;
 if(z?.estado!=='OK_TARJETA'||z.version!=='BETAGS_V18C'||z.external_calls!==0||String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||!Array.isArray(z.cuotas))return;
 const valid=a=>Array.isArray(a)&&a.length===7&&a.every(isProb)&&Math.abs(a[0]+a[1]+a[2]-1)<1e-6&&Math.abs(a[3]+a[4]-1)<1e-6&&Math.abs(a[5]+a[6]-1)<1e-6;
 const g=(z.prediction?.modelos||[]).find(x=>x.modelo==='GEO'&&x.estado==='REGISTRADO'&&valid(x.probabilidades));const v=z.geo_preview;const p=g?.probabilidades||(!z.prediction&&v?.estado==='PREVIA_NO_REGISTRADA'&&v.modelo==='GEO'&&v.version==='GEO_V1_PREVIA'&&valid(v.probabilidades)?v.probabilidades:null);
 if(!p){info.replaceChildren(el('small','Pronóstico GEO aún no disponible.','muted'));return}
 const quotes=z.cuotas.filter(q=>q&&Number.isSafeInteger(q.bookmaker_id)&&typeof q.bookmaker_name==='string'&&Number.isFinite(q.odds)&&q.odds>1&&q.odds<=1000&&cardSelections.some(x=>x[0]===q.market&&x[1]===q.selection));
 const q=proBookQuote(quotes,proDefaultBook(quotes),'1X2','LOCAL');const val=proMarketValues(p[0],q);
 const strip=el('div',undefined,'neon-metrics-grid');for(const [label,value] of [['Local',percent(val.p)],['Cuota',dec(val.odds)],['EV',val.ev==null?'—':(val.ev>0?'+':'')+(val.ev*100).toFixed(1)+'%'],['Confianza',v24ConfidenceText(v24ConfidenceEntry(z.confianzas,'1X2','GEO','GEO'))]]){const d=el('div');d.append(el('small',label),el('b',value,label==='EV'&&val.ev!=null?(val.ev>0?'good':val.ev<0?'pro-negative':''):''));strip.append(d)}
 info.replaceChildren(el('small','Victoria local · GEO '+(g?'registrado':'previa')+(q?' · '+q.bookmaker_name+(proQuoteFresh(z)?' · mejor cuota reciente':' · mejor cuota archivada'):' · sin cuota'),'muted'),strip);
 }catch{if(session===owner&&serial===ticket&&info.isConnected)info.replaceChildren(el('small','Consulta el detalle para revisar los datos.','muted'))}})();}
 root.append(matches);
 const bs=el('section',undefined,'neon-section');bs.append(heading('Mis bots',action('Gestionar →','bots')));const tiles=el('div',undefined,'neon-bots');
 for(const b of (bots||[]).slice().sort((a,b)=>Number(a.paused)-Number(b.paused)).slice(0,3)){const c=el('div',undefined,'neon-bot'),cfg=b.config||{};c.append(el('span','⌘','neon-kpi-icon'),el('strong',cfg.name||'Bot'),el('small',({OU25:'Goles 2.5',BTTS:'Ambos marcan','1X2':'Resultado final'})[cfg.market]||cfg.market||'Mercado no informado'),el('small',b.paused?'● Pausado':'● Activo',b.paused?'warn':'good'));tiles.append(c)}if(!tiles.childElementCount)tiles.append(el('p',bots?'No hay bots registrados.':'Bots no disponibles.','muted'));bs.append(tiles);root.append(bs);
 const shortcuts=el('div',undefined,'neon-shortcuts');shortcuts.append(action('Escáner de coincidencias','scanner'),action('Mi bitácora','personal'),action('Alertas Telegram','telegram'));root.append(shortcuts);
 const adv=el('details',undefined,'technical-details');adv.append(el('summary','Herramientas avanzadas'),action('Modelos y backtesting','v22models'),action('Estado del sistema','continuity'),action('Catálogo de ligas','v22leagues'));if(session?.access?.admin){const b=el('button','Administrar usuarios','btn secondary');b.type='button';b.onclick=()=>v25OpenAdmin();adv.append(b)}root.append(adv);
}
function renderOps(root,j){const o=j.summary;root.append(stats([['Listos para nuevo pronóstico',o.ready],['Temporadas',o.seasons],['Liquidados',o.settled],['Encuentros almacenados',o.fixtures],['Próximos 48 h',o.upcoming],['Capturas de cuotas',o.snapshots],['Pronósticos totales',o.predictions],['Partidos CSV',o.csv_matches]]));root.append(el('p','Listos = candidatos nuevos con datos suficientes, no estado de ejecución del director. Esta consulta no certifica que cron, Telegram o la IA estén activos.','notice'));const b=el('div');b.append(stats([['Intentos de API hoy',o.attempts_today],['Límite local',o.local_daily_limit],['Saldo local',o.local_remaining],['Reserva resultados',o.result_reserve]]));root.append(panel('Presupuesto informado por Supabase',b));if(o.calendar_latest)root.append(el('p','Última captura de calendario: '+mexDate(o.calendar_latest)+' · México centro','notice'));if(Array.isArray(j.reasons))root.append(panel('Motivos del estado de candidatos',table(j.reasons)));if(Array.isArray(j.candidates))root.append(panel('Candidatos devueltos ('+j.candidates.length+')',table(j.candidates,['home_team','away_team','league_name','kickoff','estado','captura_disponible'])));const d=el('details');d.append(el('summary','Todos los campos del resumen'),table([o]));root.append(panel('Detalle operativo',d))}
function team(v){return typeof v==='string'?v:typeof v?.name==='string'?v.name:null}
// Calendar presentation only: preserve raw provider status in r and exported JSON.
function calendarStatus(raw,kickoff,now){if(raw!=='NS')return raw;const k=typeof kickoff==='string'&&/T.*(?:Z|[+-]\d{2}:\d{2})$/.test(kickoff)?Date.parse(kickoff):NaN;if(!Number.isFinite(k))return 'NS_UNKNOWN';return k<=now?'NS_PAST':'NS'}
function match(r,now=Date.now()){const home=team(r.home_team)??team(r.teams?.home),away=team(r.away_team)??team(r.teams?.away);const st=r.status;return {r,home,away,league:typeof r.league_name==='string'?r.league_name:(r.league?.name||leagueNames[r.league_id]||(r.league_id!=null?'Liga '+r.league_id:'Liga no informada')),country:r.country||r.league?.country||'',kickoff:r.kickoff||r.fixture?.date,status:calendarStatus(typeof st==='string'?st:(st?.short||r.fixture?.status?.short||'—'),r.kickoff||r.fixture?.date,now),id:r.fixture_id??r.fixture?.id,hg:r.hg??r.goals_home??r.home_goals??r.goals?.home??null,ag:r.ag??r.goals_away??r.away_goals??r.goals?.away??null}}
const statusNames={NS:'Por iniciar',NS_PAST:'Hora superada · estado pendiente',NS_UNKNOWN:'Inicio sin fecha válida',FT:'Finalizado',AET:'Tras prórroga',PEN:'Penales',PST:'Aplazado',CANC:'Cancelado',1:'',HT:'Descanso','1H':'Primer tiempo','2H':'Segundo tiempo',TBD:'Hora por definir',LIVE:'En juego',SUSP:'Suspendido',ABD:'Abandonado'};
function durationMinutes(v){if(typeof v!=='number'||!Number.isFinite(v)||v<0)return 'No disponible';const n=Math.floor(v),d=Math.floor(n/1440),h=Math.floor(n%1440/60),m=n%60;if(d)return d+' d '+h+' h';if(h)return h+' h '+m+' min';return n===0?'Menos de 1 min':n+' min'}
function teamIdentity(name,raw,id){
 const w=el('span',undefined,'teamidentity'),initials=String(name||'?').split(/\s+/).filter(Boolean).slice(0,2).map(x=>x[0]).join('').toUpperCase(),badge=el('span',initials,'teamcrest');
 badge.setAttribute('aria-hidden','true');
 const n=Number(id),url='https://media.api-sports.io/football/teams/'+n+'.png';
 if(Number.isSafeInteger(n)&&n>0&&(raw==null||raw===''||raw===url)){
 const img=el('img');img.alt='';img.loading='lazy';img.decoding='async';img.referrerPolicy='no-referrer';
 img.onload=()=>badge.classList.add('crest-loaded');
 img.onerror=()=>{badge.replaceChildren(initials);badge.classList.remove('crest-loaded');badge.title='Escudo no disponible';};
 badge.replaceChildren(img);img.src=url;
 }
 w.append(badge,el('strong',name));return w;
}
function gfStats(s){const w=el('div',undefined,'fixture-statgrid');for(const [name,pj,gf,gc] of [['Local',s.home_pj,s.home_gf,s.home_gc],['Visitante',s.away_pj,s.away_gf,s.away_gc]]){const b=el('div',undefined,'fixture-statbox');b.append(el('strong',name));for(const [k,v] of [['Partidos',Number.isInteger(pj)?pj:'—'],['GF',dec(gf)],['GC',dec(gc)]]){const r=el('div');r.append(el('span',k,'muted'),el('b',v));b.append(r)}w.append(b)}return w}
function coverageMatches(row,filter){if(!filter)return true;if(!row)return false;switch(filter){case 'model':return row.has_model===true;case 'quotes':return row.has_quotes===true;case 'both':return row.has_model===true&&row.has_quotes===true;case 'fresh':return row.fresh===true;case 'capture':return row.has_capture===true;default:return false}}
function coverageText(row){if(!row)return 'Disponibilidad sin comprobar';return (row.has_model?'Modelo registrado':'Sin modelo conciliado')+' · '+(row.fresh?'Cuotas vigentes al consultar':row.has_quotes?'Cuotas almacenadas':row.has_capture?'Captura sin cuotas admitidas':'Sin captura')+(row.has_stats?' · GF/GC registrados':'')}
function fixtureCardInfo(m){const d=el('details');const rows=[['País',m.country],['Jornada',m.r.round],['Estadio',m.r.stadium],['Ciudad',m.r.city],['Temporada',m.r.season],['Inicio',mexDate(m.kickoff)],['Actualización calendario',mexDate(m.r.updated_at)],['ID del encuentro',m.id]];const info=el('dl',undefined,'fixture-info');for(const [k,v] of rows){info.append(el('dt',k),el('dd',v==null||v===''?'No informado':String(v)))}const audit=el('details');audit.append(el('summary','Auditoría técnica · JSON'),el('pre',JSON.stringify(m.r,null,2)));d.append(el('summary','Información del partido'),info,audit);return d}
const cardSelections=[['1X2','LOCAL','Local'],['1X2','EMPATE','Empate'],['1X2','VISITANTE','Visitante'],['OU25','OVER_25','Over 2.5'],['OU25','UNDER_25','Under 2.5'],['BTTS','BTTS_SI','BTTS Sí'],['BTTS','BTTS_NO','BTTS No']];

function proMatchHeader(m,large=false){
 const hero=el('div',undefined,large?'pro-match-hero large':'pro-match-hero');
 const meta=el('div',undefined,'pro-match-meta');meta.append(el('span',m.league),el('span',statusNames[m.status]||m.status));hero.append(meta);
 const teams=el('div',undefined,'pro-match-teams');
 for(const side of ['home','away']){
 if(side==='away'){const center=el('div',undefined,'pro-match-center');center.append(el('strong',Number.isInteger(m.hg)&&Number.isInteger(m.ag)?m.hg+' : '+m.ag:'VS'),el('small',mexTime(m.kickoff)));teams.append(center);}
 const r=m.r,w=el('div',undefined,'pro-match-team');w.append(teamIdentity(m[side],r[side+'_logo']??r.teams?.[side]?.logo,r[side+'_id']??r.teams?.[side]?.id));teams.append(w);
 }
 hero.append(teams);if(large)hero.append(el('p',mexDate(m.kickoff),'pro-match-date'));return hero;
}
function proMarketValues(pr,q){
 const p=isProb(pr)?pr:null,odds=q&&typeof q.odds==='number'&&Number.isFinite(q.odds)&&q.odds>1&&q.odds<=1000?q.odds:null;
 return {p,odds,fair:p!==null&&p>0?1/p:null,ev:p!==null&&odds!==null?p*odds-1:null};
}
function proQuoteFresh(j,now=Date.now()){
 const source=Date.parse(j.captura?.provider_updated_at),capture=Date.parse(j.captura?.captured_at),evaluated=Date.parse(j.evaluado_en),kick=Date.parse(j.kickoff);
 return j.cuotas_estado==='VIGENTE_TEMPORAL'&&j.estado_proveedor==='NS'&&[source,capture,evaluated,kick].every(Number.isFinite)&&source<=capture&&capture<=evaluated&&evaluated<=now&&now-source<=3600000&&now<kick-900000;
}
function proDraft(m,j,models,model,market,key,q,now=Date.now()){
 const idx=cardSelections.findIndex(x=>x[0]===market&&x[1]===key),p=model?.probabilidades?.[idx],evalAt=Date.parse(j.evaluado_en),recorded=Date.parse(model?.registrado_en),kick=Date.parse(m.kickoff);
 if(!isProductionFixture(m.r)||idx<0||!isProb(p)||model?.estado!=='REGISTRADO'||!models.includes(model)||!Number.isSafeInteger(j.prediction?.prediction_id)||j.prediction.prediction_id<=0||String(j.fixture_id)!==String(m.id)||Date.parse(j.kickoff)!==kick||j.estado_proveedor!=='NS'||![evalAt,recorded,kick].every(Number.isFinite)||recorded>now||evalAt>now||now-evalAt>300000||now>=kick-300000)return null;
 const validQuote=proQuoteFresh(j,now)&&q&&q.market===market&&q.selection===key&&proMarketValues(p,q).odds!==null?q:null;
 return {row:{id:j.prediction.prediction_id,fixture_id:Number(m.id),league_id:Number(m.r.league_id??m.r.league?.id),home_team:m.home,away_team:m.away,kickoff:m.kickoff,confianzas:j.confianzas},models,choice:{model:model.modelo,market,selection:key,odds:validQuote?.odds??null,book:validQuote?.bookmaker_name??null,quoteAt:validQuote?j.captura.provider_updated_at:null}};
}

function v27Geo10Panel(m,j,dialog){
 const body=el('div'),btn=el('button','Calcular GEO10','btn secondary'),out=el('div');btn.type='button';body.append(el('p','Solo los últimos 10 partidos en casa del local y los últimos 10 fuera del visitante, temporada actual. Sin respaldo de otras temporadas.','muted'),btn,out);
 btn.onclick=async()=>{const s=session,ticket=serial;if(!s||!dialog.open)return;btn.disabled=true;out.replaceChildren(el('p','Calculando GEO10…','notice'));try{const z=await rpc(s,'betags_v27_read_geo10',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff},AbortSignal.timeout(20000));if(session!==s||serial!==ticket||!dialog.open||!out.isConnected)return;
 if(z?.estado!=='PREVIA_EXPERIMENTAL'){out.replaceChildren(el('p',String(z?.estado||'NO_DISPONIBLE').replaceAll('_',' ')+(z?.home_pj!=null?' · Local '+z.home_pj+'/10 · Visitante '+z.away_pj+'/10':''),'notice'));return;}
 const valid=p=>Array.isArray(p)&&p.length===7&&p.every(isProb)&&Math.abs(p[0]+p[1]+p[2]-1)<1e-8&&Math.abs(p[3]+p[4]-1)<1e-8&&Math.abs(p[5]+p[6]-1)<1e-8;
 if(String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||z.home_pj!==10||z.away_pj!==10||z.external_calls!==0||!valid(z.probabilidades)||!valid(z.geo_full?.probabilidades))throw Error('Datos no conciliados');
 const num=x=>Number.isFinite(x)?x.toFixed(3):'—';out.replaceChildren(el('p','Temporada '+z.season+' · 10/10 por condición','notice'),el('p','GF/GC local: '+num(z.home_gf)+' / '+num(z.home_gc)+' · GF/GC visitante: '+num(z.away_gf)+' / '+num(z.away_gc)),el('p','Goles esperados GEO10: '+num(z.lambda_home)+' – '+num(z.lambda_away)),el('p','GEO temporada completa: '+z.home_all_pj+' partidos local / '+z.away_all_pj+' visitante · medias '+num(z.geo_full.lambda_ind_home)+' – '+num(z.geo_full.lambda_ind_away),'muted'),table(cardSelections.map((v,i)=>({mercado:v[2],geo10:(100*z.probabilidades[i]).toFixed(2)+'%',geo_temporada:(100*z.geo_full.probabilidades[i]).toFixed(2)+'%'})),['mercado','geo10','geo_temporada']),el('p','Experimental. No registrado, no usado en AUTO ni bots.','notice'));
 }catch(e){if(session===s&&serial===ticket&&out.isConnected)out.replaceChildren(el('p',e.message||'No disponible','notice error'));}finally{btn.disabled=false;}};return panel('Poisson geométrico GEO10',body);
}
function v27Geo10Coverage(){
 const body=el('div'),btn=el('button','Consultar backtesting GEO10','btn secondary'),out=el('div');btn.type='button';body.append(el('p','Comparación pareada contra GEO de temporada completa; cada equipo debe tener 10 resultados previos en su condición.','muted'),btn,out);
 btn.onclick=async()=>{const s=session,ticket=serial;if(!s)return;btn.disabled=true;out.replaceChildren(el('p','Leyendo resultados guardados…','notice'));try{const j=await rpc(s,'betags_v27_read_geo10_coverage',{},AbortSignal.timeout(20000));if(session!==s||serial!==ticket||!out.isConnected)return;if(j?.estado!=='OK'||j.external_calls!==0||!Array.isArray(j.ligas))throw Error('Datos no conciliados');
 const ls=j.ligas,sel=el('select'),detail=el('div'),label=el('label','Detalle por liga');for(const l of ls){const o=el('option',l.nombre);o.value=String(l.league_id);sel.append(o);}label.append(sel);const draw=()=>{const l=ls.find(x=>String(x.league_id)===sel.value);detail.replaceChildren();if(!l)return;const r=l.backtest;if(!r){detail.append(el('p','Sin histórico admitido para backtesting.'));return;}detail.append(el('p','Temporada '+l.season+' · '+r.paired+' comparables · '+r.different_window+' con ventana diferente · '+r.invalid+' inválidos. '+(r.paired<50?'Muestra insuficiente.':'Exploratorio.')+' '+(l.matches_current_capture?'Captura coincidente.':'Captura anterior.'),'notice'));detail.append(table(r.metrics||[],['model','market','n','brier','logloss']));const names=['Local','Empate','Visitante','Over 2.5','Under 2.5','BTTS Sí','BTTS No'];detail.append(table((r.selections||[]).map(x=>({...x,seleccion:names[x.i-1]})),['model','seleccion','n','brier','logloss','mean_p','actual']));};sel.onchange=draw;
 out.replaceChildren(stats([['Ligas catalogadas',ls.length],['Backtests',ls.filter(x=>x.backtest).length],['Comparables',ls.reduce((a,x)=>a+Number(x.backtest?.paired||0),0)],['Ventana distinta',ls.reduce((a,x)=>a+Number(x.backtest?.different_window||0),0)]]),table(ls.map(l=>({liga:l.nombre,temporada:l.season,estado:l.coverage,historico:l.backtest?.history??l.history,comparables:l.backtest?.paired??null,ventana_distinta:l.backtest?.different_window??null})),['liga','temporada','estado','historico','comparables','ventana_distinta']),label,detail,el('p','Reconstrucción retrospectiva con corte de 30 h; no acredita capturas históricas individuales. Sin promoción automática.','notice'));draw();
 }catch(e){if(session===s&&serial===ticket&&out.isConnected)out.replaceChildren(el('p',e.message||'No disponible','notice error'));}finally{btn.disabled=false;}};return panel('GEO10 · Backtesting por liga',body);
}

function v26BivariatePanel(m,j,dialog){
 const b=el('div'),btn=el('button','Calcular Poisson bivariado','btn secondary'),out=el('div');btn.type='button';b.append(el('p','Modelo experimental · GF/GC local en casa y visitante fuera · solo temporada actual. No se registra ni modifica el modelo automático.','muted'),btn,out);
 btn.onclick=async()=>{const s=session,ticket=serial;if(!s||!dialog.open)return;btn.disabled=true;out.replaceChildren(el('p','Calculando con el histórico almacenado…','notice'));
 try{const z=await rpc(s,'betags_v26_read_bivariate',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff},AbortSignal.timeout(20000));if(session!==s||ticket!==serial||!dialog.open||!out.isConnected)return;
 if(z?.estado!=='PREVIA_EXPERIMENTAL'){out.replaceChildren(el('p',String(z?.estado||'NO_DISPONIBLE').replaceAll('_',' ')+(z?.league_pj!=null?' · Liga: '+z.league_pj+' partidos; local: '+(z.home_pj??0)+'; visitante: '+(z.away_pj??0):''),'notice'));return;}
 if(String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||z.external_calls!==0||!Array.isArray(z.probabilidades)||z.probabilidades.length!==7||!z.probabilidades.every(isProb)||Math.abs(z.probabilidades.slice(0,3).reduce((a,b)=>a+b,0)-1)>1e-8||Math.abs(z.probabilidades[3]+z.probabilidades[4]-1)>1e-8||Math.abs(z.probabilidades[5]+z.probabilidades[6]-1)>1e-8)throw Error('Probabilidades no conciliadas');
 const num=x=>Number.isFinite(x)?x.toFixed(3):'—',p=el('div');
 p.append(el('p','Temporada '+z.season+' · '+z.league_pj+' partidos de liga · '+z.home_pj+' en casa / '+z.away_pj+' fuera','notice'),el('p','Local GF / GC: '+num(z.home_gf)+' / '+num(z.home_gc)+' · Visitante GF / GC: '+num(z.away_gf)+' / '+num(z.away_gc)),el('p','Promedios liga local / visitante: '+num(z.league_avg_home)+' / '+num(z.league_avg_away)),el('p','Ataque / debilidad defensiva local: '+num(z.attack_home)+' / '+num(z.defense_home)+' · visitante: '+num(z.attack_away)+' / '+num(z.defense_away)),el('p','Goles esperados: '+num(z.lambda_home)+' – '+num(z.lambda_away)+' · Dependencia: '+num(z.lambda_shared)+' · Correlación: '+num(z.correlation)),el('p','Muestra dependencia: '+z.covariance_pj+' partidos. Estimación por residuos leave-one-out regularizada hacia cero.','muted'));
 const tab=el('table'),head=el('thead'),hr=el('tr');hr.append(el('th','Mercado'),el('th','Probabilidad'));head.append(hr);tab.append(head);const tb=el('tbody');for(let i=0;i<7;i++){const tr=el('tr');tr.append(el('td',cardSelections[i][2]),el('td',(100*z.probabilidades[i]).toFixed(2)+'%'));tb.append(tr);}tab.append(tb);p.append(tab,el('p','No calibrado ni validado fuera de muestra. No participa en bots ni en la selección AUTO.','notice'));out.replaceChildren(p);
 }catch(e){if(session===s&&ticket===serial&&out.isConnected)out.replaceChildren(el('p',e.message||'No disponible','notice error'));}finally{btn.disabled=false;}
 };return panel('Poisson bivariado · temporada actual',b);
}

const advancedMetricList=[
 ['n','Partidos en muestra',''],
 ['gf','Goles a favor / partido',''],['gc','Goles en contra / partido',''],['attack','Fuerza ofensiva (1 = media de liga)','×'],['defense','Debilidad defensiva (1 = media de liga)','×'],
 ['efficiency','Eficacia de remate (goles / disparos)','%'],['shots','Disparos / partido',''],['sot','Disparos a puerta / partido',''],['shots_conceded','Disparos concedidos / partido',''],
 ['over25','Frecuencia Over 2.5','%'],['under25','Frecuencia Under 2.5','%'],['btts_yes','Frecuencia ambos anotan Sí','%'],['btts_no','Frecuencia ambos anotan No','%'],
 ['elo','Rating Elo (liga)',''],['weighted_form','Forma ponderada (puntos / partido)',''],['rest_days','Días desde último partido',''],
 ['corners','Córners a favor / partido',''],['corners_against','Córners concedidos / partido',''],['yellow','Tarjetas amarillas / partido',''],['red','Tarjetas rojas / partido',''],
 ['gf_ht','Goles a favor 1.ª parte',''],['gc_ht','Goles en contra 1.ª parte',''],['gf_2h','Goles a favor 2.ª parte',''],['gc_2h','Goles en contra 2.ª parte',''],['over05_ht','Frecuencia Over 0.5 1.ª parte','%'],
 ['opponent_adjusted','Rendimiento ajustado por rival (Elo)','pp']
];
const advancedScopes=[['home','Local'],['away','Visitante'],['both','Cada equipo'],['sum','Suma de equipos'],['diff','Local menos visitante'],['avg','Promedio de equipos']];
const advancedOps=[['gte','Mayor o igual (≥)'],['lte','Menor o igual (≤)'],['gt','Mayor que (>)'],['lt','Menor que (<)'],['eq','Igual (=)'],['between','Entre (inclusive)']];
const advancedSymbols={gte:'≥',lte:'≤',gt:'>',lt:'<',eq:'=',between:'entre'};
const advancedLabels=Object.fromEntries(advancedMetricList.map(([k,l])=>[k,l]));
function advancedRuleText(c){
 const fs=Array.isArray(c?.advanced_filters)?c.advanced_filters:[],groups=new Map();
 fs.forEach((r,i)=>{const key=r.group===undefined?'individual_'+i:'or_'+r.group;const label=(advancedLabels[r.metric]||r.metric)+' · '+(Object.fromEntries(advancedScopes)[r.scope]||r.scope)+' '+(advancedSymbols[r.op]||r.op)+' '+r.value+(r.op==='between'?' y '+r.value_max:'');if(!groups.has(key))groups.set(key,[]);groups.get(key).push(label)});
 return groups.size?[...groups.values()].map(a=>a.length>1?'('+a.join(' O ')+')':a[0]).join(' Y '):'Sin filtros estadísticos adicionales';
}
function advancedFilterEditor(c){
 const section=el('details',undefined,'v30-more'),list=el('div'),add=el('button','+ Añadir condición','btn secondary'),entries=[];
 section.append(el('summary','Estadísticas avanzadas (opcional)'),el('p','Las condiciones independientes se combinan con Y. Asigna el mismo número de grupo a las alternativas que quieras combinar con O. Todos los grupos deben cumplirse. Últimos 10 partidos; porcentajes de 0 a 100. Un grupo sin evidencia suficiente queda pendiente.','muted'),list,add);
 add.type='button';const select=(opts,val)=>{const s=el('select');for(const [k,v] of opts){const o=el('option',v);o.value=k;s.append(o)}s.value=val??opts[0][0];return s;};
 function addRow(r={metric:'gf',scope:'home',op:'gte',value:''}){
  if(entries.length>=40)return;
  const row=el('div',undefined,'predcard'),metric=select(advancedMetricList.map(([k,l])=>[k,l]),r.metric),scope=select(advancedScopes,r.scope),op=select(advancedOps,r.op),value=el('input'),max=el('input'),group=el('input'),remove=el('button','Quitar condición','btn secondary'),fg=el('div',undefined,'formgrid');
  for(const input of [value,max]){input.type='number';input.step='any';input.min='-100000';input.max='100000';}
  value.required=true;value.value=r.value??'';max.value=r.value_max??'';group.type='number';group.min='1';group.max='40';group.step='1';group.placeholder='Independiente (Y)';group.value=r.group??'';remove.type='button';
  for(const [label,input] of [['Indicador',metric],['Equipo',scope],['Comparación',op],['Valor / mínimo',value],['Grupo O (opcional)',group]]){const l=el('label',label);l.append(input);fg.append(l);}
  const maxLabel=el('label','Máximo (inclusive)');maxLabel.append(max);fg.append(maxLabel);
  const sync=()=>{maxLabel.hidden=op.value!=='between';max.disabled=op.value!=='between';max.required=op.value==='between';};op.onchange=sync;sync();
  const item={metric,scope,op,value,max,group,row,remove};entries.push(item);row.append(fg,remove);list.append(row);
  remove.onclick=()=>{const i=entries.indexOf(item);if(i>=0)entries.splice(i,1);row.remove();add.disabled=false;};
  add.disabled=entries.length>=40;
 }
 add.onclick=()=>{section.open=true;addRow()};for(const f of Array.isArray(c.advanced_filters)?c.advanced_filters:[])addRow(f);
 section.open=entries.length>0;
 return {section,get:()=>entries.map(r=>({metric:r.metric.value,scope:r.scope.value,op:r.op.value,value:r.value.value===''?null:Number(r.value.value),...(r.op.value==='between'?{value_max:r.max.value===''?null:Number(r.max.value)}:{}),...(r.group.value===''?{}:{group:Number(r.group.value)})})),disable:()=>{add.disabled=true;for(const r of entries)for(const k of ['metric','scope','op','value','max','group','remove'])r[k].disabled=true}};
}
function advancedConditionInvalid(r){return !Number.isFinite(r.value)||Math.abs(r.value)>100000||(r.op==='between'&&(!Number.isFinite(r.value_max)||Math.abs(r.value_max)>100000||r.value_max<r.value))||(r.group!==undefined&&(!Number.isInteger(r.group)||r.group<1||r.group>40));}

function fixtureStatisticsPanel(m,dialog){
 const detail=el('details',undefined,'v30-more'),body=el('div'),retry=el('button','Consultar estadísticas','btn secondary'),controls=el('div',undefined,'formgrid'),windowSelect=el('select'),venueSelect=el('select');let generation=0;
 const add=(s,k,v)=>{const o=el('option',v);o.value=k;s.append(o)};
 for(const [k,v] of [['5','Últimos 5 partidos'],['10','Últimos 10 partidos'],['15','Últimos 15 partidos'],['20','Últimos 20 partidos'],['CURRENT','Temporada actual'],['PREVIOUS','Temporada anterior']])add(windowSelect,k,v);windowSelect.value='10';
 for(const [k,v] of [['ALL','Rendimiento general'],['VENUE','Local en casa / visitante fuera']])add(venueSelect,k,v);
 for(const [label,input] of [['Muestra',windowSelect],['Condición',venueSelect]]){const l=el('label',label);l.append(input);controls.append(l)}
 detail.append(el('summary','Estadísticas comparativas · Local vs visitante'),controls,body);retry.type='button';body.append(retry);
 const basic=[['n','Partidos en muestra',''],['wins','Victorias',''],['draws','Empates',''],['losses','Derrotas',''],['gf_total','Goles a favor (total)',''],['gc_total','Goles en contra (total)',''],['goal_difference','Diferencia de goles',''],['goals_avg','Goles totales / partido',''],['clean_sheets','Porterías imbatidas',''],['failed_score','Sin marcar','']];
 const missing=[['possession','Posesión','%'],['pass_accuracy','Precisión de pases','%'],['shots_inside_box','Disparos dentro del área',''],['shots_outside_box','Disparos fuera del área',''],['xg','xG',''],['xga','xGA','']];
 const coverageKey={shots:'shots',sot:'sot',shots_conceded:'shots_conceded',efficiency:'shots',corners:'corners',corners_against:'corners_against',yellow:'yellow',red:'red',gf_ht:'halftime',gc_ht:'halftime',gf_2h:'halftime',gc_2h:'halftime',over05_ht:'halftime',opponent_adjusted:'opponent_adjusted'};
 async function load(){
  if(!detail.open||!dialog.open||!session)return;
  const owner=session,ticket=serial,n=++generation,w=windowSelect.value,v=venueSelect.value;body.replaceChildren(el('p','Calculando la muestra seleccionada…','muted'));
  try{
   const z=await rpc(owner,'betags_v52_read_window_stats',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff,p_window:w,p_venue:v},AbortSignal.timeout(12000));
   if(owner!==session||ticket!==serial||n!==generation||!dialog.open||!detail.isConnected)return;
   if(z?.estado!=='OK_WINDOW_STATS'||z.version!=='BETAGS_V52_STATS'||z.external_calls!==0||String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||z.window!==w||z.venue!==v||!z.home||!z.away)throw Error('Estadísticas no conciliadas');
   const tab=el('table'),thead=el('thead'),hr=el('tr'),tb=el('tbody');hr.append(el('th','Indicador'),el('th','Local'),el('th','Visitante'));thead.append(hr);tab.append(thead,tb);
   const countKeys=new Set(['n','wins','draws','losses','gf_total','gc_total','goal_difference','clean_sheets','failed_score','elo']);
   const format=(o,k,suffix)=>{const x=o[k],sample=coverageKey[k]?o.samples?.[coverageKey[k]]:null;const value=typeof x==='number'&&Number.isFinite(x)?x.toFixed(countKeys.has(k)?0:2)+(suffix?' '+suffix:''):'Sin datos';return value+(Number.isFinite(sample)?' ('+sample+'/'+o.n+')':'')};
   for(const [k,label,unit] of [...basic,...advancedMetricList.filter(x=>x[0]!=='n'),...missing]){const tr=el('tr');tr.append(el('td',label),el('td',format(z.home,k,unit)),el('td',format(z.away,k,unit)));tb.append(tr);}
   const scroll=el('div');scroll.style.overflowX='auto';scroll.append(tab);
   const dates=o=>o.first_match?mexDate(o.first_match)+' — '+mexDate(o.last_match):'Sin muestra';
   body.replaceChildren(el('p',z.retro?'Reconstrucción retrospectiva: resultados anteriores al corte; la captura pudo ocurrir después.':'Datos conocidos al corte operativo.','notice'),
    el('small','Corte: '+mexDate(z.cutoff)+(z.target_season?' · Temporada '+z.target_season:'')+' · Mínimo de 5 observaciones para promedios; cobertura indicada entre paréntesis. Elo y descanso consideran la última observación de la liga antes del corte.','muted'),
    el('small','Local: '+dates(z.home)+' | Visitante: '+dates(z.away),'muted'),el('small','Fuente: API-Football archivado; Elo derivado. Última captura avanzada: local '+(z.home.last_stats?mexDate(z.home.last_stats):'sin datos')+' · visitante '+(z.away.last_stats?mexDate(z.away.last_stats):'sin datos')+'.','muted'),scroll,retry);
   retry.textContent='Actualizar estadísticas';
  }catch(e){if(owner===session&&ticket===serial&&n===generation&&dialog.open&&detail.isConnected)body.replaceChildren(el('p',e.message||'No disponible','notice warn'),retry)}
 }
 retry.onclick=()=>load();windowSelect.onchange=venueSelect.onchange=()=>void load();detail.addEventListener('toggle',()=>{if(detail.open)void load();else generation++});return {detail,load};
}

const v51Names={'1X2':'Resultado 1X2','DC':'Doble oportunidad','DNB':'Empate no acción','OU':'Total de goles','GOAL_LINE':'Línea de goles asiática','HOME_TOTAL':'Goles del local','AWAY_TOTAL':'Goles del visitante','AH':'Hándicap asiático (línea local)','EH':'Hándicap europeo (línea local)','EXACT':'Marcador exacto','BTTS':'Ambos anotan','RESULT_BTTS':'Resultado y ambos anotan','RESULT_OU':'Resultado y total','BTTS_OU':'Ambos anotan y total','WIN_NIL':'Gana sin recibir gol','HOME_SCORE':'Local marca','AWAY_SCORE':'Visitante marca','ODD_EVEN':'Goles pares/impares','TOTAL_EXACT':'Goles exactos totales','HOME_EXACT':'Goles exactos local','AWAY_EXACT':'Goles exactos visitante','MARGIN':'Margen de victoria'};
function v51Selection(r){
 const labels={HOME:'Local',DRAW:'Empate',AWAY:'Visitante',YES:'Sí',NO:'No',OVER:'Over',UNDER:'Under',ODD:'Impar',EVEN:'Par',EXACT:'Exacto',HOME_PLUS:'Local por al menos',AWAY_PLUS:'Visitante por al menos'};
 const sel=String(r.selection).split('/').map(s=>labels[s]||s).join(' / '),n=Number(r.line);
 if(['AH','EH'].includes(r.market))return sel+' · ajuste local '+(n>0?'+':'')+n;
 if(['OU','GOAL_LINE','HOME_TOTAL','AWAY_TOTAL','RESULT_OU','BTTS_OU','TOTAL_EXACT','HOME_EXACT','AWAY_EXACT'].includes(r.market)||(r.market==='MARGIN'&&r.selection!=='DRAW'))return sel+' '+n;
 return sel;
}
function v51Pct(x){return typeof x==='number'&&Number.isFinite(x)?(x*100).toFixed(1)+'%':'—';}
function v51Num(x){return typeof x==='number'&&Number.isFinite(x)?x.toFixed(2):'—';}
function v51Gain(r){return Number.isFinite(r.p_win)&&Number.isFinite(r.p_half_win)?r.p_win+r.p_half_win:null;}
function v51Return(r){return Number.isFinite(r.p_push)?r.p_push:null;}
function goalMarketsPanel(m,dialog){
 const detail=el('details',undefined,'v30-more'),body=el('div'),button=el('button','Consultar mercados','btn secondary');let seq=0,data=null;
 button.type='button';detail.append(el('summary','Mercados ampliados · goles y resultado'),body);body.append(button);
 function render(z){
  const header=el('div'),f=el('select'),mode=el('select'),results=el('div'),catalog=el('details',undefined,'v30-more'),catBody=el('div');
  const note=z.model_status==='GEO_REGISTRADO'?'Poisson geométrico registrado':z.model_status==='GEO_PREVIA'?'Previa GEO, no registrada':'Modelo no disponible';
  header.append(el('strong',note),el('p','Mercados en validación estadística independiente. No generan alertas ni se habilitan en bots desde esta pantalla. Sin confianza calibrada por estas líneas.','notice'));
  if(z.captured_at)header.append(el('small','Cuotas prepartido: '+mexDate(z.captured_at)+' · proveedor '+mexDate(z.provider_updated_at)+' · '+({CAPTURADA:'Capturada',ANTIGUA:'Antigua',HISTORICA:'Histórica'}[z.odds_status]||z.odds_status),'muted'));
  else header.append(el('small','Sin captura prepartido conciliada para este horario.','muted'));
  const opts=[...new Set(z.markets.map(r=>r.market))].sort((a,b)=>(v51Names[a]||a).localeCompare(v51Names[b]||b,'es'));
  for(const k of opts){const opt=el('option',v51Names[k]||k);opt.value=k;f.append(opt)}
  if(opts.includes('OU'))f.value='OU';
  for(const [k,l] of [['all','Todas las selecciones'],['quoted','Con cuota capturada']]){const opt=el('option',l);opt.value=k;mode.append(opt)}
  const fg=el('div',undefined,'formgrid');for(const [label,input] of [['Familia de mercado',f],['Disponibilidad',mode]]){const l=el('label',label);l.append(input);fg.append(l)}
  function update(){
   const rows=z.markets.filter(r=>r.market===f.value&&(mode.value!=='quoted'||Number.isFinite(r.odds)));
   results.replaceChildren();
   if(['AH','EH'].includes(f.value))results.append(el('p','La línea se aplica al marcador local; cuota del proveedor sin normalizar por convención de signo pendiente de verificar.','notice warn'));
   if(f.value==='DNB'||f.value==='MARGIN')results.append(el('p','Probabilidades calculadas. Etiquetas de cuota no conciliadas; se muestran sin EV.','muted'));
   if(!rows.length){results.append(el('p','No hay selecciones en este filtro.','muted'));return}
   for(const r of rows){
    const card=el('div',undefined,'predcard'),top=el('div'),values=el('div',undefined,'formgrid');
    top.append(el('strong',v51Selection(r)),el('small',r.bookmaker_name?' · '+r.bookmaker_name:' · Sin cuota','muted'));
    for(const [label,value] of [['Prob. de ganancia',v51Pct(v51Gain(r))],['Ganancia completa',v51Pct(r.p_win)],['Media ganancia',v51Pct(r.p_half_win)],['Devolución completa',v51Pct(v51Return(r))],['Media pérdida',v51Pct(r.p_half_loss)],['Pérdida completa',v51Pct(r.p_loss)],['Cuota justa',v51Num(r.fair_odds)],['Mejor cuota',v51Num(r.odds)],['EV teórico',v51Pct(r.ev)],['Implícita / sin margen',v51Pct(r.implied_probability)+' / '+v51Pct(r.no_vig_probability)]]){
     const c=el('div');c.append(el('small',label,'muted'),el('strong',value));values.append(c);
    }
    card.append(top,values);results.append(card);
   }
  }
  f.onchange=mode.onchange=update;
  catalog.append(el('summary','Catálogo capturado · '+z.catalog.length+' mercados del proveedor'),catBody);
  for(const c of z.catalog){const row=el('div',undefined,'predcard');row.append(el('strong',c.name||'Mercado '+c.provider_market_id),el('small',c.bookmakers+' casas · '+c.selections+' selecciones · '+(c.mapped_quotes>0?'Cuotas normalizadas: '+c.mapped_quotes:'Sin normalización validada'),'muted'));catBody.append(row)}
  body.replaceChildren(header,fg,results,catalog,button);button.textContent='Actualizar mercados';update();
 }
 async function load(){
  if(!detail.open||!dialog.open||!session)return;
  const owner=session,ticket=serial,n=++seq;button.disabled=true;body.replaceChildren(el('p','Calculando probabilidades y conciliando cuotas archivadas…','muted'));
  try{
   const z=await rpc(owner,'betags_v51_read_goal_markets',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff},AbortSignal.timeout(25000));
   if(owner!==session||ticket!==serial||n!==seq||!dialog.open||!detail.isConnected)return;
   if(z?.estado!=='OK_MARKETS'||z.version!=='BETAGS_V51_GEO_FT'||z.external_calls!==0||String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||!Array.isArray(z.markets)||!Array.isArray(z.catalog))throw Error('No se pudieron conciliar los mercados');
   data=z;render(data);
  }catch(e){if(owner===session&&ticket===serial&&n===seq&&dialog.open&&detail.isConnected)body.replaceChildren(el('p',e.message||'Mercados no disponibles','notice warn'),button);}
  finally{if(n===seq)button.disabled=false}
 }
 button.onclick=()=>void load();detail.addEventListener('toggle',()=>{if(detail.open)void load();else seq++});dialog.addEventListener('close',()=>{seq++;data=null;button.disabled=false;body.replaceChildren(button)});return {detail,load};
}


function periodMarketsPanel(m,dialog){
 const detail=el('details',undefined,'v30-more'),body=el('div'),retry=el('button','Consultar mercados por tiempos','btn secondary');let seq=0;retry.type='button';detail.append(el('summary','Mercados por tiempos · 1.ª, 2.ª y descanso/final'),body);body.append(retry);
 async function load(){
  if(!detail.open||!dialog.open||!session)return;
  const owner=session,ticket=serial,n=++seq;body.replaceChildren(el('p','Calculando modelos independientes por mitad…','muted'));retry.disabled=true;
  try{
   const z=await rpc(owner,'betags_v52_read_period_markets',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff},AbortSignal.timeout(25000));
   if(owner!==session||ticket!==serial||n!==seq||!dialog.open||!detail.isConnected)return;
   if(z?.estado!=='OK_PERIOD_MARKETS'||z.version!=='BETAGS_V52_PERIOD_GEO'||z.external_calls!==0||String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||!Array.isArray(z.markets))throw Error('Mercados por tiempos no conciliados');
   const p=el('select'),f=el('select'),out=el('div'),controls=el('div',undefined,'formgrid');const add=(s,k,v)=>{const o=el('option',v);o.value=k;s.append(o)};
   for(const [k,v] of [['1H','Primera mitad'],['2H','Segunda mitad'],['HTFT','Descanso / final']])add(p,k,v);
   function update(){const current=f.value,keys=[...new Set(z.markets.filter(r=>r.period===p.value).map(r=>r.market))];f.replaceChildren();for(const k of keys)add(f,k,k==='HTFT'?'Descanso / final':(v51Names[k]||k));if(keys.includes(current))f.value=current;else if(keys.includes('1X2'))f.value='1X2';show()}
   function show(){out.replaceChildren();const rows=z.markets.filter(r=>r.period===p.value&&r.market===f.value);if(!rows.length){out.append(el('p','Sin selecciones','muted'));return}
    if(['AH','EH'].includes(f.value))out.append(el('p','Línea canónica aplicada al local. No se asocia cuota con signo ambiguo.','notice warn'));
    out.append(table(rows.map(r=>({seleccion:v51Selection(r),ganancia:v51Pct(v51Gain(r)),media_ganancia:v51Pct(r.p_half_win),devolucion:v51Pct(r.p_push),media_perdida:v51Pct(r.p_half_loss),perdida:v51Pct(r.p_loss),cuota_justa:v51Num(r.fair_odds),cuota:v51Num(r.odds),casa:r.bookmaker_name||'Sin cuota',ev:v51Pct(r.ev)})),['seleccion','ganancia','media_ganancia','devolucion','media_perdida','perdida','cuota_justa','cuota','casa','ev']))}
   for(const [label,input] of [['Tiempo',p],['Familia',f]]){const l=el('label',label);l.append(input);controls.append(l)}
   p.onchange=update;f.onchange=show;
   body.replaceChildren(el('p',z.model_status==='SIN_MUESTRA'?'Muestra por mitades insuficiente.':z.retro?'Reconstrucción histórica por mitades; no es pronóstico previo registrado.':'Previa por mitades; no es pronóstico congelado.','notice warn'),
   el('small','Últimos 10 por sede. Descanso/final supone incrementos independientes de ambas mitades. Muestra válida: local '+(z.home_sample??0)+' · visitante '+(z.away_sample??0)+'. Corte '+mexDate(z.cutoff)+'. Sin confianza calibrada ni alertas automáticas. Cuota y modelo pueden tener cortes distintos; EV ilustrativo, no simulación estricta.','muted'),
   stats([['λ local 1H',v51Num(z.lh1)],['λ visitante 1H',v51Num(z.la1)],['λ local 2H',v51Num(z.lh2)],['λ visitante 2H',v51Num(z.la2)]]),
   el('small',z.snap_at?'Cuotas originales capturadas: '+mexDate(z.snap_at)+' · fuente '+mexDate(z.provider_at):'Sin captura conciliada.','muted'),controls,out,retry);update();
  }catch(e){if(owner===session&&ticket===serial&&n===seq&&dialog.open&&detail.isConnected)body.replaceChildren(el('p',e.message||'Mercados no disponibles','notice warn'),retry)}finally{if(n===seq)retry.disabled=false}
 }
 retry.onclick=()=>void load();detail.addEventListener('toggle',()=>{if(detail.open)void load();else seq++});dialog.addEventListener('close',()=>{seq++;retry.disabled=false;body.replaceChildren(retry)});return {detail,load};
}

function fixtureAnalysis(m){
 const wrap=el('div'),button=el('button','Ver análisis del partido ›','btn pro-open'),d=el('dialog',undefined,'pro-match-dialog'),body=el('div',undefined,'pro-match-modal'),top=el('div',undefined,'pro-modal-top'),close=el('button','Cerrar','btn secondary'),refresh=el('button','Actualizar datos','btn secondary'),out=el('div',undefined,'pro-match-data');
 button.type=close.type=refresh.type='button';d.setAttribute('aria-label','Análisis de '+m.home+' contra '+m.away);
 const actions=el('div',undefined,'pro-modal-actions');actions.append(refresh,close);top.append(el('strong','BETAGS · ANÁLISIS DEL PARTIDO'),actions);const advancedStats=fixtureStatisticsPanel(m,d),goalMarkets=goalMarketsPanel(m,d),periodMarkets=periodMarketsPanel(m,d);body.append(top,proMatchHeader(m,true),advancedStats.detail,out,goalMarkets.detail,periodMarkets.detail,fixtureCardInfo(m));d.append(body);wrap.append(button,d);
 let seq=0;close.onclick=()=>{seq++;d.close()};d.addEventListener('close',()=>{seq++;if(button.isConnected)button.focus({preventScroll:true})});
 async function load(){
 if(!session||!Number.isSafeInteger(Number(m.id))||Number(m.id)<=0||!Number.isFinite(Date.parse(m.kickoff)))return;
 const s=session,ticket=serial,n=++seq;refresh.disabled=true;out.replaceChildren(el('p','Consultando modelos y cuotas…','notice'));
 try{const j=await rpc(s,'betags_v18c_read_fixture_card',{p_fixture_id:Number(m.id),p_kickoff:m.kickoff},AbortSignal.timeout(20000));
 if(session!==s||ticket!==serial||n!==seq||!d.open||!out.isConnected)return;
 if(j?.estado!=='OK_TARJETA'||j.version!=='BETAGS_V18C'||j.external_calls!==0||String(j.fixture_id)!==String(m.id)||Date.parse(j.kickoff)!==Date.parse(m.kickoff)||!Number.isFinite(Date.parse(j.evaluado_en))||!Array.isArray(j.cuotas))throw Error('Datos no conciliados. Actualiza el calendario.');
 renderFixtureAnalysis(out,j,m,d);v24FixtureTabs(out,j);const adv=el('details',undefined,'neon-advanced');adv.append(el('summary','Modelos experimentales · Bivariado y GEO10'),v26BivariatePanel(m,j,d),v27Geo10Panel(m,j,d));out.append(adv);
 }catch(e){if(session===s&&ticket===serial&&n===seq&&d.open&&out.isConnected)out.replaceChildren(el('p',e.message||'Consulta fallida','notice error'))}
 finally{if(n===seq)refresh.disabled=false}
 }
 refresh.onclick=()=>{void load();void advancedStats.load();void goalMarkets.load();void periodMarkets.load()};button.onclick=()=>{markTouched();if(!d.open){d.showModal();d.scrollTop=0;body.scrollTop=0;close.focus({preventScroll:true});}void load();void advancedStats.load()};return wrap;
}
function proDefaultBook(quotes){return quotes.length?'BEST':'';}
function proBookQuote(quotes,book,market,key){
 const matches=quotes.filter(q=>q.market===market&&q.selection===key&&(book==='BEST'||String(q.bookmaker_id)===book)&&Number.isSafeInteger(q.bookmaker_id)&&q.bookmaker_id>0&&typeof q.bookmaker_name==='string'&&Number.isFinite(q.odds)&&q.odds>1&&q.odds<=1000);
 const unique=matches.filter(q=>matches.filter(x=>x.bookmaker_id===q.bookmaker_id).length===1);
 return book==='BEST'?(unique.sort((a,b)=>b.odds-a.odds||a.bookmaker_id-b.bookmaker_id)[0]||null):unique.length===1?unique[0]:null;
}
function renderFixtureAnalysis(root,j,matchInfo,dialog){root.replaceChildren();const p=j.prediction||{},preview=j.geo_preview,names={GEO:'Poisson geométrico',ADAPTIVE:'Poisson adaptativo',ISOTONIC:'Isotónica regularizada',LEAGUE:'Frecuencia de liga'},models=(Array.isArray(p.modelos)?p.modelos:[]).filter(m=>Object.hasOwn(names,m.modelo)&&m.estado==='REGISTRADO'&&Array.isArray(m.probabilidades)&&m.probabilidades.length===7&&m.probabilidades.every((v,i)=>m.modelo==='ISOTONIC'&&i<3?v===null:isProb(v))&&(m.modelo==='ISOTONIC'||Math.abs(m.probabilidades[0]+m.probabilidades[1]+m.probabilidades[2]-1)<=1e-6)&&Math.abs(m.probabilidades[3]+m.probabilidades[4]-1)<=1e-6&&Math.abs(m.probabilidades[5]+m.probabilidades[6]-1)<=1e-6);const previewOK=!models.length&&!j.prediction&&preview?.estado==='PREVIA_NO_REGISTRADA'&&preview.modelo==='GEO'&&preview.version==='GEO_V1_PREVIA'&&Array.isArray(preview.probabilidades)&&preview.probabilidades.length===7&&preview.probabilidades.every(isProb)&&Math.abs(preview.probabilidades[0]+preview.probabilidades[1]+preview.probabilidades[2]-1)<=1e-6&&Math.abs(preview.probabilidades[3]+preview.probabilidades[4]-1)<=1e-6&&Math.abs(preview.probabilidades[5]+preview.probabilidades[6]-1)<=1e-6;
if(previewOK)models.push({modelo:'GEO',estado:'PREVIA_NO_REGISTRADA',version:preview.version,registrado_en:preview.evaluado_en,probabilidades:preview.probabilidades});
const ap=j.adaptive_preview,adaptiveZeroOK=!models.length&&!j.prediction&&ap?.estado==='PREVIA_NO_REGISTRADA'&&ap.modelo==='ADAPTIVE'&&ap.version==='BETAGS_ADAPTIVE_POISSON_V1_PREVIA_CERO'&&ap.motivo==='LAMBDA_GEO_CERO'&&Array.isArray(ap.probabilidades)&&ap.probabilidades.length===7&&ap.probabilidades.every(isProb)&&Math.abs(ap.probabilidades[0]+ap.probabilidades[1]+ap.probabilidades[2]-1)<=1e-6&&Math.abs(ap.probabilidades[3]+ap.probabilidades[4]-1)<=1e-6&&Math.abs(ap.probabilidades[5]+ap.probabilidades[6]-1)<=1e-6;
if(adaptiveZeroOK)models.push({modelo:'ADAPTIVE',estado:'PREVIA_NO_REGISTRADA',version:ap.version,registrado_en:ap.evaluado_en,probabilidades:ap.probabilidades,lambdas_goles:ap.lambdas_goles});
const final=j.verified_final_result,verifiedFinal=final?.status==='FT'&&Number.isSafeInteger(final.hg)&&Number.isSafeInteger(final.ag)&&final.hg>=0&&final.ag>=0,closed=j.estado_proveedor!=='NS'||Date.parse(j.kickoff)<=Math.max(Date.parse(j.evaluado_en),Date.now())+5*60000;const finalOutcome=key=>{if(!verifiedFinal)return null;const h=final.hg,a=final.ag;return ({LOCAL:h>a,EMPATE:h===a,VISITANTE:h<a,OVER_25:h+a>2,UNDER_25:h+a<=2,BTTS_SI:h>0&&a>0,BTTS_NO:h===0||a===0})[key]??null};const states={SIN_CAPTURA:'Sin cuotas almacenadas',CAPTURA_NO_CONCILIADA:'Captura no conciliada',SIN_MERCADOS_COMPLETOS:'Sin mercados completos',HISTORICA_ULTIMA_ADMITIDA:'Última captura válida · referencia histórica',HISTORICA_INICIO_SUPERADO:'Cuotas históricas · inicio superado',HISTORICA_FUERA_CORTE:'Cuotas históricas · fuera del corte',CALENDARIO_NO_CONCILIADO:'Calendario no conciliado · referencia histórica',DESACTUALIZADA:'Cuotas desactualizadas · referencia histórica',VIGENTE_TEMPORAL:'Cuotas temporalmente vigentes al consultar'};root.append(el('p',states[j.cuotas_estado]||'Estado de cuotas no reconocido','notice '+(j.cuotas_estado==='VIGENTE_TEMPORAL'?'good':'warn')));if(j.cuotas_estado==='SIN_CAPTURA'&&j.estado_proveedor==='NS'){
 const kick=Date.parse(j.kickoff),now=Date.parse(j.evaluado_en),review=kick-7*86400000;
 if(Number.isFinite(kick)&&Number.isFinite(now)&&now<review)root.append(el('p','Ventana de búsqueda de cuotas: desde '+mexDate(new Date(review).toISOString())+'. Las cuotas dependen del proveedor y de los controles de API.','notice'));
 else root.append(el('p','Sin captura admitida por el momento. Consulta Monitor de cuotas para revisar el sincronizador.','notice'));
 }if(verifiedFinal)root.append(el('p','Resultado confirmado: '+final.hg+' – '+final.ag,'notice good'));if(previewOK)root.append(el('p','Poisson GEO · pronóstico anticipado hasta 48 horas antes. Registro automático cuando los datos cumplen los controles.','notice quant-preview'));else if(adaptiveZeroOK)root.append(el('p','Poisson adaptativo · vista previa de respaldo: una media geométrica es cero. Corrección por medias de liga, sin registro definitivo.','notice warn'));else if(!models.length)root.append(el('p',p.estado?'Pronóstico no conciliado.':('Modelo pendiente de datos admitidos'+(preview?.estado?' · '+preview.estado.replaceAll('_',' '):'')), 'notice'));const selectBook=el('select'),controls=el('div',undefined,'fixture-controls'),grid=el('div'),familyChoice=new Map(),policy=Array.isArray(j.market_models)?j.market_models:[],historicalPolicy=(Array.isArray(j.historical_market_models)?j.historical_market_models:[]).filter(r=>r?.policy==='EXPLORATORY_CONSISTENT_V1').map(r=>({...r,candidate:r.winner,decision:r.reason}));const candidateNames={GEO:'Poisson geométrico',ADAPTIVE:'Poisson adaptativo',CAL_GEO:'Poisson geométrico calibrado',REFERENCIA:'Frecuencia histórica de liga',DC:'Poisson Dixon-Coles'};function opt(s,k,t){const o=el('option',t);o.value=k;s.append(o)}const quotes=j.cuotas.filter(q=>q&&Number.isSafeInteger(q.bookmaker_id)&&typeof q.bookmaker_name==='string'&&typeof q.odds==='number'&&Number.isFinite(q.odds)&&q.odds>1&&q.odds<=1000&&cardSelections.some(x=>x[0]===q.market&&x[1]===q.selection));const books=new Map(quotes.map(q=>[String(q.bookmaker_id),q.bookmaker_name]));if(books.size)opt(selectBook,'BEST','Mejor cuota · todas las casas');else opt(selectBook,'','Sin cuotas disponibles');for(const [k,v] of [...books].sort((a,b)=>a[1].localeCompare(b[1],'es')))opt(selectBook,k,v);selectBook.disabled=!books.size;if(books.size)selectBook.value=proDefaultBook(quotes);for(const [t,s] of [['Casa de apuestas',selectBook]]){const l=el('label',t);l.append(s);controls.append(l)}root.append(controls,grid);const freezeState=j.auto_freeze_state;const freezeLabel=freezeState==='CONGELADO'?'AUTO congelado antes del inicio · no cambia con el resultado':freezeState==='HISTORICO_SIN_CONGELACION'?'Histórico · AUTO verificado o modelo original registrado':freezeState==='PENDIENTE_CONGELACION'?'AUTO pendiente · respaldo registrado':'Vista previa · aún no es un pronóstico congelado';root.insertBefore(el('p',freezeLabel,'notice '+(freezeState==='CONGELADO'?'good':'warn')),grid);function draw(){const book=selectBook.value;grid.replaceChildren();
for(const [family,title] of [['1X2','Resultado final · 1X2'],['OU25','Total de goles · 2.5'],['BTTS','Ambos anotan']]){
 const group=el('section',undefined,'pro-market-group market-'+family.toLowerCase()),list=el('div',undefined,'pro-market-list');group.append(el('h3',title));
 const idx=family==='1X2'?[0,1,2]:family==='OU25'?[3,4]:[5,6], available=models.filter(m=>idx.every(i=>isProb(m.probabilidades[i]))), base=available.find(m=>m.modelo==='GEO')||available.find(m=>m.modelo==='ADAPTIVE')||available.find(m=>m.estado==='REGISTRADO')||null;
 const selectedMode=familyChoice.get(family)||(previewOK?'GEO':'AUTO'),historicalMode=selectedMode==='AUTO';const evidence=(historicalMode?historicalPolicy:policy).find(r=>r?.market===family&&(r.recovered===true||r.frozen===true||Number.isSafeInteger(r.report_id))&&Number.isFinite(Date.parse(r.frozen===true?r.frozen_at:r.evaluated_at))&&Date.parse(r.frozen===true?r.frozen_at:r.evaluated_at)<=Math.min(Date.parse(j.evaluado_en),Date.parse(j.kickoff)));
 const recovered=historicalMode&&evidence?.recovered===true&&evidence.source==='CONFIRMED_ALERT',frozenCandidate=evidence?.frozen===true&&evidence.source==='PREMATCH_FROZEN'&&evidence.candidate!=='GEO';const qualified=(recovered||frozenCandidate||((historicalMode?evidence?.decision==='LIDER_HISTORICO_CONSISTENTE':evidence?.decision==='ASPIRANTE_RETROSPECTIVO')&&evidence?.candidate!=='GEO'&&typeof evidence.test_improvement_pct==='number'&&evidence.test_improvement_pct>=(historicalMode?0.001:1)))&&Object.hasOwn(candidateNames,evidence.candidate)&&Array.isArray(evidence.probabilities)&&evidence.probabilities.length===idx.length&&evidence.probabilities.every(isProb)&&Math.abs(evidence.probabilities.reduce((s,v)=>s+v,0)-1)<1e-6;
 const registeredCandidate=qualified&&evidence.candidate==='ADAPTIVE'?available.find(m=>m.modelo==='ADAPTIVE'&&m.estado==='REGISTRADO'&&idx.every((k,z)=>Math.abs(m.probabilidades[k]-evidence.probabilities[z])<1e-8)):null;
 const choice=el('select'), lab=el('label','Modelo para este mercado','pro-family-picker'),meta=el('div',undefined,'pro-family-meta');
 opt(choice,'AUTO','AUTO · líder histórico por liga');opt(choice,'AUTO_ESTRICTO','AUTO estricto · criterio BETAGS');
 for(const a of available)opt(choice,a.modelo,names[a.modelo]+(a.estado==='PREVIA_NO_REGISTRADA'?' · vista previa':''));
 const chosen=selectedMode;choice.value=['AUTO','AUTO_ESTRICTO'].includes(chosen)||available.some(a=>a.modelo===chosen)?chosen:'AUTO';choice.onchange=()=>{familyChoice.set(family,choice.value);draw()};lab.append(choice);
 const auto=['AUTO','AUTO_ESTRICTO'].includes(choice.value),useCandidate=auto&&qualified,fallbackAuto=auto&&!useCandidate&&['HISTORICO_SIN_CONGELACION','PENDIENTE_CONGELACION'].includes(freezeState),m=auto?(useCandidate?(registeredCandidate||null):base):available.find(a=>a.modelo===choice.value);
 const activeName=useCandidate?candidateNames[evidence.candidate]:(m?names[m.modelo]:'Sin modelo disponible');
 const readOnlyCandidate=(useCandidate&&(!registeredCandidate||recovered))||(auto&&freezeState==='PENDIENTE_CONGELACION');
 meta.append(el('strong',activeName,'pro-family-name'));
 if(useCandidate&&recovered)meta.append(el('small','Recuperado de alerta prepartido confirmada','muted'));else if(useCandidate&&frozenCandidate)meta.append(el('small','Probabilidad prepartido congelada','muted'));else if(useCandidate)meta.append(el('small','Alternativa exploratoria · sin confirmación prospectiva','warn'));
 else if(fallbackAuto)meta.append(el('small',m?'Respaldo registrado · no equivale a AUTO original':'Sin probabilidad registrada verificable','muted'));else if(auto&&adaptiveZeroOK)meta.append(el('small','Respaldo adaptativo por media de goles cero · solo vista previa','warn'));else if(auto)meta.append(el('small',!evidence?'Sin informe disponible · respaldo GEO':evidence.decision==='MUESTRA_INSUFICIENTE'?'Muestra insuficiente · respaldo GEO':['ASPIRANTE_RETROSPECTIVO','LIDER_HISTORICO_CONSISTENTE'].includes(evidence.decision)?'Líder '+(candidateNames[evidence.candidate]||evidence.candidate)+' sin probabilidades conciliadas · respaldo GEO':evidence.decision==='RESULTADO_NO_CONSISTENTE'?'Validación y test no coinciden · respaldo GEO':'Sin candidato que cumpla criterios · respaldo GEO','muted'));
 else if(m)meta.append(el('small','Selección manual · '+m.version+' · '+mexDate(m.registrado_en),'muted'));
 const confidenceModel=useCandidate?evidence.candidate:m?.modelo;const confidenceEntry=previewOK&&confidenceModel==='GEO'&&!useCandidate?v24ConfidenceEntry(j.confianzas,family,'GEO','GEO'):confidenceModel&&!fallbackAuto&&!(useCandidate&&recovered)?v24ConfidenceEntry(j.confianzas,family,choice.value,confidenceModel):null;
 const modelDetail=el('details',undefined,'neon-family-detail');modelDetail.append(el('summary','Cambiar modelo · '+activeName),lab,meta,v24ConfidenceBlock(confidenceEntry,true));group.append(modelDetail);
 if(previewOK)meta.append(el('small','Confianza histórica del GEO; no es probabilidad de acierto ni pronóstico registrado.','muted'));if(m?.modelo==='GEO')meta.append(el('small','λ local: '+dec(previewOK?preview.lambda_home:p.lambda_home)+' · λ visitante: '+dec(previewOK?preview.lambda_away:p.lambda_away),'muted'));
 if(m?.modelo==='ADAPTIVE'&&Array.isArray(m.lambdas_goles))meta.append(el('small','λ goles local: '+dec(m.lambdas_goles[0])+' · λ goles visitante: '+dec(m.lambdas_goles[1]),'muted'));
 cardSelections.forEach(([market,key,label],i)=>{
 if(market!==family)return;
 const pr=useCandidate?evidence.probabilities[idx.indexOf(i)]:m?.probabilidades[i],q=proBookQuote(quotes,book,market,key),v=proMarketValues(pr,q),card=el('div',undefined,'pro-market-card'),head=el('div',undefined,'pro-market-head');
 const probability=el('div',undefined,'pro-probability');probability.append(el('small','Probabilidad'),el('b',percent(v.p)));head.append(el('strong',label),probability);const bar=el('div',undefined,'bar'),fill=el('i');fill.style.width=(v.p===null?0:v.p*100)+'%';bar.append(fill);card.append(head,bar);
 const values=el('div',undefined,'pro-market-values');
 for(const [k,val] of [['Cuota justa',v.fair===null?'—':dec(v.fair)],[book==='BEST'?'Mejor cuota':'Cuota casa',v.odds===null?'—':dec(v.odds)],['EV teórico',v.ev===null?'—':(v.ev>0?'+':'')+(v.ev*100).toFixed(2)+'%']]){
 const cell=el('div');cell.append(el('small',k),el('b',val,k==='EV teórico'&&v.ev!==null?(v.ev>0?'good':v.ev<0?'pro-negative':'muted'):''));values.append(cell);}
 card.append(values,el('small',q?'Casa: '+q.bookmaker_name:'Casa: sin cuota admitida','pro-market-model'),el('small','Modelo: '+activeName+' · Confianza '+v24ConfidenceText(confidenceEntry),'pro-market-model'));const outcome=finalOutcome(key);if(outcome!==null){card.style.borderColor=outcome?'#34d399':'#f87171';card.append(el('strong',outcome?'✓ ACERTADA':'✕ FALLADA',outcome?'good':'pro-negative'));}else if(closed&&j.estado_proveedor==='FT')card.append(el('small','Resultado pendiente de conciliación','muted'));if(q&&!proQuoteFresh(j)&&!closed)card.append(el('small','Última cuota registrada · no vigente','muted'));
 if(!closed){const register=el('button',readOnlyCandidate?'Vista exploratoria · sin registro':m?.estado==='PREVIA_NO_REGISTRADA'?'Pendiente de registro del modelo':q&&proQuoteFresh(j)?'Registrar selección':'Registrar cuota manual','btn secondary pro-register');register.type='button';register.disabled=readOnlyCandidate||!proDraft(matchInfo,j,models,m,market,key,q);
 register.onclick=()=>{if(readOnlyCandidate)return;const draft=proDraft(matchInfo,j,models,m,market,key,q);if(!draft){register.disabled=true;card.append(el('p','Vigencia agotada; actualiza datos.','notice error'));return}linkDraft=draft;dialog.close();select('register');$('refresh').click()};
 card.append(register);}list.append(card);
 });group.append(list);grid.append(group);
}
}selectBook.onchange=draw;draw();if(freezeState==='HISTORICO_SIN_CONGELACION'&&Array.isArray(j.auto_sent_evidence)&&j.auto_sent_evidence.length){const evidenceBox=el('details');evidenceBox.append(el('summary','Probabilidades exactas enviadas a Telegram'));for(const e of j.auto_sent_evidence){const label=cardSelections.find(x=>x[0]===e.market&&x[1]===e.selection)?.[2]||e.selection;evidenceBox.append(el('p',label+' · '+percent(e.probability)+' · '+(candidateNames[e.model]||e.model)+' · '+mexDate(e.sent_at),'muted'));}root.append(evidenceBox);}if(p.estadisticas){const s=p.estadisticas,d=el('details');d.append(el('summary','Estadísticas GF/GC originales'),gfStats(s),el('p','Partidos de liga: '+(s.league_pj??'—')+' · GF local liga: '+dec(s.league_avg_home)+' · GF visitante liga: '+dec(s.league_avg_away),'muted'));root.append(d)}const audit=el('details');audit.append(el('summary','Auditoría técnica del detalle'),el('pre',JSON.stringify(j,null,2)));root.append(audit)}

function dayFixtureAnalysis(m){const wrap=el('div'),b=el('button','Ver análisis del partido ›','btn pro-open');b.type='button';b.onclick=()=>{const full=fixtureAnalysis(m);wrap.replaceChildren(full);full.querySelector('button')?.click()};wrap.append(b);return wrap}
function v54RenderCardSummary(node,z,m){
 node.replaceChildren();
 if(z?.estado!=='OK_TARJETA'||z.version!=='BETAGS_V18C'||z.external_calls!==0||String(z.fixture_id)!==String(m.id)||Date.parse(z.kickoff)!==Date.parse(m.kickoff)||!Array.isArray(z.cuotas)){node.append(el('small','Datos no conciliados. Consulta el análisis.','muted'));return}
 const valid=a=>Array.isArray(a)&&a.length===7&&a.every(isProb)&&Math.abs(a[0]+a[1]+a[2]-1)<1e-6&&Math.abs(a[3]+a[4]-1)<1e-6&&Math.abs(a[5]+a[6]-1)<1e-6;
 const g=(z.prediction?.modelos||[]).find(x=>x.modelo==='GEO'&&x.estado==='REGISTRADO'&&valid(x.probabilidades)),v=z.geo_preview;
 const p=g?.probabilidades||(!z.prediction&&v?.estado==='PREVIA_NO_REGISTRADA'&&v.modelo==='GEO'&&v.version==='GEO_V1_PREVIA'&&valid(v.probabilidades)?v.probabilidades:null);
 const qmap=new Map();for(const q of z.cuotas){if(q&&Number.isSafeInteger(q.bookmaker_id)&&typeof q.bookmaker_name==='string'&&Number.isFinite(q.odds)&&q.odds>1&&q.odds<=1000&&cardSelections.some(x=>x[0]===q.market&&x[1]===q.selection)){const key=q.market+'|'+q.selection;if(!qmap.has(key)||q.odds>qmap.get(key).odds)qmap.set(key,q)}}
 const fresh=proQuoteFresh(z),reason=z.prediction?.estado||v?.estado;const title=(g?'GEO registrado':p?'GEO · previa no registrada':'Modelo no disponible'+(reason?' · '+String(reason).replaceAll('_',' ').toLowerCase():''))+' · '+(qmap.size?(fresh?'mejores cuotas recientes':'mejores cuotas archivadas/no vigentes'):'sin cuotas admitidas');
 node.append(el('small',title,'v54-card-title'));
 if(!p&&!qmap.size)return;
 const table=el('div',undefined,'v54-card-grid');
 for(const [i,[market,key,label]] of cardSelections.entries()){const q=qmap.get(market+'|'+key),pval=p?.[i]??null,ev=pval!==null&&q?pval*q.odds-1:null,confidence=v24ConfidenceText(v24ConfidenceEntry(z.confianzas,market,'GEO','GEO'));
 const row=el('div',undefined,'v54-card-row');row.append(el('strong',label),el('span',pval===null?'—':percent(pval)),el('span',q?dec(q.odds):'—'),el('span',ev===null?'—':(ev>0?'+':'')+(ev*100).toFixed(1)+'%',ev===null||!fresh?'muted':ev>=0?'good':'pro-negative'),el('small',(q?q.bookmaker_name:'Sin cuota')+' · Conf. '+confidence,'v54-card-book'));table.append(row)}
 const legend=el('div',undefined,'v54-card-legend');for(const t of ['Selección','Prob.','Cuota',fresh?'EV':'EV informativo'])legend.append(el('small',t));
 node.append(legend,table);
 if(z.captura?.captured_at){const at=Date.parse(z.evaluado_en),provider=Date.parse(z.captura.provider_updated_at),captured=Date.parse(z.captura.captured_at),valid=[at,provider,captured].every(Number.isFinite)&&provider<=captured&&captured<=at;node.append(el('small','Captura '+mexDate(z.captura.captured_at)+(valid?' · hace '+durationMinutes((at-captured)/60000):''),'muted'));node.append(el('small','Proveedor '+mexDate(z.captura.provider_updated_at)+(valid?' · hace '+durationMinutes((at-provider)/60000):''),'muted'));}
 if(z.captura?.solo_visualizacion)node.append(el('small','Horario original distinto · solo visualización.','warn'));
}
function renderDay(root,j){
 const evaluatedAt=Date.parse(j.server_now),scope=j.fixtures.filter(isProductionFixture),rows=scope.map(r=>match(r,evaluatedAt)),named=rows.filter(r=>r.home&&r.away);
 const groups=['LIVE','UPCOMING','FINAL','PENDING','DISRUPTED'],groupOf=m=>['PST','CANC','SUSP','ABD','INT','AWD','WO'].includes(m.status)?'DISRUPTED':groups.includes(m.r.display_group)?m.r.display_group:'PENDING';
 const counts=Object.fromEntries(groups.map(k=>[k,0]));for(const m of named)counts[groupOf(m)]++;
 const state=dayUiState?.day===j.day?dayUiState:null;
 root.append(stats([['Partidos',named.length],['En vivo',counts.LIVE],['Próximos',counts.UPCOMING],['Finalizados',counts.FINAL],['Pendientes',counts.PENDING],['Incidencias',counts.DISRUPTED]]));
 if(!j.calendar_available)root.append(el('p','No hay captura de calendario para esta fecha. No equivale a una jornada sin partidos.','notice'));
 else {const ca=Date.parse(j.updated_at),age=(evaluatedAt-ca)/60000;root.append(el('p','Calendario almacenado: '+mexDate(j.updated_at)+' · '+durationMinutes(age)+' de antigüedad · estados consultados: '+mexDate(j.server_now),'muted'));if(j.day===today()&&Number.isFinite(age)&&age>15)root.append(el('p','Calendario pendiente de sincronización reciente. No se presume inicio ni resultado por la hora.','notice warn'));}
 if(named.length!==scope.length)root.append(el('p',(scope.length-named.length)+' registros sin equipos reconocibles.','notice'));
 const controls=el('div',undefined,'subcontrols'),search=el('input'),league=el('select'),status=el('select');
 search.type='search';search.placeholder='Equipo o liga';search.setAttribute('aria-label','Buscar equipo o liga');search.value=state?.search||'';
 function opt(sel,value,txt){const o=el('option',txt);o.value=value;sel.append(o)}
 opt(league,'','Todas las ligas');for(const k of [...new Set(named.map(r=>r.country+' · '+r.league))].sort((a,b)=>a.localeCompare(b,'es')))opt(league,k,k.replace(/^ · /,''));
 if([...league.options].some(o=>o.value===state?.league))league.value=state.league;
 const tabs=[['','Todos',named.length],['LIVE','En vivo',counts.LIVE],['UPCOMING','Por iniciar',counts.UPCOMING],['FINAL','Finalizados',counts.FINAL],['PENDING','Sin confirmar',counts.PENDING],['DISRUPTED','Aplazados / suspendidos / cancelados',counts.DISRUPTED]];
 for(const [v,t] of tabs)opt(status,v,t);status.value=tabs.some(x=>x[0]===state?.status)?state.status:'';
 for(const [t,i] of [['Buscar',search],['Liga',league]]){const l=el('label',t);l.append(i);controls.append(l)}
 const coverageBox=el('div',undefined,'coverage-controls'),availability=el('select'),coverageButton=el('button','Comprobar disponibilidad de datos','btn secondary'),coverageNote=el('p','Consulta opcional a Supabase, sin llamadas a API-Football.','muted');let coverage=new Map();
 opt(availability,'','Todos los partidos');for(const [v,t] of [['model','Con pronóstico conciliado'],['quotes','Con cuotas almacenadas admitidas'],['both','Con pronóstico y cuotas'],['fresh','Con cuotas temporalmente vigentes'],['capture','Con captura almacenada']])opt(availability,v,t);
 availability.disabled=true;const avLabel=el('label','Disponibilidad de datos');avLabel.append(availability);coverageBox.append(coverageButton,avLabel,coverageNote);
 const wrap=el('div'),info=el('p',undefined,'muted'),grid=el('div',undefined,'matchgrid'),pager=el('div',undefined,'pager'),prev=el('button','Anterior','btn secondary'),next=el('button','Siguiente','btn secondary'),count=el('small');pager.append(prev,count,next);
 const quick=el('div',undefined,'v24-tabs');for(const [val,title,n] of tabs){const b=el('button',title+' · '+n,'v24-chip');b.type='button';b.dataset.status=val;b.onclick=()=>{status.value=val;page=0;draw()};quick.append(b)}
 const extra=el('details',undefined,'neon-advanced');extra.append(el('summary','Filtros de disponibilidad'),coverageBox);wrap.append(quick,controls,extra,info,grid,pager);root.append(panel('Calendario · horario México centro',wrap));
 const methodology=el('details',undefined,'technical-details');methodology.append(el('summary','Cómo interpretar los datos'),el('p','En vivo requiere estado del proveedor observado hace como máximo 15 minutos; nunca se deduce el inicio o final por el reloj. Sin confirmar incluye estados pendientes de verificación; las incidencias de calendario se muestran en un filtro independiente. La confianza histórica se consulta en el análisis individual cuando no está precalculada.','muted'));root.append(methodology);
 let page=state?.page||0;const batchCache=new Map();let batchTimer=null,batchController=null;const size=12,norm=v=>String(v).normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();
 const labelsDay={...statusNames,ET:'Prórroga',BT:'Descanso de prórroga',P:'Penales en curso',INT:'Interrumpido',AWD:'Resultado administrativo',WO:'Incomparecencia',UNKNOWN:'Estado desconocido'};
 function draw(){
  clearTimeout(batchTimer);batchController?.abort();batchController=null;const batchTargets=[];
  dayUiState={day:j.day,search:search.value,league:league.value,status:status.value,page};
  for(const b of quick.querySelectorAll('button')){b.classList.toggle('selected',b.dataset.status===status.value);b.setAttribute('aria-pressed',String(b.dataset.status===status.value))}
  const q=norm(search.value.trim()),rs=named.filter(r=>(!q||norm([r.home,r.away,r.league,r.country].join(' ')).includes(q))&&(!league.value||r.country+' · '+r.league===league.value)&&(!status.value||groupOf(r)===status.value)&&coverageMatches(coverage.get(String(r.id)),availability.value));
  const pages=Math.max(1,Math.ceil(rs.length/size));page=Math.max(0,Math.min(page,pages-1));dayUiState.page=page;grid.replaceChildren();info.textContent=rs.length+' encuentros encontrados';
  const grouped=new Map();for(const m of rs.slice(page*size,(page+1)*size)){const k=m.country+' · '+m.league;if(!grouped.has(k))grouped.set(k,[]);grouped.get(k).push(m)}
  for(const [k,list] of grouped){const section=el('section',undefined,'v24-league'),header=el('div',undefined,'v24-league-head'),logo=list[0].r.league_logo;if(typeof logo==='string'&&/^https:\/\/media\.api-sports\.io\//.test(logo)){const img=el('img');img.src=logo;img.alt='';img.loading='lazy';header.append(img)}header.append(el('strong',k.replace(/^ · /,'')),el('small',list.length+' partidos'));section.append(header);
   for(const m of list){const c=el('article',undefined,'v24-match-row'),teams=el('div',undefined,'v24-match-teams'),g=groupOf(m);for(const side of ['home','away'])teams.append(teamIdentity(m[side],m.r[side+'_logo']??m.r.teams?.[side]?.logo,m.r[side+'_id']??m.r.teams?.[side]?.id));
   const score=el('div',undefined,'v24-match-score'),hasScore=Number.isInteger(m.hg)&&Number.isInteger(m.ag),live=g==='LIVE',final=g==='FINAL';
   score.append(el('strong',(live||final)&&hasScore?m.hg+' : '+m.ag:mexTime(m.kickoff)));
   const label=g==='PENDING'&&['1H','HT','2H','ET','BT','P','LIVE'].includes(m.r.status)?'Estado en vivo sin actualizar':g==='PENDING'&&m.r.status==='NS'?'Inicio superado · pendiente':labelsDay[m.status]||m.status;
   score.append(el('small',label,live?'good':''));
   if(live&&Number.isInteger(m.r.elapsed_visual))score.append(el('small',m.r.elapsed_visual+"' · último dato"));
   if((g==='PENDING'||g==='DISRUPTED')&&hasScore)score.append(el('small','Último marcador: '+m.hg+' : '+m.ag));
   if(m.r.state_at||m.r.updated_at)score.append(el('small','Dato '+mexTime(m.r.state_at||m.r.updated_at)));
   const top=el('div',undefined,'v24-match-top');top.append(teams,score);c.append(top);
   if(Array.isArray(m.r.confianzas)&&m.r.confianzas.length)c.append(v24ConfidenceStrip(m.r.confianzas));else c.append(el('small','Confianza histórica disponible para consulta en el análisis, cuando exista evidencia.','muted'));
   if(coverage.size)c.append(el('p',coverageText(coverage.get(String(m.id))),'v24-coverage'));
   const summary=el('div',undefined,'v54-card-summary'),cacheKey=String(m.id)+'|'+m.kickoff;
   if(batchCache.has(cacheKey))v54RenderCardSummary(summary,batchCache.get(cacheKey),m);
   else if(Number.isSafeInteger(Number(m.id))&&Number(m.id)>0&&Number.isFinite(Date.parse(m.kickoff))&&Math.abs(Date.parse(m.kickoff)-evaluatedAt)<=6.9*86400000){summary.append(el('small','Consultando modelo y cuotas almacenadas…','muted'));batchTargets.push({m,summary,cacheKey})}
   else summary.append(el('small','Consulta el análisis histórico para ver datos disponibles.','muted'));
   c.append(summary,dayFixtureAnalysis(m));section.append(c)}grid.append(section)}
  if(!rs.length)grid.append(el('p',j.calendar_available?'No hay partidos con esos filtros.':'Sin calendario almacenado para esta fecha.','muted'));prev.disabled=page===0;next.disabled=page>=pages-1;count.textContent=(page+1)+' / '+pages;
  if(batchTargets.length){const owner=session,ticket=serial;batchTimer=setTimeout(async()=>{if(!owner||session!==owner||serial!==ticket||!grid.isConnected)return;const c=new AbortController();batchController=c;const timer=setTimeout(()=>c.abort(),20000);
   try{const data=await rpc(owner,'betags_v54_read_card_batch',{p_fixtures:batchTargets.map(({m})=>({fixture_id:Number(m.id),kickoff:new Date(m.kickoff).toISOString()}))},c.signal);
    if(session!==owner||serial!==ticket||batchController!==c||!grid.isConnected)return;
    if(data?.estado!=='OK_CARD_BATCH'||data.version!=='BETAGS_V54'||data.external_calls!==0||!Array.isArray(data.rows)||data.rows.length!==batchTargets.length)throw Error('Contrato no conciliado');
    for(const {m,summary,cacheKey} of batchTargets){const matches=data.rows.filter(x=>String(x.fixture_id)===String(m.id)&&Date.parse(x.kickoff)===Date.parse(m.kickoff));if(matches.length!==1){summary.replaceChildren(el('small','Tarjeta no conciliada.','muted'));continue}batchCache.set(cacheKey,matches[0]);v54RenderCardSummary(summary,matches[0],m)}
   }catch(e){if(session===owner&&serial===ticket&&batchController===c&&grid.isConnected)for(const {summary} of batchTargets)summary.replaceChildren(el('small','No se pudieron consultar las cuotas y modelo. Abre el análisis o actualiza.','muted'))}
   finally{clearTimeout(timer);if(batchController===c)batchController=null}
  },180)}
 }
 coverageButton.type='button';coverageButton.onclick=async()=>{if(!session||coverageButton.disabled||document.hidden)return;const s=session,ticket=serial,ids=[...new Set(named.map(r=>Number(r.id)).filter(n=>Number.isSafeInteger(n)&&n>0))];if(!ids.length||ids.length>2000){coverageNote.textContent='No hay identificadores válidos o el calendario supera el límite de 2,000. No se aplica el filtro.';return}coverageButton.disabled=true;coverageNote.textContent='Comprobando disponibilidad…';try{const a=await rpc(s,'betags_v18d_read_coverage',{p_fixture_ids:ids},AbortSignal.timeout(40000));if(session!==s||serial!==ticket||!coverageBox.isConnected)return;if(a?.estado!=='OK_COBERTURA'||a.version!=='BETAGS_V18D'||!Array.isArray(a.rows)||!Number.isFinite(Date.parse(a.evaluado_en))||a.external_calls!==0)throw Error('Respuesta de cobertura no reconocida.');const expected=new Map(named.map(r=>[String(r.id),Date.parse(r.kickoff)])),nextCoverage=new Map();for(const row of a.rows){const key=String(row.fixture_id);if(expected.has(key)&&Number.isFinite(expected.get(key))&&Date.parse(row.kickoff)===expected.get(key)&&['has_model','has_capture','has_quotes','fresh','has_stats'].every(k=>typeof row[k]==='boolean')&&!nextCoverage.has(key))nextCoverage.set(key,row)}coverage=nextCoverage;availability.disabled=!coverage.size;if(!coverage.size)availability.value='';coverageNote.textContent='Comprobados '+coverage.size+' de '+ids.length+' encuentros con ID válido · '+mexDate(a.evaluado_en)+'. Los filtros excluyen los no comprobados; la vigencia corresponde a esa consulta.';page=0;draw()}catch(e){if(session===s&&serial===ticket&&coverageBox.isConnected){coverage=new Map();availability.value='';availability.disabled=true;coverageNote.textContent='No se pudo comprobar disponibilidad. Calendario sin filtro de cobertura. '+(e.message||'');page=0;draw()}}finally{if(session===s&&serial===ticket)coverageButton.disabled=false}};
 for(const i of [search,league,status,availability])i.addEventListener(i===search?'input':'change',()=>{page=0;draw()});prev.onclick=()=>{page--;draw()};next.onclick=()=>{page++;draw()};draw();
}

function metricChart(rows){if(!rows.length)return null;const groups=new Map;for(const r of rows){const market=r.mercado??r.market;if(!market)continue;const a=groups.get(market)||[];if(typeof r.brier==='number'&&Number.isFinite(r.brier))a.push([r.modelo??r.method??r.model??'Modelo',r.brier,r.n]);else for(const [k,v] of Object.entries(r))if(k.startsWith('brier_')&&typeof v==='number'&&Number.isFinite(v))a.push([k.slice(6).toUpperCase(),v,r.n]);groups.set(market,a)}const body=el('div',undefined,'modelchart');for(const [market,entries] of groups){if(!entries.length)continue;const chart=el('div',undefined,'chartmarket');chart.append(el('h3',label(market)),el('small','Brier Score · escala propia del mercado · menor es mejor'));const max=market==='1X2'?2:1;for(const [name,v,n] of entries){const line=el('div',undefined,'chartline'),b=el('div',undefined,'bar'),i=el('i');i.style.width=Math.max(0,Math.min(100,100*v/max))+'%';b.append(i);line.append(el('span',name+(n!=null?' · '+n:'')),b,el('b',v.toFixed(5)));chart.append(line)}body.append(chart)}return body.childElementCount?panel('Comparación visual · Brier Score',body):null}

const trackerMarkets=[['1X2','Resultado del partido',[['Local','p_home'],['Empate','p_draw'],['Visitante','p_away']]],['OU25','Goles 2.5',[['Over','p_over25'],['Under','p_under25']]],['BTTS','Ambos anotan',[['Sí','p_btts_yes'],['No','p_btts_no']]]];
const isProb=v=>typeof v==='number'&&Number.isFinite(v)&&v>=0&&v<=1;
const dec=(v,n=2)=>typeof v==='number'&&Number.isFinite(v)?v.toFixed(n):'—';
const percent=v=>isProb(v)?(v*100).toFixed(2)+'%':'—';
const dateMX=v=>{if(!v||!Number.isFinite(Date.parse(v)))return '';const p=new Intl.DateTimeFormat('en-CA',{timeZone:'America/Mexico_City',year:'numeric',month:'2-digit',day:'2-digit'}).formatToParts(new Date(v));return ['year','month','day'].map(k=>p.find(x=>x.type===k).value).join('-')};
const trackerLeague=r=>leagueNames[r.league_id]||(r.league_id!=null?'Liga '+r.league_id:'Liga no informada');
function trackerState(r){if(r.estado==='EVALUADO')return 'Evaluado';if(r.estado==='PENDIENTE')return Date.parse(r.kickoff)<=Date.now()?'Pendiente de liquidar · hora de inicio alcanzada':'Pendiente · antes del inicio registrado';return String(r.estado??'Estado no informado')}
function marketOddsPanel(r){const body=el('div',undefined,'odds-body');if(r.snapshot_id==null){body.append(el('p','Sin captura original vinculada. No implica que no existan capturas posteriores.','muted'));return body}const b=el('button','Consultar captura original #'+r.snapshot_id,'btn secondary'),result=el('div');body.append(b,result);b.onclick=async()=>{if(!session||!dateMX(r.kickoff))return;const s=session,ticket=serial;b.disabled=true;result.replaceChildren(el('p','Consultando captura almacenada…','muted'));try{const j=await rpc(s,'betags_v1_read_markets',{p_day:dateMX(r.kickoff),p_snapshot_id:r.snapshot_id},AbortSignal.timeout(20000));if(ticket!==serial||session!==s)return;const snap=Array.isArray(j.catalog)?j.catalog.find(x=>String(x.snapshot_id)===String(r.snapshot_id)&&String(x.fixture_id)===String(r.fixture_id)&&Date.parse(x.kickoff)===Date.parse(r.kickoff)):null;if(!snap)throw Error('La captura no está disponible o no coincide con el encuentro.');const c=Date.parse(snap.captured_at),u=Date.parse(snap.provider_updated_at),g=Date.parse(r.generated_at),k=Date.parse(r.kickoff);const valid=[c,u,g,k].every(Number.isFinite)&&u<=c&&c<=g&&c<k;result.replaceChildren(el('p','Captura: '+mexDate(snap.captured_at)+' · México centro','muted'),el('p','Actualización proveedor: '+mexDate(snap.provider_updated_at),'muted'),el('p',valid?'Edad al generar: '+((g-u)/60000).toFixed(1)+' min. Referencia histórica; no representa un precio actual.':'Cronología no conciliada; no se muestran cuotas.','notice'));if(valid){const rows=Array.isArray(j.rows)?j.rows.filter(x=>String(x.snapshot_id)===String(r.snapshot_id)&&String(x.fixture_id)===String(r.fixture_id)&&Date.parse(x.kickoff)===k):[];result.append(table(rows,['bookmaker_name','market','selection','odds','no_vig_probability','overround']));if(!rows.length)result.append(el('p','Sin mercados conciliados para esta captura.','muted'))}}catch(e){if(ticket===serial&&session===s)result.replaceChildren(el('p',e.name==='TimeoutError'?'Tiempo agotado al consultar la captura.':e.message,'notice error'))}finally{if(ticket===serial&&session===s)b.disabled=false}};return body}
function modelDetailPanel(r){
 const body=el('div',undefined,'model-detail'),b=el('button','Comparar modelos registrados','btn secondary'),result=el('div');
 body.append(el('p','Consulta individual de solo lectura. No se reconstruyen modelos históricos.','muted'),b,result);
 const names={GEO:'GEO',ADAPTIVE:'Adaptativo',ISOTONIC:'Isotónica',LEAGUE:'Liga'};
 const states={REGISTRADO:'Registrado',SIN_REGISTRO:'Sin registro',ANTERIOR_ACTIVACION:'Anterior a la activación',FUENTE_NO_ADMITIDA:'Fuente no admitida',NO_CONCILIADO:'No conciliado'};
 b.onclick=async()=>{
  if(!session||!Number.isSafeInteger(r.id)||r.id<=0)return;
  const s=session,ticket=serial;b.disabled=true;result.replaceChildren(el('p','Consultando modelos almacenados…','muted'));
  try{
   const j=await rpc(s,'betags_v1_read_model_detail',{p_prediction_id:r.id},AbortSignal.timeout(20000));
   if(ticket!==serial||session!==s||!body.isConnected)return;
   if(j?.estado!=='OK'||j.version!=='BETAGS_MODEL_DETAIL_V1'||String(j.prediction_id)!==String(r.id)||String(j.fixture_id)!==String(r.fixture_id)||Date.parse(j.kickoff)!==Date.parse(r.kickoff)||Date.parse(j.generated_at)!==Date.parse(r.generated_at)||!Array.isArray(j.modelos))throw Error('Respuesta no conciliada con el pronóstico.');
   const models=['GEO','ADAPTIVE','ISOTONIC','LEAGUE'].map(k=>{
    const found=j.modelos.filter(m=>m?.modelo===k);if(found.length!==1)throw Error('Contrato de modelos incompleto o duplicado.');
    const m=found[0],p=m.probabilidades;
    if(m.estado==='REGISTRADO'){
     if(!Array.isArray(p)||p.length!==7||!p.every((v,i)=>k==='ISOTONIC'&&i<3?v===null:isProb(v)))throw Error('Probabilidades individuales inválidas.');
     if((k!=='ISOTONIC'&&Math.abs(p[0]+p[1]+p[2]-1)>1e-6)||Math.abs(p[3]+p[4]-1)>1e-6||Math.abs(p[5]+p[6]-1)>1e-6)throw Error('Probabilidades no normalizadas.');
     if(k==='GEO'&&trackerMarkets.flatMap(x=>x[2]).some((x,i)=>!isProb(r[x[1]])||Math.abs(p[i]-r[x[1]])>1e-9))throw Error('GEO no coincide con el pronóstico registrado; actualiza la página.');
    }
    return m;
   });
   result.replaceChildren();
   const status=el('div',undefined,'model-status-grid');
   for(const m of models){const x=el('div',undefined,'model-status');x.append(el('b',names[m.modelo]),el('small',states[m.estado]||'Estado no reconocido'));if(m.estado==='REGISTRADO'&&m.registrado_en)x.append(el('small',mexDate(m.registrado_en)));status.append(x)}
   result.append(status);
   if(j.conflicto_archivo||j.duplicidad)result.append(el('p','Existe un conflicto de integridad. Los modelos no conciliados no se muestran.','notice error'));
   const index=new Map(trackerMarkets.flatMap(x=>x[2]).map((x,i)=>[x[1],i]));
   for(const [key,title,items] of trackerMarkets){const section=el('section',undefined,'predmarket');section.append(el('h4',title));const head=el('div',undefined,'compare-grid compare-head');head.append(el('span','Selección'),...models.map(m=>el('span',names[m.modelo])));section.append(head);for(const [name,k] of items){const row=el('div',undefined,'compare-grid');row.append(el('span',name));for(const m of models){const p=m.estado==='REGISTRADO'?m.probabilidades[index.get(k)]:null;row.append(el('b',percent(p)))}section.append(row)}result.append(section)}
   const a=models[1],l=models[3];if(a.estado==='REGISTRADO'&&Array.isArray(a.lambdas_goles))result.append(el('p','Adaptativo · λ de goles: '+a.lambdas_goles.map(x=>dec(x)).join(' / '),'muted'));if(l.estado==='REGISTRADO'&&Number.isSafeInteger(l.n))result.append(el('p','Referencia de liga: '+l.n+' partidos congelados.','muted'));
   result.append(el('p','— = no disponible o mercado no calibrado. Isotónica no modifica 1X2. Comparación descriptiva; no demuestra rentabilidad.','muted'));b.textContent='Actualizar comparación';
   if(r.estado==='PENDIENTE'&&Date.parse(r.kickoff)>Date.now()+300000&&models.some(m=>m.estado==='REGISTRADO')){
    const link=el('button','Documentar operación vinculada','btn secondary');link.type='button';link.onclick=()=>{if(session!==s||serial!==ticket||!body.isConnected)return;linkDraft={row:r,models:models.filter(m=>m.estado==='REGISTRADO')};select('register');$('refresh').click();};result.append(link,el('p','Solo para una operación ya realizada o una simulación. El servidor vuelve a comprobar modelo y corte.','muted'));
   }
  }catch(e){if(ticket===serial&&session===s&&body.isConnected)result.replaceChildren(el('p',e.name==='TimeoutError'?'Tiempo agotado al consultar los modelos.':e.message,'notice error'))}
  finally{if(ticket===serial&&session===s)b.disabled=false}
 };
 return body;
}

function trackerCard(r,market){const card=el('article',undefined,'predcard'),meta=el('div',undefined,'predmeta');meta.append(el('span',trackerLeague(r)+' · '+(r.season??'—')),el('span','#'+(r.id??'—')));card.append(meta);const score=el('div',undefined,'predteams');score.append(el('strong',r.home_team??'Local'),el('b',r.estado==='EVALUADO'&&Number.isInteger(r.hg)&&Number.isInteger(r.ag)?r.hg+' – '+r.ag:'VS','predscore'),el('strong',r.away_team??'Visitante'));card.append(score,el('p',mexDate(r.kickoff)+' · México centro','predtime'),el('p',trackerState(r),'predstate '+(r.estado==='EVALUADO'?'good':'')));const lam=el('div',undefined,'predlambda');for(const [name,v] of [['λ Local',r.lambda_home],['λ Visitante',r.lambda_away],['λ Total',typeof r.lambda_home==='number'&&typeof r.lambda_away==='number'?r.lambda_home+r.lambda_away:null]]){const x=el('div');x.append(el('small',name),el('b',dec(v)));lam.append(x)}card.append(lam,el('p','GEO · Probabilidades originales registradas','predcaption'),v24ConfidenceStrip(r.confianzas,'GEO'));for(const [key,name,items] of trackerMarkets){if(market&&key!==market)continue;const section=el('section',undefined,'predmarket'),grid=el('div',undefined,'probgrid');grid.style.gridTemplateColumns='repeat('+items.length+',minmax(0,1fr))';section.append(el('h4',name));for(const [label,k] of items){const p=r[k],cell=el('div',undefined,'probcell'),bar=el('div',undefined,'bar'),fill=el('i');fill.style.width=(isProb(p)?p*100:0)+'%';bar.append(fill);cell.append(el('small',label),el('b',percent(p)),bar,el('small','Justa '+(isProb(p)&&p>0?dec(1/p):'—')));grid.append(cell)}section.append(grid);card.append(section)}const models=el('details');models.append(el('summary','Modelos y trazabilidad'),modelDetailPanel(r),el('p','Generado: '+mexDate(r.generated_at)+' · México centro','muted'),el('p','Versión: '+(r.model_version??'—')+' · Fixture '+(r.fixture_id??'—'),'muted'));const inputs=r.inputs||{};models.append(table([{equipo:'Local',pj:inputs.home_pj,gf:inputs.home_gf,gc:inputs.home_gc},{equipo:'Visitante',pj:inputs.away_pj,gf:inputs.away_gf,gc:inputs.away_gc}],['equipo','pj','gf','gc']),el('p','Liga: '+(inputs.league_pj??'—')+' partidos · GF local '+dec(inputs.league_avg_home)+' · GF visitante '+dec(inputs.league_avg_away),'muted'),el('p','Fuente: '+(inputs.source_kind??'—'),'muted'));card.append(models);const odds=el('details');odds.append(el('summary','Cuotas · '+(r.snapshot_id==null?'Sin captura original':'Captura #'+r.snapshot_id)),marketOddsPanel(r));card.append(odds);if(r.estado==='EVALUADO'){const d=el('details');d.append(el('summary','Evaluación del resultado'),el('p','Liquidado: '+mexDate(r.settled_at),'muted'),table([{mercado:'1X2',brier:r.brier_1x2,logloss:r.logloss_1x2},{mercado:'OU25',brier:r.brier_over25,logloss:r.logloss_over25},{mercado:'BTTS',brier:r.brier_btts,logloss:r.logloss_btts}],['mercado','brier','logloss']));card.append(d)}return card}
function renderTracker(root,j){const rows=j.rows.filter(r=>r&&typeof r==='object'&&!Array.isArray(r)),s=j.summary||{};root.append(stats([['Pronósticos',s.predicciones],['Pendientes',s.pendientes],['Evaluados',s.evaluados],['Registros en página',rows.length]]));const body=el('div'),controls=el('div',undefined,'trackerfilters'),search=el('input'),league=el('select'),state=el('select'),day=el('input'),market=el('select');search.type='search';search.placeholder='Equipo o ID';day.type='date';function option(sel,v,t){const o=el('option',t);o.value=v;sel.append(o)}option(league,'','Todas');for(const r of [...new Map(rows.map(r=>[String(r.league_id),r])).values()].sort((a,b)=>trackerLeague(a).localeCompare(trackerLeague(b),'es')))option(league,String(r.league_id),trackerLeague(r));option(state,'','Todos');for(const k of [...new Set(rows.map(r=>r.estado).filter(Boolean))])option(state,k,k==='EVALUADO'?'Evaluados':k==='PENDIENTE'?'Pendientes':k);option(market,'','Los 7 resultados');for(const [k,t] of trackerMarkets)option(market,k,t);for(const [t,v] of [['Buscar',search],['Liga',league],['Estado',state],['Fecha México',day],['Mercado visible',market]]){const l=el('label',t);l.append(v);controls.append(l)}const info=el('p',undefined,'muted'),grid=el('div',undefined,'predgrid'),pages=el('div',undefined,'pager'),prev=el('button','Página anterior','btn secondary'),next=el('button','Página siguiente','btn secondary'),page=el('small');const offset=Number.isSafeInteger(j.offset)&&j.offset>=0?j.offset:Number($('offset')?.value||0),size=Number.isSafeInteger(j.page_size)&&j.page_size>0?j.page_size:50;prev.disabled=offset===0;next.disabled=rows.length<size||(typeof s.predicciones==='number'&&offset+rows.length>=s.predicciones);page.textContent='Desde '+(offset+1)+' · '+rows.length+' recibidos';function turn(o){if(!$('offset'))return;$('offset').value=String(Math.max(0,o));$('refresh').click()}prev.onclick=()=>turn(offset-size);next.onclick=()=>turn(offset+size);pages.append(prev,page,next);body.append(controls,el('p','Los filtros se aplican a la página recibida, no a toda la base. Usa la paginación para consultar otros registros.','muted'),info,grid,pages);root.append(panel('Pronósticos registrados',body));const norm=v=>String(v??'').normalize('NFD').replace(/[\u0300-\u036f]/g,'').toLowerCase();function draw(){const q=norm(search.value.trim()),rs=rows.filter(r=>(!q||norm([r.home_team,r.away_team,trackerLeague(r),r.id,r.fixture_id].join(' ')).includes(q))&&(!league.value||String(r.league_id)===league.value)&&(!state.value||r.estado===state.value)&&(!day.value||dateMX(r.kickoff)===day.value));grid.replaceChildren(...rs.map(r=>trackerCard(r,market.value)));info.textContent=rs.length+' de '+rows.length+' registros visibles';if(!rs.length)grid.append(el('p','No hay pronósticos con esos filtros en esta página.','notice'))}for(const v of [search,league,state,day,market])v.addEventListener(v===search?'input':'change',draw);draw();const summary=el('div');summary.append(table([{mercado:'1X2',brier:s.brier_1x2,logloss:s.logloss_1x2},{mercado:'OU25',brier:s.brier_over25,logloss:s.logloss_over25},{mercado:'BTTS',brier:s.brier_btts,logloss:s.logloss_btts}],['mercado','brier','logloss']),el('p','Resumen GEO devuelto por el lector. No es la cohorte pareada de Performance Lab.','muted'));root.append(panel('Métricas de bitácora',summary))}


function renderRisk(root,j){
 const s=j.resumen||{}, rows=Array.isArray(j.metricas)?j.metricas:[], trends=Array.isArray(j.tendencia)?j.tendencia:[], weeks=Array.isArray(j.semanas)?j.semanas:[];
 root.append(stats([['Pronósticos GEO',s.geo_total],['Pares evaluables',s.pares_evaluables]]));
 root.append(el('p','Evaluación probabilística de pares GEO–ADAPTIVE. No representa ganancias, pérdidas ni drawdown monetario.','notice'));
 if(!rows.length){root.append(el('p','Sin pares evaluables para los filtros seleccionados.','notice'));audit(root,j);return;}
 if(s.pares_evaluables<200)root.append(el('p','Muestra limitada: '+s.pares_evaluables+' encuentros. No permite declarar un modelo superior.','notice'));
 const names={OU25:'Goles 2.5',BTTS:'Ambos anotan','1X2':'Resultado 1X2'};
 const f=v=>typeof v==='number'&&Number.isFinite(v)?v.toFixed(4):'—';
 for(const k of ['1X2','OU25','BTTS']){
  const body=el('div'), rr=rows.filter(r=>r.mercado===k), tt=trends.filter(r=>r.mercado===k);
  for(const r of rr){const c=el('div',undefined,'predcard');c.append(el('h4',r.modelo==='ADAPTIVE'?'Adaptativo':'GEO'),stats([['Brier',f(r.brier)],['Log Loss',f(r.logloss)],['Desv. Brier',f(r.sd_brier)],['Desv. Log Loss',f(r.sd_logloss)],['Resultados con p < 20%',r.resultados_p_menor_20],['Prob. real mínima',percent(r.menor_prob_real)]]));body.append(c)}
  const t=tt.map(r=>({modelo:r.modelo,n_reciente:r.n_reciente??0,n_anterior:r.n_anterior??0,delta_brier:f(r.delta_brier),delta_logloss:f(r.delta_logloss),estado:r.estado==='MUESTRA_INSUFICIENTE'?'Muestra insuficiente':'Descriptivo'}));
  body.append(el('h4','Últimos 30 frente a 30 anteriores (aprox.)'),table(t),el('p','Se respetan los grupos de inicio simultáneo. Se requiere un mínimo de 30 en cada bloque. Un delta positivo significa mayor error; no es una prueba de deterioro.','muted'));
  const wk=weeks.filter(r=>r.mercado===k);if(wk.length)body.append(el('h4','Evolución semanal · UTC'),table(wk,['semana_utc','modelo','n','brier','logloss']));
  root.append(panel(names[k],body));
 }
 if(Array.isArray(j.diagnostico))root.append(panel('Diagnóstico de admisión',table(j.diagnostico)));
 audit(root,j);
}


function renderSettlementPreview(root,j){
 const banks=Array.isArray(j.catalogo)?j.catalogo:[],sel=$('economicBank');sel.replaceChildren();
 for(const b of banks){const o=el('option',`${b.name} · ${b.apuestas} registros`);o.value=b.id;sel.append(o)}
 root.append(el('p','Solo lectura. Resultado deportivo preliminar según el registro de BETAGS. No modifica apuestas, no confirma pagos ni liquida saldos. Los encuentros sin vínculo no se reconstruyen.','notice'));
 if(!j.bankroll){root.append(el('p','Sin bankroll propio.','notice'));audit(root,j);return}sel.value=j.bankroll.id;
 const status={SIN_VINCULACION:'Sin pronóstico vinculado',REVISAR_HUELLA_ECONOMICA:'Revisar huella económica',YA_LIQUIDADA_EN_ORIGEN:'Ya liquidada en origen',REVISAR_IDENTIDAD_O_CORTE:'Revisar identidad o corte',CONFLICTO_ARCHIVO:'Conflicto de resultados',REVISAR_MODELO_O_MERCADO:'Revisar modelo o mercado',ESPERANDO_INICIO:'Esperando inicio',ESPERANDO_RESULTADO:'Esperando resultado registrado',RESULTADO_NO_CONCILIADO:'Resultado no conciliado',MERCADO_NO_ADMITIDO:'Mercado no admitido',RESULTADO_DEPORTIVO_PRELIMINAR:'Resultado deportivo preliminar'};
 root.append(panel('Diagnóstico de esta página',stats(Object.entries(j.resumen_pagina||{}).map(([k,v])=>[status[k]||k,v]))));
 for(const r of j.rows||[]){const card=el('section',undefined,'panel');card.append(el('h3',r.partido||'Encuentro'),el('p',[r.mercado,r.seleccion,r.naturaleza,r.moneda].filter(Boolean).join(' · '),'muted'),el('p',status[r.estado]||r.estado,'notice'),el('p','Estado económico original: '+(r.estado_original||'—'),'muted'));if(r.prediction_id!=null)card.append(el('p','Pronóstico #'+r.prediction_id));if(Number.isInteger(r.hg)&&Number.isInteger(r.ag))card.append(stats([['Marcador registrado',r.hg+' – '+r.ag],['Resultado deportivo',r.resultado_deportivo]]),el('p','Resultado registrado en: '+mexDate(r.resultado_registrado_en)+' · No es fecha de pago.','muted'));root.append(card)}
 if(!j.rows?.length)root.append(el('p','Sin registros en esta página.','notice'));
 const nav=el('div',undefined,'row'),offset=j.offset||0,size=j.page_size||50;for(const [t,n,disabled] of [['Anterior',Math.max(0,offset-size),offset===0],['Siguiente',offset+size,offset+size>=(j.total_bankroll||0)]]){const b=el('button',t,'btn secondary');b.disabled=disabled;b.onclick=()=>{$('offset').value=String(n);$('refresh').click()};nav.append(b)}root.append(nav);audit(root,j);
}


function renderBankHistoryReset(root,bank){
 if(!bank?.id)return;
 const owner=session,ticket=serial,view=active.id,wrap=el('details',undefined,'history-reset'),body=el('div',undefined,'history-reset-body');
 const live=()=>session===owner&&serial===ticket&&active.id===view;
 const button=el('button','Consultar registros a borrar','btn secondary'),out=el('div');
 button.type='button';
 wrap.append(el('summary','Borrar historial del bankroll'),body);
 body.append(el('p','Esta acción elimina las apuestas y sus liquidaciones de '+bank.name+'. Conserva el bankroll, capital declarado, depósitos, retiros y comprobantes de envío de Telegram. No cancela apuestas reales.','notice warn'),button,out);
 root.append(panel('Administrar historial',wrap));
 button.onclick=async()=>{if(!live()||button.disabled)return;button.disabled=true;out.replaceChildren(el('p','Consultando historial…','muted'));try{
 const j=await rpc(owner,'betags_v23_bank_history_preview',{p_bankroll_id:bank.id},AbortSignal.timeout(20000));if(!live())return;
 if(j.estado!=='PREVIEW'||j.bankroll_id!==bank.id||!/^[a-f0-9]{32}$/.test(j.fingerprint)||!Number.isSafeInteger(j.bets)||!Number.isSafeInteger(j.parallel))throw Error('Vista previa no conciliada');
 out.replaceChildren(stats([['Apuestas',j.bets],['Paralelas',j.parallel],['Pendientes',j.pending]]));
 if(j.bets+j.parallel===0){out.append(el('p','Este historial está vacío.','muted'));return;}
 const form=el('form'),label=el('label','Escribe BORRAR para confirmar'),input=el('input'),confirm=el('button','Borrar historial definitivamente','btn danger-action'),msg=el('p',undefined,'muted');
 input.type='text';input.autocomplete='off';input.placeholder='BORRAR';input.required=true;input.maxLength=6;label.append(input);confirm.type='submit';confirm.disabled=true;
 input.oninput=()=>{confirm.disabled=input.value!=='BORRAR'};
 form.append(el('p','Se eliminarán incluso las apuestas pendientes. No se puede deshacer desde la aplicación.','notice error'),label,confirm,msg);out.append(form);
 form.onsubmit=async e=>{e.preventDefault();if(!live()||confirm.disabled||input.value!=='BORRAR')return;confirm.disabled=true;input.disabled=true;button.disabled=true;msg.textContent='Borrando historial…';try{
 const q=await rpc(owner,'betags_v23_clear_bank_history',{p_bankroll_id:bank.id,p_expected_hash:j.fingerprint,p_confirmation:input.value},AbortSignal.timeout(25000));if(!live())return;
 if(q.estado==='HISTORIAL_CAMBIO'){out.replaceChildren(el('p','El historial cambió. Consulta nuevamente antes de confirmar.','notice warn'));return;}
 if(!['BORRADO','VACIO'].includes(q.estado))throw Error('Borrado no confirmado');
 showMsg('message','Historial eliminado: '+(q.deleted_bets+q.deleted_parallel)+' registros.');$('offset').value='0';$('refresh').click();
 }catch(e){if(live()){msg.textContent='No confirmado: '+e.message+'. Consulta el historial antes de repetir.';input.disabled=false;confirm.disabled=false;}}finally{if(live())button.disabled=false}};
 }catch(e){if(live())out.replaceChildren(el('p',e.message,'notice error'));}finally{if(live())button.disabled=false}};
}
function telegramAlertCards(rows){
 const wrap=el('div',undefined,'telegram-alert-list'),groups=new Map();
 for(const r of rows){const t=r.telegram;if(!t||!Number.isSafeInteger(t.draft_id))continue;if(!groups.has(t.draft_id))groups.set(t.draft_id,[]);groups.get(t.draft_id).push(r)}
 const num=(v,d=2)=>v==null||!Number.isFinite(Number(v))?'—':Number(v).toFixed(d);
 const crestId=v=>typeof v==='string'?Number(v.match(/^https:\/\/media\.api-sports\.io\/football\/teams\/(\d+)\.png$/)?.[1]):NaN;
 for(const rs of groups.values()){
 const t=rs[0].telegram,card=el('article',undefined,'telegram-match-card'),header=el('div',undefined,'telegram-card-header'),head=el('div',undefined,'telegram-card-kicker');
 const final=t.final_result,finished=final&&Number.isInteger(final.hg)&&Number.isInteger(final.ag)&&final.hg>=0&&final.ag>=0;head.append(el('span',finished?'TELEGRAM · FINALIZADO':'TELEGRAM · ALERTA ENVIADA','telegram-tag'),el('small','Mensaje #'+t.message_id));
 const teams=el('div',undefined,'telegram-teams');teams.append(teamIdentity(t.home,t.home_logo,crestId(t.home_logo)),el('b',finished?final.hg+' – '+final.ag:'VS','telegram-versus'),teamIdentity(t.away,t.away_logo,crestId(t.away_logo)));
 header.append(head,el('p',t.league||'Liga','telegram-league'),teams,el('p','Inicio · '+mexDate(t.kickoff),'telegram-time'));
 card.append(header);const picks=el('div',undefined,'telegram-picks');
 for(const r of rs){const p=el('section',undefined,'telegram-pick'),top=el('div',undefined,'telegram-pick-top'),caption=el('div');
 caption.append(el('small',r.market||'Mercado'),el('strong',r.selection||'Selección'),el('small',r.bookmaker||'Casa'));
 const outcome=r.outcome||r.status,st=el('span',outcome==='WON'?'Ganada':outcome==='LOST'?'Perdida':'Pendiente','telegram-status '+(outcome==='WON'?'good':outcome==='LOST'?'error':'warn'));
 top.append(caption,st);p.append(top,el('p',t.model==='ADAPTIVE'?'Poisson adaptativo':t.model==='GEO'?'Poisson geométrico':t.model,'telegram-model'));
 const metrics=el('div',undefined,'telegram-metrics');for(const [k,v,cl] of [['Probabilidad',r.prob==null?'—':num(r.prob,1)+'%',''],['Cuota',num(r.bookie_odds),''],['Cuota justa',num(r.fair_odds),''],['EV estimado',r.ev==null?'—':(Number(r.ev)>=0?'+':'')+num(r.ev)+'%',Number(r.ev)>=0?'good':'error']]){const cell=el('div');cell.append(el('small',k),el('b',v,cl));metrics.append(cell)}
 p.append(metrics,el('small','🛡 Confianza original: '+botConfidence(r).label,'muted'),el('small','Stake simulado: '+num(r.stake)+' MXN','muted'));const profit=r.profit??r.beneficio_estimado;if((outcome==='WON'||outcome==='LOST')&&profit!=null&&Number.isFinite(Number(profit)))p.append(el('b',(Number(profit)>=0?'+':'')+num(profit)+' MXN',Number(profit)>=0?'good':'error'));picks.append(p)}
 card.append(picks);const foot=el('div',undefined,'telegram-card-foot');foot.append(el('p',t.historical_at_send?'⚠ Cuota histórica al enviar · verificar precio':'Cuota reciente al enviar',t.historical_at_send?'warn':'muted'),el('small','Precio actualizado: '+mexDate(t.quote_updated_at)),el('small','Enviada: '+mexDate(t.sent_at)),el('small','Pronóstico #'+t.prediction_id+' · Captura #'+t.snapshot_id));card.append(foot);wrap.append(card)
 }
 return wrap;
}


function renderScopedLedger(root,j,isTelegram){
 const scope=isTelegram?'TELEGRAM':'PERSONAL',b=j.bankroll,s=j.resumen,rows=j.rows;
 if(j.scope!==scope||!b?.id||!s||!Array.isArray(rows)){root.append(el('p','No se pudo verificar el historial.','notice error'));return;}
 const title=el('div',undefined,'ledger-title'),name=el('div');name.append(el('h3',isTelegram?'Alertas registradas':'Mis apuestas'),el('small',isTelegram?'Simulación · sin dinero real':b.name));title.append(name);
 const openBank=()=>{select('economicblock');const field=$('economicBank'),o=el('option','Bankroll seleccionado');o.value=b.id;field.append(o);field.value=b.id;$('refresh').click()};
 if(!isTelegram){const add=el('button','Registrar apuesta','btn');add.type='button';add.onclick=()=>{select('register');const sel=$('economicBank'),o=el('option','Bankroll Principal');o.value=b.id;sel.append(o);sel.value=b.id;$('refresh').click()};title.append(add)}
 else {const rules=el('button','Reglas de Telegram','btn secondary');rules.type='button';rules.onclick=()=>select('notifyaudit');title.append(rules)}
 root.append(title,stats([['Registros',s.registros],['Pendientes',s.pendientes],['Ganadas',s.ganadas],['Perdidas',s.perdidas]]));
 const list=el('div',undefined,'ledger-list'),num=v=>v==null||!Number.isFinite(Number(v))?'—':Number(v).toFixed(2),percent=v=>v==null||!Number.isFinite(Number(v))?'—':Number(v).toFixed(1)+'%';
 if(isTelegram)list.append(telegramAlertCards(rows));
 else for(const r of rows){const card=el('article',undefined,'predcard ledger-card'),head=el('div',undefined,'ledger-title'),name=el('div'),state=r.status==='WON'?'Ganada':r.status==='LOST'?'Perdida':r.status==='PENDING'?'Pendiente':r.status||'Sin estado';name.append(el('h3',r.match||'Encuentro'),el('small',[r.league,r.date].filter(Boolean).join(' · ')));head.append(name,el('span',state,'telegram-status '+(r.status==='WON'?'good':r.status==='LOST'?'error':'warn')));card.append(head,el('h4',[r.market,r.selection].filter(Boolean).join(' · ')),el('small',r.bookmaker||'Casa no indicada'),stats([['Probabilidad',percent(r.prob)],['Cuota',num(r.bookie_odds)],['Cuota justa',num(r.fair_odds)],['EV estimado',percent(r.ev)],['Stake',num(r.stake)],['Beneficio estimado',num(r.beneficio_estimado)]]));card.append(el('small','🛡 Confianza original: '+botConfidence(r).label,'muted'));if(r.admision!=='ADMITIDA')card.append(el('p','Revisar registro','warn'));list.append(card)}
 if(isTelegram&&rows.some(r=>!r.telegram))list.append(el('p','Hay registros confirmados con detalles no conciliados. Consulta el bankroll.','notice warn'));
 if(!rows.length){const empty=el('div',undefined,'ledger-empty');empty.append(el('strong',isTelegram?'Sin alertas registradas':'Aún no tienes apuestas registradas'),el('p',isTelegram?'Las alertas confirmadas aparecerán aquí automáticamente.':'Los pronósticos de BETAGS no se añaden a tu bitácora personal.','muted'));list.append(empty)}
 const offset=j.offset||0,size=j.page_size||50;
 if(offset>0||s.registros>size){const nav=el('div',undefined,'row');for(const [t,n,disabled] of [['Anterior',Math.max(0,offset-size),offset===0],['Siguiente',offset+size,offset+size>=s.registros]]){const btn=el('button',t,'btn secondary');btn.disabled=disabled;btn.onclick=()=>{$('offset').value=String(n);$('refresh').click()};nav.append(btn)}list.append(nav)}
 root.append(list);const bankLink=el('button','Ver bankroll y liquidaciones','btn secondary');bankLink.type='button';bankLink.onclick=openBank;root.append(bankLink);audit(root,j);
}

function renderEconomic(root,j){
 const banks=Array.isArray(j.catalogo)?j.catalogo:[], sel=$('economicBank');
 sel.replaceChildren();
 if(!banks.length){const o=el('option','Sin bankrolls');o.value='';sel.append(o);root.append(el('p','No hay bankrolls propios disponibles.','notice'));audit(root,j);return;}
 for(const b of banks){const o=el('option',String(b.name||b.id)+' · '+b.apuestas+' registros');o.value=b.id;sel.append(o)}
 if(!j.bankroll||!j.resumen){root.append(el('p','No se recibió un resumen de bankroll.','notice error'));audit(root,j);return;}
 sel.value=j.bankroll.id;
 const blockLink=el('button','Bankroll y riesgo económico · V13','btn secondary');blockLink.onclick=()=>{const bank=sel.value;select('economicblock');const o=el('option','Bankroll seleccionado');o.value=bank;$('economicBank').append(o);$('economicBank').value=bank;$('refresh').click()};root.append(blockLink,el('p','Esta vista incorpora los cierres simulados conciliados de Telegram. Los documentos y el riesgo se consultan en Bankroll y riesgo económico.','notice'));
 const docLink=el('button','Documentar historial','btn secondary');docLink.onclick=()=>{const bank=sel.value;select('documents');const choice=el('option','Bankroll seleccionado');choice.value=bank;$('economicBank').append(choice);$('economicBank').value=bank;$('refresh').click()};root.append(docLink);const previewLink=el('button','Vista previa de liquidación','btn secondary');previewLink.onclick=()=>{const bank=sel.value;select('settlement');const o=el('option','Bankroll seleccionado');o.value=bank;$('economicBank').append(o);$('economicBank').value=bank;$('refresh').click()};root.append(previewLink); const regLink=el('button','Registrar operación','btn secondary');regLink.onclick=()=>{const bank=sel.value;select('register');const choice=el('option','Bankroll seleccionado');choice.value=bank;$('economicBank').append(choice);$('economicBank').value=bank;$('refresh').click()};root.append(regLink);
 const b=j.bankroll,s=j.resumen, rows=Array.isArray(j.rows)?j.rows:[];
 renderBankHistoryReset(root,b);
 const amount=v=>typeof v==='number'&&Number.isFinite(v)?v.toLocaleString('es-MX',{minimumFractionDigits:2,maximumFractionDigits:2}):'—';
 const pct=v=>typeof v==='number'&&Number.isFinite(v)?(100*v).toFixed(2)+'%':'—';
 root.append(el('p','Moneda y naturaleza real/simulada no confirmadas. Beneficio reconstruido por cuota, stake y estado WON/LOST; no acredita pagos reales. Sin suma entre bankrolls.','notice'));
 const hero=el('div');hero.append(stats([['Beneficio estimado',amount(s.beneficio_estimado)],['Yield estimado',pct(s.yield_estimado)],['Acierto',pct(s.acierto)],['Cuota media liquidada',amount(s.cuota_media_liquidada)],['Stake liquidado',amount(s.stake_liquidado)],['Stake pendiente',amount(s.stake_pendiente)]]));root.append(panel(b.name||'Bankroll',hero));
 root.append(stats([['Registros',s.registros],['Liquidadas admitidas',s.liquidadas],['Ganadas',s.ganadas],['Perdidas',s.perdidas],['Pendientes admitidas',s.pendientes],['Excluidas',s.excluidas]]));
 const cash=el('div');cash.append(stats([['Inicial registrado',amount(b.initial)],['Depósitos registrados',amount(b.total_deposited)],['Retiros registrados',amount(b.total_withdrawn)],['Movimientos de caja',b.movimientos]]),el('p','Saldo no conciliado.','muted'));root.append(panel('Capital declarado · No conciliado',cash));
 if(s.liquidadas<30)root.append(el('p','Muestra descriptiva escasa. El rendimiento observado no predice resultados futuros.','notice'));
 if(b.paralelas||s.excluidas||j.apuestas_sin_bank_propio)root.append(el('p','Registros separados: '+(b.paralelas??0)+' en parallel_bets; '+(s.excluidas??0)+' excluidos de este bank; '+(j.apuestas_sin_bank_propio??0)+' sin bank propio (global del usuario).','notice'));
 const markets=(j.mercados||[]).map(m=>({mercado:m.mercado,liquidadas:m.liquidadas,ganadas:m.ganadas,stake:amount(m.stake_liquidado),beneficio:amount(m.beneficio_estimado),yield:pct(m.yield_estimado)}));root.append(panel('Rendimiento por mercado',table(markets)));
 const list=el('div');const status={WON:'Ganada',LOST:'Perdida',PENDING:'Pendiente'};
 list.append(telegramAlertCards(rows));
 for(const r of rows.filter(x=>!x.telegram)){const card=el('div',undefined,'predcard');card.append(el('h4',r.match||'Encuentro sin nombre'),el('p',[r.league,r.date].filter(Boolean).join(' · '),'muted'),el('p',[r.market,r.selection].filter(Boolean).join(' · ')),stats([['Estado',status[r.status]||r.status||'No definido'],['Cuota registrada',amount(r.bookie_odds)],['Stake',amount(r.stake)],['Beneficio estimado',amount(r.beneficio_estimado)]]));if(r.admision!=='ADMITIDA')card.append(el('p','Excluida: '+r.admision,'notice'));list.append(card)}
 if(!rows.length)list.append(el('p','Sin registros en esta página.','muted'));
 const nav=el('div',undefined,'row');const offset=j.offset||0, size=j.page_size||50;
 for(const [title,next,disabled] of [['Anterior',Math.max(0,offset-size),offset===0],['Siguiente',offset+size,offset+size>=s.registros]]){const button=el('button',title,'btn secondary');button.disabled=disabled;button.onclick=()=>{$('offset').value=String(next);$('refresh').click()};nav.append(button)}
 list.append(el('p',rows.length+' registros en página · '+s.registros+' en el bankroll','muted'),nav);root.append(panel('Historial de apuestas',list));
 const diag=el('details',undefined,'technical-details');diag.append(el('summary','Diagnóstico de registros'),table(j.diagnostico||[]));root.append(diag);audit(root,j);
}

function renderEconomicDocs(root,j){
 const banks=Array.isArray(j.catalogo)?j.catalogo:[],sel=$('economicBank');sel.replaceChildren();
 for(const b of banks){const o=el('option',`${b.name} · ${b.apuestas} registros`);o.value=b.id;sel.append(o)}
 if(!j.bankroll){root.append(el('p','Sin bankroll propio.','notice'));return}
 sel.value=j.bankroll.id;const s=j.resumen||{},rows=j.rows||[];
 root.append(el('p','Documentación manual de apuestas ya registradas. No modifica apuestas ni realiza operaciones con casas de apuestas. Los pagos son declarados por ti; no verificamos recibos.','notice'),stats([['Registros',s.registros],['Documentados',s.documentados],['Pagos documentados',s.pagos_documentados],['Por revisar',s.por_revisar]]));
 root.append(panel('Pagos declarados · Por moneda y naturaleza',table(j.grupos_pago||[])));
 const status={WON:'Ganada',LOST:'Perdida',PENDING:'Pendiente'};
 function localInput(v){if(!v)return '';const d=new Date(v);if(!Number.isFinite(d.getTime()))return '';const p=n=>String(n).padStart(2,'0');return `${d.getFullYear()}-${p(d.getMonth()+1)}-${p(d.getDate())}T${p(d.getHours())}:${p(d.getMinutes())}:${p(d.getSeconds())}`}
 for(const r of rows){const card=el('section',undefined,'panel'),d=r.documento||{};
 card.append(el('h3',r.match||'Encuentro'),el('p',[r.league,r.market,r.selection,status[r.status]||r.status].filter(Boolean).join(' · '),'muted'),stats([['Stake',r.stake],['Cuota',r.bookie_odds]]),el('p',r.coincide?'Documentación vigente':r.documento?'El original cambió; revisar datos antes de guardar':'Sin documentar','notice'));
 const trace=el('details'),traceBody=el('div'),traceBtn=el('button','Consultar vínculo','btn secondary');traceBtn.type='button';trace.append(el('summary','Pronóstico asociado'),traceBtn,traceBody);card.append(trace);
 const traceSession=session,traceSerial=serial;traceBtn.onclick=async()=>{if(!traceSession||traceSession!==session||traceSerial!==serial)return;traceBtn.disabled=true;try{const x=await rpc(traceSession,'betags_v1_read_economic_prediction_link',{p_bet_id:r.id},AbortSignal.timeout(20000));if(traceSerial!==serial||traceSession!==session||!card.isConnected)return;traceBody.replaceChildren();if(x?.estado==='SIN_VINCULACION'){traceBody.append(el('p','Sin pronóstico asociado; no se reconstruye.','muted'));return}if(!['VINCULADA','REVISAR_VINCULACION'].includes(x?.estado)||!x.registro||x.registro.bet_id!==r.id)throw Error('Respuesta de vínculo no conciliada.');const a=x.registro;traceBody.append(el('p',x.estado==='VINCULADA'?'Vínculo registrado':'Registro original cambió: requiere revisión','notice'),el('p',`Pronóstico #${a.prediction_id} · ${a.model} · ${a.model_version}`),el('p',`${a.market} · ${a.selection} · Probabilidad original ${percent(a.probability)}`),el('p','Modelo registrado: '+mexDate(a.model_recorded_at)+' · Vínculo: '+mexDate(a.linked_at),'muted'));}catch(e){if(traceSerial===serial&&traceSession===session)traceBody.replaceChildren(el('p',e.message,'notice error'))}finally{traceBtn.disabled=false}};
 if(!r.admisible){card.append(el('p','Tipo o datos no admitidos.','muted'));root.append(card);continue}
 const detail=el('details'),form=el('form');detail.append(el('summary','Documentar o corregir registro'),form);
 const field2=(name,type,val)=>{const l=el('label',name),i=el('input');i.type=type;i.value=val??'';l.append(i);form.append(l);return i};
 const currency=field2('Moneda (código de 3 letras)','text',d.currency);currency.required=true;currency.maxLength=3;currency.pattern='[A-Za-z]{3}';currency.placeholder='MXN, USD, EUR…';
 const l=el('label','Naturaleza'),nature=el('select');nature.required=true;for(const [v,t] of [['','Selecciona'],['REAL','Real'],['SIMULADA','Simulada']]){const o=el('option',t);o.value=v;nature.append(o)}nature.value=d.nature||'';l.append(nature);form.append(l);
 const placed=field2('Fecha real de registro (opcional; hora del dispositivo)','datetime-local',localInput(d.placed_at));placed.step='1';
 let settled=null,payout=null;if(r.status!=='PENDING'){settled=field2('Fecha de liquidación (hora del dispositivo)','datetime-local',r.coincide?localInput(d.settled_at):'');settled.step='1';payout=field2('Retorno total recibido, incluido stake si se devolvió','number',r.coincide?d.payout:'');payout.min='0';payout.step='any';form.append(el('small','Deja ambos campos vacíos si desconoces el pago o la fecha. No uses la fecha del partido como sustituto.'));}
 const cl=el('label'),check=el('input');check.type='checkbox';check.required=true;check.style.width='auto';cl.style.display='flex';cl.append(check,el('span','Confirmo que los datos corresponden a este registro.'));form.append(cl);
 const button=el('button','Guardar documentación','btn'),msg=el('p','','notice');button.type='submit';msg.hidden=true;form.append(button,msg);const captured=session,bank=j.bankroll.id,viewSerial=serial;
 form.onsubmit=async e=>{e.preventDefault();if(!session||session!==captured||active.id!=='documents'||serial!==viewSerial)return;button.disabled=true;msg.hidden=false;msg.textContent='Guardando…';
 try{const iso=i=>i?.value?new Date(i.value).toISOString():null,hasPayout=!!payout&&payout.value!=='';if(Boolean(settled?.value)!==hasPayout)throw Error('Completa pago y fecha juntos, o deja ambos vacíos.');const amount=hasPayout?Number(payout.value):null;if(amount!==null&&(!Number.isFinite(amount)||amount<0))throw Error('Importe inválido.');const result=await rpc(captured,'betags_v1_document_economic_bet',{p_bet_id:r.id,p_bankroll_id:bank,p_currency:currency.value.trim().toUpperCase(),p_nature:nature.value,p_placed_at:iso(placed),p_settled_at:iso(settled),p_payout:amount,p_expected_revision:d.revision??0,p_expected_source_hash:r.source_hash},AbortSignal.timeout(20000));if(result?.estado!=='DOCUMENTADO')throw Error('No se confirmó el guardado.');if(session===captured&&active.id==='documents'&&serial===viewSerial){msg.textContent='Documentación guardada. Actualizando…';$('refresh').click()}}
 catch(err){msg.textContent='No se confirmó el guardado: '+err.message+'. Consulta de nuevo antes de reintentar.';msg.classList.add('error');}finally{button.disabled=false}};
 card.append(detail);root.append(card)}
 if(!rows.length)root.append(el('p','Sin registros para documentar.','notice'));
 const nav=el('div',undefined,'row'),offset=j.offset||0,size=j.page_size||50;for(const [t,n,disabled] of [['Anterior',Math.max(0,offset-size),offset===0],['Siguiente',offset+size,offset+size>=s.registros]]){const b=el('button',t,'btn secondary');b.disabled=disabled;b.onclick=()=>{$('offset').value=String(n);$('refresh').click()};nav.append(b)}root.append(nav);audit(root,j);
}


function renderEconomicRegister(root,j){
 const sel=$('economicBank'),banks=Array.isArray(j.catalogo)?j.catalogo:[];sel.replaceChildren();
 for(const b of banks){const o=el('option',`${b.name} · ${b.apuestas} registros`);o.value=b.id;sel.append(o)}
 if(!j.bankroll){root.append(el('p','Sin bankroll propio.','notice'));return}sel.value=j.bankroll.id;
 const bank=j.bankroll.id, summary=j.resumen||{}, draft=linkDraft;
 root.append(el('p','Solo registra una operación que ya realizaste o simulaste. No envía apuestas ni recomienda importes. El capital sigue sin conciliar.','notice'));
 if(draft){const notice=el('div',undefined,'panel'),cancel=el('button','Cancelar vínculo y volver a registro manual','btn secondary');cancel.type='button';cancel.onclick=()=>{linkDraft=null;render(j)};notice.append(el('h3','Vinculación · Pronóstico #'+draft.row.id),el('p',draft.row.home_team+' vs '+draft.row.away_team),el('p','Inicio registrado: '+mexDate(draft.row.kickoff),'muted'),cancel);root.append(notice)}
 if(summary.registros!==summary.documentados){root.append(el('p','Este bankroll tiene registros sin documentación vigente. Para evitar mezclar moneda o naturaleza, selecciona un bankroll vacío compatible o documenta primero su historial.','notice'));return}
 const form=el('form');const group=el('div',undefined,'formgrid');form.append(group);
 function inp(label,type,extra={}){const l=el('label',label),i=el('input');i.type=type;i.required=true;Object.assign(i,extra);l.append(i);group.append(l);return i}
 function choice(label,values){const l=el('label',label),i=el('select');i.required=true;for(const [v,t] of values){const o=el('option',t);o.value=v;i.append(o)}l.append(i);group.append(l);return i}
 const league=inp('Liga','text',{maxLength:160}),matchName=inp('Encuentro (equipos)','text',{maxLength:220}),date=inp('Fecha del encuentro','date'),placed=inp('Fecha y hora real de colocación (hora del dispositivo)','datetime-local',{step:'1'});
 const market=choice('Mercado',[['','Selecciona'],['1X2','Resultado 1X2'],['OU25','Over / Under 2.5'],['BTTS','Ambos anotan']]);
 const selection=choice('Selección',[['','Selecciona mercado']]);
 let model=null;const modelInfo=el('p','','muted');
 if(draft){league.value=trackerLeague(draft.row);matchName.value=draft.row.home_team+' vs '+draft.row.away_team;date.value=dateMX(draft.row.kickoff);for(const i of [league,matchName,date])i.readOnly=true;model=choice('Modelo original',[['','Selecciona'],...draft.models.map(m=>[m.modelo,m.modelo])]);group.append(modelInfo)}
 const selections={ '1X2':[['LOCAL','Local'],['EMPATE','Empate'],['VISITANTE','Visitante']],OU25:[['OVER_25','Over 2.5'],['UNDER_25','Under 2.5']],BTTS:[['BTTS_SI','Sí'],['BTTS_NO','No']]};
 function updateModelInfo(){if(!draft)return;const m=draft.models.find(x=>x.modelo===model.value),k=['LOCAL','EMPATE','VISITANTE','OVER_25','UNDER_25','BTTS_SI','BTTS_NO'].indexOf(selection.value),p=m?.probabilidades?.[k];modelInfo.textContent=isProb(p)?'Probabilidad original: '+percent(p)+' · Registrada: '+mexDate(m.registrado_en)+' · Confianza histórica: '+v24ConfidenceText(v24ConfidenceEntry(draft.row.confianzas,market.value,m.modelo,m.modelo))+' (referencia, no se guarda en este registro)':'Selecciona modelo, mercado y selección disponibles.';}
 market.onchange=()=>{selection.replaceChildren();for(const [v,t] of [['','Selecciona'],...(selections[market.value]||[])]){const o=el('option',t);o.value=v;selection.append(o)}updateModelInfo()};
 if(model){model.onchange=()=>{for(const o of market.options)if(o.value==='1X2')o.disabled=model.value==='ISOTONIC';if(model.value==='ISOTONIC'&&market.value==='1X2'){market.value='';market.onchange()}updateModelInfo()};selection.onchange=updateModelInfo;updateModelInfo()}
 if(!draft)group.append(el('p','Confianza: no registrada en operaciones manuales sin pronóstico vinculado.','muted'));
 const odds=inp('Cuota decimal registrada','number',{step:'any',min:'1.00000001',max:'1000000'}),stake=inp('Importe ya registrado','number',{step:'any',min:'0.00000001',max:'1000000000'}),book=inp('Casa o fuente de registro','text',{maxLength:160});
 
 if(draft?.choice&&model){
 const c=draft.choice;model.value=c.model;model.onchange();market.value=c.market;market.onchange();selection.value=c.selection;updateModelInfo();model.disabled=market.disabled=selection.disabled=true;
 const quoteAt=Date.parse(c.quoteAt),fresh=c.odds!==null&&Number.isFinite(quoteAt)&&quoteAt<=Date.now()&&Date.now()-quoteAt<=3600000&&Date.now()<Date.parse(draft.row.kickoff)-900000;
 if(fresh){odds.value=String(c.odds);book.value=c.book||'';}
 const calc=el('p','','notice');
 const update=()=>{const m=draft.models.find(x=>x.modelo===model.value),i=cardSelections.findIndex(x=>x[0]===market.value&&x[1]===selection.value),p=m?.probabilidades?.[i],v=proMarketValues(p,{odds:Number(odds.value)});calc.textContent=v.ev!==null?'Probabilidad '+percent(v.p)+' · Cuota justa '+(v.fair===null?'—':dec(v.fair))+' · EV teórico '+(v.ev*100).toFixed(2)+'%':'Introduce la cuota realmente registrada.';};
 odds.addEventListener('input',update);update();group.append(calc,el('p',fresh?'Cuota precargada; confirma el dato de tu operación.':'No hay cuota vigente precargada. Escribe la cuota de tu operación.','muted'));
 }
 const currency=inp('Moneda (3 letras)','text',{maxLength:3,pattern:'[A-Za-z]{3}',placeholder:'MXN, USD, EUR'}),nature=choice('Naturaleza',[['','Selecciona'],['REAL','Real'],['SIMULADA','Simulada']]);
 const check=el('input'),cl=el('label');check.type='checkbox';check.required=true;check.style.width='auto';cl.style.display='flex';cl.append(check,el('span','Confirmo que esta operación ya fue realizada o simulada y que sus datos son correctos.'));
 const button=el('button','Guardar registro','btn'),msg=el('p','','notice');button.type='submit';msg.hidden=true;form.append(cl,button,msg);root.append(panel('Nueva operación manual',form));
 const captured=session, viewSerial=serial;let frozen=null,finished=false;
 form.onsubmit=async e=>{e.preventDefault();if(finished||!session||session!==captured||serial!==viewSerial||active.id!=='register')return;msg.hidden=false;msg.classList.remove('error');button.disabled=true;
 try{
 if(!frozen){const datePlaced=new Date(placed.value);if(!Number.isFinite(datePlaced.getTime())||datePlaced.getTime()>Date.now())throw Error('Fecha real inválida o futura.');const q=Number(odds.value),st=Number(stake.value);if(!Number.isFinite(q)||q<=1||!Number.isFinite(st)||st<=0)throw Error('Importes inválidos.');
 frozen={p_request_id:crypto.randomUUID(),p_bankroll_id:bank,p_match_date:date.value,p_league:league.value.trim(),p_match:matchName.value.trim(),p_market:market.value,p_selection:selection.value,p_odds:odds.value,p_stake:stake.value,p_bookmaker:book.value.trim(),p_currency:currency.value.trim().toUpperCase(),p_nature:nature.value,p_placed_at:datePlaced.toISOString(),p_confirm:check.checked};
 if(draft){const m=draft.models.find(x=>x.modelo===model.value);const k=['LOCAL','EMPATE','VISITANTE','OVER_25','UNDER_25','BTTS_SI','BTTS_NO'].indexOf(selection.value);if(!m||!isProb(m.probabilidades?.[k])||datePlaced.getTime()<Date.parse(m.registrado_en)||Date.now()>=Date.parse(draft.row.kickoff)-300000){frozen=null;throw Error('Modelo, selección o fecha de colocación fuera del corte permitido.');}delete frozen.p_match_date;delete frozen.p_league;delete frozen.p_match;frozen.p_prediction_id=draft.row.id;frozen.p_model=model.value;}
 for(const i of group.querySelectorAll('input,select'))i.disabled=true;check.disabled=true;}
 msg.textContent='Guardando registro…';const result=await rpc(captured,draft?'betags_v1_register_linked_economic_bet':'betags_v1_register_economic_bet',frozen,AbortSignal.timeout(20000));
 if(!['REGISTRADO','YA_REGISTRADO'].includes(result?.estado))throw Error('No se confirmó el registro.');finished=true;if(session!==captured||serial!==viewSerial)return;msg.textContent='Registro confirmado: '+result.bet_id+(draft?' · Pronóstico vinculado #'+draft.row.id:'')+'. Pendiente de liquidación.';button.textContent='Registro guardado';
 const back=el('button','Consultar historial','btn secondary');back.type='button';back.onclick=()=>{if(j.bankroll.name==='Bankroll Principal'){select('personal');return;}select('economic');const o=el('option','Bankroll seleccionado');o.value=bank;$('economicBank').append(o);$('economicBank').value=bank;$('refresh').click()};form.append(back);
 }catch(err){msg.classList.add('error');msg.textContent='No se confirmó: '+err.message+(frozen?'. Puedes reintentar esta misma solicitud sin cambiar datos. Si sales, consulta el historial antes de crear otra.':'');button.textContent=frozen?'Reintentar misma solicitud':'Guardar registro';}finally{button.disabled=finished}};
}

function renderEconomicBlock(root,j){
 const sel=$('economicBank');sel.replaceChildren();for(const b of j.catalogo||[]){const o=el('option',`${b.name} · ${b.apuestas} registros`);o.value=b.id;sel.append(o)}if(j.bankroll)sel.value=j.bankroll.id;
 const amount=v=>v===null||v===undefined||!Number.isFinite(Number(v))?'—':Number(v).toLocaleString('es-MX',{minimumFractionDigits:2,maximumFractionDigits:2});
 const pct=v=>v==null?'—':(100*Number(v)).toFixed(2)+'%';
 const s=j.resumen||{},p=j.perfil,c=j.caja||{};
 root.append(el('p','Saldo real no conciliado.','muted'));
 root.append(el('p',j.cierre_simulado_habilitado===true?'Liquidación simulada disponible.':'Liquidación simulada desactivada.','muted'));
 const bank=j.bankroll?.id;
 const captured=session, ticket=serial;
 function refreshBank(id){if(session!==captured||serial!==ticket)return;if(id){let o=Array.from(sel.options).find(x=>x.value===id);if(!o){o=el('option','Bankroll creado');o.value=id;sel.append(o)}sel.value=id;}$('offset').value='0';$('refresh').click()}
 function formSection(title,defs,submitName,build,success){const details=el('details'),form=el('form'),grid=el('div',undefined,'formgrid'),controls={};details.append(el('summary',title),form);form.append(grid);for(const d of defs){const l=el('label',d.label),i=el(d.options?'select':'input');if(d.options){for(const [v,t] of d.options){const o=el('option',t);o.value=v;i.append(o)}}else{i.type=d.type||'text';Object.assign(i,d.props||{})}i.required=true;controls[d.key]=i;l.append(i);grid.append(l)}const cl=el('label'),ck=el('input');ck.type='checkbox';ck.required=true;ck.style.width='auto';cl.style.display='flex';cl.append(ck,el('span','Confirmo que son datos declarados correctos; no es una transferencia ni una orden.'));const btn=el('button',submitName,'btn'),msg=el('p','','notice');btn.type='submit';msg.hidden=true;form.append(cl,btn,msg);let frozen=null,finished=false;form.onsubmit=async ev=>{ev.preventDefault();if(finished||session!==captured||ticket!==serial)return;btn.disabled=true;msg.hidden=false;msg.classList.remove('error');try{if(!frozen){frozen=build(controls,ck.checked);for(const x of Object.values(controls))x.disabled=true;ck.disabled=true}const answer=await rpc(captured,frozen.name,frozen.args,AbortSignal.timeout(20000));if(!['CREADO','YA_CREADO','REGISTRADO','YA_REGISTRADO'].includes(answer?.estado))throw Error('Respuesta no confirmada');finished=true;msg.textContent='Guardado confirmado';btn.textContent='Guardado';success(answer)}catch(e){msg.classList.add('error');msg.textContent=e.message+(frozen?' · Reintenta la misma solicitud; si sales, consulta antes de repetir.':'');btn.textContent=frozen?'Reintentar misma solicitud':submitName}finally{btn.disabled=finished}};root.append(panel(title,details));}
 // Creación de bankrolls deshabilitada en la interfaz: conservar Principal y Telegram.
 if(!bank){root.append(el('p','No hay bankroll seleccionado.','notice'));audit(root,j);return}
 renderBankHistoryReset(root,j.bankroll);
 const bankName=j.bankroll.name||'Bankroll';root.append(panel(bankName,stats([['Registros',s.registros],['Liquidadas simuladas',s.cierres_simulados],['Pagos declarados',s.pagos_declarados],['Pendientes',s.pendientes],['Por revisar',s.excluidos]])));
 if(p){root.append(panel('Perfil del bankroll',stats([['Moneda',p.currency],['Naturaleza',p.nature],['Capital inicial declarado',amount(p.initial_declared)],['Depósitos declarados V12',amount(c.depositos_declarados)],['Retiros declarados V12',amount(c.retiros_declarados)],['Saldo conciliado','No disponible']])));
 formSection('Movimiento de caja',[{key:'kind',label:'Tipo',options:[['','Selecciona'],['DEPOSITO','Depósito ya realizado'],['RETIRO','Retiro ya realizado']]},{key:'amount',label:'Importe declarado',type:'number',props:{min:0.00000001,max:1000000000,step:'any'}},{key:'date',label:'Fecha y hora real (dispositivo)',type:'datetime-local',props:{step:1}}],'Guardar movimiento',(i,ok)=>({name:'betags_v1_record_managed_cash',args:{p_request_id:crypto.randomUUID(),p_bankroll_id:bank,p_kind:i.kind.value,p_amount:i.amount.value,p_occurred_at:new Date(i.date.value).toISOString(),p_confirm:ok}}),()=>refreshBank(bank));
 root.append(panel('Últimos movimientos declarados V12',table(j.movimientos||[],['kind','amount','occurred_at'])));
 }else root.append(el('p','Capital sin documentar.','muted'));
 root.append(el('h3','Rendimiento documentado y riesgo económico'));
 if(!j.grupos?.length)root.append(el('p','Sin liquidaciones aún.','muted'));
 for(const g of j.grupos||[]){const r=g.riesgo||{},content=el('div');content.append(el('p',`${g.currency} · ${g.nature} · ${g.fuente==='CIERRE_SIMULADO'?'Cierres simulados':'Pagos declarados'}`,'muted'),stats([['Operaciones',g.n],['Ganadas',g.ganadas],['Perdidas',g.perdidas],['Beneficio',amount(g.beneficio)],['Yield',pct(g.yield)],['Drawdown máximo de beneficio',amount(r.drawdown_max)],['Drawdown actual de beneficio',amount(r.drawdown_actual)],['Racha ganadora máxima',r.racha_ganadas??'—'],['Racha perdedora máxima',r.racha_perdidas??'—']]));
 content.append(el('p','Muestra parcial por fuente. Drawdown sobre beneficio acumulado desde cero, no sobre saldo del bankroll. Cierres simultáneos mixtos cortan rachas; no se inventa su orden.','notice'));
 const curve=r.curva||[];if(curve.length){const w=el('div',undefined,'scroll'),svg=document.createElementNS('http://www.w3.org/2000/svg','svg');svg.setAttribute('viewBox','0 0 320 120');svg.setAttribute('width','100%');svg.setAttribute('role','img');svg.setAttribute('aria-label','Curva de beneficio acumulado documentado');const vals=[0,...curve.map(x=>Number(x.acumulado))],min=Math.min(...vals),max=Math.max(...vals),span=max-min||1;const path=document.createElementNS(svg.namespaceURI,'polyline');path.setAttribute('points',vals.map((v,k)=>`${10+300*k/Math.max(1,vals.length-1)},${110-100*(v-min)/span}`).join(' '));path.setAttribute('fill','none');path.setAttribute('stroke','#2862A8');path.setAttribute('stroke-width','2');svg.append(path);w.append(svg);content.append(w,el('p','Eje horizontal: grupos de liquidación registrados, no intervalos de tiempo iguales.','muted'));const d=el('details');d.append(el('summary','Detalle de la curva'),table(curve));content.append(d)}root.append(panel('Grupo de rendimiento',content))}
 const statusMap={CIERRE_SIMULADO:'Cierre simulado',PAGO_DECLARADO:'Pago declarado',PENDIENTE:'Pendiente',REVISAR_CIERRE:'Revisar cierre',NO_DOCUMENTADO_O_NO_ADMITIDO:'Sin documentación de pago / excluido'};const list=el('div');list.append(telegramAlertCards(j.rows||[]));for(const r of (j.rows||[]).filter(x=>!x.telegram)){const card=el('section',undefined,'predcard');card.append(el('h4',r.match||'Encuentro'),el('p',`${statusMap[r.admission]||r.admission} · ${r.currency||'Moneda desconocida'} · ${r.nature||'Naturaleza desconocida'}`,'muted'),stats([['Estado original',r.status],['Resultado complementario',r.outcome],['Beneficio',amount(r.profit)]]));list.append(card)}const nav=el('div',undefined,'row'),offset=j.offset||0;for(const [t,n,disabled] of [['Anterior',Math.max(0,offset-50),offset===0],['Siguiente',offset+50,offset+50>=(s.registros||0)]]){const b=el('button',t,'btn secondary');b.disabled=disabled;b.onclick=()=>{$('offset').value=String(n);$('refresh').click()};nav.append(b)}list.append(nav);root.append(panel('Libro complementario',list));audit(root,j);
}

// V14: resampling of common UTC week clusters. No economic or prediction writes.
function computeMonteCarlo(j, reps=10000, seed=20261212){
 const keys=['bg','bf','bi','lg','lf','li'], markets=['BTTS','OU25'];
 const fail=reason=>({estado:reason,comparaciones:[]});
 if(j?.estado!=='OK_COHORTE_REPRODUCIDA')return fail('COHORTE_NO_REPRODUCIDA');
 if(!Array.isArray(j.semanas)||!Array.isArray(j.metricas)||!Array.isArray(j.verificacion)||j.verificacion.length!==2||j.metricas.length!==2||typeof j.huella_test!=='string'||!/^[a-f0-9]{32}$/.test(j.huella_test)||!Number.isInteger(reps)||reps<100||reps>20000)return fail('CONTRATO_INVALIDO');
 const map=new Map();
 for(const r of j.semanas){
  if(!r||!markets.includes(r.mercado)||!/^\d{4}-\d{2}-\d{2}$/.test(r.semana)||!Number.isSafeInteger(r.n)||r.n<=0||keys.some(k=>typeof r[k]!=='number'||!Number.isFinite(r[k])||r[k]<0||r[k]>r.n*(k[0]==='b'?1:35)+1e-8))return fail('CONTRATO_INVALIDO');
  if(!map.has(r.semana))map.set(r.semana,{});
  const w=map.get(r.semana);if(w[r.mercado])return fail('SEMANA_DUPLICADA');w[r.mercado]=r;
 }
 const weeks=[...map.keys()].sort().map(k=>map.get(k));
 if(weeks.some(w=>!w.BTTS||!w.OU25||w.BTTS.n!==w.OU25.n))return fail('COHORTES_DISTINTAS');
 const n=weeks.reduce((a,w)=>a+w.BTTS.n,0);
 for(const m of markets){const c=j.verificacion.filter(x=>x?.mercado===m), a=j.metricas.filter(x=>x?.mercado===m);
  if(c.length!==1||c[0].coincide!==true||c[0].n!==1522||c[0].fixtures!==1522||n!==1522||a.length!==1||a[0].n!==n||a[0].fixtures!==n||keys.some(k=>typeof a[0][k]!=='number'||!Number.isFinite(a[0][k])||Math.abs(weeks.reduce((s,w)=>s+w[m][k],0)/n-a[0][k])>1e-9))return fail('METRICAS_NO_CONCILIADAS');
 }
 if(n<200||weeks.length<20)return {...fail('MUESTRA_INSUFICIENTE'),n,semanas:weeks.length};
 const defs=markets.flatMap(m=>[['BRIER','GEO','bi','bg'],['BRIER','FRECUENCIA_LIGA','bi','bf'],['LOGLOSS','GEO','li','lg'],['LOGLOSS','FRECUENCIA_LIGA','li','lf']].map(([metrica,referencia,a,b])=>({mercado:m,metrica,referencia,a,b})));
 const vectors=weeks.map(w=>({n:w.BTTS.n,d:defs.map(x=>w[x.mercado][x.a]-w[x.mercado][x.b])}));
 const means=defs.map((_,i)=>vectors.reduce((s,w)=>s+w.d[i],0)/n), dist=defs.map(()=>[]);
 let state=seed>>>0;
 const rand=()=>{state=(state+0x6D2B79F5)>>>0;let t=Math.imul(state^(state>>>15),1|state);t^=t+Math.imul(t^(t>>>7),61|t);return ((t^(t>>>14))>>>0)/4294967296};
 for(let r=0;r<reps;r++){let den=0;const sum=defs.map(()=>0);for(let k=0;k<vectors.length;k++){const w=vectors[Math.floor(rand()*vectors.length)];den+=w.n;for(let i=0;i<sum.length;i++)sum[i]+=w.d[i];}for(let i=0;i<sum.length;i++)dist[i].push(sum[i]/den);}
 const quant=(v,p)=>{const x=(v.length-1)*p,i=Math.floor(x);return v[i]+(v[Math.min(i+1,v.length-1)]-v[i])*(x-i)};
 const comparisons=defs.map((d,i)=>{const v=dist[i].sort((a,b)=>a-b),low=quant(v,.025),high=quant(v,.975);return {mercado:d.mercado,metrica:d.metrica,referencia:d.referencia,delta:means[i],p025:low,p975:high,lectura:high<0?'Menor error en intervalo':low>0?'Mayor error en intervalo':'Intervalo incluye cero'};});
 return {estado:'OK_EXPLORATORIO',metodo:'BOOTSTRAP_PAREADO_SEMANAS_UTC_PERCENTIL_95',n,semanas:weeks.length,repeticiones:reps,semilla:seed>>>0,comparaciones:comparisons};
}
function renderMonteCarlo(root,j){
 const result=computeMonteCarlo(j);j.monte_carlo_local=result;
 root.append(el('p','Test retrospectivo ya observado, no independiente. Solo OU 2.5 y BTTS. Se mantienen modelos y calibración congelados; no se estima rentabilidad ni se modifican apuestas.','notice'));
 root.append(stats([['Estado del remuestreo',result.estado==='OK_EXPLORATORIO'?'Exploratorio':result.estado],['Partidos por mercado',result.n],['Semanas UTC',result.semanas],['Simulaciones',result.repeticiones]]));
 if(result.estado!=='OK_EXPLORATORIO'){root.append(el('p','No se generan intervalos si la cohorte, las métricas o los mínimos no se concilian. Consulta el diagnóstico.','notice'));audit(root,j);return;}
 root.append(el('p','Diferencia = error de isotónica regularizada menos error de referencia. Cada repetición remuestrea semanas completas con reemplazo y pondera por partidos. Intervalos percentiles 95% exploratorios, no simultáneos; no corrigen dependencia entre semanas ni comparaciones múltiples.','notice'));
 for(const m of ['OU25','BTTS']){const content=el('div');for(const c of result.comparaciones.filter(x=>x.mercado===m)){const row=el('div',undefined,'predcard');row.append(el('h4',c.metrica+' · vs '+(c.referencia==='GEO'?'GEO':'Frecuencia liga')),stats([['Delta observado',dec(c.delta,6)],['Percentil 2.5%',dec(c.p025,6)],['Percentil 97.5%',dec(c.p975,6)]]),el('p',c.lectura,'muted'));content.append(row);}root.append(panel(m==='BTTS'?'Ambos anotan':'Goles 2.5',content));}
 root.append(el('p','No usar estos intervalos para promover modelos: falta validación prospectiva independiente. Semilla fija '+result.semilla+' para reproducibilidad.','notice'));audit(root,j);
}


function renderOddsMonitor(root,j){
 if(j.estado!=='OK_MONITOR_CUOTAS'||!j.resumen||!Array.isArray(j.capturas_recientes)){root.append(el('p','Respuesta del monitor no reconocida. No se certifica vigencia.','notice error'));audit(root,j);return;}
 const a=j.resumen,p=j.planificador||{};
 root.append(el('p','Solo lectura. Vigencia temporal máxima de 60 minutos y corte de 15 minutos antes del inicio. No confirma una cuota ejecutable ni habilita alertas. No se solicitan cuotas nuevas.','notice'));
 root.append(stats([['Capturas totales',a.capturas_totales],['Vigentes al capturar',a.vigentes_al_capturar],['Antiguas al capturar',a.antiguas_al_capturar],['Fechas inválidas / fuera de corte',a.invalidas_o_fuera_corte],['Vigentes temporales ahora',a.vigentes_temporales_ahora],['Encuentros con vigencia temporal',a.encuentros_vigentes_temporales],['Edad media al capturar (min)',a.edad_media_captura_min]]));
 const b=el('div');b.append(el('p',String(p.estado||'Sin diagnóstico del planificador'),'notice'),stats([['Automático',p.automatico===true?'Sí':p.automatico===false?'No':'—'],['Despachos hoy',p.despachos_hoy],['Límite diario',p.limite_auto_diario],['Sin confirmar',p.sin_confirmar],['Fallos',p.fallos],['Candidatos',p.candidatos_revision],['Saldo local manual',p.manual_remaining],['Saldo proveedor informado',p.remaining_proveedor_ultimo]]),el('p','Vigente hasta: '+mexDate(p.vigente_hasta)+' · Prioridad de resultados: '+(p.prioridad_resultados===true?'Sí':p.prioridad_resultados===false?'No':'—'),'muted'));root.append(panel('Estado del planificador existente',b));
 if(Array.isArray(j.solicitudes))root.append(panel('Solicitudes por estado · histórico',table(j.solicitudes,['estado','reason','total'])));
 const wrap=el('div',undefined,'predgrid');for(const r of j.capturas_recientes){const c=el('div',undefined,'predcard');c.append(el('h3','Captura #'+r.id+' · Encuentro '+r.fixture_id),el('p',mexDate(r.kickoff)+' · Inicio','muted'),el('p',String(r.estado_actual||'—'),'notice'),el('p','Al capturar: '+String(r.calidad_temporal_original||'—'),'muted'),stats([['Edad al capturar (min)',r.edad_captura_min],['Edad actual (min)',r.edad_actual_min],['Casas con mercados completos',r.casas_con_mercados],['Casas con 7 selecciones',r.casas_con_7_selecciones]]),el('p','Proveedor: '+mexDate(r.provider_updated_at)+' · Captura: '+mexDate(r.captured_at),'muted'));wrap.append(c);}if(!wrap.childElementCount)wrap.append(el('p','Sin capturas almacenadas.','muted'));root.append(panel('Últimas '+j.capturas_recientes.length+' capturas · México centro',wrap));audit(root,j);
}

// V16: private versioned rule configuration. Retrospective descriptive review only.

function compactView(root){
 const info=el('details',undefined,'technical-details'),body=el('div');info.append(el('summary','Información y metodología'),body);
 const explanatory=/^(Nuevo libro complementario|Cierre definitivo bloqueado|Cierre simulado habilitado|Esta vista conserva estados originales|Moneda y naturaleza real\/simulada no confirmadas|Muestra descriptiva escasa|Solo lectura\. Resultado deportivo preliminar|Documentación manual de apuestas|Las reglas activas se evalúan|Historial privado de evaluaciones manuales|Simulación manual sin envíos|Evaluación probabilística de pares|Datos de Supabase:|Listos = candidatos nuevos|Catálogo de preparación:|Test retrospectivo ya observado|Diferencia = error de isotónica|No usar estos intervalos|Solo lectura\. Vigencia temporal|Modelos experimentales\. No se sustituyen|No hay liquidaciones con importe|Bankroll anterior: sin perfil|Vigencia observación:)/;
 for(const n of Array.from(root.children)){if(n.tagName==='P'&&!n.classList.contains('error')&&explanatory.test(n.textContent||''))body.append(n);}
 if(active.desc)body.prepend(el('p',active.desc,'muted'));if(body.childElementCount)root.append(info);
}


function renderBotModelPerformance(root,p,botId=null){
 if(!p||p.estado!=='OK'||!Array.isArray(p.modelos)||!Array.isArray(p.por_bot)){if(botId===null)root.append(panel('Rendimiento por modelo',el('p','No se pudo consultar el rendimiento. Actualiza la página.','notice')));return;}
 const names={GEO:'Poisson geométrico',ADAPTIVE:'Poisson adaptativo',DC:'Dixon-Coles',CAL_GEO:'Geométrico calibrado',REFERENCIA:'Referencia de liga'};
 const money=v=>v==null?'—':(Number(v)>0?'+':'')+Number(v).toFixed(2)+' '+(p.moneda||'');
 const pct=v=>v==null?'—':(Number(v)>0?'+':'')+(100*Number(v)).toFixed(1)+'%';
 const list=el('div',undefined,'ledger-list'),rows=botId===null?p.modelos:p.por_bot.filter(x=>x.bot_id===botId);
 if(botId===null)list.append(stats([['Selecciones',p.total],['Liquidadas',p.liquidadas],['Pendientes',p.pendientes],['Beneficio simulado',money(p.beneficio)]]));
 for(const x of rows){
  if(!Object.hasOwn(names,x.modelo))continue;
  const card=el('div',undefined,'predcard'),top=el('div',undefined,'row'),name=el('strong',names[x.modelo]),profit=el('strong',money(x.beneficio));
  if(x.beneficio!=null)profit.style.color=Number(x.beneficio)>0?'#22c55e':Number(x.beneficio)<0?'#f87171':'inherit';
  top.style.justifyContent='space-between';top.append(name,profit);card.append(top);
  card.append(el('p',x.liquidadas+' liquidadas · '+x.pendientes+' pendientes · '+x.ganadas+' G / '+x.perdidas+' P','muted'),el('p','Yield '+pct(x.yield)+' · Cuota media '+(x.cuota_media==null?'—':Number(x.cuota_media).toFixed(2)),'muted'));
  if(!x.liquidadas)card.append(el('small',x.n?'Aún sin liquidaciones':'Sin registros','muted'));else if(x.liquidadas<200)card.append(el('small','Muestra insuficiente','muted'));
  list.append(card);
 }
 if(botId===null){list.append(el('p','Cuotas reales archivadas · stake simulado · solo alertas confirmadas. Las muestras de cada modelo no son equivalentes. '+(p.excluidas?'Excluidas por conciliación: '+p.excluidas+'. ':''),'muted'));root.append(panel('Rendimiento por modelo',list));}
 else if(rows.length){const detail=el('details');detail.append(el('summary','Beneficio por modelo · '+rows.reduce((n,x)=>n+x.liquidadas,0)+' liquidadas'),list);root.append(detail);}
}


const botModelNames={GEO:'Poisson geométrico',ADAPTIVE:'Poisson adaptativo',DC:'Dixon-Coles',CAL_GEO:'Geométrico calibrado',REFERENCIA:'Referencia de liga'};
const BOT_WINDOW_OPTIONS=[['CONTINUOUS','Continua · 24 h a 5 min antes'],['H1','1 hora antes'],['H3','3 horas antes'],['H6','6 horas antes'],['H12','12 horas antes'],['H24','24 horas antes']];
const BOT_LEGACY_WINDOW=['LEGACY','Anterior · radar 3–48 h, alerta 3 h'];
const botWindowLabel=c=>[...BOT_WINDOW_OPTIONS,BOT_LEGACY_WINDOW].find(([key])=>key===(c?.window_mode??'LEGACY'))?.[1]||'Ventana no reconocida';
const botPickNames={LOCAL:'Victoria local',EMPATE:'Empate',VISITANTE:'Victoria visitante',OVER_25:'Más de 2.5 goles',UNDER_25:'Menos de 2.5 goles',BTTS_SI:'Ambos marcan: Sí',BTTS_NO:'Ambos marcan: No'};
function botPct(v){return v==null?'—':(Number(v)*100).toFixed(2)+'%'}
function botNum(v){return v==null?'—':Number(v).toFixed(2)}
function botMoney(v,c='MXN'){return v==null?'—':(Number(v)>0?'+':'')+Number(v).toFixed(2)+' '+(c||'MXN')}
function botTone(node,v){if(v!=null)node.classList.add(Number(v)>0?'bc-positive':Number(v)<0?'bc-negative':'bc-neutral');return node}
function botSummary(card,s,currency){
 const grid=el('div',undefined,'bc-summary');s=s||{};
 for(const [name,val,tone] of [['Alertas',s.alertas??0],['Liquidadas',s.liquidadas??0],['Tasa de éxito',botPct(s.liquidadas?s.ganadas/s.liquidadas:null)],['Cuota media',botNum(s.cuota_media)],['Cuota media ganadora',botNum(s.cuota_ganadora)],['ROI',botPct(s.roi),s.roi],['Beneficio simulado',botMoney(s.beneficio,currency),s.beneficio],['Ligas con alertas',s.ligas??0]]){const row=el('div',undefined,'bc-kv');row.append(el('span',name),botTone(el('strong',String(val)),tone));grid.append(row);}
 card.append(grid);
}
function botConfidence(row){
 const c=(row.evidence||row).confianza;
 if(!c||typeof c!=='object')return {label:'No registrada',range:'Sin registro',valid:false};
 const valid=['CONF_BT_V2','CONF_EXP_V1'].includes(c.version)&&Number.isInteger(c.score)&&c.score>=0&&c.score<=100;
 if(!valid)return {label:'No evaluable',range:'No evaluable',valid:false,data:c};
 const level=c.score>=85?'Muy alta':c.score>=70?'Alta':c.score>=55?'Moderada':c.score>=40?'Baja':'Muy baja';
 const range=c.score>=85?'85–100':c.score>=70?'70–84':c.score>=55?'55–69':c.score>=40?'40–54':'0–39';
 return {label:c.score+'/100 · '+level,range,valid:true,data:c};
}
function renderBotCenter(root,b,data,back){
 const cfg=b.config||{};let currency=data?.moneda||'MXN',all=Array.isArray(data?.rows)?data.rows:[],now=Date.parse(data?.now)||Date.now(),historyLoaded=!!data,historyBusy=false,historyError='';
 let tab='upcoming',period='all',stake='100',model='all',day='all',limit=30;
 let radar=null,radarError='',radarBusy=false,radarCategory='all',radarTimer=null;const radarOwner=session;
 const shell=el('section',undefined,'bc-center'),head=el('div',undefined,'bc-header'),go=el('button','‹ Todos los bots','btn secondary');
 go.type='button';go.onclick=back;
 head.append(go,el('h2',cfg.name||'Bot'),el('p',(botPickNames[cfg.selection]||cfg.selection)+' · '+botWindowLabel(cfg)+' · '+(b.paused?'Pausado':'Activo'),'muted'));
 const tabs=el('div',undefined,'bc-tabs'),body=el('div',undefined,'bc-body');
 shell.append(head,tabs,body);root.replaceChildren(shell);
 const tabButtons={};
 for(const [id,title] of [['history','Historial'],['upcoming','Próximos'],['profit','Beneficio']]){const bt=el('button',title,'bc-tab');bt.type='button';bt.onclick=()=>{tab=id;limit=30;render();if(id==='upcoming')void refreshRadar();else if(!historyLoaded)void loadHistory()};tabButtons[id]=bt;tabs.append(bt);}
 async function loadHistory(){if(historyBusy||historyLoaded||!shell.isConnected||session!==radarOwner)return;historyBusy=true;historyError='';render();try{const j=await rpc(radarOwner,'betags_v23_read_bot_center',{p_bot_id:b.bot_id,p_revision:b.revision},AbortSignal.timeout(35000));if(!shell.isConnected||session!==radarOwner||active.id!=='bots')return;if(j?.estado!=='OK'||j.bot_id!==b.bot_id||j.revision!==b.revision||!Array.isArray(j.rows)||j.external_calls!==0)throw Error('Historial no conciliado');data=j;all=j.rows;currency=j.moneda||'MXN';now=Date.parse(j.now)||Date.now();historyLoaded=true;}catch(e){historyError=e.message||'Historial no disponible';}finally{historyBusy=false;if(shell.isConnected&&session===radarOwner&&active.id==='bots'&&tab!=='upcoming')render();}}
 function filterBar(target,withPeriod){const line=el('div',undefined,'bc-filters');if(withPeriod){for(const [id,t] of [['7','7 días'],['14','14 días'],['30','30 días'],['all','Todos']]){const bt=el('button',t,'bc-chip');bt.type='button';bt.classList.toggle('selected',period===id);bt.onclick=()=>{period=id;limit=30;render()};line.append(bt);}}
 const pick=el('select');pick.setAttribute('aria-label','Filtrar modelo');for(const [k,v] of [['all','Todos los modelos'],...Object.entries(botModelNames)]){const o=el('option',v);o.value=k;pick.append(o);}pick.value=model;pick.onchange=()=>{model=pick.value;limit=30;render()};line.append(pick);target.append(line);}
 function metrics(rows,unit=null){const closed=rows.filter(r=>r.estado==='WON'||r.estado==='LOST'),wins=closed.filter(r=>r.estado==='WON'),loss=closed.length-wins.length,n=closed.length;let risk=0,profit=0,payout=0;for(const r of closed){const s=unit===null?Number(r.stake):unit;const q=Number(r.odds);risk+=s;payout+=r.estado==='WON'?s*q:0;profit+=r.estado==='WON'?s*(q-1):-s;}
 return {alertas:rows.length,liquidadas:n,ganadas:wins.length,perdidas:loss,pendientes:rows.length-n,cuota_media:n?closed.reduce((a,r)=>a+Number(r.odds),0)/n:null,cuota_ganadora:wins.length?wins.reduce((a,r)=>a+Number(r.odds),0)/wins.length:null,ligas:new Set(rows.map(r=>r.league_id).filter(Boolean)).size,beneficio:n?profit:null,roi:risk?profit/risk:null,risk,payout,closed};}
 function summary(target,rows,unit=null){const m=metrics(rows,unit);target.append(stats([['Alertas',m.alertas],['Ganadas',m.ganadas],['Perdidas',m.perdidas],['Pendientes',m.pendientes],['Tasa de éxito',botPct(m.liquidadas?m.ganadas/m.liquidadas:null)],['Cuota media',botNum(m.cuota_media)],['Cuota media ganadora',botNum(m.cuota_ganadora)],['ROI',botPct(m.roi)],['Beneficio neto',botMoney(m.beneficio,currency)]]));return m;}
 function confidenceDetail(card,r){
 const c=botConfidence(r),d=c.data||{},box=el('div');box.append(el('strong','Confianza histórica: '+c.label));
 if(c.valid&&d.version==='CONF_BT_V2'){
  const n=d.componentes||{},f=({SEMANAL:'Backtesting semanal',EXPANSION:'Validación de liga',BACKTEST_CONF:'Backtesting de confianza'})[d.fuente]||'Backtesting',fmt=v=>v==null?'—':Number(v).toFixed(4);
  box.append(el('p',f+' · Validación: '+(d.validacion_n??'—')+' · Test: '+(d.test_n??'—')+' partidos','muted'),el('p','Brier validación/test: '+fmt(d.brier_validacion)+' / '+fmt(d.brier_test)+' · Log Loss: '+fmt(d.ll_validacion)+' / '+fmt(d.ll_test),'muted'),el('p','Mejora media relativa: '+fmt(d.mejora_media_pct)+'% · Peor mejora: '+fmt(d.peor_mejora_pct)+'%','muted'));box.append(el('p','Rendimiento (50%): '+fmt(n.rendimiento)+' · Consistencia (30%): '+fmt(n.consistencia)+' · Muestra (20%): '+fmt(n.muestra),'muted'),el('p','Índice experimental por modelo, liga y familia de mercado. No equivale a probabilidad de acierto ni a rentabilidad demostrada.','muted'));
 }
 else if(!c.valid)box.append(el('p','No se asigna una puntuación sin evidencia admitida. Las alertas anteriores no se recalifican.','muted'));
 box.append(el('small','Índice experimental. Si el bot tiene un mínimo activo, se exige en las nuevas coincidencias; el historial conserva su puntuación original.','muted'));card.append(fold('🛡️ Confianza · '+c.label,box));
 }
 function confidenceGroups(target,rows,unit){
 const ranges=['85–100','70–84','55–69','40–54','0–39','No evaluable','Sin registro','Otra versión'],box=el('div'),m=new Map();
 for(const r of rows){const c=botConfidence(r),key=c.valid&&c.data.version!=='CONF_BT_V2'?'Otra versión':c.range;if(!m.has(key))m.set(key,[]);m.get(key).push(r)}
 for(const k of ranges){if(!m.has(k))continue;const z=metrics(m.get(k),unit),line=el('div',undefined,'bc-kv');line.append(el('span',k+' · '+z.liquidadas+' cerradas'),botTone(el('strong',botMoney(z.beneficio,currency)+' · ROI '+botPct(z.roi)),z.beneficio));box.append(line)}
 if(!m.size)box.append(el('p','Sin registros.','muted'));
 box.append(el('small','Puntuación original guardada antes del partido; resultados simulados. No demuestra causalidad.','muted'));target.append(fold('Resultados por confianza',box));
 }
 function team(card,name,logo,score){const row=el('div',undefined,'bc-team');if(typeof logo==='string'&&/^https:\/\/media\.api-sports\.io\//.test(logo)){const img=el('img');img.src=logo;img.alt='';img.loading='lazy';row.append(img);}row.append(el('span',name||'Equipo'));if(score!=null)row.append(el('strong',String(score),'bc-score'));card.append(row);}
 
function telegram(card,r,isUpcoming=false){const e=r.evidence||r;const h=e.home_team,a=e.away_team,q=Number(isUpcoming?r.cuota:r.odds),pr=Number(isUpcoming?r.probabilidad:e.probabilidad),ev=Number(isUpcoming?r.ev:e.ev_estimado);if(!(q>1&&pr>0&&pr<1&&Number.isFinite(ev)))return;
 const detail=el('details',undefined,'bc-telegram'),pre=el('div',undefined,'bc-message');detail.append(el('summary',isUpcoming?'Vista previa de Telegram':'Vista de la alerta enviada'),pre);
 const modelName=r.modelo,closed=!isUpcoming&&['WON','LOST'].includes(r.estado),live=!isUpcoming&&!closed&&r.live_h!=null&&r.live_a!=null;
 const selection=e.selection||cfg.selection,book=e.bookmaker_name||({'11':'1xBet','8':'Bet365','4':'Pinnacle','32':'Betano','3':'Betfair','2':'Marathonbet','36':'BetVictor','7':'William Hill','5':'SBO','9':'Dafabet'}[String(e.bookmaker_id??cfg.bookmaker_id)]||'Casa '+(e.bookmaker_id??cfg.bookmaker_id)),botNames=Array.isArray(e.bot_names)?e.bot_names.join(', '):cfg.name;
 pre.append(el('strong',closed?'🏁 BETAGS PRO · FINALIZADO':live?'🔴 BETAGS PRO · EN DIRECTO':'⚖️ BETAGS PRO · ALERTA ESTADÍSTICA'),el('p','🏆 '+(r.league||'Liga')),el('strong','🆚 '+h+' – '+a),el('p','🗓 '+mexDate(r.kickoff)+' · México'));
 if(closed)pre.append(el('strong','🏁 Marcador: '+r.hg+' – '+r.ag+' · FT'));else if(live)pre.append(el('strong','Marcador: '+r.live_h+' – '+r.live_a+' · '+r.live_min+"'"));
 pre.append(el('strong','🎯 Mercado: '+(botPickNames[selection]||selection)),el('p','🧠 '+(botModelNames[modelName]||modelName)+(botNames?' · '+botNames:'')),el('p','💰 Cuota justa BETAGS: '+botNum(1/pr)+' · Prob. '+(100*pr).toFixed(1)+'%'),el('p','🟢 '+book+' cuota: '+botNum(q)+'  🔎 EV: '+(ev>=0?'+':'')+botPct(ev)));
 pre.append(el('p','🛡️ Confianza backtest: '+botConfidence(r).label));
 if(closed)pre.append(botTone(el('p',(r.estado==='WON'?'✅ GANADA':'❌ PERDIDA')+' · '+botMoney(r.beneficio,currency)),r.beneficio));else if(live){const h=Number(r.live_h),a=Number(r.live_a),ok=({LOCAL:h>a,EMPATE:h===a,VISITANTE:h<a,OVER_25:h+a>2,UNDER_25:h+a<=2,BTTS_SI:h>0&&a>0,BTTS_NO:h===0||a===0})[selection];if(typeof ok==='boolean')pre.append(el('p',ok?'🟢 Favorable provisional':'🔴 Desfavorable provisional'));pre.append(el('small','Marcador provisional · sujeto a corrección · sin liquidar','muted'));}
 pre.append(el('small','Seguimiento simulado','muted'),el('small',isUpcoming?'Previa estimada: aún no es una alerta confirmada.':'Reconstrucción de la selección; el mensaje real puede agrupar otros bots.','muted'));card.append(detail);
 }
 function matchCard(r,isUpcoming=false,unit=null){const e=r.evidence||r,card=el('article',undefined,'bc-match');card.append(el('small',(isUpcoming?'Próximo · ':'Alerta · ')+mexDate(isUpcoming?r.kickoff:r.sent_at),'muted'),el('p',r.league||'Liga','bc-league'));const closed=!isUpcoming&&['WON','LOST'].includes(r.estado);
 team(card,e.home_team,r.home_logo,closed?r.hg:r.live_h);team(card,e.away_team,r.away_logo,closed?r.ag:r.live_a);
 card.append(el('p',mexDate(r.kickoff)+' · '+(botModelNames[r.modelo]||r.modelo||'—'),'muted'));
 const line=el('div',undefined,'bc-kv');line.append(el('strong','Cuota '+botNum(isUpcoming?r.cuota:r.odds)+(e.bookmaker_name?' · '+e.bookmaker_name:'')),el('span',isUpcoming?(r.already_sent?'Alerta ya enviada':'Coincidencia provisional'):closed?(r.estado==='WON'?'✓ Ganada':'× Perdida'):r.live_h!=null?'En directo · provisional':'Pendiente',closed?(r.estado==='WON'?'bc-positive':'bc-negative'):'muted'));card.append(line);
 if(closed){const profit=unit===null?Number(r.beneficio):r.estado==='WON'?unit*(Number(r.odds)-1):-unit;card.append(botTone(el('strong',botMoney(profit,currency)),profit));}
 confidenceDetail(card,r);telegram(card,r,isUpcoming);return card;
 }
 function fold(title,content){const f=el('details',undefined,'bc-fold');f.append(el('summary',title),content);return f;}
 function historyList(target,rows,unit=null){if(!rows.length){target.append(el('p','No hay registros para este filtro.','notice'));return;}for(const r of rows.slice(0,limit))target.append(matchCard(r,false,unit));if(rows.length>limit){const more=el('button','Ver más alertas','btn secondary');more.type='button';more.onclick=()=>{limit+=30;render()};target.append(more);}}
 function chart(rows,unit){const wrap=el('div',undefined,'bc-chart');if(!rows.length){wrap.append(el('p','Sin liquidaciones para graficar.','muted'));return wrap;}const ordered=[...rows].sort((a,b)=>Date.parse(a.result_at)-Date.parse(b.result_at)||String(a.bet_id).localeCompare(String(b.bet_id)));const byTime=new Map();for(const r of ordered){const t=r.result_at;byTime.set(t,(byTime.get(t)||0)+(r.estado==='WON'?unit*(Number(r.odds)-1):-unit));}
 let sum=0,peak=0,dd=0;const values=[0];for(const v of byTime.values()){sum+=v;values.push(sum);peak=Math.max(peak,sum);dd=Math.max(dd,peak-sum);}
 const ns='http://www.w3.org/2000/svg',svg=document.createElementNS(ns,'svg');svg.setAttribute('viewBox','0 0 340 155');svg.setAttribute('role','img');svg.setAttribute('aria-label','Evolución acumulada del beneficio simulado');
 const min=Math.min(0,...values),max=Math.max(0,...values),range=max-min||1,Y=v=>12+125*(max-v)/range,X=i=>8+324*i/Math.max(1,values.length-1);function shape(tag,attrs){const n=document.createElementNS(ns,tag);for(const [k,v] of Object.entries(attrs))n.setAttribute(k,String(v));svg.append(n);return n;}
 shape('line',{x1:8,x2:332,y1:Y(0),y2:Y(0),stroke:'currentColor','stroke-opacity':.35,'stroke-dasharray':'4 4'});const points=values.map((v,i)=>X(i)+','+Y(v)).join(' ');shape('polyline',{points,fill:'none',stroke:sum>=0?'#22c55e':'#ef4444','stroke-width':2.5,'stroke-linejoin':'round'});wrap.append(el('strong',botMoney(sum,currency),'bc-profit-title'),svg,el('small','Máximo drawdown: '+botMoney(dd,currency)+' · agrupado por momento de liquidación','muted'));return wrap;}
 function groups(target,rows,unit){for(const [field,title] of [['league','Resultados por liga'],['modelo','Resultados por modelo']]){const m=new Map();for(const r of rows){const k=r[field]||'Sin dato';if(!m.has(k))m.set(k,[]);m.get(k).push(r);}const g=el('div');for(const [k,rr] of m){const z=metrics(rr,unit),item=el('div',undefined,'bc-kv');item.append(el('span',(field==='modelo'?botModelNames[k]||k:k)+' · '+z.liquidadas+' cerradas'),botTone(el('strong',botMoney(z.beneficio,currency)+' · '+botPct(z.roi)),z.beneficio));g.append(item);}if(!m.size)g.append(el('p','Sin registros.','muted'));target.append(fold(title,g));}}
 function rules(target){const p=el('div');p.append(el('p','Mercado: '+(botPickNames[cfg.selection]||cfg.selection)),el('p','Modelo: '+(cfg.model==='AUTO'?'Automático por liga y mercado':cfg.model)),el('p','Probabilidad: '+botPct(cfg.prob_min)+' – '+botPct(cfg.prob_max)),el('p','EV mínimo: '+botPct(cfg.ev_min)),el('p','Ventana: '+botWindowLabel(cfg)),el('p','EV según favorito: '+({ANY:'Cualquier selección',FAVORITE:'Solo favorito',NON_FAVORITE:'Solo no favoritos'}[cfg.favorite_mode??'ANY']||'No reconocido')),el('p','Confianza mínima: '+(cfg.confidence_min>0?cfg.confidence_min+'/100':'Sin filtro')),el('p','Cuotas: '+(cfg.odds_min??'Sin mínimo')+' – '+(cfg.odds_max??'Sin máximo')),el('p','Liga: '+(cfg.league_id??'Todas las ligas activas')),el('p','Revisión '+b.revision));p.append(el('p',advancedRuleText(cfg),'muted'));target.append(fold('Reglas actuales del bot',p));}
 const radarReasons={RADAR_PREPARANDO:'Evaluación pendiente de actualizar; todavía no se clasifica este partido',CALENDARIO_DESACTUALIZADO:'Calendario pendiente de actualizar',IDENTIDAD_O_VIGENCIA:'Datos o identidad pendientes de conciliación',PENDIENTE_PRONOSTICO:'Pronóstico pendiente',PENDIENTE_VENTANA_OPERATIVA:'Todavía no abre la ventana configurada',FUERA_VENTANA_OPERATIVA:'La ventana configurada ya cerró',EVALUACION_INCOMPLETA:'Evaluación incompleta',MODELO_NO_CONCILIADO:'Modelo pendiente de conciliación',SIN_CUOTA_ADMITIDA:'Cuota pendiente',SIN_MERCADO_COMPLETO:'Mercado pendiente',CUOTA_AMBIGUA:'Cuota ambigua',CONFIANZA_NO_EVALUABLE:'Confianza no evaluable',FUERA_PROBABILIDAD:'No cumple probabilidad',FUERA_CUOTA_EV:'No cumple cuota, EV o favorito',FUERA_CONFIANZA:'No cumple confianza',FUERA_ESTADISTICA:'No cumple los filtros estadísticos',SIN_ESTADISTICA:'Estadística insuficiente al corte',COINCIDENCIA_CON_CUOTA:'Cumple reglas de la evaluación',COINCIDENCIA_PROBABILIDAD:'Cumple reglas de probabilidad',VIGENCIA_AGOTADA_DURANTE_REVISION:'Vigencia agotada durante revisión'};
 function radarCard(r){const card=el('article',undefined,'bc-match'),category=r.categoria,valid=category==='CONFIRMADO',fresh=r.datos_vigentes===true&&!radarError;
 const status=radarError?'Última lectura · sin confirmar':valid?'Confirmado en evaluación':category==='DESCARTADO'?'No cumple ahora':r.motivo==='RADAR_PREPARANDO'?'Actualización pendiente':'En seguimiento';
 card.append(el('small',mexDate(r.kickoff)+' · '+(r.league||'Liga'),'muted'),el('strong',status,valid&&!radarError?'bc-positive':category==='DESCARTADO'&&!radarError?'bc-negative':'muted'));
 team(card,r.home_team,r.home_logo);team(card,r.away_team,r.away_logo);
 card.append(el('p',radarReasons[r.motivo]||String(r.motivo||'Pendiente').replaceAll('_',' '),'muted'));
 if(r.calendar_updated_at)card.append(el('small','Calendario: '+mexDate(r.calendar_updated_at),'muted'));
 if(fresh){const archived=r.cuota_archivada_visual?.solo_informativa===true&&r.cuota==null?r.cuota_archivada_visual:null;
 const historical=r.confianza_visual&&!r.confianza?botConfidence({confianza:r.confianza_visual}):null;
 const v=r.probabilidad_visual,visual=r.probabilidad==null&&v?.solo_informativa===true&&['REGISTRADO','PREVIA_NO_REGISTRADA'].includes(v.estado)&&typeof v.probabilidad==='number'&&Number.isFinite(v.probabilidad)&&v.probabilidad>=0&&v.probabilidad<=1?v:null;
 const prob=visual?visual.probabilidad:r.probabilidad,quote=archived?archived.cuota:r.cuota;
 const finite=(x,lo,hi)=>x!==null&&x!==undefined&&x!==''&&Number.isFinite(Number(x))&&Number(x)>=lo&&Number(x)<=hi;
 const hasP=finite(prob,0,1),hasQ=finite(quote,1.000000001,1000);
 const evv=r.ev_visual,informative=r.ev==null&&evv?.solo_informativa===true&&hasP&&hasQ&&finite(evv.ev,-1,999)&&Math.abs(Number(evv.probabilidad)-Number(prob))<1e-10&&Math.abs(Number(evv.cuota)-Number(quote))<1e-10&&Math.abs(Number(evv.ev)-(Number(prob)*Number(quote)-1))<1e-9;
 const ev=informative?evv.ev:r.ev,hasEV=finite(ev,-1,999)&&hasP&&hasQ&&Math.abs(Number(ev)-(Number(prob)*Number(quote)-1))<1e-8;
 const cf=historical||botConfidence(r);
 const metrics=stats([[visual?.estado==='PREVIA_NO_REGISTRADA'?'Probabilidad previa':'Probabilidad',hasP?botPct(prob):'Pendiente'],[archived?'Cuota archivada':'Cuota',hasQ?botNum(quote):'Pendiente'],[informative?'EV informativo':'EV',hasEV?(Number(ev)>0?'+':'')+botPct(ev):'No calculable'],[historical?'Confianza histórica':'Confianza',cf.label]]);
 const nums=metrics.querySelectorAll('.stat b');if(hasP)nums[0].style.color='var(--accent)';if(hasEV)botTone(nums[2],ev);if(cf.valid)nums[3].style.color='var(--warning)';card.append(metrics);if(hasQ)card.append(el('small','Casa: '+(archived?.bookmaker_name||r.bookmaker_name||'Casa ID '+(archived?.bookmaker_id??r.bookmaker_id??'—')),'muted'));
 if(informative)card.append(el('small','EV calculado con la probabilidad y cuota mostradas; solo informativo, no habilita alertas.','muted'));
 if(!hasQ)card.append(el('small','No hay cuota compatible con el mercado y las reglas; EV no calculable.','muted'));
 if(hasP&&hasQ&&!hasEV)card.append(el('small','EV pendiente de conciliación.','muted'));
 if(visual)card.append(el('small',(visual.estado==='REGISTRADO'?'Modelo registrado':'Vista previa no registrada')+' · '+(botModelNames[visual.modelo]||visual.modelo)+' · solo informativa; no genera alertas.','muted'));
 else if(r.probabilidad==null)card.append(el('small','Probabilidad pendiente de datos conciliados.','muted'));
 if(archived)card.append(el('small','Última cuota del mismo horario: '+mexDate(archived.captured_at)+' · solo informativa; no válida para nuevas alertas.','muted'));
 if(historical)card.append(el('small','Confianza del backtesting por mercado y modelo; no equivale a probabilidad de acierto.','muted'));
 if(valid){confidenceDetail(card,r);telegram(card,r,true);}}
 else {card.append(stats([['Probabilidad','Sin validar'],['Cuota','Sin validar'],['EV','No calculable'],['Confianza','Sin validar']]));card.append(el('small','Datos pendientes de conciliación; no es una coincidencia confirmada.','muted'));}
 return card;}
 function renderRadar(){body.append(el('p','Radar visual de 72 h · búsqueda y alertas según la ventana configurada. Las condiciones pueden cambiar; un partido que no cumple ahora se vuelve a evaluar mientras la ventana esté abierta.','notice'));
 if(b.paused)body.append(el('p','Bot pausado: no se enviarán alertas.','notice'));
 const refresh=el('button',radarBusy?'Actualizando…':'Actualizar radar','btn secondary');refresh.type='button';refresh.disabled=radarBusy;refresh.onclick=()=>void refreshRadar();body.append(refresh);
 if(radarError)body.append(el('p','No se pudo renovar el radar: '+radarError+' · La última lectura no confirma coincidencias actuales.','notice error'));
 if(!radar){body.append(el('p',radarBusy?'Consultando encuentros…':'Sin lectura del radar. Usa Actualizar radar.','muted'));return;}
 body.append(el('small',radar.visual_cache_at?'Evaluado: '+mexDate(radar.visual_cache_at)+' · consulta: '+mexDate(radar.read_at||radar.now):'Evaluación inicial pendiente · consulta automática cada minuto','muted'));
 if(radar.cache_pending)body.append(el('p','Hay encuentros pendientes de evaluación. No se consideran descartados ni confirmados hasta actualizar los datos.','notice'));
 const rows=radar.rows.filter(r=>Date.parse(r.kickoff)>Date.now());
 body.append(stats([['Confirmados',radarError||!radar.visual_cache_at?'—':rows.filter(r=>r.categoria==='CONFIRMADO').length],['En seguimiento',rows.filter(r=>r.categoria==='SEGUIMIENTO').length],['No cumplen ahora',rows.filter(r=>r.categoria==='DESCARTADO').length]]));
 const categories=el('div',undefined,'bc-filters');for(const [k,v] of [['all','Todos'],['CONFIRMADO','Confirmados'],['SEGUIMIENTO','En seguimiento'],['DESCARTADO','No cumplen ahora']]){const x=el('button',v,'bc-chip');x.type='button';x.classList.toggle('selected',radarCategory===k);x.onclick=()=>{radarCategory=k;limit=30;render()};categories.append(x);}body.append(categories);
 const localDay=v=>new Intl.DateTimeFormat('en-CA',{timeZone:'America/Mexico_City',year:'numeric',month:'2-digit',day:'2-digit'}).format(new Date(v));const days=['all',...new Set(rows.map(r=>localDay(r.kickoff)))];if(!days.includes(day))day='all';
 const bar=el('div',undefined,'bc-filters');for(const dt of days){const x=el('button',dt==='all'?'Todos los días':dt,'bc-chip');x.type='button';x.classList.toggle('selected',day===dt);x.onclick=()=>{day=dt;limit=30;render()};bar.append(x);}body.append(bar);
 const shown=rows.filter(r=>(radarCategory==='all'||r.categoria===radarCategory)&&(day==='all'||localDay(r.kickoff)===day));
 if(!shown.length)body.append(el('p',radar.cache_pending?'No hay encuentros evaluados en este filtro todavía.':'No hay encuentros en este filtro. No se fuerzan coincidencias.','muted'));
 for(const r of shown.slice(0,limit))body.append(radarCard(r));if(shown.length>limit){const more=el('button','Ver más encuentros','btn secondary');more.type='button';more.onclick=()=>{limit+=30;render()};body.append(more);}}
 async function refreshRadar(){if(radarBusy||!radarOwner||session!==radarOwner||!shell.isConnected||active.id!=='bots'||tab!=='upcoming'||document.hidden)return;radarBusy=true;if(!radar)render();try{const j=await rpc(radarOwner,'betags_v24_read_bot_radar',{p_bot_id:b.bot_id,p_revision:b.revision},AbortSignal.timeout(45000));if(j?.estado!=='OK_RADAR'||j.bot_id!==b.bot_id||j.revision!==b.revision||!Array.isArray(j.rows)||j.external_calls!==0)throw Error('Respuesta no conciliada');radar=j;radarError='';}catch(e){radarError=e.message||'Consulta no disponible';}finally{radarBusy=false;if(shell.isConnected&&session===radarOwner&&active.id==='bots'&&tab==='upcoming')render();}}
 function render(){for(const [k,bt] of Object.entries(tabButtons)){bt.classList.toggle('selected',k===tab);bt.setAttribute('aria-pressed',String(k===tab));}body.replaceChildren();if(tab==='upcoming'){renderRadar();return;}if(!historyLoaded){body.append(el('p',historyBusy?'Consultando historial y beneficio…':historyError||'Historial pendiente de consulta.',historyError?'notice error':'muted'));if(!historyBusy){const retry=el('button','Cargar historial','btn secondary');retry.type='button';retry.onclick=()=>void loadHistory();body.append(retry);}return;}if(data.total>all.length)body.append(el('p','Se muestran las últimas '+all.length+' de '+data.total+' alertas; los cálculos de esta vista corresponden a ellas.','notice'));if(data.excluidas)body.append(el('p',data.excluidas+' registros excluidos por conciliación.','notice'));
 const rows=all.filter(r=>['PENDING','WON','LOST'].includes(r.estado)&&(model==='all'||r.modelo===model));
 if(tab==='history'){filterBar(body,false);summary(body,rows);groups(body,rows,null);confidenceGroups(body,rows,null);rules(body);historyList(body,rows);return;}
 filterBar(body,true);const amount=el('input');amount.type='number';amount.min='0.01';amount.max='1000000';amount.step='any';amount.value=stake;const label=el('label','Stake fijo simulado ('+currency+')');label.append(amount);body.append(label);const range=rows.filter(r=>period==='all'||(Date.parse(r.result_at)>=now-Number(period)*86400000));const closed=range.filter(r=>r.estado==='WON'||r.estado==='LOST');const area=el('div');body.append(area);
 function draw(){area.replaceChildren();const unit=Number(stake);if(!Number.isFinite(unit)||unit<=0||unit>1000000){area.append(el('p','Introduce un stake entre 0.01 y 1,000,000.','notice error'));return;}area.append(chart(closed,unit));const m=summary(area,closed,unit);area.append(stats([['Importe simulado',botMoney(m.risk,currency)],['Retorno bruto',botMoney(m.payout,currency)]]));groups(area,closed,unit);confidenceGroups(area,closed,unit);const ordered=[...closed].sort((a,b)=>Date.parse(a.result_at)-Date.parse(b.result_at)||String(a.bet_id).localeCompare(String(b.bet_id)));let w=0,l=0,mw=0,ml=0;for(const r of ordered){if(r.estado==='WON'){w++;l=0;mw=Math.max(mw,w);}else{l++;w=0;ml=Math.max(ml,l);}}const streak=el('div');streak.append(stats([['Máx. victorias',mw],['Máx. derrotas',ml]]),el('small','Orden por liquidación; empates de hora ordenados por identificador.','muted'));area.append(fold('Rachas de victorias y derrotas',streak),el('p','Simulación de stake fijo · cuotas reales registradas · no modifica la bitácora.','muted'));historyList(area,[...closed].sort((a,b)=>Date.parse(b.result_at)-Date.parse(a.result_at)),unit);}
 amount.oninput=()=>{stake=amount.value;draw()};draw();
 }
 render();void refreshRadar();radarTimer=setInterval(()=>{if(!shell.isConnected||session!==radarOwner||active.id!=='bots'){clearInterval(radarTimer);return;}if(tab==='upcoming'&&!document.hidden)void refreshRadar();},60000);
}


/* V60 system arbitrage bot — read-only, independent from user revisions. */
function renderArbitrageCard(list,owner,live){
 const card=el('div',undefined,'predcard bc-bot-card'),head=el('div',undefined,'v30-bot-head'),badge=el('span','Verificando…','v30-bot-status warn'),info=el('p','Consultando radar de arbitraje…','muted'),kpi=el('div'),details=el('details',undefined,'v30-more'),detail=el('div'),results=el('div'),hist=el('details',undefined,'v30-more'),histBody=el('div'),filter=el('input'),refresh=el('button','Actualizar radar','btn secondary');
 head.append(el('h3','Arbitraje deportivo'),badge);filter.type='number';filter.min='0';filter.max='1000';filter.step='0.1';filter.value='0';refresh.type='button';
 const label=el('label','Margen bruto mínimo (%)');label.append(filter);hist.append(el('summary','Detecciones anteriores · no vigentes'),histBody);
 details.append(el('summary','Abrir radar de arbitraje ›'),detail);detail.append(label,results,hist,refresh,el('p','Datos prepartido de una misma captura. Verifica disponibilidad, reglas de liquidación y costes de cada casa. Margen bruto teórico; no incluye comisiones, impuestos, cambios de cuota ni límites. No realiza apuestas ni genera alertas de Telegram.','notice warn'));
 card.append(head,el('p','Bot del sistema · búsqueda continua de 24 h a 5 min antes · 1X2 / Over-Under 2.5 / Ambos marcan','muted'),info,kpi,details);list.append(card);
 let data=null,inFlight=false,requestAt=0,loadedAt=0,serverAt=0,lastError='',timer;
 const alive=()=>live()&&card.isConnected;
 const num=v=>Number(v);
 const pct=v=>Number.isFinite(num(v))?(100*num(v)).toFixed(2)+'%':'—';
 const fmtOdds=v=>Number.isFinite(num(v))?num(v).toLocaleString('es-MX',{minimumFractionDigits:2,maximumFractionDigits:4}):'—';
 const marketLabel=m=>({ '1X2':'Resultado final (1X2)',OU25:'Total de goles · 2.5',BTTS:'Ambos equipos marcan'}[m]||m);
 function rowCard(r){
  const item=el('article',undefined,'bc-match'),title=el('h3',r.home_team+' vs '+r.away_team),margin=el('b','+'+pct(r.margin),'good');const top=el('div',undefined,'v30-bot-head');top.append(title,margin);
  item.append(top,el('small',r.league_name+' · '+mexDate(r.kickoff)+' · '+marketLabel(r.market),'muted'),el('p','Cuotas de '+mexDate(r.provider_updated_at)+' · vigencia de captura hasta '+mexDate(r.valid_until),'muted'));
  const legs=el('div',undefined,'bc-fold');for(const x of r.legs){const row=el('div',undefined,'row');row.append(el('strong',botPickNames[x.selection]||x.selection),el('span',x.bookmaker_name,'muted'),el('b',fmtOdds(x.odds)),el('small','Proporción teórica '+pct(x.share),'muted'));legs.append(row);}item.append(legs);return item;
 }
 function paint(){
  if(!alive())return;const now=serverAt+(Date.now()-loadedAt);const fresh=data&&data.estado==='OK_ARBITRAJE'&&data.enabled===true&&data.cache_fresh===true&&now-Date.parse(data.scanned_at)<=180000&&!lastError;
  badge.textContent=lastError?'Consulta no disponible':!data?'Verificando…':!data.enabled?'Cron inactivo':fresh?'Siempre activo':'Radar pendiente';badge.className='v30-bot-status '+(fresh?'good':'warn');
  kpi.replaceChildren();results.replaceChildren();
  if(!data||lastError){info.textContent=lastError||'Consultando radar…';results.append(el('p','No hay datos confirmados para mostrar.','notice'));return;}
  const c=data.coverage||{},rows=fresh?data.rows.filter(r=>Date.parse(r.valid_until)>now&&Date.parse(r.kickoff)>now+300000):[];
  info.textContent=(fresh?'Último ciclo: ':'Último ciclo disponible: ')+(data.scanned_at?mexDate(data.scanned_at):'—')+' · vigencia máxima de cuotas: 15 min';
  kpi.append(stats([['Vigentes',rows.length],['Partidos revisados',c.fixtures??'—'],['Con cuotas recientes',c.fresh??'—']]));
  if(!fresh){results.append(el('p','Radar sin ciclo vigente. No se muestran oportunidades anteriores como activas.','notice warn'));return;}
  if((c.stale||0)+(c.missing||0)+(c.invalid||0)>0)results.append(el('p','Cobertura de la última revisión: '+(c.stale||0)+' con cuotas desactualizadas · '+(c.missing||0)+' sin cuotas · '+(c.invalid||0)+' no conciliados.','muted'));
  const min=filter.value===''?0:num(filter.value);if(!Number.isFinite(min)||min<0||min>1000){results.append(el('p','Margen mínimo no válido.','notice warn'));return;}
  const shown=rows.filter(r=>num(r.margin)>0&&num(r.margin)*100>=min&&r.books_count>=2&&Array.isArray(r.legs));
  if(!shown.length){const msg=!rows.length?(c.fresh===0?'Sin capturas suficientemente recientes; no se puede confirmar arbitraje ahora.':'No se encontraron márgenes positivos vigentes.'):'Hay oportunidades fuera del margen seleccionado.';results.append(el('p',msg,'notice'));}
  else for(const r of shown)results.append(rowCard(r));
 }
 function renderHistory(){histBody.replaceChildren();if(!data?.history?.length){histBody.append(el('p','Todavía no hay detecciones registradas.','muted'));return;}for(const r of data.history){const row=el('div',undefined,'bc-match');row.append(el('strong',r.home_team+' vs '+r.away_team),el('p',marketLabel(r.market)+' · margen observado +'+pct(r.margin)+' · '+mexDate(r.detected_at),'muted'));histBody.append(row);}}
 async function load(){if(!alive()||inFlight)return;inFlight=true;requestAt=Date.now();refresh.disabled=true;try{const j=await rpc(owner,'betags_v60_read_arbitrage',{},AbortSignal.timeout(15000));if(!alive())return;if(!['OK_ARBITRAJE','RADAR_DESACTUALIZADO','CRON_INACTIVO'].includes(j?.estado)||j.external_calls!==0||!Array.isArray(j.rows)||!Array.isArray(j.history)||!Number.isFinite(Date.parse(j.read_at)))throw Error('Contrato de radar no admitido');data=j;loadedAt=Date.now();serverAt=Date.parse(j.read_at);lastError='';renderHistory();}catch(e){if(alive()){lastError='Radar no disponible: '+e.message;histBody.replaceChildren(el('p','Consulta no confirmada.','muted'));}}finally{inFlight=false;refresh.disabled=false;paint();}}
 refresh.onclick=()=>void load();filter.oninput=paint;details.addEventListener('toggle',()=>{if(details.open&&Date.now()-requestAt>60000)void load();else paint();});
 timer=setInterval(()=>{if(!alive()){clearInterval(timer);return;}if(!document.hidden){if(Date.now()-requestAt>=60000)void load();else paint();}},5000);
 void load();
}


/* V61: global in-app odds-drop notification monitor; shared by all modules and the system bot. */
function oddsDropRows(m){
 if(!m?.data||m.error||m.data.estado!=='OK_ODDS_DROP'||m.data.enabled!==true||m.data.cache_fresh!==true)return [];
 const now=m.serverAt+(Date.now()-m.loadedAt);
 if(now-Date.parse(m.data.scanned_at)>180000)return [];
 return m.data.rows.filter(x=>Date.parse(x.valid_until)>now&&Date.parse(x.kickoff)>now+300000);
}
function stopOddsDropMonitor(){
 if(dropMonitor){clearInterval(dropMonitor.timer);dropMonitor.controller?.abort();dropMonitor.listeners.clear();dropMonitor=null;}
 dropFocus=false;const notice=$('oddsDropNotice');if(notice){notice.hidden=true;notice.onclick=null;notice.textContent='';}
}
function startOddsDropMonitor(owner){
 if(dropMonitor?.owner===owner)return;stopOddsDropMonitor();
 const m={owner,data:null,error:'',requestAt:0,serverAt:0,loadedAt:0,inFlight:false,controller:null,listeners:new Set(),timer:null};
 dropMonitor=m;const notice=$('oddsDropNotice');
 const alive=()=>dropMonitor===m&&session===owner;
 function emit(){
  if(!alive())return;
  const n=oddsDropRows(m).filter(x=>x.confirmed===true).length;
  if(notice){notice.hidden=n===0||$('app').hidden;notice.textContent=n===1?'Caída de cuota confirmada · ver aviso ›':n+' caídas de cuota confirmadas · ver avisos ›';}
  for(const fn of m.listeners)if(fn()===false)m.listeners.delete(fn);
 }
 m.load=async()=>{
  if(!alive()||m.inFlight)return;
  m.inFlight=true;m.requestAt=Date.now();const ctrl=new AbortController();m.controller=ctrl;const timeout=setTimeout(()=>ctrl.abort(),15000);
  try{
   const j=await rpc(owner,'betags_v61_read_odds_drop',{},ctrl.signal);if(!alive()||ctrl.signal.aborted)return;
   if(!['OK_ODDS_DROP','RADAR_DESACTUALIZADO','CRON_INACTIVO'].includes(j?.estado)||j.external_calls!==0||!Array.isArray(j.rows)||!Array.isArray(j.history)||!Number.isFinite(Date.parse(j.read_at)))throw Error('Contrato de radar no admitido');
   m.data=j;m.loadedAt=Date.now();m.serverAt=Date.parse(j.read_at);m.error='';
  }catch(e){if(alive())m.error='Radar no disponible: '+e.message;}
  finally{clearTimeout(timeout);m.inFlight=false;if(m.controller===ctrl)m.controller=null;emit();}
 };
 if(notice)notice.onclick=()=>{if(!alive())return;if(active.id==='bots'&&$('oddsDropCard'))$('oddsDropCard').scrollIntoView({block:'start'});else{dropFocus=true;select('bots');}};
 m.timer=setInterval(()=>{if(!alive()){clearInterval(m.timer);return;}if(!document.hidden){if(Date.now()-m.requestAt>=60000)void m.load();else emit();}},5000);
 void m.load();
}
function renderOddsDropCard(list,owner,live){
 if(dropMonitor?.owner!==owner)startOddsDropMonitor(owner);
 const m=dropMonitor;const card=el('div',undefined,'predcard bc-bot-card');card.id='oddsDropCard';
 const header=el('div',undefined,'v30-bot-head'),status=el('span','Verificando…','v30-bot-status warn'),summary=el('p','Consultando radar…','muted'),kpi=el('div'),details=el('details',undefined,'v30-more'),body=el('div'),current=el('div'),recent=el('details',undefined,'v30-more'),recentBody=el('div'),refresh=el('button','Actualizar radar','btn secondary');
 refresh.type='button';refresh.onclick=()=>void m?.load();header.append(el('h3','Odds Drop Radar'),status);recent.append(el('summary','Historial de avisos confirmados'),recentBody);
 details.append(el('summary','Abrir radar de caídas ›'),body);
 body.append(current,recent,refresh,el('p','Criterio: al menos 8% en hasta 2 h o 12% en 2–6 h, incremento de probabilidad implícita y probabilidad sin margen, mínimo dos casas y mayoría de movimientos en la misma dirección. Se trata de un movimiento ya observado, no de una predicción de la cuota futura.','notice'),el('p','Avisos en BETAGS con la aplicación abierta. Las detecciones se guardan en el servidor aunque esté cerrada. Telegram no está integrado en este bot; no realiza apuestas.','muted'));
 card.append(header,el('p','Bot del sistema · revisión cada minuto · 24 h a 5 min antes','muted'),summary,kpi,details);list.append(card);
 const alive=()=>live()&&card.isConnected;
 const pct=v=>Number.isFinite(Number(v))?(100*Number(v)).toFixed(2)+'%':'—';
 const pp=v=>Number.isFinite(Number(v))?(100*Number(v)).toFixed(2)+' pp':'—';
 const fmt=v=>Number.isFinite(Number(v))?Number(v).toLocaleString('es-MX',{minimumFractionDigits:2,maximumFractionDigits:4}):'—';
 const mm=m=>({ '1X2':'1X2',OU25:'Goles 2.5',BTTS:'Ambos marcan'}[m]||m);
 function buildRow(r,historic=false){
  const item=el('article',undefined,'bc-match'),top=el('div',undefined,'v30-bot-head');
  top.append(el('strong',r.home_team+' vs '+r.away_team),el('b','−'+pct(r.median_drop),r.confirmed&&!historic?'good':'muted'));
  item.append(top,el('small',(r.league_name||'')+' · '+mm(r.market)+' · '+(botPickNames[r.selection]||r.selection),'muted'),
   el('p',(historic?'Detección histórica · no implica vigencia':r.confirmed?'Caída confirmada':'Movimiento aislado / no confirmado')+' · '+r.strong_books+' de '+r.comparable_books+' casas superan el umbral · '+Number(r.window_minutes).toFixed(0)+' min','muted'),
   el('small','Desde '+mexDate(r.baseline_provider_updated_at)+' hasta '+mexDate(r.provider_updated_at)+(historic?' · Aviso '+mexDate(r.detected_at):' · Válida hasta '+mexDate(r.valid_until)),'muted'),
   el('p','Incremento mediano implícito: '+pp(r.median_implied_shift)+' · sin margen: '+pp(r.median_no_vig_shift),'muted'));
  if(Array.isArray(r.legs))for(const leg of r.legs){const row=el('div',undefined,'row');row.append(el('strong',leg.bookmaker_name),el('b',fmt(leg.old_odds)+' → '+fmt(leg.new_odds)),el('small','−'+pct(leg.drop_fraction),'muted'));item.append(row);}
  return item;
 }
 let seenHistory='';
 function paint(){
  if(!alive())return false;
  const d=m?.data,now=(m?.serverAt??0)+(Date.now()-(m?.loadedAt??0));
  const fresh=d&&d.estado==='OK_ODDS_DROP'&&d.enabled===true&&d.cache_fresh===true&&!m.error&&now-Date.parse(d.scanned_at)<=180000;
  status.textContent=m?.error?'Consulta no disponible':!d?'Verificando…':!d.enabled?'Cron inactivo':fresh?'Siempre activo':'Radar pendiente';status.className='v30-bot-status '+(fresh?'good':'warn');
  current.replaceChildren();kpi.replaceChildren();
  if(!d||m.error){summary.textContent=m?.error||'Consultando radar…';current.append(el('p','No hay lectura confirmada.','notice'));return true;}
  const c=d.coverage||{},rows=oddsDropRows(m),confirmed=rows.filter(r=>r.confirmed===true),isolated=rows.filter(r=>r.confirmed!==true);
  summary.textContent=(fresh?'Último ciclo: ':'Último ciclo disponible: ')+(d.scanned_at?mexDate(d.scanned_at):'—')+' · Telegram '+(d.telegram_control_enabled?'sin integración para este bot':'canal deshabilitado');
  kpi.append(stats([['Caídas confirmadas',confirmed.length],['Comparables',c.with_baseline??'—'],['Partidos revisados',c.fixtures??'—']]));
  if(!fresh)current.append(el('p','Radar sin ciclo vigente. No se muestran movimientos anteriores como actuales.','notice warn'));
  else {
   current.append(el('p','Cobertura: '+(c.fresh||0)+' cuotas recientes · '+(c.stale||0)+' desactualizadas · '+(c.without_baseline||0)+' sin captura histórica comparable · '+(c.missing||0)+' sin cuota · '+(c.invalid||0)+' no conciliados.','muted'));
   if(!confirmed.length)current.append(el('p',c.fresh===0?'Sin capturas recientes: no es posible confirmar caídas ahora.':c.with_baseline===0?'Sin capturas históricas comparables en la ventana de seis horas.':'Sin caídas confirmadas en las capturas disponibles.','notice'));
   for(const r of confirmed)current.append(buildRow(r));
   if(isolated.length){const fold=el('details',undefined,'v30-more');fold.append(el('summary','Observaciones sin confirmación ('+isolated.length+')'));for(const r of isolated)fold.append(buildRow(r));current.append(fold);}
  }
  const fingerprint=d.history.map(x=>x.alert_id).join(',');
  if(fingerprint!==seenHistory||!recentBody.childNodes.length){seenHistory=fingerprint;recentBody.replaceChildren();if(!d.history.length)recentBody.append(el('p','Aún no hay avisos históricos.','muted'));else for(const r of d.history)recentBody.append(buildRow(r,true));}
  return true;
 }
 m?.listeners.add(paint);paint();if(dropFocus){dropFocus=false;details.open=true;card.scrollIntoView({block:'start'});}
}


function renderLiveGoalsCard(list,owner,live){
 const card=el('div',undefined,'predcard bc-bot-card');card.id='liveGoalsCard';
 const header=el('div',undefined,'v30-bot-head'),status=el('span','Verificando…','v30-bot-status warn'),
 summary=el('p','Consultando último ciclo…','muted'),kpi=el('div'),detail=el('details',undefined,'v30-more'),
 body=el('div'),refresh=el('button','Actualizar radar','btn secondary');
 refresh.type='button';header.append(el('h3','Live Goals Radar'),status);
 detail.append(el('summary','Ver mercados en vivo ›'),body,refresh);
 card.append(header,el('p','Bot del sistema · One More Goal + BTTS Yes · minutos 70–80','muted'),summary,kpi,detail,
 el('p','Cuotas de API-Football en vivo · solo si el marcador es reciente y el partido está entre 70–80. EV experimental, sin calibración ni apuestas automáticas.','notice'));
 list.append(card);
 const alive=()=>live()&&card.isConnected;
 const pct=v=>typeof v==='number'&&Number.isFinite(v)?(100*v).toFixed(1)+'%':'—';
 const states={SIN_MARCADOR_RECIENTE:'Sin marcador reciente',DATOS_NO_CONCILIADOS:'Marcador no conciliado',FASE_NO_ADMITIDA:'Fase no admitida',SIN_MODELO_PREVIO:'Sin modelo previo válido',FUERA_VENTANA_70_80:'Fuera de la ventana 70–80',MARCADOR_NO_APTO_LIVE:'Marcador de más de 60 segundos: no elegible',SIN_MERCADO_OBJETIVO:'Sin mercado objetivo'};
 let busy=false,timer=null,ctrl=null;
 async function load(){
  if(!alive()){clearTimeout(timer);ctrl?.abort();return}
  if(busy)return;
  clearTimeout(timer);
  if(document.hidden){timer=setTimeout(load,60000);return}
  busy=true;refresh.disabled=true;ctrl=new AbortController();
  const timeout=setTimeout(()=>ctrl?.abort(),12000),started=Date.now();
  try{
   const d=await rpc(owner,'betags_v63_read_live_goals',{},ctrl.signal);
   if(!alive())return;
   if(d?.estado!=='OK_LIVE_GOALS'||typeof d.odds_enabled!=='boolean'||!Number.isInteger(d.daily_limit)||d.daily_limit<0||d.daily_limit>60||d.strategy_version!=='LATE_GOALS_70_80_V1'||d.window_minute_from!==70||d.window_minute_to!==80||!Array.isArray(d.rows))throw Error('Contrato no conciliado');
   const fresh=d.cron_active===true&&!!d.scanned_at&&Date.parse(d.read_at)-Date.parse(d.scanned_at)<=180000&&Date.parse(d.scanned_at)<=Date.parse(d.read_at);
   status.textContent=!fresh?'Ciclo pendiente':d.odds_enabled===true&&d.odds_cron_active===true?'Live activo':d.odds_enabled?'Cron de cuotas pendiente':'Modo observación';status.className='v30-bot-status '+(fresh&&(!d.odds_enabled||d.odds_cron_active===true)?'good':'warn');
   summary.textContent='Último ciclo: '+(d.scanned_at?mexDate(d.scanned_at):'—')+' · '+(d.odds_enabled?'Cuotas '+(d.attempts_today??0)+'/'+d.daily_limit+' hoy UTC':'Cuotas desactivadas')+' · '+(d.odds_history_count??0)+' cuotas archivadas';
   kpi.replaceChildren(stats([['En juego',d.coverage?.active??0],['Elegibles 70–80',d.coverage?.modeled??0],['Fuera de ventana',d.coverage?.outside_window??0],['Sin datos válidos',d.coverage?.unavailable??0]]));
   body.replaceChildren();
   if(!fresh)body.append(el('p','El ciclo automático no está confirmado; consulta de datos existentes únicamente.','notice'));
   if(d.odds_enabled){const info={READY:'Listo si hay partido elegible',DISABLED_OR_EXPIRED:'Control vencido o desactivado',DAILY_LIMIT:'Límite diario alcanzado',INTERVAL:'Esperando intervalo',PROVIDER_COOLDOWN:'Pausa por límite del proveedor',PROVIDER_RESERVE:'Reserva proveedor protegida',RESULTS_PRIORITY:'Resultados prioritarios',GLOBAL_BUDGET_OR_COOLDOWN:'Presupuesto global protegido'};body.append(el('p',(info[d.odds_status]||'Esperando datos')+' · Vigente hasta '+(d.valid_until?mexDate(d.valid_until):'—'),'muted'));if(d.last_dispatch?.state==='CLAIMED')body.append(el('p','Consulta en conciliación; no se lanzará otra hasta finalizar.','notice'));}
   if(!d.rows.length)body.append(el('p','No hay encuentros operativos en juego en los datos disponibles.','notice'));
   else if(d.coverage?.modeled===0)body.append(el('p','Sin encuentros elegibles de minuto 70 a 80 con marcador y modelo válidos.','notice'));
   for(const r of d.rows){
    if(r.state==='FUERA_VENTANA_70_80')continue;
    const item=el('article',undefined,'bc-match'),top=el('div',undefined,'v30-bot-head');
    top.append(el('strong',r.home_team+' vs '+r.away_team),el('b',r.state==='MODELO_EXPERIMENTAL'?r.home_goals+' – '+r.away_goals:'—'));
    item.append(top,el('small',r.league_name||'','muted'));
    if(r.state!=='MODELO_EXPERIMENTAL'||!Array.isArray(r.strategies)){item.append(el('p',states[r.state]||'Datos no disponibles','notice'));body.append(item);continue}
    item.append(el('p','Minuto observado '+r.minute+' · '+mexDate(r.observed_at)+' · no es reloj en tiempo real','muted'));
    for(const m of r.strategies){
     const row=el('div',undefined,'row');
     row.append(el('strong',m.strategy==='ONE_MORE_GOAL'?'One More Goal · Over '+m.line:'BTTS · Sí'),el('span','Prob. '+pct(m.probability)),el('small','Cuota justa: '+(typeof m.fair_odds==='number'&&Number.isFinite(m.fair_odds)?m.fair_odds.toFixed(2):'—'),'muted'));
     const quote=el('small','EV: sin cuota live validada','muted');row.append(quote);
     const age=Date.parse(d.read_at)-Date.parse(m.provider_updated_at),deliveryAge=Date.now()-started;
     if(d.odds_enabled&&typeof m.decimal_odds==='number'&&Number.isFinite(m.decimal_odds)&&m.decimal_odds>1&&typeof m.ev==='number'&&Number.isFinite(m.ev)&&age>=0&&age+deliveryAge<30000){
      quote.textContent='Cuota '+m.decimal_odds.toFixed(2)+' · EV '+(m.ev>0?'+':'')+pct(m.ev)+' · fuente live sin casa identificada';quote.className=m.ev>0?'good':'muted';
      setTimeout(()=>{quote.textContent='Cuota vencida · EV no vigente';quote.className='muted'},Math.max(0,30000-age-deliveryAge));
     }item.append(row);
    }
    item.append(el('small','La cuota puede suspenderse o cambiar. Modelo sin calibración en vivo.','muted'));body.append(item);
   }
  }catch(e){if(alive()){status.textContent='Consulta no disponible';status.className='v30-bot-status warn';summary.textContent='No se confirmó el estado del radar.';kpi.replaceChildren();body.replaceChildren(el('p','No se muestran resultados anteriores como vigentes.','notice'));}}
  finally{clearTimeout(timeout);busy=false;ctrl=null;refresh.disabled=false;if(alive())timer=setTimeout(load,detail.open?15000:60000);}
 }
 detail.addEventListener('toggle',()=>{if(detail.open)void load()});
 refresh.onclick=()=>void load();
 setTimeout(load,0);
}

function renderBotStudio(root,j){
 const telegramSettings=el('details',undefined,'v30-more');telegramSettings.append(el('summary','Configuración de Telegram'));const telegramBody=el('div');telegramSettings.append(telegramBody);telegramSettings.addEventListener('toggle',()=>{if(telegramSettings.open&&!telegramBody.childElementCount)renderTelegramRule(telegramBody)});
 if(j.estado!=='OK_BOT_STUDIO'||j.envios_habilitados!==false||j.automatico!==false||!Array.isArray(j.bots)){root.append(el('p','Contrato de Bot Studio no admitido.','notice error'));return;}
 root.append(stats([['Bots propios',j.bots.length],['Activos propios',j.bots.filter(b=>!b.paused).length],['Bots de sistema',3]]),el('p','Los bots AUTO activos alimentan las alertas de Telegram y su seguimiento simulado.','muted'));
 const globalModels=el('details',undefined,'bc-fold');const globalBody=el('div');globalModels.append(el('summary','Rendimiento global por modelo'),globalBody);
 const names={AUTO:'Probabilidad BETAGS automática',GEO:'GEO · regla anterior',ADAPTIVE:'Adaptativo · regla anterior',ISOTONIC:'Isotónica · regla anterior',LEAGUE:'Frecuencia liga · regla anterior'}, bookNames={'0':'Mejor cuota automática','11':'1xBet','8':'Bet365','4':'Pinnacle','32':'Betano','3':'Betfair','2':'Marathonbet','36':'BetVictor','7':'William Hill','5':'SBO','9':'Dafabet'}, selections={ '1X2':[['LOCAL','Local'],['EMPATE','Empate'],['VISITANTE','Visitante']],OU25:[['OVER_25','Over 2.5'],['UNDER_25','Under 2.5']],BTTS:[['BTTS_SI','Sí'],['BTTS_NO','No']]};
 const monitor=el('button','Consultar automatización y ejecuciones','btn secondary');monitor.type='button';monitor.onclick=()=>select('prospective');const editor=el('div',undefined,'v30-sheet-content'),editorWrap=el('dialog',undefined,'v30-bot-editor'),editorHead=el('div',undefined,'v30-sheet-head'),editorTitle=el('h2','Nuevo bot'),editorClose=el('button','Cerrar','btn secondary');editorClose.type='button';editorClose.onclick=()=>{if(!editor.querySelector('button[type=submit]:disabled'))editorWrap.close()};editorWrap.addEventListener('cancel',e=>{if(editor.querySelector('button[type=submit]:disabled'))e.preventDefault()});editorHead.append(editorTitle,editorClose);editorWrap.append(editorHead,editor);
 const list=el('div',undefined,'v30-bot-list'),create=el('button','+ Nuevo bot','btn v30-create');create.type='button';create.onclick=()=>{edit();editorTitle.textContent='Nuevo bot';if(!editorWrap.open)editorWrap.showModal()};const extra=el('details',undefined,'v30-more');extra.append(el('summary','Automatización y rendimiento'),monitor,globalModels,telegramSettings);root.append(create,list,editorWrap,extra);
 const owner=session,ticket=serial;const live=()=>session===owner&&serial===ticket&&active.id==='bots';
 renderArbitrageCard(list,owner,live);
 renderOddsDropCard(list,owner,live);
 renderLiveGoalsCard(list,owner,live);
 const kpiUpdates=[];let perfController=null,perfTimer=null;const perfStatus=el('p','Consultando estadísticas históricas…','muted'),perfRetry=el('button','Actualizar estadísticas','btn secondary');perfRetry.type='button';perfRetry.hidden=true;root.append(perfStatus,perfRetry);
 function applyPerf(p){globalBody.replaceChildren();renderBotModelPerformance(globalBody,p);for(const f of kpiUpdates)f(p);perfStatus.textContent='Estadísticas históricas actualizadas';perfRetry.hidden=false;}
 function stopPerf(){clearTimeout(perfTimer);perfController?.abort();perfController=null;}
 async function loadPerf(){if(!live()||!list.isConnected||perfController)return;const ctrl=new AbortController();perfController=ctrl;const tm=setTimeout(()=>ctrl.abort(),20000);perfRetry.disabled=true;perfStatus.textContent='Consultando estadísticas históricas…';try{const z=await rpc(owner,'betags_v16_read_bots',{},ctrl.signal);if(!live()||!list.isConnected||ctrl.signal.aborted)return;if(z?.estado!=='OK_BOT_STUDIO'||z.external_calls!==0||!Array.isArray(z.bots)||z.rendimiento_modelos?.estado!=='OK')throw Error('Estadísticas no conciliadas');const revisions=new Map(z.bots.map(x=>[x.bot_id,x.revision]));if(revisions.size!==j.bots.length||j.bots.some(x=>revisions.get(x.bot_id)!==x.revision))throw Error('Las reglas cambiaron; actualiza la lista');j.rendimiento_modelos=z.rendimiento_modelos;applyPerf(j.rendimiento_modelos);}catch(e){if(live()&&list.isConnected&&!ctrl.signal.aborted){perfStatus.textContent='Estadísticas no disponibles: '+e.message;perfRetry.hidden=false;}else if(live()&&list.isConnected&&perfController===ctrl){perfStatus.textContent='Consulta de estadísticas agotada. Puedes reintentar.';perfRetry.hidden=false;}}finally{clearTimeout(tm);if(perfController===ctrl)perfController=null;perfRetry.disabled=false;}}
 perfRetry.onclick=()=>void loadPerf();
 const run=async(name,args)=>{const c=new AbortController(),t=setTimeout(()=>c.abort(),35000);try{return await rpc(owner,name,args,c.signal)}finally{clearTimeout(t)}};
 function edit(b=null){editor.replaceChildren();let frozen=null;const c=b?.config||{},form=el('form'),grid=el('div',undefined,'formgrid');grid.style.display='grid';grid.style.gap='10px';const fields={};
 function input(key,title,value,type='text',extra={}){const l=el('label',title),i=el('input');i.type=type;Object.assign(i,extra);i.value=value??'';l.append(i);grid.append(l);fields[key]=i;return i}
 function selectField(key,title,values,value){const l=el('label',title),s=el('select');for(const [k,t] of values){const o=el('option',t);o.value=k;s.append(o)}s.value=value??values[0][0];l.append(s);grid.append(l);fields[key]=s;return s}
 input('name','Nombre de la regla',c.name,'text',{required:true,maxLength:80});const book=selectField('bookmaker_id','Casa de apuestas',Object.entries(bookNames).sort((a,b)=>a[0]==='0'?-1:b[0]==='0'?1:a[1].localeCompare(b[1])),String(c.bookmaker_id??0));const market=selectField('market','Mercado',[['1X2','Resultado final (1X2)'],['OU25','Over / Under 2.5'],['BTTS','Ambos anotan']],c.market);const sel=selectField('selection','Selección',selections[market.value],c.selection);
 function updateSelection(preferred){sel.replaceChildren();for(const [k,t] of selections[market.value]){const o=el('option',t);o.value=k;sel.append(o)}if(selections[market.value].some(([k])=>k===preferred))sel.value=preferred}
 market.onchange=()=>updateSelection(sel.value);updateSelection(c.selection);
 input('prob_min','Probabilidad mínima (%)',c.prob_min==null?0:c.prob_min*100,'number',{min:0,max:100,step:'any',required:true});input('prob_max','Probabilidad máxima (%)',c.prob_max==null?100:c.prob_max*100,'number',{min:0,max:100,step:'any',required:true});
 selectField('league_id','Liga operativa',[['','Todas las ligas activas'],...Object.entries(PRODUCTION_LEAGUES)],c.league_id==null?'':String(c.league_id));input('odds_min','Cuota mínima (opcional)',c.odds_min,'number',{min:1.000001,max:1000,step:'any'});input('odds_max','Cuota máxima (opcional)',c.odds_max,'number',{min:1.000001,max:1000,step:'any'});input('ev_min','EV mínimo (%)',c.ev_min==null?5:Math.max(0,c.ev_min*100),'number',{min:0,max:1000,step:'any',required:true});
 selectField('favorite_mode','EV según favorito del mercado',[['ANY','Cualquier selección'],['FAVORITE','Solo favorito (menor cuota)'],['NON_FAVORITE','Solo no favoritos']],c.favorite_mode??'ANY');
 selectField('window_mode','¿Cuándo buscar coincidencias?',b?[...BOT_WINDOW_OPTIONS,BOT_LEGACY_WINDOW]:BOT_WINDOW_OPTIONS,c.window_mode??(b?'LEGACY':'CONTINUOUS'));
 input('confidence_min','Confianza mínima del backtesting (0–100)',c.confidence_min??0,'number',{min:0,max:100,step:1,required:true});
 const advancedEditor=advancedFilterEditor(c);const pause=selectField('paused','Estado de regla',[['true','Pausada'],['false','Activa para simulación automática']],String(b?.paused??true));
 const save=el('button',b?'Guardar nueva revisión':'Crear regla','btn');save.type='submit';const cancel=el('button','Nueva regla / cancelar edición','btn secondary');cancel.type='button';cancel.onclick=()=>{if(!save.disabled)editorWrap.close()};const msg=el('p',undefined,'notice');msg.hidden=true;const buttons=el('div',undefined,'row');buttons.append(save,cancel);form.append(grid,advancedEditor.section,el('p','Continua: reevalúa con datos disponibles cada minuto entre 24 h y 5 min antes. Horario fijo: empieza al alcanzar el tiempo elegido y permite hasta 5 min de tolerancia. No duplica una coincidencia registrada. Probabilidades automáticas de BETAGS · comparación con cuotas · simulación. Favorito = menor cuota única de la casa elegida en el mercado completo. Si hay empate de cuota mínima, no se admite con filtro de favorito. Confianza: 0 = sin filtro; de 1 a 100 exige una puntuación histórica igual o superior. Sin evaluación se excluye si el filtro está activo.','muted'),buttons,msg);editor.append(form);
 const botId=b?.bot_id??crypto.randomUUID();form.onsubmit=async e=>{e.preventDefault();if(!live()||save.disabled)return;const n=k=>fields[k].value===''?null:Number(fields[k].value);const config={name:fields.name.value.trim(),model:'AUTO',bookmaker_id:Number(book.value),market:market.value,selection:sel.value,prob_min:n('prob_min')/100,prob_max:n('prob_max')/100,league_id:n('league_id'),odds_min:n('odds_min'),odds_max:n('odds_max'),ev_min:n('ev_min')===null?null:n('ev_min')/100,confidence_min:n('confidence_min'),favorite_mode:fields.favorite_mode.value,window_mode:fields.window_mode.value,advanced_filters:advancedEditor.get()};if(config.advanced_filters.some(advancedConditionInvalid)){msg.hidden=false;msg.textContent='Revisa valores, rangos y grupos de las condiciones estadísticas.';return;}if(!Number.isInteger(config.confidence_min)||config.confidence_min<0||config.confidence_min>100||!config.name||config.prob_min>config.prob_max||(config.odds_min!==null&&config.odds_max!==null&&config.odds_min>config.odds_max)){msg.hidden=false;msg.textContent='Revisa el nombre y los límites.';return;}
 if(!frozen)frozen={p_bot_id:botId,p_expected:b?.revision??0,p_config:config,p_paused:pause.value==='true'};save.disabled=true;cancel.disabled=true;Object.values(fields).forEach(x=>x.disabled=true);advancedEditor.disable();msg.hidden=false;msg.textContent='Guardando…';try{const result=await run('betags_v16_save_bot',frozen);if(!live())return;if(result.estado!=='GUARDADO'||result.bot_id!==botId)throw Error('Guardado no confirmado');msg.textContent='Regla guardada · revisión '+result.revision;showMsg('message',msg.textContent);$('refresh').click();}catch(err){if(!live())return;msg.textContent='Guardado no confirmado: '+err.message+'. Reintenta con los mismos datos o consulta la lista antes de crear otra regla.';save.disabled=false;cancel.disabled=false;}};
 }
 edit();if(!j.bots.length)list.append(el('p','Todavía no hay reglas.','muted'));
 for(const b of j.bots){const c=b.config||{},card=el('div',undefined,'predcard'),botHead=el('div',undefined,'v30-bot-head');botHead.append(el('h3',c.name),el('span',b.paused?'Pausado':'Activo', 'v30-bot-status '+(b.paused?'warn':'good')));card.append(botHead,el('p',`${c.market} · ${c.selection} · ${c.model==='AUTO'?(bookNames[String(c.bookmaker_id)]||'Casa '+c.bookmaker_id):'Regla anterior (editar para actualizar)'}`,'muted'),el('p',`Rango: ${(c.prob_min*100).toFixed(2)}% – ${(c.prob_max*100).toFixed(2)}% · Liga: ${c.league_id??'Todas'}`),el('p',`Revisión ${b.revision} · ${b.paused?'Pausada':'Activa (sujeta a vigencia)'} · ${mexDate(b.created_at)}`,'muted'));
 if(c.model==='AUTO')card.append(el('p','EV mínimo: '+(c.ev_min*100).toFixed(1)+'% · '+(c.odds_min??'Sin mínimo')+' – '+(c.odds_max??'Sin máximo')+' de cuota','muted'));else if(c.odds_min!=null||c.odds_max!=null||c.ev_min!=null)card.append(el('p','Filtros de cuota/EV guardados.','muted'));
 card.append(el('p','Ventana: '+botWindowLabel(c),'muted'),el('p','EV según favorito: '+({ANY:'Cualquier selección',FAVORITE:'Solo favorito',NON_FAVORITE:'Solo no favoritos'}[c.favorite_mode??'ANY']||'No reconocido'),'muted'),el('p','Confianza mínima: '+(c.confidence_min>0?c.confidence_min+'/100':'Sin filtro'),'muted'));
 card.append(el('p',advancedRuleText(c),'muted'));card.classList.add('bc-bot-card');
 const kpis=el('div',undefined,'v30-bot-kpis'),perfBody=el('div');card.append(kpis);const more=el('details',undefined,'v30-more'),moreBody=el('div');more.append(el('summary','Rendimiento y gestión avanzada'),moreBody);moreBody.append(perfBody);
 function paintPerf(p){const s=p?.resumen_bots?.find(x=>x.bot_id===b.bot_id);kpis.replaceChildren();for(const [k,v] of [['Alertas',p?(s?.alertas??0):'…'],['Acierto',s?.liquidadas?botPct(s.ganadas/s.liquidadas):'—'],['ROI',s?botPct(s.roi):'—']]){const item=el('div');item.append(el('small',k),el('b',String(v)));kpis.append(item)}perfBody.replaceChildren();if(p){botSummary(perfBody,s,p.moneda);renderBotModelPerformance(perfBody,p,b.bot_id);}else perfBody.append(el('p','Estadísticas pendientes de consulta.','muted'));}
 kpiUpdates.push(paintPerf);paintPerf(j.rendimiento_modelos);
 const open=el('button','Abrir centro del bot ›','btn');open.type='button';open.onclick=()=>{if(!live()||open.disabled)return;stopPerf();renderBotCenter(root,b,null,()=>{if(live()){root.replaceChildren();renderBotStudio(root,j)}});root.scrollIntoView({block:'start'});};card.append(open);
 if(c.model==='AUTO'){
 const toggle=el('button',b.paused?'Activar bot':'Pausar bot','btn secondary');toggle.type='button';toggle.setAttribute('role','switch');toggle.setAttribute('aria-checked',String(!b.paused));
 toggle.onclick=async()=>{if(!live()||toggle.disabled)return;toggle.disabled=true;try{const result=await run('betags_v16_save_bot',{p_bot_id:b.bot_id,p_expected:b.revision,p_config:c,p_paused:!b.paused});if(!live())return;if(result.estado!=='GUARDADO'||result.bot_id!==b.bot_id)throw Error('Cambio no confirmado');$('refresh').click();}catch(e){if(live()){toggle.disabled=false;card.append(el('p',e.message,'notice error'));}}};card.append(toggle);}

 const buttons=el('div',undefined,'row'),ed=el('button','Editar / pausar','btn secondary'),review=el('button','Evaluación histórica','btn secondary'),out=el('div');ed.type='button';ed.onclick=()=>{edit(b);editorTitle.textContent='Editar bot';if(!editorWrap.open)editorWrap.showModal()};review.onclick=async()=>{if(!live()||review.disabled)return;review.disabled=true;out.replaceChildren(el('p','Consultando historial…','muted'));try{const a=await run('betags_v16_review_bot',{p_bot_id:b.bot_id,p_revision:b.revision});if(!live())return;out.replaceChildren();if(a.estado==='FILTROS_CUOTAS_PENDIENTES'){out.append(el('p','La evaluación histórica de esta regla requiere probabilidades y cuotas archivadas; usa la simulación prospectiva.','notice'));return}if(a.estado!=='OK_DESCRIPTIVO')throw Error('Respuesta no admitida');const percent=v=>v==null?'—':(v*100).toFixed(2)+'%';out.append(stats([['Candidatos revisados',a.candidatos_revisados],['Conciliados',a.conciliados],['Coincidencias',a.coincidencias],['Aciertos',a.aciertos],['Frecuencia observada',percent(a.frecuencia)],['Prob. media',percent(a.prob_media)],['Brier',a.brier==null?'—':a.brier.toFixed(6)],...(a.favorite_mode?[['Beneficio simulado',a.beneficio_simulado==null?'—':Number(a.beneficio_simulado).toFixed(2)+' u'],['Yield simulado',percent(a.yield_simulado)],['Sin cuota admitida',a.sin_cuota],['Sin confianza evaluable',a.sin_confianza]]:[])]),el('p','Regla definida después de observar el historial. Máximo 200 candidatos; muestra no independiente. '+(a.favorite_mode?'Corte fijo 3 h 40 s antes del inicio, cuota archivada y 1 unidad por selección. Confianza del modelo por liga y mercado, no de la estrategia. No demuestra rentabilidad futura. ':'No estima rentabilidad. ')+(a.coincidencias<70?'Muestra insuficiente para concluir.':''),'notice'));}catch(err){if(live())out.replaceChildren(el('p',err.message,'notice error'))}finally{if(live())review.disabled=false}};const del=el('button','Eliminar bot','btn danger-action');del.type='button';del.onclick=()=>{if(!live()||del.disabled)return;const confirmation=el('div',undefined,'bot-delete-confirm'),p=el('p','Se desactivará y quitará este bot de la lista. Su historial se conserva; Telegram no cambia.','notice warn'),input=el('input'),ok=el('button','Confirmar eliminación','btn danger-action'),cancel=el('button','Cancelar','btn secondary'),msg=el('p',undefined,'muted');input.placeholder='ELIMINAR';input.setAttribute('aria-label','Escribe ELIMINAR');input.maxLength=8;ok.type=cancel.type='button';ok.disabled=true;input.oninput=()=>{ok.disabled=input.value!=='ELIMINAR'};del.disabled=true;confirmation.append(p,input,ok,cancel,msg);card.append(confirmation);cancel.onclick=()=>{confirmation.remove();del.disabled=false};ok.onclick=async()=>{if(!live()||ok.disabled||input.value!=='ELIMINAR')return;ok.disabled=cancel.disabled=input.disabled=true;msg.textContent='Eliminando…';try{const q=await run('betags_v23_delete_bot',{p_bot_id:b.bot_id,p_expected:b.revision,p_confirmation:input.value});if(!live())return;if(q.estado==='REVISION_CAMBIO'){msg.textContent='El bot cambió. Actualiza la lista.';cancel.disabled=false;return;}if(!['ELIMINADO','YA_ELIMINADO'].includes(q.estado)||q.bot_id!==b.bot_id)throw Error('Eliminación no confirmada');$('refresh').click();}catch(e){if(live()){msg.textContent=e.message;input.disabled=cancel.disabled=false;ok.disabled=input.value!=='ELIMINAR';}}};};buttons.append(review,del);moreBody.append(buttons,out);card.append(ed,more);list.append(card);}
 audit(root,j);if(j.rendimiento_modelos?.estado==='OK')applyPerf(j.rendimiento_modelos);else perfTimer=setTimeout(()=>void loadPerf(),250);
}

// V17A: persisted manual retrospective review receipts and legacy channel status.

function renderTelegramRule(root){
 const area=el('div',undefined,'predcard'),owner=session,ticket=serial,section=active.id;
 const live=()=>session===owner&&serial===ticket&&active.id===section;
 area.append(el('p','Consultando regla de Telegram…','muted'));root.append(panel('Telegram · reglas de alertas',area));
 async function load(){
  try{const j=await rpc(owner,'betags_v23_read_telegram_rule',{},AbortSignal.timeout(20000));if(!live())return;show(j);}
  catch(e){if(live())area.replaceChildren(el('p','No se pudo consultar la regla: '+e.message,'notice error'));}
 }
 function show(j){
  if(j?.estado!=='OK'||!Array.isArray(j.bookmakers)||!j.bookmakers.some(b=>b.id===j.bookmaker_id))throw Error('Regla no conciliada');
  area.replaceChildren();
  if(j.source==='BOT_RULES'){
   const bots=Array.isArray(j.active_bots)?j.active_bots:[],d=j.delivery||{},status=el('p',d.automatico?'Canal habilitado · reglas de bots':'Canal desactivado','muted');
   area.append(status,stats([['Bots conectados',bots.length],['Ventana','Según configuración de cada bot'],['Envíos confirmados',d.mensajes_enviados??0],['Límite diario',d.limite_diario??'—']]));
   if(bots.length){const list=el('div',undefined,'ledger-list');for(const b of bots){const card=el('div',undefined,'predcard');card.append(el('strong',b.name),el('small',(b.bookmaker_id===0?'Mejor cuota automática':j.bookmakers.find(x=>x.id===b.bookmaker_id)?.name||'Casa '+b.bookmaker_id)+' · EV mínimo '+(b.min_ev*100).toFixed(1)+'% · Confianza '+(b.confidence_min>0?b.confidence_min+'/100':'sin filtro')));list.append(card)}area.append(list)}
   else area.append(el('p','Sin bots activos. No se generan nuevas alertas.','muted'));
   const edit=el('button','Administrar bots','btn secondary');edit.type='button';edit.onclick=()=>select('bots');area.append(edit);return;
  }
  const selectBook=el('select'),l=el('label','Casa de apuestas de Telegram');
  for(const b of j.bookmakers){const o=el('option',b.name);o.value=String(b.id);selectBook.append(o);}
  selectBook.value=String(j.bookmaker_id);l.append(selectBook);
  const status=el('p',undefined,'muted'),save=el('button','Guardar casa de apuestas','btn');
  save.type='button';save.disabled=true;
  selectBook.onchange=()=>{save.disabled=selectBook.value===String(j.bookmaker_id);status.textContent=''};
  area.append(stats([['Casa activa',j.bookmakers.find(b=>b.id===j.bookmaker_id).name],['Probabilidad mínima',(j.min_probability*100).toFixed(1)+'%'],['EV mínimo',(j.min_ev*100).toFixed(1)+'%'],['Envíos confirmados',j.delivery?.mensajes_enviados??0]]),el('p','Solo se evaluará la casa seleccionada. No se sustituye por otra ni se repiten alertas enviadas.','notice'),l,save,status);
  save.onclick=async()=>{if(!live()||save.disabled)return;const id=Number(selectBook.value);if(!Number.isSafeInteger(id)||!j.bookmakers.some(b=>b.id===id))return;save.disabled=true;selectBook.disabled=true;status.textContent='Guardando…';try{const a=await rpc(owner,'betags_v23_save_telegram_bookmaker',{p_bookmaker_id:id,p_expected_at:j.updated_at},AbortSignal.timeout(20000));if(!live())return;if(a.estado==='REGLA_CAMBIO'||a.estado==='ENVIO_EN_CURSO'){status.textContent='La regla cambió o hay un envío en curso. Actualiza antes de guardar.';selectBook.disabled=false;save.disabled=false;return;}if(a.estado!=='OK'||a.bookmaker_id!==id)throw Error('No se confirmó el cambio');show(a);showMsg('message','Casa de Telegram actualizada.');}catch(e){if(live()){status.textContent='No confirmado: '+e.message;selectBook.disabled=false;save.disabled=false;}}};
 }
 void load();
}

function renderNotificationAudit(root,j){
 renderTelegramRule(root);
 if(j.estado!=='OK_V17A'||j.envios_habilitados!==false||j.automatico!==false||!Array.isArray(j.evaluaciones)||!Array.isArray(j.revisiones)){root.append(el('p','Contrato V17A no admitido.','notice error'));return;}
 root.append(el('p','Historial de evaluaciones manuales. Las entregas confirmadas del canal se consultan en el panel superior.','notice'),stats([['Evaluaciones guardadas',j.evaluaciones_totales],['Revisiones',j.revisiones_totales],['Canal','Ver estado superior']]));
 const c=j.canal_existente;
 root.append(panel('Canal anterior · solo diagnóstico',stats([['Control',c?.enabled===true?'Habilitado':c?.enabled===false?'Deshabilitado':'Desconocido'],['Autorización vigente',c?.vigente===true?'Sí':c?.vigente===false?'No':'—'],['Límite diario',c?.daily_limit],['Vigente hasta',c?.valid_until?mexDate(c.valid_until):'—'],['Borradores',j.borradores_legacy],['Entrega automática registrada','No']])));
 root.append(panel('Despachos del sistema anterior',table(Array.isArray(j.despachos_legacy)?j.despachos_legacy:[],['estado','total'])));
 const owner=session,ticket=serial;const live=()=>session===owner&&serial===ticket&&active.id==='notifyaudit';
 const container=el('div');root.append(panel('Revisiones privadas · últimas 100',container));
 if(!j.revisiones.length)container.append(el('p','Sin revisiones registradas.','muted'));
 for(const r of j.revisiones){const card=el('div',undefined,'predcard');const btn=el('button','Guardar evaluación histórica','btn secondary'),out=el('p',undefined,'muted');let requestId=null;card.append(el('h3',r.nombre),el('p',`Revisión ${r.revision} · ${r.paused?'Pausada':'Preparada'} · ${mexDate(r.created_at)}`,'muted'),btn,out);container.append(card);
 btn.onclick=async()=>{if(!live()||btn.disabled)return;btn.disabled=true;out.textContent='Registrando evaluación manual…';try{if(!requestId)requestId=crypto.randomUUID();const q=await rpc(owner,'betags_v17_record_review',{p_request_id:requestId,p_bot_id:r.bot_id,p_revision:r.revision},AbortSignal.timeout(50000));if(!live())return;if(q.estado==='EVALUACION_NO_REGISTRADA'){out.textContent='Evaluación no guardada: '+q.motivo;btn.disabled=false;return;}if(q.estado!=='EVALUACION_REGISTRADA'||q.request_id!==requestId)throw Error('Registro no confirmado');showMsg('message','Evaluación histórica guardada.');$('refresh').click();}catch(e){if(live()){out.textContent='No confirmado: '+e.message+'. Reintenta con la misma solicitud o consulta el historial.';btn.disabled=false;}}};}
 const history=el('div');root.append(panel('Historial de evaluaciones · últimas 50',history));if(!j.evaluaciones.length)history.append(el('p','Todavía no hay evaluaciones guardadas.','muted'));
 const pct=x=>x==null?'—':(x*100).toFixed(2)+'%';for(const e of j.evaluaciones){const x=e.result||{},card=el('div',undefined,'predcard');card.append(el('h3',e.nombre),el('p',`Revisión ${e.revision} · ${mexDate(e.recorded_at)}`,'muted'),el('p',e.huella_correcta===true?'Huella de configuración correcta':'Huella no conciliada',e.huella_correcta===true?'muted':'notice error'),stats([['Revisados',x.candidatos_revisados],['Conciliados',x.conciliados],['Coincidencias',x.coincidencias],['Aciertos',x.aciertos],['Frecuencia',pct(x.frecuencia)],['Prob. media',pct(x.prob_media)],['Brier',x.brier==null?'—':Number(x.brier).toFixed(6)]]),el('p','Retrospectivo no independiente. No equivale a una alerta ni mide rentabilidad.','notice'));history.append(card);}
 audit(root,j);
}

// V17C: manual forward observation, never sends messages.
function renderBotAutomation(root,a){
 const box=el('div');
 if(!a||a.version!=='BETAGS_BOTS_V23'||a.modo!=='SIMULACION_AUTOMATICA'||a.external_calls!==0||a.envios_habilitados!==false||!Array.isArray(a.historial)){
 box.append(el('p','Estado automático no verificable. Actualiza la consulta.','notice error'));root.append(panel('Automatización de bots',box));return;}
 const age=Date.now()-Date.parse(a.ultimo_ciclo);
 const recent=Number.isFinite(age)&&age>=0&&age<=75*60000;
 const working=a.habilitado===true&&a.cron_activo===true&&recent&&a.estado!=='REVISAR_ERRORES';
 const msg=working?'Motor habilitado · último ciclo reciente':a.habilitado!==true?'Motor pausado o vencido':a.cron_activo!==true?'Planificador inactivo':a.estado==='REVISAR_ERRORES'?'Revisar errores del último ciclo':'Último ciclo no reciente; revisar estado';
 box.append(el('p',msg,working?'good':'notice error'),stats([['Bots activos',a.bots_activos],['Evaluaciones automáticas',a.evaluaciones],['Observaciones nuevas',a.observaciones_nuevas],['Errores registrados',a.errores]]),el('p','Último ciclo: '+mexDate(a.ultimo_ciclo)+' · Vigencia: '+mexDate(a.vigencia),'muted'),el('p','Radar configurable · evaluación cada minuto en nuevas ventanas; reglas anteriores conservan el ciclo de 30 min. Los bots AUTO activos alimentan Telegram; no se colocan apuestas reales.','notice'));
 const rows=a.historial.map(r=>({fecha:mexDate(r.evaluated_at),revision:r.revision,estado:r.estado,candidatos:r.candidatos,revisados:r.revisados,coincidencias:r.coincidencias,nuevas:r.nuevas,existentes:r.existentes,error:r.sqlstate_code||'—'}));
 box.append(table(rows,['fecha','revision','estado','candidatos','revisados','coincidencias','nuevas','existentes','error']));
 root.append(panel('Automatización de bots · V23',box));
}
function renderProspective(root,j){
 renderTelegramRule(root);
 if(j.estado!=='OK_V17C'||j.envios_habilitados!==false||j.automatico!==false||!Array.isArray(j.bots)||!Array.isArray(j.historial)){root.append(el('p','Contrato V17C no admitido.','notice error'));return;}
 renderBotAutomation(root,j.automatizacion);
 root.append(el('p','Simulación manual · ventana configurada en cada bot. Las reglas anteriores conservan su corte de creación; las automáticas consultan los pronósticos disponibles.','notice'),stats([['Consultas guardadas',j.consultas_totales],['Observaciones únicas',j.observaciones_totales],['Envíos manuales','No']]));
 const owner=session,ticket=serial;const live=()=>session===owner&&serial===ticket&&active.id==='prospective';
 const list=el('div');root.append(panel('Reglas vigentes · prueba manual',list));
 if(!j.bots.length)list.append(el('p','Crea una regla en Bot Studio.','muted'));
 for(const b of j.bots){const c=b.config||{},card=el('div',undefined,'predcard'),btn=el('button','Registrar simulación','btn secondary'),out=el('p',undefined,'muted');let id=null;
 card.append(el('h3',c.name),el('p',`Revisión ${b.revision} · ${b.paused?'Pausada':'Activa'} · ${mexDate(b.created_at)}`,'muted'),el('p',`${c.model} · ${c.market} · ${c.selection}`),btn,out);list.append(card);
 btn.onclick=async()=>{if(!live()||btn.disabled)return;btn.disabled=true;out.textContent='Evaluando datos almacenados…';try{if(!id)id=crypto.randomUUID();const q=await rpc(owner,'betags_v17c_run',{p_request_id:id,p_bot_id:b.bot_id,p_revision:b.revision},AbortSignal.timeout(50000));if(!live())return;if(q.estado!=='OK_SIMULACION_PROSPECTIVA'||q.request_id!==id||q.bot_id!==b.bot_id||q.revision!==b.revision||q.envios_habilitados!==false||q.external_calls!==0)throw Error('Contrato de respuesta no admitido');showMsg('message','Simulación registrada. Sin envíos.');$('refresh').click();}catch(e){if(live()){out.textContent='Consulta no confirmada: '+e.message+'. Reintenta con la misma solicitud o revisa el historial.';btn.disabled=false;}}};}
 const h=el('div');root.append(panel('Historial · últimas 20 consultas',h));
 if(!j.historial.length)h.append(el('p','Sin consultas documentadas.','muted'));
 const names={IDENTIDAD_O_VIGENCIA:'Identidad o vigencia no conciliada',MODELO_NO_CONCILIADO:'Modelo no conciliado',FUERA_PROBABILIDAD:'Fuera del rango de probabilidad',SIN_CUOTA_ADMITIDA:'Sin captura reciente admitida',FUERA_CUOTA_EV:'Fuera de filtros de cuota/EV/favorito',FUERA_CONFIANZA:'Confianza inferior al mínimo',FUERA_ESTADISTICA:'No cumple filtros estadísticos',SIN_ESTADISTICA:'Estadística insuficiente al corte',CONFIANZA_NO_EVALUABLE:'Confianza no evaluable',SIN_MERCADO_COMPLETO:'Sin mercado completo',COINCIDENCIA_PROBABILIDAD:'Coincidencia estadística sin cuota',COINCIDENCIA_CON_CUOTA:'Coincidencia de regla con cuota histórica vigente al evaluar',VIGENCIA_AGOTADA_DURANTE_REVISION:'Vigencia agotada',DATOS_INVALIDOS:'Datos inválidos'};
 for(const x of j.historial){const card=el('div',undefined,'predcard'),b=j.bots.find(b=>b.bot_id===x.bot_id&&b.revision===x.revision),d=Array.isArray(x.detalle)?x.detalle:[],counts={};for(const v of d)counts[v.estado]=(counts[v.estado]||0)+1;
 card.append(el('h3',b?.config?.name||'Revisión histórica'),el('p',`Revisión ${x.revision} · ${mexDate(x.evaluado_en)} · ${x.pausada?'Pausada':'Preparada'}`,'muted'),stats([['Candidatos',x.candidatos_totales],['Revisados',x.revisados],['Coincidencias',x.coincidencias],['Nuevas',x.observaciones_nuevas],['Ya observadas',x.observaciones_existentes]]),el('p',x.requiere_cuota?'Filtros de cuota/EV evaluados solo con captura admitida.':'Regla estadística sin filtros de cuota. No apta para inferir EV.','notice'));
 if(x.limite_200_alcanzado)card.append(el('p','Muestra limitada a los primeros 200 candidatos.','notice'));
 if(x.candidatos_totales===0)card.append(el('p','No hay pronósticos posteriores a la revisión dentro de la ventana. No es un fallo.','muted'));
 const a=el('div');for(const [key,n] of Object.entries(counts))a.append(el('p',`${names[key]||key}: ${n}`,'muted'));card.append(a);h.append(card);}
 audit(root,j);
}


/* V24 presentation layer: read-only views over the existing validated contracts. */
function v24ConfidenceEntry(rows,market,policy,model=null){const found=Array.isArray(rows)?rows.filter(r=>r.market===market&&r.politica===policy&&(!model||r.model===model)):[];return found.length===1?found[0]:null}
function v24ConfidenceText(entry){const c=entry?.confidence;return c?.version==='CONF_BT_V2'&&c.estado==='EXPERIMENTAL'&&Number.isInteger(c.score)&&c.score>=0&&c.score<=100?c.score+'/100':'No evaluable'}
function v24ConfidenceBlock(entry,detail=false){const c=entry?.confidence,text=v24ConfidenceText(entry),box=el('div',undefined,'v24-confidence-block');box.append(el('strong','🛡 Confianza: '+text));if(text!=='No evaluable'){box.append(el('small',(entry.previa?'Índice histórico · previsión no registrada':entry.reconstruida?'Reconstruida con corte prepartido':'Índice histórico')+' · '+(botModelNames[entry.model]||entry.model)));if(detail)box.append(el('small','Validación '+c.validacion_n+' · Test '+c.test_n+' · Brier '+dec(c.brier_test,4)+' · Log Loss '+dec(c.ll_test,4)));}else box.append(el('small','Sin evidencia conciliada para este modelo y mercado.'));return box}
function v24ConfidenceStrip(rows,policy='AUTO'){const isPreview=Array.isArray(rows)&&rows.some(x=>x.previa===true&&x.politica==='GEO');if(isPreview&&policy==='AUTO')policy='GEO';const w=el('div',undefined,'v24-confidence-strip');for(const [k,title] of [['1X2','1X2'],['OU25','Goles 2.5'],['BTTS','Ambos marcan']]){const e=v24ConfidenceEntry(rows,k,policy),item=el('div');item.append(el('small',title),el('strong',v24ConfidenceText(e)));w.append(item)}const outer=el('div',undefined,'v24-confidence-wrap');outer.append(el('small','🛡 Confianza histórica '+(policy==='AUTO'?'AUTO':'GEO')+(isPreview?' · vista previa':'')+(Array.isArray(rows)&&rows.some(x=>x.reconstruida)?' · reconstruida':'')),w);return outer}
function v24LogoId(url){const m=typeof url==='string'&&url.match(/^https:\/\/media\.api-sports\.io\/football\/teams\/(\d+)\.png$/);return m?Number(m[1]):null}
function v24StatusMatches(s,f){return !f||f==='V24_LIVE'&&['1H','HT','2H','ET','BT','P','LIVE','INT'].includes(s)||f==='V24_FINAL'&&['FT','AET','PEN'].includes(s)||f==='V24_PENDING'&&['NS_PAST','NS_UNKNOWN','TBD'].includes(s)||s===f}
function v24FixtureTabs(root,j){
 const prediction=el('div'),statistics=el('div'),odds=el('div'),auditPane=el('div'),nav=el('div',undefined,'v24-tabs');
 for(const child of Array.from(root.children)){const summary=child.tagName==='DETAILS'?child.querySelector('summary')?.textContent||'':'';if(summary.startsWith('Auditoría técnica'))auditPane.append(child);else if(summary.startsWith('Estadísticas GF/GC'))statistics.append(child);else prediction.append(child)}
 const s=j.prediction?.estadisticas;
 if(s){statistics.prepend(el('h3','Goles anotados y recibidos · datos originales'),gfStats(s),el('p','Partidos de liga: '+(s.league_pj??'—')+' · Media local '+dec(s.league_avg_home)+' · Media visitante '+dec(s.league_avg_away),'muted'))}
 else statistics.append(el('p','No hay estadísticas GF/GC originales conciliadas para este encuentro.','notice'));
 const quotes=j.cuotas.filter(q=>q&&Number.isSafeInteger(q.bookmaker_id)&&typeof q.bookmaker_name==='string'&&typeof q.odds==='number'&&Number.isFinite(q.odds)&&q.odds>1&&q.odds<=1000&&cardSelections.some(x=>x[0]===q.market&&x[1]===q.selection));
 odds.append(el('p','Capturas archivadas · '+(j.cuotas_estado||'Estado no informado')+' · '+mexDate(j.evaluado_en)+'. No son cuotas en vivo ni una garantía de vigencia.','notice'));
 if(!quotes.length)odds.append(el('p','No hay cuotas admitidas.','muted'));else{
 const books=new Map(quotes.map(q=>[String(q.bookmaker_id),q.bookmaker_name])),select=el('select'),label=el('label','Casa de apuestas'),out=el('div');
 const best=el('option','Mejor cuota · todas las casas');best.value='BEST';select.append(best);for(const [k,v] of books){const o=el('option',v);o.value=k;select.append(o)}select.value=proDefaultBook(quotes);label.append(select);odds.append(label,out);
 const draw=()=>{const rows=cardSelections.map(([market,key,name])=>{const q=proBookQuote(quotes,select.value,market,key);return {selección:name,cuota:q?dec(q.odds):'—',casa:q?.bookmaker_name||'—'}});out.replaceChildren(table(rows,['selección','cuota','casa']))};select.onchange=draw;draw();
 }
 const panes=[['Pronósticos',prediction],['Estadísticas',statistics],['Cuotas',odds],['Datos',auditPane]],buttons=[];
 for(const [name,pane] of panes){const button=el('button',name,'v24-chip');button.type='button';button.onclick=()=>activate(name);buttons.push(button);nav.append(button)}
 function activate(name){for(let i=0;i<panes.length;i++){const on=panes[i][0]===name;panes[i][1].hidden=!on;buttons[i].classList.toggle('selected',on);buttons[i].setAttribute('aria-pressed',String(on))}}
 root.replaceChildren(nav,...panes.map(x=>x[1]));activate('Pronósticos');
}
async function loadV24Scanner(s,signal){
 const studio=await rpc(s,'betags_v16_read_bots',{},signal);if(studio?.estado!=='OK_BOT_STUDIO'||!Array.isArray(studio.bots))throw Error('Reglas no conciliadas.');
 const rules=studio.bots.filter(b=>!b.paused&&b.config?.model==='AUTO');const errors=[],rows=[],checked=rules.slice(0,20);if(rules.length>20)errors.push('Límite de 20 bots por consulta.');
 for(let i=0;i<checked.length;i+=3){const batch=checked.slice(i,i+3),results=await Promise.allSettled(batch.map(b=>rpc(s,'betags_v23_read_bot_center',{p_bot_id:b.bot_id,p_revision:b.revision},signal)));
 for(let n=0;n<batch.length;n++){const b=batch[n],r=results[n],j=r.value;if(r.status!=='fulfilled'||j?.estado!=='OK'||j.bot_id!==b.bot_id||j.revision!==b.revision||j.external_calls!==0||!Array.isArray(j.upcoming)||j.preview_truncated){errors.push((b.config.name||'Bot')+': consulta incompleta');continue}
 for(const x of j.upcoming){const p=Number(x.probabilidad),q=Number(x.cuota),ev=Number(x.ev);if(!Number.isSafeInteger(Number(x.fixture_id))||Number(x.fixture_id)<=0||!Number.isFinite(Date.parse(x.kickoff))||!(p>0&&p<1&&q>1&&q<=1000&&Number.isFinite(ev)&&Math.abs(p*q-1-ev)<1e-6)||typeof x.home_team!=='string'||typeof x.away_team!=='string')continue;
 rows.push({...x,bot:b.config.name,market:b.config.market,selection:b.config.selection,bookmaker_id:x.bookmaker_id})}}
 }
 return {estado:errors.length?'PARCIAL':'OK_ESCANER',version:'V24_SCANNER',rows,errors,bots:rules.length,external_calls:0};
}
function renderV24Scanner(root,j){
 if(!['OK_ESCANER','PARCIAL'].includes(j?.estado)||!Array.isArray(j.rows)||j.external_calls!==0){root.append(el('p','Respuesta del escáner no admitida.','notice error'));return}
 const rows=j.rows.filter(isProductionFixture);root.append(el('p','Coincidencias de bots AUTO activos · según ventana configurada. Cuotas archivadas; no se envían apuestas ni alertas desde aquí.','notice'),stats([['Bots activos',j.bots],['Coincidencias',rows.length],['Partidos distintos',new Set(rows.map(r=>r.fixture_id)).size]]));
 if(j.errors?.length)root.append(el('p','Consulta parcial: '+j.errors.join(' · '),'notice warn'));
 const controls=el('div',undefined,'v24-scan-controls'),out=el('div',undefined,'v24-scan-grid'),count=el('p',undefined,'muted'),search=el('input'),market=el('select'),league=el('select'),model=el('select'),sort=el('select'),prob=el('input'),ev=el('input'),confidence=el('input'),oddsMin=el('input'),oddsMax=el('input');
 search.type='search';search.placeholder='Equipo o bot';function options(s,arr){for(const [v,t] of arr){const o=el('option',t);o.value=v;s.append(o)}}
 options(market,[['','Todos'],...cardSelections.map(x=>[x[1],x[2]])]);options(league,[['','Todas'],...[...new Map(rows.map(r=>[String(r.league_id),r.league])).entries()]]);options(model,[['','Todos'],...[...new Set(rows.map(r=>r.modelo))].filter(Boolean).map(x=>[x,botModelNames[x]||x])]);options(sort,[['kickoff','Hora'],['ev','EV'],['prob','Probabilidad'],['confidence','Confianza']]);
 for(const [input,initial,min,max,step] of [[prob,'0',0,100,1],[ev,'0',0,10000,1],[confidence,'0',0,100,1],[oddsMin,'1',1,1000,.01],[oddsMax,'1000',1,1000,.01]]){input.type='number';input.min=min;input.max=max;input.step=step;input.value=initial}
 for(const [name,input] of [['Buscar',search],['Mercado',market],['Liga',league],['Modelo',model],['Probabilidad mín. (%)',prob],['EV mín. (%)',ev],['Confianza mín. (0 = todas)',confidence],['Cuota mín.',oddsMin],['Cuota máx.',oddsMax],['Orden',sort]]){const l=el('label',name);l.append(input);controls.append(l)}
 const filters=el('details',undefined,'v24-filter-box');filters.append(el('summary','Filtros del escáner'),controls);root.append(filters,count,out);
 function draw(){out.replaceChildren();const nums=[prob,ev,confidence,oddsMin,oddsMax].map(x=>Number(x.value));if(nums.some(x=>!Number.isFinite(x))||nums[0]<0||nums[0]>100||nums[1]<0||nums[2]<0||nums[2]>100||nums[3]<1||nums[4]<nums[3]){count.textContent='Revisa los límites.';return}const q=search.value.trim().toLocaleLowerCase('es'),filtered=rows.filter(r=>{const c=botConfidence(r);return (!q||[r.home_team,r.away_team,r.bot].join(' ').toLocaleLowerCase('es').includes(q))&&(!market.value||r.selection===market.value)&&(!league.value||String(r.league_id)===league.value)&&(!model.value||r.modelo===model.value)&&100*Number(r.probabilidad)>=nums[0]&&100*Number(r.ev)>=nums[1]&&(!nums[2]||c.valid&&c.data.score>=nums[2])&&Number(r.cuota)>=nums[3]&&Number(r.cuota)<=nums[4]});
 const comp={ev:(a,b)=>b.ev-a.ev,prob:(a,b)=>b.probabilidad-a.probabilidad,confidence:(a,b)=>(botConfidence(b).data?.score??-1)-(botConfidence(a).data?.score??-1),kickoff:(a,b)=>Date.parse(a.kickoff)-Date.parse(b.kickoff)};filtered.sort(comp[sort.value]||comp.kickoff);count.textContent=filtered.length+' coincidencias visibles';
 if(!filtered.length){out.append(el('p','Sin coincidencias con estos filtros.','notice'));return}
 for(const r of filtered){const card=el('article',undefined,'v24-scan-card'),c=botConfidence(r);card.append(el('small',r.league+' · '+mexDate(r.kickoff),'muted'),teamIdentity(r.home_team,r.home_logo,v24LogoId(r.home_logo)),teamIdentity(r.away_team,r.away_logo,v24LogoId(r.away_logo)),el('strong',botPickNames[r.selection]||r.selection),el('small',(botModelNames[r.modelo]||r.modelo)+' · '+r.bot,'muted'),stats([['Prob.',botPct(r.probabilidad)],['Cuota',botNum(r.cuota)],['EV teórico',botPct(r.ev)],['Confianza',c.label]]),el('small',(r.already_sent?'Alerta ya enviada':'Coincidencia provisional')+' · '+(r.bookmaker_name||'Casa ID '+r.bookmaker_id),'muted'));
 const m=match({...r,status:'NS',home_team:r.home_team,away_team:r.away_team,home_id:v24LogoId(r.home_logo),away_id:v24LogoId(r.away_logo),league_name:r.league});card.append(fixtureAnalysis(m));out.append(card)}
 }
 for(const x of [search,market,league,model,sort,prob,ev,confidence,oddsMin,oddsMax])x.addEventListener(x.tagName==='SELECT'?'change':'input',draw);draw();
}

fillConfig();
$('signin').disabled=false;
v25InitPanels();if(!setupRegistration())void restoreSession();else clearStored();

// V53: installable identity; no data or session is cached by the worker.
if('serviceWorker' in navigator && window.isSecureContext){window.addEventListener('load',()=>{navigator.serviceWorker.register('./sw.js',{scope:'./',updateViaCache:'none'}).catch(()=>{});},{once:true});}
