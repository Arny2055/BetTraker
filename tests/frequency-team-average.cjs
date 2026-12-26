// Tests equal-weight frequencies and historical evidence in the bot editor.
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const source=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
let selected=['O','1'];const host={innerHTML:'',querySelectorAll:()=>[],addEventListener(){}},help={}
const form={elements:{model:{value:'frequency_pure_v1'}},querySelectorAll(q){return q==='[data-predictive]'?[]:selected.map(value=>({value}))},addEventListener(){}}
const ctx={structuredClone,form,labels:{O:'Over 2.5','1':'Local'},pureFrequency:'frequency_pure_v1',esc:String,fmt:x=>Number(x).toFixed(2),$:id=>id==='frequencyRows'?host:help}
vm.createContext(ctx)
vm.runInContext(source.slice(source.indexOf('const frequencyScopes='),source.indexOf('async function edit(b,allowMultiple')),ctx)
const rules={O:{both_venue:{min:60,max:80,n:4}},'1':{both_all_5:{min:50,max:100,n:4}}}
ctx.rules=rules
const binding=vm.runInContext('bindFrequency(form,{frequency_rules:rules})',ctx)
assert.deepEqual(JSON.parse(JSON.stringify(binding.read())),rules)
assert.match(host.innerHTML,/Promedio de ambos · casa\/fuera/)
assert.match(host.innerHTML,/Promedio de ambos · general/)
assert.match(host.innerHTML,/Mínimo de partidos por equipo/)
assert.match(host.innerHTML,/Victorias del local y derrotas del visitante/)
ctx.x={market:'O',frequency_snapshot:{scopes:{home_venue:{n:10,counts:{O:7}},away_venue:{n:20,counts:{O:10}}}}}
assert.match(vm.runInContext('frequencyEvidence(x,rules)',ctx),/60.00% \(local 7\/10 · visitante 10\/20\)/)
delete ctx.x.frequency_snapshot.scopes.away_venue.counts.O
assert.match(vm.runInContext('frequencyEvidence(x,rules)',ctx),/sin muestra de ambos equipos/)
ctx.x={market:'1',frequency_snapshot:{scopes:{home_all_5:{n:5,counts:{'1':4}},away_all_5:{n:4,counts:{'1':1}}}}}
assert.match(vm.runInContext('frequencyEvidence(x,rules)',ctx),/5 últimos: 52.50%/)
console.log('PASS: equal team weights, per-market filters, periods, sample size per team, missing data and historic evidence.')
