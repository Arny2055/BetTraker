'use strict';
const assert=require('node:assert/strict');
const fs=require('node:fs');
const vm=require('node:vm');
const html=fs.readFileSync(require('node:path').join(__dirname,'../index.html'),'utf8');
const start=html.indexOf('function btDimensionAudit(series');
const end=html.indexOf('function btAnalytics(r,b,settings){',start);
assert.ok(start>=0&&end>start);
const block=html.slice(start,end);
const ctx={esc:String,methodName:()=> 'Modelo sintético',date:String,time:String,labels:{O:'Over',Y:'BTTS'},btTable:(head,rows)=>JSON.stringify({head,rows})};
vm.createContext(ctx);
vm.runInContext(block,ctx);
const audit=(series,selected=[],total=series.length)=>JSON.parse(JSON.stringify(ctx.btDimensionAudit(series,total,selected)));
const rec=(id,key='O',at=id*100,known=at+20,p=.6,price=1.7,ev=2)=>[id,1,key,1,p,at+10,at,known,'synthetic',[price,ev,'Synthetic']];
const records=Array.from({length:10},(_,i)=>rec(i+1));
records.push(rec(8,'Y',800,820));
records.push(rec(4,'Y',790,810)); // same fixture as the early record, result too late for fit
const original=JSON.stringify(records);
const base=audit(records);
assert.equal(base.cut,800);
assert.equal(base.initial.fixtures,7);
assert.equal(base.final.fixtures,3);
assert.equal(base.initial.n,7);
assert.equal(base.final.n,4);
assert.equal(base.unassigned,1);
assert.equal(base.initial.joint,null);
assert.equal(JSON.stringify(records),original,'must not modify history');
assert.equal(audit(records,[],records.length-1).complete,false);
assert.equal(audit(records,[],null).complete,false);
const test=records.concat([rec(11,'O',1100,1120,null,null,null),rec(12,'O',1200,1220,'',0,NaN)]);
for(let bits=0;bits<8;bits++){
 const dims=['ev','prob','odds'].filter((_,i)=>bits&(1<<i));
 const r=audit(test,dims);
 assert.deepEqual(r.selectedFields,dims);
 assert.equal(r.initial.n+r.final.n+r.unassigned+r.invalid+r.duplicates,r.total);
 if(bits===0){assert.equal(r.initial.joint,null);assert.equal(r.final.joint,null);}
 else {
  for(const z of [r.initial,r.final]){
    assert.ok(z.joint<=z.n);
    for(const f of dims)assert.ok(z.joint<=z.available[f]);
  }
  assert.equal(r.final.n-r.final.joint,2,'missing values never treated as present');
 }
}
const dups=audit([...records,rec(1),rec(1),[null,1,'O'],rec(14,'INVALID')]);
assert.equal(dups.duplicates,3);
assert.equal(dups.invalid,2);
assert.equal(dups.initial.n+dups.final.n+dups.unassigned+dups.invalid+dups.duplicates,dups.total);
const tied=audit([rec(1,'O',100),rec(2,'O',100),rec(3,'O',100)]);
assert.equal(tied.cut,null);
assert.equal(tied.unassigned,3);
const empty=audit([]);
assert.equal(empty.cut,null);
assert.equal(empty.total,0);
const timing=audit([rec(1,'O',100,100),rec(2,'O',200,300),rec(3,'O',300,400),rec(4,'O',400,null)]);
assert.ok(timing.unassigned>=3);
assert.equal(timing.final.n>=0,true);
const makeRoot=()=>{
 const toggles=['ev','prob','odds'].map(v=>({checked:false,dataset:{dimension:v}}));
 const out={innerHTML:'',textContent:''};
 return {innerHTML:'',textContent:'',toggles,out,querySelectorAll:()=>toggles,querySelector:()=>out};
};
const root=makeRoot();
ctx.btDimensionAuditPanel(root,{premium_report:true,total:test.length,series:test});
assert.ok(root.innerHTML.includes('Solo Backtesting'));
assert.equal(root.toggles.some(x=>x.checked),false);
assert.ok(!root.out.innerHTML.includes('Todos disponibles'));
root.toggles[1].checked=true;
root.toggles[1].onchange();
assert.ok(root.out.innerHTML.includes('Probabilidad disponible'));
assert.ok(root.out.innerHTML.includes('Todos disponibles'));
const restricted=makeRoot();
ctx.btDimensionAuditPanel(restricted,{premium_report:false,total:0,series:[]});
assert.equal(restricted.innerHTML,'');
assert.equal(restricted.toggles[0].onchange,undefined);
assert.ok(html.includes("if(r.premium_report)btDimensionAuditPanel($('btDimensionAudit'),r)"));
assert.ok(!/request\s*\(|fetch\s*\(|localStorage|sessionStorage|\/rpc\//.test(block),'diagnostics have no network or persistence');
assert.doesNotThrow(()=>new vm.Script(html.split('<script type=module>')[1].split('</script>')[0]));
console.log('Backtesting coverage diagnostics: all eight combinations, chronology, duplicate exclusion, permissions, read-only UI and script syntax passed.');
