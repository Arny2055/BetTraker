const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const html = fs.readFileSync(path.join(__dirname, '..', 'index.html'), 'utf8');
function source(name) {
  const match = html.match(new RegExp('^function '+name+'\\([^]*?^}', 'm'));
  assert.ok(match, 'Missing '+name);
  return match[0];
}
const group = vm.runInNewContext(source('btGroups')+'\n'+source('btIntervalGroups')+'\nbtIntervalGroups');
const rows = [-100,-30.001,-30,-20.001,-20,-15.001,-15,-10.001,-10,-5.001,-5,-3.001,-3,-0.001,0,2.999,3,4.999,5,9.999,10,14.999,15,19.999,20,29.999,30,75].map((ev,id)=>({id,interval:[2,ev,'Casa sintética'],p:.55}));
rows.push({id:28,interval:[2,null]},{id:29,interval:[2,NaN]},{id:30,interval:[2,Infinity]},{id:31});
const result = group(rows,'ev');
const actual = Array.from(result, ([label,items])=>[label,Array.from(items,x=>x.id)]);
assert.deepEqual(actual, [
  ['Sin datos',[28,29,30,31]],
  ['Menos de -30%',[0,1]],
  ['-30% a < -20%',[2,3]],
  ['-20% a < -15%',[4,5]],
  ['-15% a < -10%',[6,7]],
  ['-10% a < -5%',[8,9]],
  ['-5% a < -3%',[10,11]],
  ['-3% a < 0%',[12,13]],
  ['0% a < 3%',[14,15]],
  ['3% a < 5%',[16,17]],
  ['5% a < 10%',[18,19]],
  ['10% a < 15%',[20,21]],
  ['15% a < 20%',[22,23]],
  ['20% a < 30%',[24,25]],
  ['Desde 30%',[26,27]]
]);
assert.deepEqual(actual.flatMap(([,ids])=>ids).sort((a,b)=>a-b), rows.map(x=>x.id), 'Every pick belongs to exactly one interval');
assert.deepEqual(Array.from(group(rows.slice(14,28),'ev'), ([label])=>label), actual.slice(8).map(([label])=>label), 'Positive-only reports unchanged');
assert.deepEqual(Array.from(group(rows.slice(0,2),'odds'), ([label])=>label), ['2.00 a < 2.50']);
assert.deepEqual(Array.from(group(rows.slice(0,2),'prob'), ([label])=>label), ['55% a < 60%']);
assert.deepEqual(Array.from(group(rows.slice(0,2),'book'), ([label])=>label), ['Casa sintética']);
console.log('PASS signed EV interval boundaries, missing data, coverage, positive-only and other dimensions');
