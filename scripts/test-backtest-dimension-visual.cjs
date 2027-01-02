// Real browser regression, using only local code and generated synthetic data.
'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs');
const os=require('node:os');
const path=require('node:path');
const vm=require('node:vm');
const {execFileSync}=require('node:child_process');
const {pathToFileURL}=require('node:url');
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const css=html.match(/<style>([\s\S]*?)<\/style>/)?.[1];
const start=html.indexOf('function btMetrics('),end=html.indexOf('function sixReport(',start);
assert.ok(css&&start>=0&&end>start,'Expected application styles and analytics block');
const teamSlice=html.slice(html.indexOf('// BEGIN BETAGS TEAM SCOPE'),html.indexOf('// END BETAGS TEAM SCOPE'));
assert.ok(teamSlice.includes('function btTeamScopeSelector('),'Expected team scope block');
const functions=html.slice(start,end)+html.slice(html.indexOf('function btScopePairs('),html.indexOf('function copilotSeedBacktestStatus('))+'\n'+teamSlice+'\n'+html.slice(html.indexOf('function filterBacktestRange('),html.indexOf('function backtestPanel('));
const todayFunctions=html.slice(html.indexOf('let possibleBotFilterPreference='),html.indexOf('async function botList(v)'));
const todayStart=html.indexOf("app.querySelector('section').insertAdjacentHTML('afterend','<details class=\"league dayGroup\" id=evTodayPanel");
const combinationBind=html.indexOf('bindEvModelProfit(combinationProfit,',todayStart);
const todayEnd=html.indexOf('\n',combinationBind);
assert.ok(todayStart>=0&&combinationBind>todayStart&&todayEnd>combinationBind,'Expected today and profit panels');
const todayFixture=`function renderTodayFixture(){const app=$('app'),session={email:'fixture@example.invalid'},owner=session.email,version=1,v=1,bs=[{id:'demo'}];${html.slice(todayStart,todayEnd)}}`;
const widths=[320,390,1280];
const series=Array.from({length:28},(_,i)=>{
 const at=1700000000+i*86400;
 return [i+1,1,['1','X','2','O','U','Y','N'][i%7],i%2?1:-1,.6,at+100,at,at+200,'synthetic',[i%4?1.85:null,i%3?2:null,'Synthetic']];
});
const globals=`
const $=s=>document.getElementById(s);
const labels={'1':'Local','X':'Empate','2':'Visitante',O:'Over 2.5',U:'Under 2.5',Y:'BTTS Sí',N:'BTTS No'},markets=Object.keys(labels);
const esc=x=>String(x??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;');
const time=d=>new Date(d).toLocaleTimeString('es-MX',{timeZone:'America/Mexico_City',hour:'2-digit',minute:'2-digit',hourCycle:'h23'}),date=d=>new Date(d).toLocaleDateString('sv-SE',{timeZone:'America/Mexico_City'}),fmt=x=>Number(x).toFixed(2),signed=x=>'<span class="'+(x<0?'neg':'pos')+'">'+(x>0?'+':'')+fmt(x)+'</span>';
const evBucketLabels={'0_3':'0–3%'};
const methodName=()=> 'Modelo sintético', pureFrequency='pure', leagues=[{id:1,name:'Liga sintética',country:'MX'}],marketFamilies=[];
const geoModel='geo',forceModel='force',maherModel='maher',dixonModel='dixon',cmpModel='cmp',consensusModel='consensus',bayesFrequency='bayes',modelName=m=>m==='geo'?'Poisson geométrico':m;
const report={model:'example',premium_report:true,allow_yield:false,allow_league_profit:false,series:${JSON.stringify(series)},total:${series.length},stake:1,unit:'u'};
`;
async function browserCheck(width){
 const require=(condition,message)=>{if(!condition)throw Error(message)};
 require(document.documentElement.clientWidth===width,
  'Viewport mismatch: '+document.documentElement.clientWidth+' != '+width);
 btAnalytics(report,{}, {period:'day'});
 const panel=$('btDimensionAudit'),summary=panel?.parentElement.querySelector('summary');
 require(summary,'Missing panel summary'); summary.click();
 require(panel.parentElement.open,'Panel does not expand');
 const inputs=[...panel.querySelectorAll('input[type=checkbox]')];
 require(inputs.length===3&&inputs.every(x=>!x.checked&&!x.disabled),'Expected three available, initially unchecked controls');
 for(let mask=0;mask<8;mask++){
  for(let i=0;i<3;i++)if(inputs[i].checked!==Boolean(mask&(1<<i)))inputs[i].click();
  const count=inputs.filter(x=>x.checked).length;
  require(count===mask.toString(2).replaceAll('0','').length,'Checkbox combination '+mask);
  const cols=panel.querySelectorAll('thead th').length;
  require(cols===3+count+(count?1:0),'Unexpected visible columns '+cols+' for '+mask);
  const row=panel.querySelector('.row'),scroll=panel.querySelector('.btScroll');
  const box=row.getBoundingClientRect();
  require(document.documentElement.scrollWidth<=width+1,'Page overflow: '+document.documentElement.scrollWidth);
  require(row.scrollWidth<=row.clientWidth+1,'Control row overflow');
  require([...row.querySelectorAll('label')].every(x=>{const q=x.getBoundingClientRect();return q.left>=box.left-1&&q.right<=box.right+1&&q.width>0&&q.height>0}),'Control outside visible row');
  require(scroll&&scroll.clientWidth>0&&scroll.clientWidth<=panel.clientWidth+1,'Table scroll container is not constrained');
 }
 const bands=document.createElement('div');
 document.querySelector('#detail').prepend(bands);
 const calls=[];
 const ranges=[{m:'*',k:2,bt:30,live:1,n:31,profit:6,y:19.35,ok:true},{m:'*',k:3,bt:30,live:2,n:32,profit:-2,y:-6.25,ok:false}];
 const config={prob:{enabled:false,revision:1,minimum:30,profit_min:5,ranges},odds:{enabled:true,revision:1,minimum:30,profit_min:5,ranges:[]}};
 window.request=(url,args)=>{
  calls.push(args);
  if(args.op==='save'||args.op==='seed'){
   config[args.dim_name].enabled=args.turn_on;
   config[args.dim_name].minimum=args.minimum;
   config[args.dim_name].profit_min=args.profit_min;
   config[args.dim_name].revision=(config[args.dim_name].revision||0)+1;
   if(args.op==='seed'){
    config[args.dim_name].ranges=ranges;
    config[args.dim_name].cutoff='2026-01-31T00:00:00Z';
    config[args.dim_name].valid=true;
    config[args.dim_name].seed_valid=true;
    config[args.dim_name].seed_first_day=args.first_day;
    config[args.dim_name].seed_last_day=args.last_day;
   }
  }
  return Promise.resolve({signature:'demo',config,stats:[]});
 };
 const seed=bindBotBands(bands,{id:'demo',model:'example',canEvFilter:true,markets:['O','Y']});
 await Promise.resolve();
 require(!bands.querySelector('[data-band=odds] [data-band-ranges]'),'Empty odds must show EV-identical empty message instead of 0-signal rows');
 require(bands.querySelector('[data-band=odds]').textContent.includes('Aún no hay señales liquidadas con cuota para este modelo.'),'Missing EV-identical empty notice');
 require(!bands.querySelector('[data-band=prob] [data-band-ranges]').open,'Inactive probability expanded');
 require(!bands.textContent.includes('Over 2.5 ·')&&!bands.textContent.includes('Sin muestra'),'Must not prefix by market or list empty 0-signal rows');
 require(bands.querySelectorAll('[data-band=prob] .btScopeRow').length===2,'Expected only evaluated (>0 signal) probability buckets');
 require(bands.querySelectorAll('[data-do=toggle]').length===2,'Missing active controls');
 require(bands.querySelectorAll('[data-do=seed]:not([hidden])').length===0,'Seed visible prematurely');
 seed(report,{first_day:'2026-01-01',last_day:'2026-01-31',house:''});
 require(bands.querySelectorAll('[data-do=seed]:not([hidden])').length===1,'Expected reseed control for enabled odds');
 require(bands.querySelector('[data-band=prob] [data-do=toggle]').textContent.includes('con este Backtesting'),'Activation must describe using the Backtesting');
 require(document.documentElement.scrollWidth<=width+1,'Bands panel overflow');
 for(const btn of bands.querySelectorAll('button:not([hidden])')){
  const rect=btn.getBoundingClientRect();
  require(rect.width>0&&rect.left>=0&&rect.right<=width,'Button outside viewport');
 }
 bands.querySelector('[data-band=prob] [data-do=toggle]').click();
 require(calls.length===2&&calls[1].dim_name==='prob'&&calls[1].turn_on===true&&calls[1].op==='seed'&&calls[1].first_day==='2026-01-01','Independent activation');
 await Promise.resolve();
 require(bands.querySelector('[data-band=prob] [data-band-ranges]').open,'Newly activated probability ranges not open');
 require(bands.querySelector('[data-band=prob]').textContent.includes('31 señales (30 BT + 1 reales)'),'Missing sample totals');
 require(bands.querySelector('[data-band=prob]').textContent.includes('Silenciado'),'Missing probability silenced range');
 require(bands.querySelector('[data-band=prob]').textContent.includes('Enviando alertas'),'Missing EV-identical eligible label');
 require(bands.querySelector('[data-band=prob]').textContent.includes('Semilla de Backtesting activa: 2026-01-01 — 2026-01-31'),'Missing EV-identical seed date range');
 require(bands.querySelectorAll('[data-band=prob] .btScopeRow').length===2,'Expected only evaluated probability buckets');
 require(config.odds.ranges.length===0,'Independent probability must not change odds');
 bands.querySelector('[data-band=odds] [data-do=seed]').click();
 await Promise.resolve();
 require(calls[2].dim_name==='odds'&&calls[2].op==='seed','Already enabled odds must also use the Backtesting');
 require(bands.querySelector('[data-band=odds] [data-band-ranges]').open&&bands.querySelector('[data-band=odds]').textContent.includes('31 señales'),'Seeded odds visible and open');
 // Verify flush-right alignment of Profit/Yield column in .btScopeRow across viewports.
 for(const row of bands.querySelectorAll('.btScopeRow')){
  const rr=row.getBoundingClientRect(),spans=row.querySelectorAll(':scope>span');
  require(spans.length===2,'Expected 2 columns per .btScopeRow');
  const rightRect=spans[1].getBoundingClientRect();
  require(rightRect.right>=rr.right-10,'Profit/Yield column must align flush-right: '+rightRect.right+' vs '+rr.right);
 }
 // Verify dedicated Backtesting action cards match EV action card.
 const probAction=document.createElement('section');
 document.querySelector('#detail').append(probAction);
 seed.renderAction(probAction,'prob',report,{first_day:'2026-01-01',last_day:'2026-01-31',house:''});
 require(probAction.textContent.includes('Usar este Backtesting para el filtro automático de probabilidad'),'Missing dedicated probability action card');
 probAction.querySelector('[data-band-seed-apply]').click();
 await Promise.resolve();
 require(calls[3].dim_name==='prob'&&calls[3].op==='seed'&&probAction.textContent.includes('Filtro de probabilidad activado con historial del backtesting.'),'Action card must seed probability');
 seed(null,null);
 bands.querySelector('[data-band=prob] [data-do=toggle]').click();await Promise.resolve();
 require(calls[4].op==='save'&&calls[4].turn_on===false,'Deactivate stays independent');
 bands.querySelector('[data-band=prob] [data-do=toggle]').click();await Promise.resolve();
 require(calls[5].op==='save'&&calls[5].turn_on===true,'Without report, use live history only');
 require(!filterBacktestRange({model:'example',bookmaker:'other'},report,{first_day:'2026-01-01',last_day:'2026-01-31',house:''},'prob'),'Mismatched bookmaker must not seed');
 const lateTs=Date.UTC(2026,1,2,0,0,0)/1000;
 require(!filterBacktestRange({model:'example'},{model:'example',total:1,series:[[1,1,'O',1,.6,lateTs-200,lateTs-300,lateTs,'ok',[1.85,5,'x']]]},{first_day:'2026-01-01',last_day:'2026-01-31',house:''},'prob'),'Late confirmation after cutoff must not report seedable');
 require(!filterBacktestRange({model:'example'},{model:'example',total:2,series:[[1,1,'O',1,.6,200,100,250,'ok',[1.85,5,'x']],[1,1,'O',-1,.6,200,100,250,'ok',[1.85,5,'x']]]},{first_day:'2026-01-01',last_day:'2026-01-31',house:''},'prob'),'Contradictory duplicate observations must not report seedable');
 const ev=document.createElement('div');bands.before(ev);
 let evState={enabled:false,revision:0,buckets:[]};
 const period={first_day:'2026-01-01',last_day:'2026-01-31',house:''};
 const bot={id:'demo',model:'example',markets:['O']};
 window.request=(url,args)=>{
  calls.push(args);
  evState={enabled:true,revision:evState.revision+1,seed_valid:true,seed_first_day:period.first_day,seed_last_day:period.last_day,buckets:[{key:'0_3',active:true,total_n:31,seed_n:30,live_n:1,profit:6,yield_pct:19.35}]};
  return Promise.resolve(evState);
 };
 const drawEv=()=>renderEvFilterPanel(ev,bot,evState,s=>{evState=s;drawEv()},filterBacktestRange(bot,report,period,'ev'));
 drawEv();
 require(ev.querySelector('[data-ev-toggle]').textContent.includes('con este Backtesting'),'EV activation should use the Backtesting');
 ev.querySelector('[data-ev-toggle]').click();await Promise.resolve();
 require(calls[6].operation==='seed_and_enable'&&calls[6].first_day===period.first_day,'EV must seed on activation');
 require(ev.querySelector('details').open&&ev.textContent.includes('31 señales'),'EV seeded range visible');
 const evRow=ev.querySelector('.btScopeRow'),evRR=evRow.getBoundingClientRect(),evRight=evRow.querySelectorAll(':scope>span')[1].getBoundingClientRect();
 require(evRight.right>=evRR.right-10,'EV Profit/Yield column must align flush-right');
 ev.querySelector('[data-ev-use-backtest]').click();await Promise.resolve();
 require(calls[7].operation==='seed_and_enable'&&calls[7].expected_revision===1,'EV reseed uses latest revision');
 // Direct profitable-league scope: same real renderer and one existing save RPC.
 const scopePanel=document.createElement('section');bands.before(scopePanel);
 const scopeSeries=[[1,1,'O',1],[2,1,'O',1],[1,1,'Y',-1],[2,1,'Y',-1]];
 let scope={permitted:true,revision:2,signature:'synthetic',selection:{}};
 const scopeReport={series:scopeSeries,total:scopeSeries.length,stake:1,unit:'u',house:'',league_snapshot:'sample',league_scope:scope};
 const scopeCalls=[],oldConfirm=window.confirm;
 window.confirm=()=>true;
 window.request=(url,args)=>{scopeCalls.push({url,args});return Promise.resolve({...scope,revision:3,selection:{O:[1]}})};
 btScopeSelector(scopePanel,scopeReport,{id:'demo',name:'Sintético'},period,{min:2,y:0,profit:0,keys:new Set()},scope,()=>scope,s=>{scope=s});
 const use=scopePanel.querySelector('[data-scope-use]'),useRect=use.getBoundingClientRect();
 require(use.textContent==='Usar ligas rentables'&&!use.disabled,'Missing direct profitable-leagues action');
 require(useRect.left>=0&&useRect.right<=width+1&&useRect.height>0,'Profitable-leagues button outside viewport');
 require(document.documentElement.scrollWidth<=width+1,'Profitable-leagues page overflow');
 use.click();await Promise.resolve();
 require(scopeCalls.length===1&&scopeCalls[0].url==='rest/v1/rpc/sc_bt_league_scope','Must use the existing league-scope save');
 require(JSON.stringify(scopeCalls[0].args.selected)===JSON.stringify([{lid:1,market:'O'}]),'Must not save the losing market of a profitable league');
 require(scopePanel.textContent.includes('Selección aplicada')&&scopePanel.querySelector('[data-scope-key="1|O"]').checked,'Saved selection visible');
 const activeHost=document.createElement('section');scopePanel.before(activeHost);
 btScopeBotSummary(activeHost,{leagues:[1,2,3],markets:['O','Y']},scope);
 require(activeHost.textContent.includes('1 liga activa por Backtesting')&&activeHost.textContent.includes('3 ligas base'),'Confirmed active vs base league scope visible');
 activeHost.querySelector('summary').click();
 require(activeHost.scrollWidth<=activeHost.clientWidth+1&&document.documentElement.scrollWidth<=width+1,'Active scope summary overflow');
 const recoveryPanel=document.createElement('section');scopePanel.after(recoveryPanel);
 const recoveryCalls=[];let recovered=null;
 window.request=(url,args)=>{recoveryCalls.push({url,args});return Promise.reject(Error('Los datos del backtesting cambiaron. Ejecuta de nuevo la simulación.'))};
 btScopeSelector(recoveryPanel,scopeReport,{id:'demo',name:'Sintético'},period,{min:2,y:0,profit:0,keys:new Set(['1|O'])},scope,()=>scope,()=>{throw Error('Unexpected save')},args=>{recovered=args});
 recoveryPanel.querySelector('[data-scope-apply]').click();await Promise.resolve();await Promise.resolve();
 require(recoveryCalls.length===1&&recovered?.keys[0]==='1|O'&&recoveryPanel.textContent.includes('no se guardó'),'Snapshot conflict should preserve explicit selection and never retry a write');
 // Profitable teams filter (#154): collapsible panel, empty/missing-leagues, manual selection, explicit OR/AND, preview, save, summary, 320/390/1280px overflow.
 const teamEmpty=document.createElement('section');teamEmpty.id='btTeamScope';recoveryPanel.after(teamEmpty);
 let tScope={permitted:true,enabled:false,effective_state:'off',match_mode:null,revision:0,league_revision:null,current_league_revision:3,has_league_scope:true,signature:'synthetic',selection:null};
 btTeamScopeSelector(teamEmpty,{...scopeReport,team_report:{has_league_scope:false,league_revision:0,groups:[],signals:[],coverage:{},team_snapshot:'empty'}},{id:'demo',name:'Sintético',stake_unit:'u'},period,{key:'e',min:2,profit:0,y:0,mode:'',keys:new Set(),open:false,fLeague:'',fMarket:'',fSide:'',fSearch:''},()=>({...scope,selection:null}),()=>tScope,()=>{});
 require(teamEmpty.querySelector('details')&&!teamEmpty.querySelector('details').open&&teamEmpty.textContent.includes('Aún no hay una selección confirmada de ligas'),'Team scope must start collapsed and explain missing league scope');
 teamEmpty.remove();
 const teamPanel=document.createElement('section');teamPanel.id='btTeamScope';recoveryPanel.after(teamPanel);
 const tSignals=[[1,1,'O',501,502,1.2,1767312000],[2,1,'O',501,503,0.8,1767398400],[3,1,'O',504,502,1.0,1767484800]];
 const tGroups=[
  {lid:1,market:'O',team_id:501,side:'home',team_name:'Equipo Alfa Largo FC',seasons:[2026],matches:2,signals:2,wins:2,losses:0,voids:0,net:2.0,profit:2.0,yield:100},
  {lid:1,market:'O',team_id:502,side:'away',team_name:'Equipo Beta SC',seasons:[2026],matches:2,signals:2,wins:2,losses:0,voids:0,net:2.2,profit:2.2,yield:110},
  {lid:1,market:'O',team_id:503,side:'away',team_name:'Equipo Perdedor CF',seasons:[2026],matches:1,signals:1,wins:0,losses:1,voids:0,net:-1.0,profit:-1.0,yield:-100}
 ];
 const tReport={...scopeReport,series:[[1,1,'O',1.2],[2,1,'O',0.8],[3,1,'O',1.0]],total:3,team_scope:tScope,team_report:{has_league_scope:true,league_revision:3,coverage:{total_in_league_scope:4,resolved_signals:3,excluded_missing_id:1,seasons:[2026]},groups:tGroups,signals:tSignals,team_snapshot:'snap-t1'}};
 const tCalls=[];let releaseTeam;
 window.request=(url,args)=>{tCalls.push({url,args});return new Promise(res=>{releaseTeam=()=>res({...tScope,enabled:true,effective_state:'active',match_mode:args.match_mode,revision:1,league_revision:3,selection:{O:{'1':{home:[501],away:[502]}}},source:{first_day:period.first_day,last_day:period.last_day,min_sample:2,min_profit:0,min_yield:0,groups:tGroups.slice(0,2)},expired_unsent:1})})};
 const tDraft={key:'t1',min:2,profit:0,y:0,mode:'',keys:new Set(),open:false,fLeague:'',fMarket:'',fSide:'',fSearch:''};
 btTeamScopeSelector(teamPanel,tReport,{id:'demo',name:'Sintético',stake_unit:'u'},period,tDraft,()=>scope,()=>tScope,s=>{tScope=s;btTeamScopeBotSummary(activeHost,s)});
 const tDetails=teamPanel.querySelector('details');
 require(tDetails&&!tDetails.open,'Team scope panel must start collapsed');
 tDetails.querySelector('summary').click();
 require(tDetails.open,'Team scope panel expands on click');
 require(teamPanel.textContent.includes('3 de 4 señales simuladas')&&teamPanel.textContent.includes('No elegible: Profit ≤ 0'),'Team coverage and ineligible reason visible');
 teamPanel.querySelector('[data-tscope-all]').click();
 const tApply=teamPanel.querySelector('[data-tscope-apply]');
 require(tApply.disabled&&teamPanel.textContent.includes('Elige un modo de coincidencia'),'Apply must stay disabled until explicit OR/AND mode is chosen');
 teamPanel.querySelector('input[data-tscope-mode][value="any"]').click();
 require(!tApply.disabled&&teamPanel.textContent.includes('contaron una sola vez')&&teamPanel.textContent.includes('Evaluación temporal sin fuga'),'Deduplicated preview and temporal split rendered');
 require(teamPanel.scrollWidth<=teamPanel.clientWidth+1&&document.documentElement.scrollWidth<=width+1,'Team scope panel overflow at '+width+'px');
 for(const btn of teamPanel.querySelectorAll('button')){const r=btn.getBoundingClientRect();require(r.left>=0&&r.right<=width+1&&r.height>0,'Team scope button outside viewport');}
 tApply.click();
 require(tApply.disabled&&teamPanel.textContent.includes('Verificando el backtesting y guardando equipos'),'Waiting state locks apply button');
 releaseTeam();await Promise.resolve();await Promise.resolve();
 require(tCalls.length===1&&tCalls[0].url==='rest/v1/rpc/sc_bt_team_scope'&&tCalls[0].args.match_mode==='any','Saved via sc_bt_team_scope');
 require(teamPanel.textContent.includes('Filtro de equipos aplicado')&&activeHost.textContent.includes('Filtro de equipos activo'),'Confirmed saved team scope shown in panel and bot header');
 require(activeHost.scrollWidth<=activeHost.clientWidth+1&&document.documentElement.scrollWidth<=width+1,'Active bot header with team scope overflow at '+width+'px');
 window.confirm=oldConfirm;
 // Real restricted renderer must not reveal controls.
 const restricted=document.createElement('div');
 btDimensionAuditPanel(restricted,{...report,premium_report:false});
 require(!restricted.querySelector('input'),'Restricted report rendered controls');
 // Real today panels, using the original insertion and synthetic read responses only.
 const todayCalls=[],now=Date.now(),asOf=new Date(now).toISOString(),kick=new Date(now+Math.floor((evTodayDayEnd(now)-now)/2)).toISOString();
 const match={fid:1,lid:1,home:'Equipo Local',away:'Equipo Visitante',day:0,kick,market:'O',prob:.61,ev:8.8,price:1.82,book:'Casa sintética',seen:asOf};
 window.request=(url,args)=>{
  todayCalls.push([url,args.dimension]);
  return Promise.resolve({as_of:asOf,bot:{id:'demo',name:'Bot de prueba con nombre largo'},rows:args.dimension==='odds'?[match,{...match,market:'Y',prob:null,ev:null}]:[match],next:null});
 };
 renderTodayFixture();
 const probToday=$('bandToday-prob'),oddsToday=$('bandToday-odds');
 require(probToday&&oddsToday&&!probToday.open&&!oddsToday.open&&todayCalls.length===0,'Today panels must start closed');
 probToday.querySelector('summary').click();oddsToday.querySelector('summary').click();
 for(let i=0;i<40&&(!probToday.querySelector('[data-ev-today-count]').textContent||!oddsToday.querySelector('[data-ev-today-count]').textContent);i++)await new Promise(r=>setTimeout(r,10));
 require(todayCalls.length===2&&todayCalls.every(c=>c[0]==='rest/v1/rpc/sc_band_possibles_today')&&new Set(todayCalls.map(c=>c[1])).size===2,'Separate probability and odds queries only');
 require(probToday.textContent.includes('Prob. 61.00%')&&oddsToday.textContent.includes('Cuota 1.82')&&oddsToday.textContent.includes('Frecuencias históricas'),'Today candidates visible with the correct metrics');
 for(const list of [probToday,oddsToday]){
  require(list.querySelector('[data-ev-today-count]').textContent==='1 partido','Group by fixture');
  require(list.scrollWidth<=list.clientWidth+1,'Today panel overflow');
  for(const row of list.querySelectorAll('.btScopeRow')){
   const rect=row.getBoundingClientRect();
   require(row.scrollWidth<=row.clientWidth+1&&rect.left>=0&&rect.right<=width+1,'Today row outside viewport');
  }
  list.querySelector('summary').click();
 }
 require(document.documentElement.scrollWidth<=width+1,'Today page overflow');
 const combination=$('filterCombinationProfitPanel'),existingEv=$('evModelProfitPanel');
 require(combination&&!combination.open&&existingEv&&!existingEv.open,'Profit panels must start collapsed');
 require(combination.getBoundingClientRect().height<120,'Collapsed profit should occupy only one summary');
 const profitCalls=[];
 window.request=(url,args)=>{
  profitCalls.push(url);
  return Promise.resolve({as_of:asOf,bot_count:1,verified_sent:8,unclassified:1,rows:Array.from({length:7},(_,i)=>({mask:i+1,model:'geo',sent:1,wins:1,losses:0,voids:0,pending:0,excluded:0,profit:.8}))});
 };
 combination.querySelector('summary').click();
 for(let i=0;i<40&&!combination.querySelector('[data-ev-model-count]').textContent;i++)await new Promise(r=>setTimeout(r,10));
 require(profitCalls.length===1&&profitCalls[0]==='rest/v1/rpc/sc_filter_combination_profit','Only the requested report queried');
 const groups=[...combination.querySelectorAll('[data-filter-combination]')];
 require(groups.length===7&&groups.every(g=>!g.open),'Seven compact, collapsed combinations');
 require(combination.textContent.includes('1 entrega sin evidencia suficiente')&&combination.querySelector('[data-ev-model-count]').textContent==='7 alertas','Verified classified count');
 const last=combination.querySelector('[data-filter-combination="7"]');last.querySelector('summary').click();
 require(last.open&&last.textContent.includes('Poisson geométrico')&&last.textContent.includes('Yield +80.00%'),'Model profit detail accessible');
 const boxes=[combination,...groups,...last.querySelectorAll('article')];
 require(boxes.every(e=>e.scrollWidth<=e.clientWidth+1),'Profit combination overflow');
 require(document.documentElement.scrollWidth<=width+1,'Profit page overflow');
 combination.querySelector('summary').click();require(!combination.open&&combination.getBoundingClientRect().height<120,'Profit collapses to one row');
 return {width,combinations:8,overflow:false,tableScrollable:panel.querySelector('.btScroll').scrollWidth>panel.querySelector('.btScroll').clientWidth};
}
const childScript=width=>globals+functions+'\n'+todayFunctions+'\n'+todayFixture+'\n('+browserCheck.toString()+')('+width+').then(r=>parent.visualReport('+width+',r),e=>parent.visualReport('+width+',{error:e.message}));';
function childHtml(width){
 return '<!doctype html><html lang="es"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><style>'+css+'</style></head><body><nav id="tabs"><button id="bots" class="on">Bots</button></nav><main id="app"><section id="detail"><div id="btAnalytics"></div></section></main><script>'+childScript(width)+'</script></body></html>';
}
function outerHtml(){
 const sources=JSON.stringify(widths.map(width=>({width,src:childHtml(width)}))).replace(/</g,'\\u003c');
 const script=`
 const results=new Map(),fixtures=${sources},out=document.getElementById('result');
 window.visualReport=(width,result)=>{
  results.set(width,result);
  out.textContent=JSON.stringify([...results.values()]);
  if(results.size===fixtures.length)out.dataset.visualStatus=fixtures.every(f=>results.get(f.width)?.combinations===8&&!results.get(f.width)?.error)?'PASS':'FAIL';
 };
 for(const f of fixtures){
  const iframe=document.createElement('iframe');
  iframe.style.cssText='display:block;border:0;width:'+f.width+'px;height:3200px';
  iframe.srcdoc=f.src;document.body.append(iframe);
 }`;
 new vm.Script(script);
 return '<!doctype html><html><head><meta charset="utf-8"></head><body><pre id="result" data-visual-status="PENDING"></pre><script>'+script+'</script></body></html>';
}
for(const width of widths)new vm.Script(childScript(width));
const fixture=outerHtml();
if(process.argv.includes('--self-test')){
 assert.ok(fixture.includes('data-visual-status="PENDING"'));
 assert.ok(!fixture.includes('supabase.co'),'No application credentials or production URLs');
 console.log('Synthetic browser fixtures generated and syntax checked for all three viewport widths.');
 process.exit(0);
}
const candidates=['google-chrome','google-chrome-stable','chromium','chromium-browser'];
const chrome=candidates.find(bin=>{try{execFileSync(bin,['--version'],{stdio:'ignore',timeout:5000});return true}catch{return false}});
assert.ok(chrome,'No working Chromium executable on the test runner');
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags89-browser-'));
try{
 const file=path.join(dir,'fixture.html');fs.writeFileSync(file,fixture);
 const result=execFileSync(chrome,['--headless','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--disable-background-networking','--no-first-run','--no-default-browser-check','--user-data-dir='+path.join(dir,'profile'),'--window-size=1400,900','--virtual-time-budget=6000','--dump-dom',pathToFileURL(file).href],{encoding:'utf8',timeout:60000,maxBuffer:8*1024*1024,stdio:['ignore','pipe','ignore']});
 const marker=result.match(/<pre id="result" data-visual-status="(PASS|FAIL|PENDING)">([\s\S]*?)<\/pre>/);
 assert.ok(marker,'Browser did not render result marker');
 assert.equal(marker[1],'PASS',marker[2]);
 console.log('Visual regression passed: '+marker[2]);
}finally{fs.rmSync(dir,{recursive:true,force:true})}
