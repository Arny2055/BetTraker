// Issue #119: test the actual match card renderers and delegated controls, without real network.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),vm=require('node:vm')
const {execFileSync}=require('node:child_process'),{pathToFileURL}=require('node:url')
const html=fs.readFileSync(path.join(__dirname,'..','index.html'),'utf8')
const slice=(a,b)=>{const x=html.indexOf(a),y=html.indexOf(b,x);assert.ok(x>=0&&y>x,a);return html.slice(x,y)}
const source=slice('const geoModel=','async function render(next=tab)')+slice('function nextOdds(','function validClose(')+slice('const scanHours=','function timingControls(')+slice('const frequencyScopes=','function frequencyPanel(')+slice('const evBucketLabels=','function filterBacktestRange(')+';\n'
const setup=`
const $=id=>document.getElementById(id),app=typeof document==='undefined'?null:$('app')
const zone='America/Mexico_City',date=d=>new Date(d).toISOString().slice(0,10),time=d=>new Date(d).toISOString().slice(11,16)
const fmt=x=>Number(x).toFixed(2),signed=x=>fmt(x),esc=x=>String(x??'').replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('>','&gt;').replaceAll('"','&quot;')
const markets=['1','X','2','O','U','Y','N'],labels={'1':'Local',X:'Empate','2':'Visitante',O:'Over 2.5',U:'Under 2.5',Y:'BTTS Sí',N:'BTTS No'}
const day=date(Date.now()),version=1,tab='games',leagues=[{id:9,name:'Liga de prueba',country:'Mexico'}],pushOptions=[['goal','Goles']],defaultEvents=['goal'],pushControl=()=>'',togglePhone=async()=>{},jumpGame=null
let session={email:'synthetic@example.invalid'},calls=[]
const syncAccount=()=>true,render=()=>{},accountPage=()=>{},error=e=>{throw e},api=async(p)=>{calls.push({p});return p==='bots?order=name'?testBots:[]}
const now=Date.now(),stamp=new Date(now-60000).toISOString(),future=new Date(now+3600000).toISOString(),past=new Date(now-3600000).toISOString(),archiveStamp=new Date(now-7200000).toISOString()
const probs={'1':.6,X:.2,'2':.2,O:.55,U:.45,Y:.51,N:.49}
const g={id:7,lid:9,h:11,a:22,home:'Club Deportivo de Nombre Extenso',away:'Visitante Unido de Nombre Extenso',kick:future,status:'NS',hg:null,ag:null,hn:8,an:9,x:1.5,y:.8,probs,maher_probs:null,consensus_probs:{'1':.99},prices:{'1':[2,'Casa prueba',stamp],X:[5.5,'Casa prueba',stamp]}}
const live={...g,id:8,kick:past,status:'2H',elapsed:70,hg:2,ag:1,prices:{'1':[2,'Casa prueba',archiveStamp]}}
const end={...live,id:9,status:'FT',hg:3,ag:2}
const archived={models:{geo_poisson_v1:{probs:{...probs,'1':.4,X:.3,'2':.3},home_n:4,away_n:5,observed:archiveStamp},consensus_v1:{probs:{'1':.99}}},prices:live.prices,frequency_source:'captured',frequency_snapshot:{scopes:{home_venue:{n:5,counts:{O:3}},away_venue:{n:5,counts:{O:2}},home_venue_5:{n:5,counts:{O:3}},away_venue_5:{n:5,counts:{O:2}},league:{n:10,counts:{O:5}}}}}
const venueHome={rows:[{id:11,gp:8,gf:16,ga:8}],summary:{gp:100,gf:160,ga:120}},venueAway={rows:[{id:22,gp:9,gf:9,ga:18}],summary:{gp:100,gf:120,ga:160}}
const leagueTables={lid:9,season:2026,as_of:stamp,tables:{season:{home:venueHome,away:venueAway}}}
archived.models.table_poisson_v1={probs:{...probs,'1':.31,X:.32,'2':.37},home_n:8,away_n:9,observed:archiveStamp}
const quote={fid:8,kick:past,state:'available',expires_at:future,prices:[1.4,4,9]}
const baseBot={id:'b1',name:'Prueba <script> privada',active:true,leagues:[9],markets:['1','O'],model:'geo_poisson_v1',poisson_window:5,pmin:55,pmax:85,omin:1.5,omax:3,emin:-5,emax:30,scan_mode:'hours',scan_hours:[3],mode:'all',bookmaker:'Casa prueba',frequency_rules:{'1':{home_venue:{min:40,max:80,n:4}}}}
const testBots=[baseBot,{...baseBot,id:'b2',name:'Otro bot',leagues:[10],active:false},{...baseBot,id:'b3',name:'Temporada completa',poisson_window:0}]
const possible={state:'ok',as_of:new Date(now).toISOString(),rows:[{fid:7,lid:9,kick:future,day:0,market:'1',prob:.65,price:2,ev:30,book:'Casa prueba',seen:stamp},{fid:8,kick:future,day:0,market:'O',prob:.99,price:2,ev:99,book:'Otra',seen:stamp}]}
const filterEv={enabled:true,min_sample:30,min_profit:5,buckets:[{key:'3_5',active:true}]}
const bands={config:{prob:{enabled:true,minimum:30,profit_min:1,ranges:[{k:5,ok:true}]},odds:{enabled:false}}}
const liveBots=[{model:'dixon_robinson_minute_v1',period:'FT',active:true,minute_min:65,minute_max:75,price_min:1.5,price_max:3,min_probability:55,min_ev:-3}]

let quality={status:'fresh',captured_at:stamp,provider_at:stamp,bookmakers:1,markets_found:2,markets:{'1':{quote_seen:stamp,quote_price:2,quote_book:'Casa prueba',quote_status:'fresh',quote_source:stamp},X:{quote_seen:stamp,quote_price:5.5,quote_book:'Casa prueba',quote_status:'unverified',quote_source:stamp}}}
const request=async(p,b)=>{calls.push({p,b});if(p.endsWith('sc_pre_quote_quality'))return quality;if(p.endsWith('sc_match_prematch'))return archived;if(p.endsWith('sc_league_tables'))return leagueTables;if(p.endsWith('sc_match_stats'))return b.p_requests.map(x=>({fid:x.fid,kind:x.kind,state:'ready',final:x.fid===9,fetched_at:stamp,elapsed:70,payload:{teams:[{team:{id:11},statistics:[{type:'Total Shots',value:6}]}]}}));if(p.endsWith('sc_live_board_quotes'))return [quote];if(p.endsWith('sc_watch_game'))return [];if(p.endsWith('sc_capacity'))return {manage_accounts:true,permissions:{ev_filter:true}};if(p.endsWith('sc_bot_possibles'))return possible;if(p.endsWith('sc_bot_ev_filter'))return filterEv;if(p.endsWith('sc_bot_bands'))return bands;if(p.endsWith('sc_live_paper_status_v3'))return liveBots;throw Error('Unexpected RPC '+p)}
`
const unit=vm.runInNewContext(setup+source+`
(()=>{
 const league=leagues[0],pre=qtHeaderHtml(g,league,null,false),playing=qtHeaderHtml(live,league,quote,true),finished=qtHeaderHtml(end,league,quote,false)
 const table=qtModelsTableHtml(g,false),privateTable=qtModelsTableHtml(g,true),archiveTable=qtModelsTableHtml(archived,false,true)
 const tp=tablePoissonFixtureSnapshot(g,leagueTables),tpTable=qtModelsTableHtml({...g,table_poisson_snapshot:tp},false)
 const selector=availableBoardModels(false),botSelector=availableBotModels(false,false)
 const endedPrediction=tablePoissonFixtureSnapshot(live,leagueTables),latePrediction=tablePoissonFixtureSnapshot(g,leagueTables,Date.parse(future))
 const full=card(g,league),archivedSummary=matchPrematchModelHtml(archived,geoModel,true),archivedNoEv=matchPrematchModelHtml(archived,geoModel,false)
 const bad=qtSummaryTiles(null,{'1':[3,'X',future]},future)
 const expired=qtQuoteHtml(live,{...quote,expires_at:archiveStamp})
 const restricted=qtQuoteHtml(live,{...quote,state:'suspended'})
 const inspect=matchRulesPrematchHtml(g,baseBot,{possible,prematch:archived,ev:filterEv,bands,permitted:true})
 const missing=matchRulesPrematchHtml(g,baseBot,{possible:{...possible,rows:[]},prematch:archived,permitted:false})
 const pure=matchRulesPrematchHtml(g,{...baseBot,model:pureFrequency},{possible})
 const windowRef=matchRuleReference(g,baseBot,'1',archived)
 const seasonRef=matchRuleReference(g,{...baseBot,poisson_window:0},'1',archived)
 const otherHouse=matchRuleReference(g,{...baseBot,poisson_window:0,bookmaker:'Otra casa'},'1',archived)
 const archivedRef=matchRuleReference(live,{...baseBot,poisson_window:0},'1',archived)
 const resultRules={inspect,missing,pure,windowRef,seasonRef,otherHouse,archivedRef,mismatch:matchRulePossibleRows({...possible,rows:[{...possible.rows[0],kick:past}]},g,baseBot).length,missingVal:matchRuleInRange(null,0,100),negEv:matchRuleInRange(-3,-5,-1),invalid:matchRuleHorizon({...g,kick:'invalid'}),freq:matchRuleFrequency(archived,'both_venue_5','O'),live:matchRulesLiveHtml(live,liveBots[0]),outside:matchRulePossibleMessage(possible,g,testBots[1]),finished:matchRulePossibleMessage(possible,end,baseBot)}
 session=null;const guest=card(g,league)
 return {pre,playing,finished,table,privateTable,archiveTable,tp,tpTable,selector,botSelector,endedPrediction,latePrediction,full,archivedSummary,archivedNoEv,bad,expired,restricted,guest,resultRules}
})()`,{document:{getElementById:()=>null}})
assert.match(unit.pre,/football\/teams\/11.png/);assert.match(unit.pre,/football\/teams\/22.png/);assert.match(unit.pre,/Prepartido/);assert.match(unit.pre,/vs/)
assert.match(unit.playing,/70′/);assert.match(unit.playing,/2 : 1/);assert.match(unit.playing,/LIVE · 1 X 2/);assert.match(unit.playing,/1\.40/);assert.match(unit.playing,/Siguiendo/)
assert.match(unit.finished,/3 : 2/);assert.match(unit.finished,/PRE · 1 X 2/);assert.doesNotMatch(unit.finished,/LIVE · 1 X 2/)
assert.match(unit.selector,/table_poisson_v1/);assert.doesNotMatch(unit.botSelector,/table_poisson_v1/)
assert.ok(unit.tp);assert.equal(unit.tp.hn,8);assert.equal(unit.tp.an,9);assert.ok(Math.abs(unit.tp.probs.O+unit.tp.probs.U-1)<1e-12);assert.equal(unit.endedPrediction,null);assert.equal(unit.latePrediction,null)
assert.match(unit.tpTable,/Poisson de tablas/);assert.match(unit.tpTable,/8L \/ 9V/);assert.match(unit.archiveTable,/31\.00%/)
assert.match(unit.table,/60\.00%/);assert.doesNotMatch(unit.table,/Consensus/);assert.match(unit.privateTable,/99\.00%/);assert.match(unit.archiveTable,/40\.00%/);assert.doesNotMatch(unit.archiveTable,/60\.00%/)
assert.match(unit.full,/data-pre-ev="19\.999/);assert.match(unit.full,/data-qt-best/);assert.match(unit.full,/data-ev-state="ref">\+20\.00%<small>ref\.<\/small>/)
assert.doesNotMatch(unit.full,/qtTile|qtGrid3|qtGrid2/);assert.match(unit.full,/qtProbBar/);assert.match(unit.full,/qtQualityDetails/)
assert.match(unit.archivedSummary,/-20\.00%/);assert.doesNotMatch(unit.archivedNoEv,/-20\.00%|>\+\d/)
assert.match(unit.bad,/Sin probabilidades/);assert.doesNotMatch(unit.bad,/PRE 3\.00/)
assert.match(unit.expired,/PRE · 1 X 2/);assert.match(unit.restricted,/LIVE suspendidas/);assert.doesNotMatch(unit.guest,/60\.00%|20\.00%|data-qt-best|data-pre-quality/)
console.log('PASS: Quant card headers, verified-live fallback, honest EV states, no duplicate tiles, permission/missing/guest guards.')
const rr=unit.resultRules
assert.match(rr.inspect,/Posible en Local/);assert.match(rr.inspect,/65\.00%/);assert.match(rr.inspect,/Últimos 5/);assert.match(rr.inspect,/3 h/);assert.match(rr.inspect,/Menos de|3% a &lt; 5%/);assert.match(rr.inspect,/Filtro[s]? rentables/);assert.doesNotMatch(rr.inspect,/99\.00%|<script>/)
assert.match(rr.missing,/No figura en Posibles/);assert.match(rr.missing,/No permite saber qué regla/);assert.doesNotMatch(rr.missing,/60\.00%/)
assert.doesNotMatch(rr.pure,/>Probabilidad<|>EV</)
assert.equal(rr.windowRef.prob,null);assert.equal(rr.windowRef.ev,null);assert.equal(rr.seasonRef.prob,60);assert.equal(rr.otherHouse.price,null);assert.equal(rr.archivedRef.prob,40)
assert.equal(rr.mismatch,0);assert.equal(rr.missingVal,'unknown');assert.equal(rr.negEv,'within');assert.equal(rr.invalid,false);assert.equal(rr.freq.p,50)
assert.match(rr.live,/70′/);assert.match(rr.live,/Dentro del rango/);assert.match(rr.outside,/liga no está seleccionada/);assert.match(rr.finished,/Fuera de la consulta/)
console.log('PASS: bot rule inspector, strict fixture/kick and window, negative EV, actual vs reference, pure frequency, selected house and live minute.')
// Real Chromium verification uses a same-origin iframe with exact CSS viewport (Chrome's
// outer desktop window may clamp at 500px). No outside requests; all RPC responses synthetic.
const probe=`
const check=(v,m)=>{if(!v)throw Error(m)}
const wait=()=>new Promise(r=>setTimeout(r,40))
async function run(){
 const staleGame={...g,id:10}
 const staleQuality={status:'stale',captured_at:stamp,provider_at:archiveStamp,bookmakers:9,markets_found:2,markets:{'1':{quote_seen:stamp,quote_price:2,quote_book:'Casa prueba',quote_status:'stale',quote_source:archiveStamp},X:{quote_seen:stamp,quote_price:5.5,quote_book:'Casa prueba',quote_status:'stale',quote_source:archiveStamp}}}
 openedLeague=9;scoreboard([g,staleGame,live,end],false,[],version,past,future,{matches:{}})
 const find=id=>document.querySelector('[data-game="'+id+'"]')
 const click=(root,k)=>root.querySelector('[data-qt-tab="'+k+'"]').click()
 const pane=(root,k)=>root.querySelector('[data-qt-pane="'+k+'"]')
 const selected=(root,k)=>root.querySelector('[data-qt-tab="'+k+'"]').getAttribute('aria-selected')==='true'&&!pane(root,k).hidden&&root.open&&root.querySelectorAll('[data-qt-pane]:not([hidden])').length===1
 const noOverflow=()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth
 const verifyLayout=()=>{check(noOverflow(),'body overflow');for(const card of document.querySelectorAll('.qtCard')){check(card.scrollWidth<=card.clientWidth+1,'card overflow');for(const b of card.querySelectorAll('[data-qt-tab]'))check(b.getBoundingClientRect().height>=40,'tab touch target')}}
 let pre=find(7);pre.open=true;await wait()
 check(selected(pre,'summary'),'NS summary default');check(pre.querySelectorAll('.qtTeam .crest').length===2,'crests')
 check(pre.querySelectorAll('.qtTile').length===0,'no duplicate summary tiles')
 check(!pre.querySelector('.qtQualityDetails').open,'quality details collapsed by default')
 check(pre.querySelector('[data-qt-best]').dataset.verified==='true'&&pre.querySelector('[data-qt-best]').textContent.includes('+20.00%'),'verified EV banner')
 const evFresh=pre.querySelector('[data-pre-market="1"] td[data-pre-ev]')
 check(evFresh.dataset.evState==='fresh'&&!evFresh.classList.contains('ref')&&evFresh.textContent==='+20.00%','fresh EV verified')
 const evUnverified=pre.querySelector('[data-pre-market="X"] td[data-pre-ev]')
 check(evUnverified.dataset.evState==='ref'&&evUnverified.classList.contains('ref')&&evUnverified.textContent.includes('+10.00%'),'unverified EV shown as honest reference')
 check(pre.querySelector('[data-pre-market="X"]').dataset.qtVerified==='false','unverified row not marked verified')
 check(!calls.some(c=>c.p.endsWith('sc_match_stats')),'NS requested live stats');verifyLayout()
 // Stale-only source match (e.g. provider timestamp > 6h): EV still shown as ref, banner clearly warns no alerts.
 const savedQuality=quality;quality=staleQuality
 let staleEl=find(10);staleEl.open=true;await wait()
 check(staleEl.querySelector('[data-qt-best]').dataset.verified==='ref'&&staleEl.querySelector('[data-qt-best]').textContent.includes('+20.00%')&&staleEl.querySelector('[data-qt-best]').textContent.includes('no genera alertas'),'stale ref banner')
 const evStale=staleEl.querySelector('[data-pre-market="1"] td[data-pre-ev]')
 check(evStale.dataset.evState==='ref'&&evStale.textContent.includes('+20.00%')&&evStale.textContent.includes('ref.'),'stale EV shown as ref')
 check(staleEl.querySelector('[data-qt-quality-summary]').textContent.includes('9 casas'),'quality summary updated')
 verifyLayout()
 quality=savedQuality
 check(!calls.some(c=>c.p.endsWith('sc_league_tables')),'tables requested before needed')
 click(pre,'models');await wait();check(pane(pre,'models').textContent.includes('Poisson de tablas')&&pane(pre,'models').textContent.includes('8L / 9V'),'table prediction in models');check(selected(pre,'models'),'models select');check(!pane(pre,'models').textContent.includes('Consensus'),'consensus permission');verifyLayout()
 click(pre,'freq');check(selected(pre,'freq'),'freq select');check(!!pane(pre,'freq').querySelector('[data-freq-period="5"]'),'frequency selector')
 pane(pre,'freq').querySelector('[data-freq-period="5"]').click();await wait();check(pane(pre,'freq').querySelector('[data-freq-period="5"]').getAttribute('aria-pressed')==='true','frequency window');verifyLayout()
 click(pre,'stats');check(selected(pre,'stats'),'NS stats tab');check(pane(pre,'stats').textContent.includes('al iniciar'),'NS no statistics');
 check(!calls.some(c=>c.p.endsWith('sc_match_stats')),'NS stats tab requested live stats')
 check(!calls.some(c=>c.p==='bots?order=name'),'bot catalog eagerly read')
 click(pre,'bots');await wait();check(selected(pre,'bots'),'bots tab select');check(calls.filter(c=>c.p==='bots?order=name').length===1,'lazy bot catalog');check(!calls.some(c=>c.p.endsWith('sc_bot_possibles')),'no bot selected but Posibles called')
 const choose=(el,id)=>{const field=pane(el,'bots').querySelector('[data-match-rule-bot]');field.value=id;field.dispatchEvent(new Event('change',{bubbles:true}))}
 choose(pre,'b1');await wait();check(pane(pre,'bots').textContent.includes('Posible en Local')&&pane(pre,'bots').textContent.includes('65.00%'),'selected bot data');check(!pane(pre,'bots').querySelector('script'),'bot name escapes HTML');verifyLayout()
 choose(pre,'b2');await wait();check(pane(pre,'bots').textContent.includes('Esta liga no está seleccionada'),'out of league');check(calls.filter(c=>c.p.endsWith('sc_bot_possibles')).length===1,'paused/other league no lookup');verifyLayout()
 click(pre,'stats');check(selected(pre,'stats'),'restore stats');
 // A started game uses archived data, not current board probabilities, and restores archived EV.
 let game=find(8);game.open=true;await wait();check(selected(game,'stats'),'started stats default')
 check(game.querySelector('.matchStatsBody').textContent.includes('Remates totales'),'live stats');verifyLayout()
 click(game,'summary');await wait();check(selected(game,'summary'),'started summary')
 check(pane(game,'summary').textContent.includes('40.00%')&&!pane(game,'summary').textContent.includes('60.00%'),'archived summary')
 check(pane(game,'summary').textContent.includes('-20.00%'),'archived EV restored');verifyLayout()
 click(game,'models');check(pane(game,'models').textContent.includes('40.00%'),'archived models');verifyLayout()
 click(game,'bots');await wait();check(selected(game,'bots'),'live game bots');pane(game,'bots').querySelector('[data-match-rules-kind=live]').click();await wait();choose(game,'dixon_robinson_minute_v1-FT');await wait();check(pane(game,'bots').textContent.includes('70′')&&pane(game,'bots').textContent.includes('Dentro del rango'),'live minute and rule');verifyLayout()
 click(game,'freq');verifyLayout();check(calls.filter(c=>c.p.endsWith('sc_match_prematch')&&c.b.target===8).length===1,'duplicate archive call')
 // Arrow navigation and model redraw preserve the selected pane.
 const active=game.querySelector('[data-qt-tab="freq"]');active.dispatchEvent(new KeyboardEvent('keydown',{key:'ArrowLeft',bubbles:true}));check(selected(game,'models'),'keyboard')
 $('boardModel').value=maherModel;$('boardModel').dispatchEvent(new Event('change'));await wait();game=find(8);pre=find(7);check(selected(game,'models')&&selected(pre,'stats'),'redraw loses tab state')
 $('boardModel').value=tablePoissonModel;$('boardModel').dispatchEvent(new Event('change'));await wait();pre=find(7);game=find(8)
 click(pre,'summary');await wait();check(pane(pre,'summary').textContent.includes('Poisson de tablas')&&pane(pre,'summary').textContent.includes('8L / 9V'),'table model summary')
 click(game,'summary');await wait();check(pane(game,'summary').textContent.includes('31.00%')&&!pane(game,'summary').textContent.includes('60.00%'),'historical table prediction')
 check(calls.filter(c=>c.p.endsWith('sc_league_tables')).length===1,'reuse league table cache across cards and renders');verifyLayout()
 const final=find(9);final.open=true;await wait();check(selected(final,'stats'),'FT stats default');check(final.querySelector('.qtScore').textContent==='3 : 2','final score');verifyLayout()
 check(calls.every(c=>c.p.startsWith('rest/v1/rpc/')||c.p==='bots?order=name'),'unexpected network path')
 stopScores();return {width:window.innerWidth,ok:true}
}
run().then(result=>parent.document.body.dataset.probe=JSON.stringify(result)).catch(e=>{parent.document.body.dataset.probe=JSON.stringify({ok:false,error:e.stack})})
`
if(process.env.BETAGS_QUANT_OFFLINE_ONLY==='1'&&!process.env.CI){console.log('Chromium deferred (explicit local-only mode).');process.exit(0)}
const chrome=['/usr/bin/google-chrome','/usr/bin/chromium','/usr/bin/chromium-browser'].find(p=>fs.existsSync(p));assert.ok(chrome,'Chromium required')
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'betags-quant-')),outer=path.join(dir,'viewport.html')
const css=html.match(/<style>([\s\S]*?)<\/style>/)[1]
try{
 // srcdoc is same-origin and permits parent probe even with restrictive file URL security.
 const frame='<!doctype html><html><head><meta charset=utf-8><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\'; style-src \'unsafe-inline\'; img-src data:"><style>'+css+'</style></head><body><div id=msg></div><main id=app></main><script>'+setup+source+probe+'</script></body></html>'
 for(const width of [320,390,1280]){
  fs.writeFileSync(outer,'<!doctype html><html><body><iframe style="border:0" width="'+width+'" height="850" srcdoc="'+frame.replaceAll('&','&amp;').replaceAll('"','&quot;')+'"></iframe></body></html>')
  const out=execFileSync(chrome,['--headless=new','--no-sandbox','--disable-gpu','--disable-dev-shm-usage','--window-size=1400,1000','--virtual-time-budget=1200','--dump-dom',pathToFileURL(outer).href],{encoding:'utf8',maxBuffer:8*1024*1024,timeout:30000,stdio:['ignore','pipe','ignore']})
  const match=out.match(/<body[^>]*data-probe="([^"]+)"/);assert.ok(match,'Missing Chromium probe at '+width)
  const result=JSON.parse(match[1].replaceAll('&quot;','"').replaceAll('&amp;','&'))
  assert.equal(result.ok,true,result.error);assert.equal(result.width,width,'Wrong iframe viewport size')
  console.log('PASS: Quant match card Chromium '+width+'px')
 }
}finally{fs.rmSync(dir,{recursive:true,force:true})}
