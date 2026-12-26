// Offline test: verifies per-selection frequency configuration and null-safe display.
const assert=require('node:assert/strict'),fs=require('node:fs'),vm=require('node:vm'),path=require('node:path')
const source=fs.readFileSync(path.join(__dirname,'../index.html'),'utf8')
let selected=['O','Y'];const predictive=[{},{}],callbacks={},host={innerHTML:'',querySelectorAll:()=>[],addEventListener:(n,fn)=>callbacks[n]=fn}
const help={},model={value:'frequency_pure_v1'}
const form={elements:{model},querySelectorAll(q){return q==='[data-predictive]'?predictive:selected.map(value=>({value}))},addEventListener:(k,fn)=>callbacks['form'+k]=fn}
const ctx={structuredClone,form,labels:{O:'Over 2.5',Y:'BTTS Sí'},pureFrequency:model.value,esc:String,fmt:x=>Number(x).toFixed(2),$:id=>id==='frequencyRows'?host:help}
vm.createContext(ctx)
vm.runInContext(source.slice(source.indexOf('const frequencyScopes='),source.indexOf('async function edit(b,allowMultiple')),ctx)
const original={O:{home_venue_5:{min:60,max:90,n:5}},Y:{league:{min:55,max:100,n:20}}}
const binding=vm.runInContext('bindFrequency(form,{frequency_rules:'+JSON.stringify(original)+'})',ctx)
assert(predictive.every(x=>x.hidden))
assert.match(host.innerHTML,/Over 2.5/);assert.match(host.innerHTML,/BTTS Sí/)
assert.deepEqual(JSON.parse(JSON.stringify(binding.read())),original)
selected=['O'];callbacks.formchange({target:{name:'markets'}})
assert(!host.innerHTML.includes('BTTS Sí'));assert.deepEqual(JSON.parse(JSON.stringify(binding.read())),{O:original.O})
selected=['O','Y'];callbacks.formchange({target:{name:'markets'}})
assert.deepEqual(JSON.parse(JSON.stringify(binding.read())),original)
model.value='frequency_bayes_v1';binding.mode();assert(predictive.every(x=>!x.hidden))
selected=['X'];assert.deepEqual(JSON.parse(JSON.stringify(binding.read())),{})
model.value='frequency_pure_v1';binding.mode();assert.throws(()=>binding.read(),/al menos una frecuencia/)
assert.match(vm.runInContext('frequencyEvidence({market:"O",frequency_snapshot:{scopes:{league:{n:10,counts:{O:7}}}}},{O:{league:{}}})',ctx),/70.00% \(7\/10\)/)
assert.match(source,/x\.prob==null\?'Frecuencias históricas/)
console.log('PASS: frequency mode, saved filters, per-selection isolation, optional/required rules, evidence and null-safe UI.')
