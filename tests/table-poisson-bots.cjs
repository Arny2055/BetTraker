'use strict';
const fs=require('node:fs');
const assert=require('node:assert/strict');
const path=require('node:path');
const vm=require('node:vm');
const html=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8');
const start=html.indexOf("const geoModel='geo_poisson_v1'");
const end=html.indexOf('let boardModel=',start);
assert.ok(start>=0 && end>start);
const label=html.match(/function deliveredProfitModelLabel\(m\)\{[^\n]+\}/)[0];
const ctx=vm.createContext({});
vm.runInContext(html.slice(start,end)+'\n'+label+'\nthis.api={availableModels,availableBotModels,methodName,modelName,poissonWindowSubmit,deliveredProfitModelLabel,tablePoissonModel};',ctx);
const a=ctx.api,model=a.tablePoissonModel;
assert.ok(!a.availableModels(true).includes(model));
assert.ok(!a.availableBotModels(true,false).includes(model));
assert.match(a.availableBotModels(true,true), /value="table_poisson_v1">Poisson de tablas/);
assert.match(a.availableBotModels(false,false,model), /value="table_poisson_v1" disabled/);
assert.match(a.availableBotModels(false,true), /consensus_v1" disabled/);
for(const w of [0,5,10,15]){
 const suffix=w?' · últimos '+w:'';
 assert.equal(a.methodName({model,poisson_window:w}),'Poisson de tablas'+suffix);
 assert.equal(a.deliveredProfitModelLabel(model+(w?':w'+w:'')),'Poisson de tablas'+suffix);
 assert.equal(a.poissonWindowSubmit(model,w,{poisson_window:0}),w);
}
assert.throws(()=>a.poissonWindowSubmit(model,7,{}));
assert.ok(html.includes('capacity.table_poisson_ready===true'));
assert.ok(html.includes('o.model===tablePoissonModel&&access.table_poisson_ready!==true'));
assert.ok(html.includes('no se reconstruyen señales antiguas con resultados actuales'));
console.log('Poisson de tablas: UI gating, labels, all 4 windows, histories and readiness passed');
