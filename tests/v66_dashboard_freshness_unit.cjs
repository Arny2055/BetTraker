const fs=require('node:fs'),vm=require('node:vm'),assert=require('node:assert/strict');
const s=fs.readFileSync(require('node:path').join(__dirname,'../assets/v24/app-shell-v66.js'),'utf8');
const pick=(a,b)=>s.slice(s.indexOf(a),s.indexOf(b,s.indexOf(a)));
const sels=[['1X2','LOCAL','Local'],['1X2','EMPATE','Empate'],['1X2','VISITANTE','Visitante'],['OU25','OVER_25','Over'],['OU25','UNDER_25','Under'],['BTTS','BTTS_SI','Sí'],['BTTS','BTTS_NO','No']];
const node=(tag,text,cls)=>({tag,text,cls,items:[],append(...x){this.items.push(...x)},replaceChildren(...x){this.items=x}});
const time=Date.parse('2026-12-16T21:20:00Z');class FixedDate extends Date {static now(){return time}}
const ctx={Date:FixedDate,el:node,cardSelections:sels,isProb:v=>typeof v==='number'&&v>=0&&v<=1,percent:v=>(v*100).toFixed(1)+'%',dec:v=>v.toFixed(2),mexDate:v=>String(v),v24ConfidenceText:()=> 'No evaluable',v24ConfidenceEntry:()=>null};
vm.createContext(ctx);vm.runInContext(pick('function calendarStatus','function match')+pick('function durationMinutes','function teamIdentity')+pick('function proQuoteFresh','function proDraft')+pick('function v54RenderCardSummary','function renderDay'),ctx);
assert.equal(ctx.calendarStatus('NS','2026-12-16T20:00:00Z',time),'NS_PAST');
assert.equal(ctx.calendarStatus('NS','2026-12-16T22:00:00Z',time),'NS');
assert.equal(ctx.calendarStatus('FT','2026-12-16T20:00:00Z',time),'FT');
const kick='2026-12-17T21:00:00Z', m={id:1,kickoff:kick};
const z={estado:'OK_TARJETA',version:'BETAGS_V18C',external_calls:0,fixture_id:1,kickoff:kick,estado_proveedor:'NS',evaluado_en:'2026-12-16T21:20:00Z',cuotas_estado:'DESACTUALIZADA',captura:{captured_at:'2026-12-16T21:10:00Z',provider_updated_at:'2026-12-16T18:00:00Z',edad_min:200},prediction:{modelos:[{modelo:'GEO',estado:'REGISTRADO',probabilidades:[.5,.25,.25,.6,.4,.55,.45]}]},cuotas:[{bookmaker_id:1,bookmaker_name:'Casa',odds:2.2,market:'1X2',selection:'LOCAL'}]};
const out=node('div');ctx.v54RenderCardSummary(out,z,m);const dump=JSON.stringify(out);assert.match(dump,/EV informativo/);assert.match(dump,/\+10.0%/);assert.match(dump,/hace 10 min/);assert.match(dump,/hace 3 h 20 min/);assert.match(dump,/archivadas/);assert(!ctx.proQuoteFresh(z,time));
z.prediction=null;z.geo_preview={estado:'HISTORIAL_DESACTUALIZADO'};ctx.v54RenderCardSummary(out,z,m);assert.match(JSON.stringify(out),/historial desactualizado/);
z.cuotas_estado='VIGENTE_TEMPORAL';z.captura.provider_updated_at='2026-12-16T21:00:00Z';assert(ctx.proQuoteFresh(z,time));
console.log('OK: status, freshness, archived EV, true source/capture age, absent model reason');
