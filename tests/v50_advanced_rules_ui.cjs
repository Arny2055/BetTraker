const assert=require('node:assert/strict');
const el=(tag,text)=>({tag,text,children:[],value:'',hidden:false,disabled:false,append(...x){this.children.push(...x)},remove(){},});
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

const legacy={advanced_filters:[{metric:'gf',scope:'home',op:'gte',value:2},{metric:'gc',scope:'away',op:'lte',value:1}]};
assert.deepEqual(advancedFilterEditor(legacy).get(),legacy.advanced_filters);
assert.match(advancedRuleText(legacy),/ Y /);
const grouped={advanced_filters:[{metric:'gf',scope:'avg',op:'between',value:1,value_max:2,group:1},{metric:'elo',scope:'diff',op:'gt',value:100,group:1},{metric:'n',scope:'both',op:'gte',value:5}]};
assert.deepEqual(advancedFilterEditor(grouped).get(),grouped.advanced_filters);
assert.match(advancedRuleText(grouped),/\(.* O .*\) Y /);
assert.equal(advancedConditionInvalid(grouped.advanced_filters[0]),false);
for(const bad of [{value:null},{value:1,group:0},{value:2,op:'between',value_max:1},{value:1,group:1.5},{value:1,op:'between',value_max:null}])assert.equal(advancedConditionInvalid(bad),true);
console.log('V50 UI: 10 assertions passed');
